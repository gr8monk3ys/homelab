#!/usr/bin/env bash
# Deploy: fast-forward the Pi's checkout to origin/main, then bring the stack and
# automation up to date (`make update`). The part up to the fast-forward is
# self-contained, so it can bootstrap a checkout that predates it:
#   git fetch origin && git show origin/main:pi/scripts/ops/update.sh | bash
# (from a homelab checkout; in a standalone pi-lab checkout drop the pi/).
#
# Why not plain `git pull`: when upstream stops tracking a runtime file (e.g.
# n8n/config, which holds n8n's credential encryption key) git deletes it from
# the working tree. Files that the NEW .gitignore ignores are therefore kept:
# their owning containers are stopped, the files copied aside, the checkout
# fast-forwarded and the files put back. Anything upstream deleted outright stays
# deleted. Nothing is touched unless the fast-forward is possible.
set -euo pipefail

# The stack folder: $REPO_DIR, else the folder this script belongs to, else (when
# piped into bash) the repo of the current directory, else ~/homelab. Inside the
# homelab repo the stack is the pi/ subfolder: git work runs at the checkout root
# but only looks at that folder, and the stack steps run inside it.
app="${REPO_DIR:-}"
if [[ -z "$app" && -f "${BASH_SOURCE[0]:-}" ]]; then
  app="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi
[[ -n "$app" ]] || app="$(git rev-parse --show-toplevel 2>/dev/null || true)"
app="${app:-$HOME/homelab}"
[[ -f "$app/docker-compose.yml" || ! -f "$app/pi/docker-compose.yml" ]] || app="$app/pi"
repo="$(git -C "$app" rev-parse --show-toplevel 2>/dev/null)" ||
  { echo "[update] ERROR: no checkout at $app" >&2; exit 1; }
prefix="$(git -C "$app" rev-parse --show-prefix)" # "pi/" in homelab, "" in a standalone checkout
scope="${prefix:-.}"
cd "$repo"
branch="${PI_LAB_DEPLOY_BRANCH:-main}"
upstream="origin/$branch"
log() { printf '[update] %s\n' "$*"; }
die() {
  printf '[update] ERROR: %s\n' "$*" >&2
  exit 1
}

git fetch -q origin "$branch" || die "git fetch failed"

