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

ALERT_URL="${MASTODON_ALERT_URL:-${NTFY_ALERT_URL:-${PI_LAB_ALERT_URL:-http://127.0.0.1:2586/pi-lab-alerts}}}"
ALERT_REPEAT_SECONDS="${MASTODON_ALERT_REPEAT_SECONDS:-1800}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/pi-lab"
STATE_FILE="$STATE_DIR/mastodon-health.state"
BACKUP_ROOT="${MASTODON_BACKUP_DIR:-$HOME/.local/state/mastodon-backups}"
BACKUP_MAX_AGE_HOURS="${MASTODON_BACKUP_MAX_AGE_HOURS:-30}"
STREAM_BASE="${MASTODON_STREAMING_API_BASE_URL:-}"
LOCAL_DOMAIN="${MASTODON_LOCAL_DOMAIN:-}"
COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")
mkdir -p "$STATE_DIR" "$BACKUP_ROOT"

prev_status_hash=""
last_alert_epoch=0
if [[ -f "$STATE_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$STATE_FILE"
fi

issues=()

if [[ -z "$LOCAL_DOMAIN" ]]; then
  issues+=("MASTODON_LOCAL_DOMAIN is not set")
else
  if ! curl -fsS --max-time 12 "https://${LOCAL_DOMAIN}/health" | grep -q 'OK'; then
    issues+=("web health endpoint failed: https://${LOCAL_DOMAIN}/health")
  fi
fi

stream_host="$(printf '%s' "$STREAM_BASE" | sed -E 's#^[a-z]+://##; s#/.*##')"
if [[ -n "$stream_host" ]]; then
  if ! curl -fsS --max-time 12 "https://${stream_host}/api/v1/streaming/health" | grep -q 'OK'; then
    issues+=("streaming health endpoint failed: https://${stream_host}/api/v1/streaming/health")
  fi
fi

containers=(
  mastodon-db
  mastodon-redis
  mastodon-web
  mastodon-streaming
  mastodon-sidekiq
  mastodon-cloudflared
)

for container in "${containers[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$container" 2>/dev/null || echo missing)"
  health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container" 2>/dev/null || echo missing)"

  if [[ "$status" != "running" ]]; then
    issues+=("${container} state=${status}")
  fi

  if [[ "$health" != "healthy" && "$health" != "none" ]]; then
    issues+=("${container} health=${health}")
  fi
done

latest_backup="$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort | tail -n 1 || true)"
if [[ -z "$latest_backup" ]]; then
  issues+=("no Mastodon backups found under ${BACKUP_ROOT}")
else
  for required in mastodon_production.dump public-system.tar.gz homelab.env SHA256SUMS; do
    [[ -f "$latest_backup/$required" ]] || issues+=("backup missing file: $latest_backup/$required")
  done

  backup_epoch="$(stat -c %Y "$latest_backup" 2>/dev/null || echo 0)"
  now_epoch="$(date +%s)"
  if [[ "$backup_epoch" =~ ^[0-9]+$ ]] && [[ "$BACKUP_MAX_AGE_HOURS" =~ ^[0-9]+$ ]]; then
    age_hours=$(( (now_epoch - backup_epoch) / 3600 ))
    if (( age_hours > BACKUP_MAX_AGE_HOURS )); then
      issues+=("latest backup is stale (${age_hours}h old, max=${BACKUP_MAX_AGE_HOURS}h)")
    fi
  fi
fi

now_epoch="$(date +%s)"
alert_sent=false
if (( ${#issues[@]} > 0 )); then
  message="[pi-lab] Mastodon health alert on $(hostname) at $(date -Is)"
  for issue in "${issues[@]}"; do
    message+=$'\n- '
    message+="$issue"
  done

  status_hash="$(printf '%s' "$message" | shasum | awk '{print $1}')"
  should_send=0
  if [[ "$status_hash" != "$prev_status_hash" ]]; then
    should_send=1
  elif (( now_epoch - last_alert_epoch >= ALERT_REPEAT_SECONDS )); then
    should_send=1
  fi

  if (( should_send == 1 )); then
    if curl -fsS -m 10 \
      -H "Title: Mastodon alert" \
      -H "Priority: high" \
      -H "Tags: warning,satellite" \
      -d "$message" \
      "$ALERT_URL" >/dev/null 2>&1; then
      alert_sent=true
      prev_status_hash="$status_hash"
      last_alert_epoch="$now_epoch"
    fi
  fi

  printf '%s\n' "$message" >&2
else
  prev_status_hash=""
  echo "mastodon health check ok at $(date -Is)"
fi

cat > "$STATE_FILE" <<STATE
prev_status_hash=$prev_status_hash
last_alert_epoch=$last_alert_epoch
STATE

if (( ${#issues[@]} > 0 )); then
  if [[ "$alert_sent" == "true" ]]; then
    echo "alert sent to $ALERT_URL" >&2
  fi
  exit 1
fi
