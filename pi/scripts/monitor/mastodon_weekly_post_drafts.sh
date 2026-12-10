#!/usr/bin/env bash
# Weekly draft pack: generates MASTODON_WEEKLY_DRAFTS_COUNT post drafts for the
# admin/author account (JSON + Markdown under MASTODON_DRAFTS_DIR), notifies with a
# preview and, when MASTODON_WEEKLY_DRAFTS_AUTOSCHEDULE=true, schedules them.
# shellcheck disable=SC2034,SC2154  # arrays and outputs are passed by name (namerefs)
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init mastodon-weekly-drafts
require_cmds docker jq

ALERT_URL="${MASTODON_WEEKLY_DRAFTS_URL:-${MASTODON_WEEKLY_LOOP_URL:-${MASTODON_ALERT_URL:-}}}"
AUTHOR="${MASTODON_CONTENT_AUTHOR:-${MASTODON_ONBOARDING_ADMIN:-admin}}"
COUNT="${MASTODON_WEEKLY_DRAFTS_COUNT:-3}"
AUTO_SCHEDULE="${MASTODON_WEEKLY_DRAFTS_AUTOSCHEDULE:-false}"
LOCAL_DOMAIN="${MASTODON_LOCAL_DOMAIN:-social.example.com}"
INSTANCE_NAME="${MASTODON_INSTANCE_NAME:-$LOCAL_DOMAIN}"
MAIN_SITE_URL="${MASTODON_MAIN_SITE_URL:-https://$LOCAL_DOMAIN}"
JOIN_URL="${MASTODON_JOIN_URL:-https://${LOCAL_DOMAIN}/auth/sign_up}"
TZ_NAME="${MASTODON_CONTENT_TZ:-${TZ:-America/Los_Angeles}}"
OUTPUT_DIR="${MASTODON_DRAFTS_DIR:-$REPO_DIR/mastodon/drafts}"

if ! [[ "$COUNT" =~ ^[0-9]+$ ]] || ((COUNT < 1)) || ((COUNT > 7)); then
  die "MASTODON_WEEKLY_DRAFTS_COUNT must be between 1 and 7"
fi

mkdir -p "$OUTPUT_DIR"

base_date_local="$(TZ="$TZ_NAME" date +%Y-%m-%d)"
week_tag="$(TZ="$TZ_NAME" date +%G-W%V)"
out_json="$OUTPUT_DIR/${week_tag}-drafts.json"
out_md="$OUTPUT_DIR/${week_tag}-drafts.md"

declare -a OPENERS=(
  "Small build-in-public note from ${INSTANCE_NAME}:"
  "Quick update from my self-hosted corner of the internet:"
  "Today's thought from the Raspberry Pi-powered feed:"
  "A practical social-media experiment I'm running:"
  "Short reflection from this week's builder conversations:"
)

declare -a BODIES=(
  "I care more about signal than reach, so I'm optimizing for thoughtful replies over viral posts."
  "I'm building this place so technical people can share work-in-progress without algorithm pressure."
  "Owning the stack makes tradeoffs visible: reliability, moderation, and product decisions are all connected."
  "I'm experimenting with calmer discussions where ideas can develop past one-liners."
  "Smaller communities can still compound fast when people show up with useful context."
)

declare -a QUESTIONS=(
  "What are you building right now that would benefit from focused feedback?"
  "What's one project you're shipping this month?"
  "What topic do you want better discussion quality on?"
  "What's your current bottleneck in product or engineering?"
  "What's one thing you wish social apps handled better for builders?"
)

declare -a CTAS=(
  "If this sounds like your vibe, join us: ${JOIN_URL}"
  "If you want to join early conversations, sign up here: ${JOIN_URL}"
  "If you want signal-over-noise discussions, come in here: ${JOIN_URL}"
)

declare -a TAGS=(
  "#Mastodon #Fediverse"
  "#BuildInPublic #Mastodon"
  "#IndieWeb #Fediverse"
  "#TechCommunity #Mastodon"
)

