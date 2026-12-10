# shellcheck shell=bash
# Ops library: the one place pi-lab scripts get env loading, logging, alerting,
# alert de-duplication, locking and Mastodon access.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
#   pilab_init my-job            # loads .env, sets the log tag, creates state dir
#
# .env (the Site config) is parsed, never sourced, with docker compose's dotenv
# rules: KEY=value, optional "export ", 'single quotes' are literal, "double
# quotes" and bare values expand ${VAR}/$VAR, a bare value ends at " #". No
# command substitution. Variables already in the environment win over .env,
# exactly as they do for compose.
#
# Interface (everything else in this file is private):
#   log / warn / die <msg>                 tagged output; die exits 1
#   require_cmds <cmd>...                  die unless every command exists
#   is_placeholder <value>                 true for "", "change-me", "change-me-*"
#   notify <title> <priority> <tags> <body>
#                                          deliver an Alert to ntfy; non-zero if undelivered
#   alert_once <key> <title> <priority> <tags> <body>
#                                          notify only when <body> changed for <key> or the
#                                          repeat window elapsed; sets ALERT_SENT=true|false.
#                                          <body> must be stable: no timestamps in it.
#   alert_clear <key>                      forget <key> (call when the condition recovers)
#   with_lock <name> <cmd>...              run <cmd> holding an exclusive flock on <name>
#   host_short                             the Pi's short hostname
#   utc_stamp                              UTC timestamp usable in file names (2026-09-23T19-47-10Z)
#   age_hours <epoch|iso-timestamp>        whole hours since then; -1 when unknown
#   report_issues <key> <title> <tags> <subject> [issue]...
#                                          a health monitor's verdict: no issues clears <key>'s
#                                          Alert; otherwise one alert_once listing them
#   job_rows                               the job table (jobs.conf) without comments/blanks
#   render_unit <src> <dst>                write a systemd unit with __REPO_DIR__ filled in
#   mastodon_enabled                       true when MASTODON_LOCAL_DOMAIN is a real domain
#   stack_compose <args>...                docker compose over the main stack, plus the
#                                          Mastodon stack when mastodon_enabled
#   compose_mastodon <args>...             docker compose over the main + Mastodon stacks
#   profile_enabled <name>                 true when the compose profile (media, docs) is on:
#                                          COMPOSE_PROFILES lists it, or is unset (all on)
#   stop_disabled_profiles                 stop running Services whose profile is off; their
#                                          containers and data stay
#   mastodon_rails [exec-args]... < ruby   rails runner in mastodon-web; prints KEY=VAL lines
#   kv_get <key> <text>                    value of the last KEY=... line in <text>
#   env_get <key>                          value of <key> in $ENV_FILE as the parser reads
#                                          it (last assignment wins); "" when absent
#   env_set <key> <value>                  set <key> in $ENV_FILE in place (appends when
#                                          absent), quoted when needed; file stays 0600;
#                                          also exported, so later compose calls see it
#   branch_checkout <dir> <remote> <branch> write|read
#                                          make <dir> a clean checkout of <remote>'s <branch>
#                                          (cloning on first use). When the remote answers that
#                                          the branch doesn't exist, "write" starts an empty
#                                          orphan branch and "read" dies; when the remote can't
#                                          be reached, both die without touching <dir>.
#   pg_dump_readable <container> <dump>    pg_restore -l the custom-format dump with the
#                                          database's own version: inside <container> when it
#                                          runs, else in a throwaway container of its compose
#                                          image; non-zero if unreadable
#
# Configuration (from .env or the environment):
#   PI_LAB_ALERT_URL              ntfy topic URL (default http://127.0.0.1:2586/pi-lab-alerts)
#   ALERT_URL                     per-script override, set by the caller before notify
#   PI_LAB_ALERT_REPEAT_SECONDS   alert_once repeat window (default 3600); ALERT_REPEAT_SECONDS
#                                 overrides it per script
#   PILAB_NOTIFY_TIMEOUT          seconds notify waits for ntfy (default 15)
#   PILAB_LOCK_TIMEOUT            seconds with_lock waits for a lock (default 3600)
#   COMPOSE_PROFILES              optional parts of the main stack to run (default media,docs;
#                                 empty runs neither)

