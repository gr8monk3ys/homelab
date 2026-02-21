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

LOOP_URL="${MASTODON_WEEKLY_LOOP_URL:-${MASTODON_WEEKLY_REPORT_URL:-${MASTODON_ALERT_URL:-${NTFY_ALERT_URL:-${PI_LAB_ALERT_URL:-http://127.0.0.1:2586/pi-lab-alerts}}}}}"
LOCAL_DOMAIN="${MASTODON_LOCAL_DOMAIN:-social.example.com}"
ADMIN_APPROVALS_URL="${MASTODON_ADMIN_APPROVALS_URL:-https://${LOCAL_DOMAIN}/admin/accounts?status=pending}"
ADMIN_REPORTS_URL="${MASTODON_ADMIN_REPORTS_URL:-https://${LOCAL_DOMAIN}/admin/reports}"
PLAYBOOK_PATH="docs/playbooks/mastodon-moderation-weekly-loop.md"
CONTENT_TZ="${MASTODON_CONTENT_TZ:-America/Los_Angeles}"
DRAFTS_DIR="${MASTODON_DRAFTS_DIR:-$REPO_DIR/mastodon/drafts}"
DRAFT_WEEK_TAG="$(TZ="$CONTENT_TZ" date +%G-W%V)"
DRAFT_JSON_PATH="$DRAFTS_DIR/${DRAFT_WEEK_TAG}-drafts.json"

MIN_SCHEDULED_POSTS="${MASTODON_WEEKLY_LOOP_MIN_SCHEDULED_POSTS:-3}"
MIN_ACTIVE_POSTERS="${MASTODON_WEEKLY_LOOP_MIN_ACTIVE_POSTERS:-3}"
LOCAL_BACKUP_MAX_AGE_HOURS="${MASTODON_WEEKLY_LOOP_LOCAL_BACKUP_MAX_AGE_HOURS:-30}"
OFFSITE_BACKUP_MAX_AGE_HOURS="${MASTODON_WEEKLY_LOOP_OFFSITE_MAX_AGE_HOURS:-54}"

BACKUP_ROOT="${MASTODON_BACKUP_DIR:-$HOME/.local/state/mastodon-backups}"
BACKUP_REPO_DIR="${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"
HOSTNAME_STR="$(hostname -s 2>/dev/null || hostname)"
OFFSITE_SUBDIR="${MASTODON_OFFSITE_SUBDIR:-secure-backups/${HOSTNAME_STR}/mastodon}"
OFFSITE_LATEST_PATH="$BACKUP_REPO_DIR/$OFFSITE_SUBDIR/LATEST-mastodon.txt"
ADMIN_USERNAME="${MASTODON_ONBOARDING_ADMIN:-gr8monk3ys}"
COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

iso_to_epoch() {
  local iso="$1"
  local normalized=""
  local epoch=""

  if [[ -z "$iso" ]]; then
    echo 0
    return
  fi

  if epoch="$(date -d "$iso" +%s 2>/dev/null)"; then
    echo "$epoch"
    return
  fi

  # Handle timestamps like 2026-02-21T09-53-03Z
  normalized="$(printf '%s' "$iso" | sed -E 's/T([0-9]{2})-([0-9]{2})-([0-9]{2})Z/T\1:\2:\3Z/')"
  date -d "$normalized" +%s 2>/dev/null || echo 0
}

hours_since_epoch() {
  local epoch="$1"
  local now_epoch
  now_epoch="$(date +%s)"
  if [[ "$epoch" =~ ^[0-9]+$ ]] && (( epoch > 0 )); then
    echo $(( (now_epoch - epoch) / 3600 ))
  else
    echo -1
  fi
}

