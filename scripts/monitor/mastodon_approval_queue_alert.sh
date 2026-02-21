#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

if [[ -f "$REPO_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_DIR/.env"
  set +a
fi

ALERT_URL="${MASTODON_APPROVAL_ALERT_URL:-${NTFY_ALERT_URL:-${PI_LAB_ALERT_URL:-http://127.0.0.1:2586/pi-lab-alerts}}}"
ALERT_REPEAT_SECONDS="${MASTODON_APPROVAL_ALERT_REPEAT_SECONDS:-900}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/pi-lab"
STATE_FILE="$STATE_DIR/mastodon-approvals.state"
ADMIN_URL="${MASTODON_ADMIN_APPROVALS_URL:-https://${MASTODON_LOCAL_DOMAIN:-social.example.com}/admin/accounts?status=pending}"
COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

mkdir -p "$STATE_DIR"

prev_pending_count=0
prev_newest_pending_id=0
last_alert_epoch=0
if [[ -f "$STATE_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$STATE_FILE"
fi

run_out="$(docker compose "${COMPOSE_ARGS[@]}" exec -T mastodon-web bundle exec rails runner - <<'RUBY'
pending = User.pending.enabled.joins(:account).where(accounts: { domain: nil })
count = pending.count
newest_id = pending.maximum(:id) || 0
handles = pending.order(id: :desc).limit(5).map { |u| "@#{u.account.username}" }
puts "PENDING_COUNT=#{count}"
puts "NEWEST_PENDING_ID=#{newest_id}"
puts "PENDING_HANDLES=#{handles.join(',')}"
RUBY
)"

pending_count="$(printf '%s\n' "$run_out" | awk -F= '/^PENDING_COUNT=/{print $2}' | tail -n 1)"
newest_pending_id="$(printf '%s\n' "$run_out" | awk -F= '/^NEWEST_PENDING_ID=/{print $2}' | tail -n 1)"
pending_handles="$(printf '%s\n' "$run_out" | awk -F= '/^PENDING_HANDLES=/{print $2}' | tail -n 1)"

pending_count="${pending_count:-0}"
newest_pending_id="${newest_pending_id:-0}"

if ! [[ "$pending_count" =~ ^[0-9]+$ && "$newest_pending_id" =~ ^[0-9]+$ ]]; then
  echo "invalid approval queue output:" >&2
  printf '%s\n' "$run_out" >&2
  exit 1
fi

now_epoch="$(date +%s)"
alert_needed=false

if (( pending_count > 0 )); then
  if (( newest_pending_id > prev_newest_pending_id )); then
    alert_needed=true
  elif (( pending_count > prev_pending_count )) && (( now_epoch - last_alert_epoch >= ALERT_REPEAT_SECONDS )); then
    alert_needed=true
  fi
fi

if [[ "$alert_needed" == "true" ]]; then
  message="[mastodon] New approvals pending on $(hostname) at $(date -Is)"
  message+=$'\n'
  message+="- Pending accounts: ${pending_count}"

  if [[ -n "$pending_handles" ]]; then
    message+=$'\n'
    message+="- Latest: ${pending_handles}"
  fi

  message+=$'\n'
  message+="- Review queue: ${ADMIN_URL}"

  curl -fsS -m 10 \
    -H "Title: Mastodon approvals pending" \
    -H "Priority: high" \
    -H "Tags: inbox_tray,busts_in_silhouette" \
    -d "$message" \
    "$ALERT_URL" >/dev/null

  last_alert_epoch="$now_epoch"
  echo "$message"
else
  echo "approval queue unchanged (pending=${pending_count})"
fi

cat > "$STATE_FILE" <<STATE
prev_pending_count=$pending_count
prev_newest_pending_id=$newest_pending_id
last_alert_epoch=$last_alert_epoch
STATE