if [[ -n "${_PILAB_COMMON_LOADED:-}" ]]; then
  return 0
fi
_PILAB_COMMON_LOADED=1

PILAB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$PILAB_LIB_DIR/../.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_DIR/.env}"
PILAB_STATE_DIR="${PILAB_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pi-lab}"
PILAB_TAG="${PILAB_TAG:-pi-lab}"
PILAB_DEFAULT_ALERT_URL="http://127.0.0.1:2586/pi-lab-alerts"
# The optional parts of the main stack (compose profiles), all on by default.
PILAB_DEFAULT_PROFILES="media,docs"

pilab_init() {
  PILAB_TAG="${1:-$PILAB_TAG}"
  _pilab_load_env
  mkdir -p "$PILAB_STATE_DIR"
}

# Parse one .env line into _PILAB_K/_PILAB_V; non-zero for blanks and comments.
_pilab_env_line() {
  local line="${1%$'\r'}" val
  [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]] || return 1
  _PILAB_K="${BASH_REMATCH[2]}"
  val="${BASH_REMATCH[3]}"
  val="${val#"${val%%[![:space:]]*}"}"
  if [[ $val =~ ^\'([^\']*)\' ]]; then
    _PILAB_V="${BASH_REMATCH[1]}"
    return 0
  elif [[ $val =~ ^\"(([^\"\\]|\\.)*)\" ]]; then
    val="${BASH_REMATCH[1]}"
    val="${val//\\\"/\"}"
  else
    val="${val%%[[:space:]]#*}"
    val="${val%"${val##*[![:space:]]}"}"
  fi
  _PILAB_V="$(_pilab_expand "$val")"
}

# Expand ${NAME} and $NAME from variables already set; anything else is literal.
_pilab_expand() {
  local rest="$1" out="" name
  while [[ $rest =~ ^([^\$]*)\$(\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))(.*)$ ]]; do
    name="${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}"
    out+="${BASH_REMATCH[1]}${!name:-}"
    rest="${BASH_REMATCH[5]}"
  done
  printf '%s' "$out$rest"
}

_pilab_load_env() {
  [[ -f "$ENV_FILE" ]] || return 0
  local line
  local -A from_file=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    _pilab_env_line "$line" || continue
    # The environment wins over .env, except over values an earlier line set.
    if [[ -n "${!_PILAB_K+x}" && -z "${from_file[$_PILAB_K]:-}" ]]; then
      continue
    fi
    from_file[$_PILAB_K]=1
    export "$_PILAB_K=$_PILAB_V"
  done <"$ENV_FILE"
}

log() { printf '[%s] %s\n' "$PILAB_TAG" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$PILAB_TAG" "$*" >&2; }
die() {
  printf '[%s] ERROR: %s\n' "$PILAB_TAG" "$*" >&2
  exit 1
}

require_cmds() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command missing: $cmd"
  done
}

is_placeholder() {
  [[ -z "$1" || "$1" == "change-me" || "$1" == change-me-* ]]
}

notify() {
  local title="$1" priority="${2:-default}" tags="${3:-}" body="${4:-}"
  local url="${ALERT_URL:-${PI_LAB_ALERT_URL:-$PILAB_DEFAULT_ALERT_URL}}"
  local -a headers=(-H "Title: $title" -H "Priority: $priority")
  [[ -n "$tags" ]] && headers+=(-H "Tags: $tags")
  if ! command -v curl >/dev/null 2>&1; then
    warn "curl missing; alert not delivered: $title"
    return 1
  fi
  if ! curl -fsS -m "${PILAB_NOTIFY_TIMEOUT:-15}" "${headers[@]}" --data-binary "$body" "$url" >/dev/null 2>&1; then
    warn "alert not delivered to $url: $title"
    return 1
  fi
}

_alert_state_file() { printf '%s/alert-%s.state' "$PILAB_STATE_DIR" "$1"; }

# shellcheck disable=SC2034  # ALERT_SENT is read by callers
alert_once() {
  local key="$1" title="$2" priority="$3" tags="$4" body="$5"
  local state repeat hash last_hash="" last_epoch=0 now
  state="$(_alert_state_file "$key")"
  repeat="${ALERT_REPEAT_SECONDS:-${PI_LAB_ALERT_REPEAT_SECONDS:-3600}}"
  hash="$(printf '%s' "$body" | sha256sum | cut -d' ' -f1)"
  if [[ -f "$state" ]]; then
    read -r last_hash last_epoch <"$state" || true
  fi
  [[ "$last_epoch" =~ ^[0-9]+$ ]] || last_epoch=0
  now="$(date +%s)"
  ALERT_SENT=false
  if [[ "$hash" != "$last_hash" ]] || ((now - last_epoch >= repeat)); then
    if notify "$title" "$priority" "$tags" "$body"; then
      ALERT_SENT=true
      mkdir -p "$PILAB_STATE_DIR"
      printf '%s %s\n' "$hash" "$now" >"$state"
    fi
  fi
}

alert_clear() { rm -f "$(_alert_state_file "$1")"; }

with_lock() {
  local name="$1"
  shift
  mkdir -p "$PILAB_STATE_DIR"
  (
    flock -w "${PILAB_LOCK_TIMEOUT:-3600}" 9 || die "timed out waiting for lock: $name"
    "$@"
  ) 9>"$PILAB_STATE_DIR/$name.lock"
}

host_short() { hostname -s 2>/dev/null || hostname; }

utc_stamp() { date -u +%Y-%m-%dT%H-%M-%SZ; }

report_issues() {
  local key="$1" title="$2" tags="$3" subject="$4" body issue
  shift 4
  if (($# == 0)); then
    alert_clear "$key"
    log "ok"
    return 0
  fi
  body="$subject on $(host_short):"
  for issue in "$@"; do body+=$'\n'"- $issue"; done
  alert_once "$key" "$title" high "$tags" "$body"
  printf '%s\n' "$body" >&2
  log "alert sent: $ALERT_SENT"
}

job_rows() { awk '$0 !~ /^[[:space:]]*(#|$)/' "$REPO_DIR/scripts/systemd/jobs.conf"; }

render_unit() { sed "s|__REPO_DIR__|$REPO_DIR|g" "$1" >"$2"; }

age_hours() {
  local when="$1" epoch now
  if [[ -z "$when" ]]; then
    echo -1
    return
  elif [[ "$when" =~ ^[0-9]+$ ]]; then
    epoch="$when"
  else
    # Accept file-name timestamps such as 2026-02-21T09-53-03Z as well as ISO 8601.
    when="$(printf '%s' "$when" | sed -E 's/T([0-9]{2})-([0-9]{2})-([0-9]{2})Z$/T\1:\2:\3Z/')"
    epoch="$(date -d "$when" +%s 2>/dev/null || echo 0)"
  fi
  now="$(date +%s)"
  if ((epoch > 0)); then
    echo $(((now - epoch) / 3600))
  else
    echo -1
  fi
}

mastodon_enabled() {
  local domain="${MASTODON_LOCAL_DOMAIN:-}"
  ! is_placeholder "$domain" && [[ "$domain" != example.com && "$domain" != *.example.com ]]
}

# Unset means "everything, as this Pi has always run"; set but empty means none.
_pilab_profiles() { printf '%s' "${COMPOSE_PROFILES-$PILAB_DEFAULT_PROFILES}"; }

profile_enabled() { [[ ",$(_pilab_profiles)," == *",$1,"* ]]; }

stack_compose() {
  local -a files=(-f "$REPO_DIR/docker-compose.yml")
  mastodon_enabled && files+=(-f "$REPO_DIR/docker-compose.mastodon.yml")
  COMPOSE_PROFILES="$(_pilab_profiles)" docker compose "${files[@]}" "$@"
}

compose_mastodon() {
  COMPOSE_PROFILES="$(_pilab_profiles)" docker compose \
    -f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml" "$@"
}

stop_disabled_profiles() {
  local profile name base running
  local -a services to_stop
  base="$(COMPOSE_PROFILES="" stack_compose config --services 2>/dev/null)" || return 0
  running="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  for profile in ${PILAB_DEFAULT_PROFILES//,/ }; do
    profile_enabled "$profile" && continue
    mapfile -t services < <(COMPOSE_PROFILES="$profile" stack_compose config --services 2>/dev/null |
      grep -vxF -f <(printf '%s\n' "$base") || true)
    to_stop=()
    for name in "${services[@]}"; do
      grep -qxF "$name" <<<"$running" && to_stop+=("$name")
    done
    ((${#to_stop[@]} > 0)) || continue
    log "profile '$profile' is off: stopping ${to_stop[*]} (containers and data are kept)"
    COMPOSE_PROFILES="$profile" stack_compose stop "${to_stop[@]}"
  done
  return 0
}

mastodon_rails() {
  compose_mastodon exec -T "$@" mastodon-web bundle exec rails runner -
}

kv_get() {
  printf '%s\n' "$2" | awk -F= -v k="$1" '$1==k{print substr($0, index($0, "=") + 1)}' | tail -n 1
}

pg_dump_readable() {
  # shellcheck disable=SC2016  # expanded by the container's shell, not this one
  local check='f="$(mktemp)" && cat >"$f" && pg_restore -l "$f" >/dev/null; rc=$?; rm -f "$f"; exit $rc'
  local image
  if [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; then
    docker exec -i "$1" sh -c "$check" <"$2"
    return
  fi
  # Database down (e.g. mid-restore): same image, throwaway container.
  image="$(compose_mastodon config --format json 2>/dev/null |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["services"][sys.argv[1]]["image"])' "$1" 2>/dev/null)" ||
    return 1
  docker run --rm -i "$image" sh -c "$check" <"$2"
}

env_get() {
  [[ -f "$ENV_FILE" ]] || return 0
  local line value=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    _pilab_env_line "$line" && [[ "$_PILAB_K" == "$1" ]] && value="$_PILAB_V"
  done <"$ENV_FILE"
  printf '%s' "$value"
}

env_set() {
  local tmp value="$2"
  if [[ ! "$value" =~ ^[A-Za-z0-9_./:@,+=%-]*$ ]]; then
    [[ "$value" != *"'"* ]] || die "env_set $1: values containing ' are not supported"
    value="'$value'"
  fi
  touch "$ENV_FILE"
  tmp="$(mktemp "$ENV_FILE.XXXXXX")"
  K="$1" V="$value" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"] }
    index($0, k "=") == 1 { if (!done) print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' "$ENV_FILE" >"$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ENV_FILE"
  export "$1=$2"
}

branch_checkout() {
  local dir="$1" remote="$2" branch="$3" mode="$4" rc=0
  if [[ ! -d "$dir/.git" ]]; then
    git init -q "$dir" || die "git init $dir failed"
    git -C "$dir" remote add origin "$remote"
  elif [[ "$(git -C "$dir" remote get-url origin 2>/dev/null)" != "$remote" ]]; then
    git -C "$dir" remote set-url origin "$remote"
  fi
  git -C "$dir" config user.name >/dev/null 2>&1 || git -C "$dir" config user.name "pi-lab automation"
  git -C "$dir" config user.email >/dev/null 2>&1 ||
    git -C "$dir" config user.email "pi-lab@$(host_short)"

  # Exit 2 = the remote answered and has no such branch. Any other failure is a
  # failure to ask, which must never be mistaken for "empty" (a writer would
  # then publish a tree without everything already on the branch).
  git -C "$dir" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1 || rc=$?
  if ((rc == 0)); then
    git -C "$dir" fetch -q origin "+refs/heads/$branch:refs/remotes/origin/$branch" ||
      die "fetching $branch from $remote failed"
    git -C "$dir" checkout -q -B "$branch" "origin/$branch" || die "checkout of $branch failed"
    git -C "$dir" reset -q --hard "origin/$branch" || die "reset of $branch failed"
    git -C "$dir" clean -qfdx
  elif ((rc == 2)); then
    [[ "$mode" == write ]] || die "branch not found on $remote: $branch"
    git -C "$dir" update-ref -d "refs/remotes/origin/$branch" 2>/dev/null || true
    git -C "$dir" checkout -q --detach 2>/dev/null || true
    git -C "$dir" update-ref -d "refs/heads/$branch" 2>/dev/null || true
    git -C "$dir" checkout -q --orphan "$branch" || die "could not start branch $branch"
    git -C "$dir" rm -rqf --cached . >/dev/null 2>&1 || true
    git -C "$dir" clean -qfdx
  else
    die "cannot reach $remote (git ls-remote exit $rc); nothing was changed"
  fi
}