# The old State capture job committed snapshots/ on main and its push could be
# rejected, leaving local-only commits. Keep those on a local branch and step
# HEAD back to the shared base (working tree untouched), so the Deploy can
# fast-forward. Any other local commit is the operator's to sort out.
if ! git merge-base --is-ancestor HEAD "$upstream"; then
  base="$(git merge-base HEAD "$upstream")"
  if [[ -z "$(git diff --name-only "$base" HEAD -- . ":!${prefix}snapshots/")" ]]; then
    keep_branch="pi-snapshots-local-$(date -u +%Y%m%d%H%M%S)"
    git branch "$keep_branch" HEAD
    git reset -q "$base"
    git checkout -q -- "${prefix}snapshots/" 2>/dev/null || true
    git clean -qfd -- "${prefix}snapshots/"
    log "moved $(git rev-list --count "$base..$keep_branch") local snapshot commit(s) to branch $keep_branch"
  else
    die "local commits on main that are not on $upstream: see 'git log $upstream..HEAD'. Rebase them
       onto $upstream (git rebase $upstream). Do NOT 'git reset --hard': it deletes runtime files
       such as n8n/config (n8n's encryption key) that this script would otherwise keep."
  fi
fi

# Files the fast-forward deletes, split into runtime files to keep (ignored by the
# new .gitignore) and files that are simply gone upstream.
# --no-renames: untracking X while adding X.example is otherwise reported as a
# rename, and the live X would be deleted without ever being considered.
mapfile -t deleted < <(git diff --no-renames --name-only --diff-filter=D HEAD "$upstream" -- "$scope")
keep_list=()
if ((${#deleted[@]} > 0)); then
  probe="$(mktemp -d)"
  git init -q "$probe"
  git show "$upstream:.gitignore" >"$probe/.gitignore" 2>/dev/null || true
  if [[ -n "$prefix" ]]; then
    mkdir -p "$probe/$prefix"
    git show "$upstream:${prefix}.gitignore" >"$probe/${prefix}.gitignore" 2>/dev/null || true
  fi
  mapfile -t keep_list < <(printf '%s\n' "${deleted[@]}" | git -C "$probe" check-ignore --no-index --stdin || true)
  rm -rf "$probe"
fi

# Local edits to tracked files that upstream also changes would block the merge.
mapfile -t upstream_changed < <(git diff --no-renames --name-only HEAD "$upstream" -- "$scope")
mapfile -t local_changed < <(git diff --name-only HEAD -- "$scope")
blocking=()
for path in "${local_changed[@]}"; do
  [[ " ${keep_list[*]} " == *" $path "* ]] && continue
  [[ " ${upstream_changed[*]} " == *" $path "* ]] && blocking+=("$path")
done
((${#blocking[@]} == 0)) || die "local edits to files upstream changed: ${blocking[*]} (commit or stash them)"

keep="$(mktemp -d)"
stopped=()
# However this ends, containers stopped below come back (a no-op for any that
# `up -d` already started), and the kept copies are discarded only after that.
trap '((${#stopped[@]} == 0)) || docker start "${stopped[@]}" >/dev/null 2>&1 || true; rm -rf "$keep"' EXIT
if ((${#keep_list[@]} > 0)); then
  running="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  for path in "${keep_list[@]}"; do
    rel="${path#"$prefix"}"
    owner="${rel%%/*}"
    if grep -qx "$owner" <<<"$running" && [[ " ${stopped[*]} " != *" $owner "* ]]; then
      stopped+=("$owner")
    fi
  done
  if ((${#stopped[@]} > 0)); then
    log "stopping ${stopped[*]} (their runtime files leave git)"
    docker stop "${stopped[@]}" >/dev/null
  fi
  for path in "${keep_list[@]}"; do
    [[ -e "$path" ]] || continue
    mkdir -p "$keep/$(dirname "$path")"
    cp -a "$path" "$keep/$path"
  done
  # Reset local modifications so they can't block the fast-forward; copies are in $keep.
  git checkout -q HEAD -- "${keep_list[@]}"
fi

restore_kept() {
  local path
  while IFS= read -r -d '' path; do
    path="${path#./}"
    mkdir -p "$(dirname "$path")"
    cp -a "$keep/$path" "$path"
    log "kept $path"
  done < <(cd "$keep" && find . \( -type f -o -type l \) -print0)
}

if ! git merge -q --ff-only "$upstream"; then
  restore_kept
  die "fast-forward failed; runtime files restored and services restarted"
fi
restore_kept
log "now at $(git log -1 --format='%h %s')"

# From here on the checkout is the new version: use its library. Automation
# first: it needs no images, and old job units point at scripts that are gone.
cd "$app"
# shellcheck source=scripts/lib/common.sh
source scripts/lib/common.sh
pilab_init update
bash scripts/install_automation.sh
stack_compose pull -q
stack_compose up -d
stop_disabled_profiles
# Services dropped from the stack. A Deploy never deletes their containers
# (something outside the stack may still use one): it names them instead.
RETIRED_SERVICES=(unbound tor privoxy watchtower scrutiny authelia)
mapfile -t leftover < <(docker ps -a --format '{{.Names}}' 2>/dev/null |
  grep -xF -f <(printf '%s\n' "${RETIRED_SERVICES[@]}") || true)
if ((${#leftover[@]} > 0)); then
  warn "retired services still present: ${leftover[*]}. Once nothing uses them, remove them with"
  warn "docker rm -f ${leftover[*]} (their data directories stay; delete those by hand too)"
fi
if is_placeholder "${PI_LAB_BACKUP_PASSPHRASE:-}"; then
  warn "PI_LAB_BACKUP_PASSPHRASE is unset or 'change-me': offsite backups are refused until you run"
  warn "scripts/backup/bootstrap_backup_passphrase.sh (see README, 'Deploying to an existing Pi')"
fi
log "done"
