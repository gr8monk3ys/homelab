#!/usr/bin/env bash
# Mastodon health: public web/streaming endpoints, container state/health and
# local backup freshness. Problems become one de-duplicated Alert (repeated every
# MASTODON_ALERT_REPEAT_SECONDS, default 1800, while they persist). The job itself
# succeeds whenever the check ran; it fails only when the checker breaks.
set -euo pipefail

# shellcheck source=scripts/lib/local_backup.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"
pilab_init mastodon-health
require_cmds curl docker

ALERT_URL="${MASTODON_ALERT_URL:-}"
ALERT_REPEAT_SECONDS="${MASTODON_ALERT_REPEAT_SECONDS:-1800}"
backup_max_age="${MASTODON_BACKUP_MAX_AGE_HOURS:-30}"
domain="${MASTODON_LOCAL_DOMAIN:-}"
stream_host="$(printf '%s' "${MASTODON_STREAMING_API_BASE_URL:-}" | sed -E 's#^[a-z]+://##; s#/.*##')"

issues=()

endpoint_ok() { curl -fsS --max-time 12 "$1" 2>/dev/null | grep -q OK; }

if is_placeholder "$domain"; then
  issues+=("MASTODON_LOCAL_DOMAIN is not set")
elif ! endpoint_ok "https://$domain/health"; then
  issues+=("web health endpoint failed: https://$domain/health")
fi
if [[ -n "$stream_host" ]] && ! endpoint_ok "https://$stream_host/api/v1/streaming/health"; then
  issues+=("streaming health endpoint failed: https://$stream_host/api/v1/streaming/health")
fi

for container in mastodon-db mastodon-redis mastodon-web mastodon-streaming mastodon-sidekiq mastodon-cloudflared; do
  state="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container" 2>/dev/null || echo "missing missing")"
  read -r status health <<<"$state"
  [[ "$status" == running ]] || issues+=("$container state=$status")
  [[ "$health" == healthy || "$health" == none ]] || issues+=("$container health=$health")
done

age="$(local_backup_age_hours mastodon)"
if ((age < 0)); then
  issues+=("no complete local Mastodon backup")
elif [[ "$backup_max_age" =~ ^[0-9]+$ ]] && ((age > backup_max_age)); then
  # No age in the text: alert_once re-sends whenever the body changes.
  issues+=("latest backup is older than ${backup_max_age}h")
fi

report_issues mastodon-health "Mastodon alert" "warning,satellite" "Mastodon health problems" "${issues[@]}"
