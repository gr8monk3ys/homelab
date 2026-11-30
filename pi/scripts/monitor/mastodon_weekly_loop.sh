#!/usr/bin/env bash
# Weekly Mastodon ops loop (Mondays): KPIs, moderation load, guardrails, backup
# freshness and timer health, plus the concrete actions for the week. Replaces the
# former separate weekly report, whose KPIs are a subset of these.
set -euo pipefail

# shellcheck source=scripts/lib/offsite.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/offsite.sh"
# shellcheck source=scripts/lib/local_backup.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"
pilab_init mastodon-weekly-loop
require_cmds docker systemctl

ALERT_URL="${MASTODON_WEEKLY_LOOP_URL:-${MASTODON_ALERT_URL:-}}"
domain="${MASTODON_LOCAL_DOMAIN:-social.example.com}"
admin="${MASTODON_ONBOARDING_ADMIN:-admin}"
approvals_url="${MASTODON_ADMIN_APPROVALS_URL:-https://$domain/admin/accounts?status=pending}"
reports_url="${MASTODON_ADMIN_REPORTS_URL:-https://$domain/admin/reports}"
min_scheduled="${MASTODON_WEEKLY_LOOP_MIN_SCHEDULED_POSTS:-3}"
min_posters="${MASTODON_WEEKLY_LOOP_MIN_ACTIVE_POSTERS:-3}"
local_max_age="${MASTODON_WEEKLY_LOOP_LOCAL_BACKUP_MAX_AGE_HOURS:-30}"
offsite_max_age="${MASTODON_WEEKLY_LOOP_OFFSITE_MAX_AGE_HOURS:-54}"
week_tag="$(TZ="${MASTODON_CONTENT_TZ:-${TZ:-America/Los_Angeles}}" date +%G-W%V)"
drafts_json="${MASTODON_DRAFTS_DIR:-$REPO_DIR/mastodon/drafts}/$week_tag-drafts.json"

kpis="$(mastodon_rails -e WEEKLY_LOOP_ADMIN="$admin" <<'RUBY'
window = 7.days.ago..Time.current
local_users = User.joins(:account).where(accounts: { domain: nil })
admin = Account.find_by(username: ENV.fetch('WEEKLY_LOOP_ADMIN', 'admin'), domain: nil)
posts = Status.joins(:account).where(accounts: { domain: nil }, created_at: window).count
puts "LOCAL_USERS_TOTAL=#{local_users.count}"
puts "NEW_SIGNUPS_7D=#{local_users.where(created_at: window).count}"
puts "PENDING_APPROVALS=#{local_users.pending.count}"
puts "PENDING_SAMPLE=#{local_users.pending.includes(:account).order(id: :desc).limit(5).map { |u| "@#{u.account.username}" }.join(',')}"
puts "ACTIVE_POSTERS_7D=#{Account.where(domain: nil).joins(:statuses).where(statuses: { created_at: window }).distinct.count}"
puts "POSTS_7D=#{posts}"
puts "POSTS_PER_DAY=#{(posts / 7.0).round(2)}"
puts "SCHEDULED_NEXT_7D=#{admin ? ScheduledStatus.where(account_id: admin.id, scheduled_at: Time.current..7.days.from_now).count : 0}"
puts "OPEN_REPORTS=#{Report.where(action_taken_at: nil).count}"
puts "REPORTS_7D=#{Report.where(created_at: window).count}"
puts "WARNINGS_7D=#{AccountWarning.where(created_at: window).count}"
puts "DOMAIN_BLOCKS_TOTAL=#{DomainBlock.count}"
puts "REGISTRATION_MODE=#{Setting.registrations_mode}"
puts "CAPTCHA_ENABLED=#{Setting.captcha_enabled}"
RUBY
)"
k() { local v; v="$(kv_get "$1" "$kpis")"; printf '%s' "${v:-${2:-0}}"; }

local_age="$(local_backup_age_hours mastodon)"
offsite_age="$(age_hours "$(offsite_latest_field mastodon timestamp)")"

actions=()
(($(k PENDING_APPROVALS) == 0)) || actions+=("Review pending approvals ($(k PENDING_APPROVALS)): $approvals_url")
(($(k OPEN_REPORTS) == 0)) || actions+=("Review open reports ($(k OPEN_REPORTS)): $reports_url")
if (($(k SCHEDULED_NEXT_7D) < min_scheduled)); then
  actions+=("Schedule $((min_scheduled - $(k SCHEDULED_NEXT_7D))) more posts for the next 7 days")
  [[ -f "$drafts_json" ]] || actions+=("Draft pack missing for $week_tag: systemctl --user start pi-lab-job@mastodon-weekly-drafts")
fi
(($(k ACTIVE_POSTERS_7D) >= min_posters)) || actions+=("Boost local activity: $(k ACTIVE_POSTERS_7D) active posters (target $min_posters)")
if ((local_age < 0)); then
  actions+=("Local backup missing: systemctl --user start pi-lab-job@mastodon-backup")
elif ((local_age > local_max_age)); then
  actions+=("Local backup stale (${local_age}h): check pi-lab-job@mastodon-backup")
fi
if ((offsite_age < 0)); then
  actions+=("Offsite backup missing: systemctl --user start pi-lab-job@mastodon-offsite-backup")
elif ((offsite_age > offsite_max_age)); then
  actions+=("Offsite backup stale (${offsite_age}h): check pi-lab-job@mastodon-offsite-backup")
fi
(($(k NEW_SIGNUPS_7D) > 0)) || actions+=("Run a growth push: post the join link on two external channels")
for timer in mastodon-health mastodon-backup mastodon-offsite-backup mastodon-approval-alert mastodon-weekly-drafts; do
  systemctl --user is-active --quiet "$timer.timer" || actions+=("Timer not active: $timer.timer")
done

msg="Weekly ops loop for $domain"
msg+=$'\n'"Users: total=$(k LOCAL_USERS_TOTAL), new_7d=$(k NEW_SIGNUPS_7D), pending=$(k PENDING_APPROVALS)"
msg+=$'\n'"Activity: active_posters_7d=$(k ACTIVE_POSTERS_7D), posts_7d=$(k POSTS_7D), posts_per_day=$(k POSTS_PER_DAY), scheduled_next_7d=$(k SCHEDULED_NEXT_7D)"
msg+=$'\n'"Moderation: open_reports=$(k OPEN_REPORTS), reports_7d=$(k REPORTS_7D), warnings_7d=$(k WARNINGS_7D), domain_blocks=$(k DOMAIN_BLOCKS_TOTAL)"
msg+=$'\n'"Guardrails: registrations=$(k REGISTRATION_MODE unknown), captcha=$(k CAPTCHA_ENABLED unknown)"
msg+=$'\n'"Backups: local=${local_age}h, offsite=${offsite_age}h"
[[ -z "$(k PENDING_SAMPLE "")" ]] || msg+=$'\n'"Pending sample: $(k PENDING_SAMPLE)"
msg+=$'\n'"Playbook: docs/playbooks/mastodon-moderation-weekly-loop.md"
if ((${#actions[@]} == 0)); then
  msg+=$'\n'"Actions: none urgent. Keep the posting and moderation cadence."
else
  msg+=$'\n'"Actions this week:"
  for action in "${actions[@]}"; do msg+=$'\n'"- $action"; done
fi

notify "Mastodon weekly ops loop" default "clipboard,bar_chart" "$msg" || die "could not deliver the weekly loop"
echo "$msg"
