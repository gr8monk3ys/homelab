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

ALERT_URL="${NTFY_ALERT_URL:-${PI_LAB_ALERT_URL:-http://127.0.0.1:2586/pi-lab-alerts}}"
NOTIFY_SUCCESS="${PI_LAB_RESTORE_DRILL_NOTIFY_SUCCESS:-false}"
HOSTNAME_STR="$(hostname -s 2>/dev/null || hostname)"

send_alert() {
  local title="$1"
  local priority="$2"
  local tags="$3"
  local body="$4"

  if ! command -v curl >/dev/null 2>&1; then
    return 1
  fi

  curl -fsS -m 10 \
    -H "Title: $title" \
    -H "Priority: $priority" \
    -H "Tags: $tags" \
    -d "$body" \
    "$ALERT_URL" >/dev/null 2>&1
}

set +e
run_out="$("$REPO_DIR/scripts/backup/restore_drill_local.sh" 2>&1)"
status=$?
set -e

if [[ "$status" -eq 0 ]]; then
  printf '%s\n' "$run_out"
  if [[ "$NOTIFY_SUCCESS" == "true" ]]; then
    success_msg="[pi-lab] Restore drill passed on ${HOSTNAME_STR} at $(date -Is)"
    success_msg+=$'\n'
    success_msg+="$run_out"
    send_alert "pi-lab restore drill ok" "default" "white_check_mark,lock" "$success_msg" || true
  fi
  exit 0
fi

printf '%s\n' "$run_out" >&2

failure_msg="[pi-lab] Restore drill FAILED on ${HOSTNAME_STR} at $(date -Is) (exit=${status})"
failure_msg+=$'\n'
failure_msg+="$run_out"
send_alert "pi-lab restore drill failed" "high" "warning,lock,backup" "$failure_msg" || true

exit "$status"