rails_out="$(docker compose "${COMPOSE_ARGS[@]}" exec -T -e WEEKLY_LOOP_ADMIN="$ADMIN_USERNAME" mastodon-web bundle exec rails runner - <<'RUBY'
window_start = 7.days.ago
window_end = Time.current
local_users = User.joins(:account).where(accounts: { domain: nil })
admin_username = ENV.fetch('WEEKLY_LOOP_ADMIN', 'gr8monk3ys')
admin = Account.find_by(username: admin_username, domain: nil)

scheduled_next_7d = if admin
  ScheduledStatus.where(account_id: admin.id).where(scheduled_at: Time.current..7.days.from_now).count
else
  0
end

pending_handles = local_users.pending.includes(:account).order(id: :desc).limit(5).map { |u| "@#{u.account.username}" }

puts "PENDING_APPROVALS=#{local_users.pending.count}"
puts "PENDING_SAMPLE=#{pending_handles.join(',')}"
puts "OPEN_REPORTS=#{Report.where(action_taken_at: nil).count}"
puts "NEW_SIGNUPS_7D=#{local_users.where('users.created_at >= ?', window_start).count}"
puts "ACTIVE_POSTERS_7D=#{Account.where(domain: nil).joins(:statuses).where(statuses: { created_at: window_start..window_end }).distinct.count}"
puts "POSTS_7D=#{Status.joins(:account).where(accounts: { domain: nil }, created_at: window_start..window_end).count}"
puts "SCHEDULED_NEXT_7D=#{scheduled_next_7d}"
puts "REGISTRATION_MODE=#{Setting.registrations_mode}"
puts "CAPTCHA_ENABLED=#{Setting.captcha_enabled}"
RUBY
)"

value() {
  local key="$1"
  printf '%s\n' "$rails_out" | awk -F= -v k="$key" '$1==k{print substr($0,index($0,"=")+1)}' | tail -n 1
}

pending_approvals="$(value PENDING_APPROVALS)"
pending_sample="$(value PENDING_SAMPLE)"
open_reports="$(value OPEN_REPORTS)"
new_signups_7d="$(value NEW_SIGNUPS_7D)"
active_posters_7d="$(value ACTIVE_POSTERS_7D)"
posts_7d="$(value POSTS_7D)"
scheduled_next_7d="$(value SCHEDULED_NEXT_7D)"
registration_mode="$(value REGISTRATION_MODE)"
captcha_enabled="$(value CAPTCHA_ENABLED)"

pending_approvals="${pending_approvals:-0}"
open_reports="${open_reports:-0}"
new_signups_7d="${new_signups_7d:-0}"
active_posters_7d="${active_posters_7d:-0}"
posts_7d="${posts_7d:-0}"
scheduled_next_7d="${scheduled_next_7d:-0}"

latest_local_dir="$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort | tail -n 1 || true)"
local_backup_age_hours=-1
local_backup_label="none"
if [[ -n "$latest_local_dir" ]]; then
  local_backup_label="$(basename "$latest_local_dir")"
  local_epoch="$(stat -c %Y "$latest_local_dir" 2>/dev/null || echo 0)"
  local_backup_age_hours="$(hours_since_epoch "$local_epoch")"
fi

offsite_backup_age_hours=-1
offsite_backup_label="none"
if [[ -f "$OFFSITE_LATEST_PATH" ]]; then
  offsite_ts="$(awk -F= '/^timestamp=/{print $2}' "$OFFSITE_LATEST_PATH")"
  offsite_backup_label="$(awk -F= '/^file=/{print $2}' "$OFFSITE_LATEST_PATH")"
  if [[ -z "$offsite_backup_label" ]]; then
    offsite_backup_label="$(awk -F= '/^parts=/{print $2}' "$OFFSITE_LATEST_PATH" | awk -F, '{print $1}')"
  fi
  if [[ -z "$offsite_backup_label" ]]; then
    offsite_backup_label="chunked-offsite"
  fi
  offsite_epoch="$(iso_to_epoch "$offsite_ts")"
  offsite_backup_age_hours="$(hours_since_epoch "$offsite_epoch")"
fi

