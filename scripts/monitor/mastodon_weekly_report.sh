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

REPORT_URL="${MASTODON_WEEKLY_REPORT_URL:-${MASTODON_ALERT_URL:-${NTFY_ALERT_URL:-${PI_LAB_ALERT_URL:-http://127.0.0.1:2586/pi-lab-alerts}}}}"
COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

stats_out="$(docker compose "${COMPOSE_ARGS[@]}" exec -T mastodon-web bundle exec rails runner - <<'RUBY'
window_start = 7.days.ago
window_end = Time.current

local_users = User.joins(:account).where(accounts: { domain: nil })
new_signups_7d = local_users.where('users.created_at >= ?', window_start).count
pending_approvals = local_users.pending.count
local_users_total = local_users.count

active_posters_7d = Account.where(domain: nil).joins(:statuses).where(statuses: { created_at: window_start..window_end }).distinct.count
posts_7d = Status.joins(:account).where(accounts: { domain: nil }, created_at: window_start..window_end).count
posts_per_day = (posts_7d / 7.0).round(2)

reports_7d = Report.where(created_at: window_start..window_end).count
warnings_7d = AccountWarning.where(created_at: window_start..window_end).count
domain_blocks_total = DomainBlock.count

puts "WINDOW_START=#{window_start.utc.iso8601}"
puts "WINDOW_END=#{window_end.utc.iso8601}"
puts "LOCAL_USERS_TOTAL=#{local_users_total}"
puts "NEW_SIGNUPS_7D=#{new_signups_7d}"
puts "PENDING_APPROVALS=#{pending_approvals}"
puts "ACTIVE_POSTERS_7D=#{active_posters_7d}"
puts "POSTS_7D=#{posts_7d}"
puts "POSTS_PER_DAY=#{posts_per_day}"
puts "REPORTS_7D=#{reports_7d}"
puts "WARNINGS_7D=#{warnings_7d}"
puts "DOMAIN_BLOCKS_TOTAL=#{domain_blocks_total}"
puts "REGISTRATION_MODE=#{Setting.registrations_mode}"
puts "CAPTCHA_ENABLED=#{Setting.captcha_enabled}"
RUBY
)"

value() {
  local key="$1"
  printf '%s\n' "$stats_out" | awk -F= -v k="$key" '$1==k{print substr($0, index($0,"=")+1)}' | tail -n 1
}

window_start="$(value WINDOW_START)"
window_end="$(value WINDOW_END)"
local_users_total="$(value LOCAL_USERS_TOTAL)"
new_signups_7d="$(value NEW_SIGNUPS_7D)"
pending_approvals="$(value PENDING_APPROVALS)"
active_posters_7d="$(value ACTIVE_POSTERS_7D)"
posts_7d="$(value POSTS_7D)"
posts_per_day="$(value POSTS_PER_DAY)"
reports_7d="$(value REPORTS_7D)"
warnings_7d="$(value WARNINGS_7D)"
domain_blocks_total="$(value DOMAIN_BLOCKS_TOTAL)"
registration_mode="$(value REGISTRATION_MODE)"
captcha_enabled="$(value CAPTCHA_ENABLED)"

message="[mastodon] Weekly instance report for ${MASTODON_LOCAL_DOMAIN:-unknown}"
message+=$'\n'
message+="Window: ${window_start} -> ${window_end}"
message+=$'\n'
message+="Users: total=${local_users_total}, new_7d=${new_signups_7d}, pending=${pending_approvals}"
message+=$'\n'
message+="Activity: active_posters_7d=${active_posters_7d}, posts_7d=${posts_7d}, posts_per_day=${posts_per_day}"
message+=$'\n'
message+="Moderation: reports_7d=${reports_7d}, warnings_7d=${warnings_7d}, domain_blocks_total=${domain_blocks_total}"
message+=$'\n'
message+="Guardrails: registrations_mode=${registration_mode}, captcha_enabled=${captcha_enabled}"

curl -fsS -m 15 \
  -H "Title: Mastodon weekly report" \
  -H "Priority: default" \
  -H "Tags: bar_chart,newspaper" \
  -d "$message" \
  "$REPORT_URL" >/dev/null

echo "$message"
