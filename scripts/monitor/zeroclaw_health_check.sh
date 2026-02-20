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
ALERT_REPEAT_SECONDS="${PI_LAB_ALERT_REPEAT_SECONDS:-3600}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/pi-lab"
STATE_FILE="$STATE_DIR/zeroclaw-monitor.state"
mkdir -p "$STATE_DIR"

prev_restarts=0
last_alert_hash=""
last_alert_epoch=0
if [[ -f "$STATE_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$STATE_FILE"
fi

active_state="$(systemctl --user is-active zeroclaw.service 2>/dev/null || true)"
restart_count="$(systemctl --user show zeroclaw.service -p NRestarts --value 2>/dev/null || echo 0)"
restart_count="${restart_count:-0}"

doctor_out="$(zeroclaw doctor 2>&1 || true)"
channel_out="$(zeroclaw channel doctor 2>&1 || true)"

issues=()
if [[ "$active_state" != "active" ]]; then
  issues+=("zeroclaw.service is not active (state=$active_state)")
fi

if [[ "$restart_count" =~ ^[0-9]+$ ]] && [[ "$prev_restarts" =~ ^[0-9]+$ ]]; then
  if (( restart_count > prev_restarts )); then
    issues+=("zeroclaw.service restart count increased ($prev_restarts -> $restart_count)")
  fi
else
  issues+=("unable to parse restart counts (prev=$prev_restarts current=$restart_count)")
fi

doctor_summary_line="$(printf '%s\n' "$doctor_out" | grep -E 'Summary: [0-9]+ ok, [0-9]+ warnings?, [0-9]+ errors?' | tail -n 1 || true)"
doctor_errors="$(printf '%s\n' "$doctor_summary_line" | sed -E 's/.* ([0-9]+) errors?.*/\1/' || true)"
if [[ -z "$doctor_errors" || ! "$doctor_errors" =~ ^[0-9]+$ ]]; then
  if printf '%s\n' "$doctor_out" | grep -q '❌'; then
    issues+=("zeroclaw doctor reported failures")
  fi
else
  if (( doctor_errors > 0 )); then
    issues+=("zeroclaw doctor reports $doctor_errors errors")
  fi
fi

if ! printf '%s\n' "$channel_out" | grep -Eq 'Telegram[[:space:]]+healthy'; then
  issues+=("zeroclaw channel doctor: Telegram not healthy")
fi

status_line="$(printf '%s\n' "$channel_out" | grep -E 'Summary: [0-9]+ healthy, [0-9]+ unhealthy, [0-9]+ timed out' | tail -n 1 || true)"
if [[ -n "$status_line" ]]; then
  unhealthy="$(printf '%s\n' "$status_line" | sed -E 's/.* ([0-9]+) unhealthy,.*/\1/')"
  timed_out="$(printf '%s\n' "$status_line" | sed -E 's/.* ([0-9]+) timed out.*/\1/')"
  if [[ "$unhealthy" =~ ^[0-9]+$ ]] && (( unhealthy > 0 )); then
    issues+=("channel doctor reports $unhealthy unhealthy channels")
  fi
  if [[ "$timed_out" =~ ^[0-9]+$ ]] && (( timed_out > 0 )); then
    issues+=("channel doctor reports $timed_out timed out channels")
  fi
fi

alert_sent=false
now_epoch="$(date +%s)"
if (( ${#issues[@]} > 0 )); then
  message="[pi-lab] ZeroClaw health alert on $(hostname) at $(date -Is)"
  for issue in "${issues[@]}"; do
    message+=$'\n- '
    message+="$issue"
  done

  alert_hash="$(printf '%s' "$message" | shasum | awk '{print $1}')"
  should_send=0
  if [[ "$alert_hash" != "$last_alert_hash" ]]; then
    should_send=1
  elif (( now_epoch - last_alert_epoch >= ALERT_REPEAT_SECONDS )); then
    should_send=1
  fi

  if (( should_send == 1 )); then
    if curl -fsS -m 10 \
      -H "Title: pi-lab zeroclaw alert" \
      -H "Priority: high" \
      -H "Tags: warning,robot" \
      -d "$message" \
      "$ALERT_URL" >/dev/null 2>&1; then
      alert_sent=true
      last_alert_hash="$alert_hash"
      last_alert_epoch="$now_epoch"
    fi
  fi

  printf '%s\n' "$message" >&2
else
  echo "zeroclaw health check ok at $(date -Is)"
fi

cat > "$STATE_FILE" <<STATE
prev_restarts=$restart_count
last_alert_hash=$last_alert_hash
last_alert_epoch=$last_alert_epoch
STATE

if (( ${#issues[@]} > 0 )); then
  if [[ "$alert_sent" == "true" ]]; then
    echo "alert sent to $ALERT_URL" >&2
  fi
  exit 1
fi