actions=()
if (( pending_approvals > 0 )); then
  actions+=("Review pending approvals (${pending_approvals}): ${ADMIN_APPROVALS_URL}")
fi
if (( open_reports > 0 )); then
  actions+=("Review open reports (${open_reports}): ${ADMIN_REPORTS_URL}")
fi
if [[ "$scheduled_next_7d" =~ ^[0-9]+$ ]] && [[ "$MIN_SCHEDULED_POSTS" =~ ^[0-9]+$ ]] && (( scheduled_next_7d < MIN_SCHEDULED_POSTS )); then
  missing=$(( MIN_SCHEDULED_POSTS - scheduled_next_7d ))
  actions+=("Schedule ${missing} more posts for next 7 days (currently ${scheduled_next_7d})")
  if [[ ! -f "$DRAFT_JSON_PATH" ]]; then
    actions+=("Draft pack missing for ${DRAFT_WEEK_TAG}: run mastodon-weekly-drafts.service")
  fi
fi
if [[ "$active_posters_7d" =~ ^[0-9]+$ ]] && [[ "$MIN_ACTIVE_POSTERS" =~ ^[0-9]+$ ]] && (( active_posters_7d < MIN_ACTIVE_POSTERS )); then
  actions+=("Boost local activity: active posters are ${active_posters_7d} (target ${MIN_ACTIVE_POSTERS})")
fi
if (( local_backup_age_hours < 0 )); then
  actions+=("Local backup missing: run mastodon-backup.service")
elif (( local_backup_age_hours > LOCAL_BACKUP_MAX_AGE_HOURS )); then
  actions+=("Local backup stale (${local_backup_age_hours}h old): investigate mastodon-backup.timer")
fi
if (( offsite_backup_age_hours < 0 )); then
  actions+=("Offsite backup missing: run mastodon-offsite-backup.service")
elif (( offsite_backup_age_hours > OFFSITE_BACKUP_MAX_AGE_HOURS )); then
  actions+=("Offsite backup stale (${offsite_backup_age_hours}h old): investigate mastodon-offsite-backup.timer")
fi
if (( new_signups_7d == 0 )); then
  actions+=("Run growth push this week: post join CTA on 2 external channels")
fi

for t in mastodon-health.timer mastodon-backup.timer mastodon-offsite-backup.timer mastodon-approval-alert.timer mastodon-weekly-drafts.timer; do
  if ! systemctl --user is-active --quiet "$t"; then
    actions+=("Timer not active: ${t}")
  fi
done

message="[mastodon] Weekly ops loop for ${LOCAL_DOMAIN}"
message+=$'\n'
message+="KPIs: signups_7d=${new_signups_7d}, pending=${pending_approvals}, open_reports=${open_reports}, active_posters_7d=${active_posters_7d}, posts_7d=${posts_7d}, scheduled_next_7d=${scheduled_next_7d}"
message+=$'\n'
message+="Guardrails: registrations_mode=${registration_mode}, captcha_enabled=${captcha_enabled}"
message+=$'\n'
message+="Backups: local=${local_backup_label} (${local_backup_age_hours}h), offsite=${offsite_backup_label} (${offsite_backup_age_hours}h)"

if [[ -n "$pending_sample" ]]; then
  message+=$'\n'
  message+="Pending sample: ${pending_sample}"
fi

message+=$'\n'
message+="Playbook: ${PLAYBOOK_PATH}"

if (( ${#actions[@]} == 0 )); then
  message+=$'\n'
  message+="Actions: none urgent. Keep steady posting + moderation cadence."
else
  message+=$'\n'
  message+="Actions this week:"
  for action in "${actions[@]}"; do
    message+=$'\n'
    message+="- ${action}"
  done
fi

curl -fsS -m 15 \
  -H "Title: Mastodon weekly ops loop" \
  -H "Priority: default" \
  -H "Tags: clipboard,bar_chart" \
  -d "$message" \
  "$LOOP_URL" >/dev/null

echo "$message"
