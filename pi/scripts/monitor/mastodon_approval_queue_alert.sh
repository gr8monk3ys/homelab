#!/usr/bin/env bash
# Alert when new local sign-ups wait for approval: immediately for a newer pending
# account, and again every MASTODON_APPROVAL_ALERT_REPEAT_SECONDS (default 900)
# while the queue keeps growing.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init mastodon-approvals
require_cmds docker

ALERT_URL="${MASTODON_APPROVAL_ALERT_URL:-${MASTODON_ALERT_URL:-}}"
repeat="${MASTODON_APPROVAL_ALERT_REPEAT_SECONDS:-900}"
admin_url="${MASTODON_ADMIN_APPROVALS_URL:-https://${MASTODON_LOCAL_DOMAIN:-social.example.com}/admin/accounts?status=pending}"
state_file="$PILAB_STATE_DIR/mastodon-approvals.state"

prev_count=0 prev_newest=0 last_alert=0
if [[ -f "$state_file" ]]; then
  read -r prev_count prev_newest last_alert <"$state_file" || true
fi

out="$(mastodon_rails <<'RUBY'
pending = User.pending.enabled.joins(:account).where(accounts: { domain: nil })
puts "PENDING_COUNT=#{pending.count}"
puts "NEWEST_PENDING_ID=#{pending.maximum(:id) || 0}"
puts "PENDING_HANDLES=#{pending.order(id: :desc).limit(5).map { |u| "@#{u.account.username}" }.join(',')}"
RUBY
)"
count="$(kv_get PENDING_COUNT "$out")"
newest="$(kv_get NEWEST_PENDING_ID "$out")"
handles="$(kv_get PENDING_HANDLES "$out")"
[[ "$count" =~ ^[0-9]+$ && "$newest" =~ ^[0-9]+$ ]] || die "unexpected rails output: $out"
for v in prev_count prev_newest last_alert; do [[ "${!v}" =~ ^[0-9]+$ ]] || printf -v "$v" 0; done

now="$(date +%s)"
if ((count > 0)) && { ((newest > prev_newest)) || { ((count > prev_count)) && ((now - last_alert >= repeat)); }; }; then
  body="Pending accounts: $count"
  [[ -n "$handles" ]] && body+=$'\n'"Latest: $handles"
  body+=$'\n'"Review queue: $admin_url"
  notify "Mastodon approvals pending" high "inbox_tray,busts_in_silhouette" "$body"
  last_alert="$now"
  log "alerted: $count pending"
else
  log "approval queue unchanged (pending=$count)"
fi
echo "$count $newest $last_alert" >"$state_file"