pick() {
  local -n arr="$1"
  local idx=$(( RANDOM % ${#arr[@]} ))
  printf '%s' "${arr[$idx]}"
}

pick_unique() {
  local array_name="$1"
  local used_name="$2"
  local out_name="$3"
  local -n used="$used_name"
  local candidate=""
  local tries=0

  while (( tries < 20 )); do
    candidate="$(pick "$array_name")"
    if [[ -z "${used["$candidate"]:-}" ]]; then
      used["$candidate"]=1
      printf -v "$out_name" '%s' "$candidate"
      return
    fi
    tries=$((tries + 1))
  done

  printf -v "$out_name" '%s' "$candidate"
}

# Build draft slots Tue/Thu/Sat 18:15 local by default.
slot_days=(2 4 6)

declare -A USED_OPENERS=()
declare -A USED_BODIES=()
declare -A USED_QUESTIONS=()

# collect recent authored posts for anti-repetition context
recent_titles="$(mastodon_rails -e DRAFT_AUTHOR="$AUTHOR" <<'RUBY'
author = ENV.fetch('DRAFT_AUTHOR', 'admin')
acct = Account.find_by(username: author, domain: nil)
if acct
  acct.statuses.where(reblog_of_id: nil).order(created_at: :desc).limit(3).each do |s|
    snippet = s.text.to_s.gsub(/\s+/, ' ').strip[0,90]
    puts snippet
  end
end
RUBY
)"

echo "Generating ${COUNT} humanized drafts for ${AUTHOR} (${week_tag})"

json_items="[]"
md_body=""

for ((i=1; i<=COUNT; i++)); do
  day_idx=$(( (i-1) % ${#slot_days[@]} ))
  dow="${slot_days[$day_idx]}"

  slot_expr="$base_date_local next Mon +$((dow-1)) days 18:15"
  scheduled_local="$(TZ="$TZ_NAME" date -d "$slot_expr" '+%Y-%m-%d %H:%M %Z')"
  scheduled_local_with_offset="$(TZ="$TZ_NAME" date -d "$slot_expr" '+%Y-%m-%d %H:%M:%S %z')"
  scheduled_utc="$(date -u -d "$scheduled_local_with_offset" '+%Y-%m-%dT%H:%M:%SZ')"

  pick_unique OPENERS USED_OPENERS opener
  pick_unique BODIES USED_BODIES body
  pick_unique QUESTIONS USED_QUESTIONS question
  cta="$(pick CTAS)"
  tag_line="$(pick TAGS)"

  text="${opener}

${body}
${question}

${cta}
${tag_line}"

  # soft humanization: if text repeats recent snippets, swap body once
  if printf '%s\n' "$recent_titles" | grep -Fqi "${body:0:25}"; then
    body="$(pick BODIES)"
    text="${opener}

${body}
${question}

${cta}
${tag_line}"
  fi

  item="$(jq -nc \
    --argjson id "$i" \
    --arg scheduled_at_utc "$scheduled_utc" \
    --arg scheduled_at_local "$scheduled_local" \
    --arg text "$text" \
    '{id:$id,scheduled_at_utc:$scheduled_at_utc,scheduled_at_local:$scheduled_at_local,text:$text}')"

  json_items="$(jq -c --argjson item "$item" '. + [$item]' <<<"$json_items")"

  md_body+="## Draft ${i}\n"
  md_body+="- Suggested local time: ${scheduled_local}\n"
  md_body+="- Suggested UTC time: ${scheduled_utc}\n\n"
  md_body+="$text\n\n"
  md_body+="---\n\n"
done

meta_json="$(jq -nc \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg timezone "$TZ_NAME" \
  --arg author "$AUTHOR" \
  --arg week_tag "$week_tag" \
  --arg join_url "$JOIN_URL" \
  --arg main_site_url "$MAIN_SITE_URL" \
  --arg local_domain "$LOCAL_DOMAIN" \
  --argjson drafts "$json_items" \
  '{generated_at:$generated_at,timezone:$timezone,author:$author,week_tag:$week_tag,join_url:$join_url,main_site_url:$main_site_url,local_domain:$local_domain,drafts:$drafts}')"

printf '%s\n' "$meta_json" > "$out_json"
{
  echo "# Weekly Mastodon Drafts (${week_tag})"
  echo
  echo "Author: @${AUTHOR}@${LOCAL_DOMAIN}"
  echo "Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Timezone: ${TZ_NAME}"
  echo
  echo "Review each draft, edit wording so it sounds like you, then schedule manually:"
  echo "\`./scripts/apps/mastodon_schedule_drafts.sh --file ${out_json} --indices 1,2,3\`"
  echo
  printf '%b' "$md_body"
} > "$out_md"

indices_csv="$(seq -s, 1 "$COUNT")"
schedule_cmd="./scripts/apps/mastodon_schedule_drafts.sh --file ${out_json} --indices ${indices_csv}"
preview="$(jq -r '.drafts[] | "- [\(.id)] \(.scheduled_at_local): " + (.text | split("\n")[0])' "$out_json")"

msg="[mastodon] Weekly humanized drafts generated (${week_tag})"
msg+=$'\n'
msg+="Files: ${out_md} | ${out_json}"
msg+=$'\n'
msg+="Review + schedule command: ${schedule_cmd}"
msg+=$'\n'
msg+="Preview:"
msg+=$'\n'
msg+="$preview"

if [[ "${AUTO_SCHEDULE,,}" == "true" ]]; then
  if schedule_output="$("$REPO_DIR/scripts/apps/mastodon_schedule_drafts.sh" --file "$out_json" --indices "$indices_csv" 2>&1)"; then
    msg+=$'\n'
    msg+="Auto-schedule: enabled"
    msg+=$'\n'
    msg+="$(printf '%s' "$schedule_output" | tail -n 8)"
  else
    msg+=$'\n'
    msg+="Auto-schedule: FAILED"
  fi
else
  msg+=$'\n'
  msg+="Auto-schedule: disabled"
fi

notify "Mastodon weekly drafts" default "memo,pencil2" "$msg" || warn "draft notification not delivered"

echo "$msg"
