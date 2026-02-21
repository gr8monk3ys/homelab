#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

FILE=""
INDICES=""
DRY_RUN="false"
AUTHOR=""

usage() {
  cat <<'USAGE'
Schedule reviewed Mastodon drafts from a weekly JSON file.

Usage:
  scripts/apps/mastodon_schedule_drafts.sh --file PATH [--indices 1,2,3] [--author USERNAME] [--dry-run]

Notes:
  - This script does NOT generate content. It only schedules drafts you reviewed.
  - If --indices is omitted, all drafts in the file are used.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --file)
      FILE="$2"
      shift 2
      ;;
    --indices)
      INDICES="$2"
      shift 2
      ;;
    --author)
      AUTHOR="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

[[ -n "$FILE" ]] || { echo "--file is required" >&2; exit 1; }
[[ -f "$FILE" ]] || { echo "file not found: $FILE" >&2; exit 1; }

if [[ -f "$REPO_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_DIR/.env"
  set +a
fi

if [[ -z "$AUTHOR" ]]; then
  AUTHOR="${MASTODON_CONTENT_AUTHOR:-${MASTODON_ONBOARDING_ADMIN:-gr8monk3ys}}"
fi

COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

if [[ -n "$INDICES" ]]; then
  selected='[]'
  IFS=',' read -r -a idx_arr <<< "$INDICES"
  for raw_idx in "${idx_arr[@]}"; do
    idx="$(printf '%s' "$raw_idx" | xargs)"
    [[ "$idx" =~ ^[0-9]+$ ]] || { echo "invalid index: $idx" >&2; exit 1; }
    item="$(jq -c --argjson i "$idx" '.drafts[] | select(.id == $i) | {id,scheduled_at_utc,text}' "$FILE")"
    [[ -n "$item" ]] || { echo "draft id not found: $idx" >&2; exit 1; }
    selected="$(jq -c --argjson item "$item" '. + [$item]' <<<"$selected")"
  done
else
  selected="$(jq -c '[.drafts[] | {id,scheduled_at_utc,text}]' "$FILE")"
fi

count="$(jq 'length' <<<"$selected")"
if (( count == 0 )); then
  echo "no drafts selected"
  exit 1
fi

echo "Selected ${count} drafts from $FILE for @$AUTHOR"
jq -r '.[] | "- [\(.id)] \(.scheduled_at_utc)"' <<<"$selected"

if [[ "$DRY_RUN" == "true" ]]; then
  echo "dry-run only; no scheduling performed"
  exit 0
fi

docker compose "${COMPOSE_ARGS[@]}" exec -T \
  -e SCHEDULE_AUTHOR="$AUTHOR" \
  -e SCHEDULE_PAYLOAD="$selected" \
  mastodon-web bundle exec rails runner - <<'RUBY'
require 'json'
require 'time'

author = ENV.fetch('SCHEDULE_AUTHOR')
payload = JSON.parse(ENV.fetch('SCHEDULE_PAYLOAD'))
account = Account.find_by(username: author, domain: nil)
raise "author account not found: #{author}" unless account

payload.each do |item|
  text = item.fetch('text').to_s.strip
  next if text.empty?

  scheduled_at = Time.iso8601(item.fetch('scheduled_at_utc'))
  draft_id = item.fetch('id')

  existing = ScheduledStatus.find_by(account_id: account.id, scheduled_at: scheduled_at)
  if existing
    puts "skipped_draft_id=#{draft_id} existing_scheduled_status_id=#{existing.id} at=#{scheduled_at.utc.iso8601}"
    next
  end

  scheduled = PostStatusService.new.call(
    account,
    text: text,
    visibility: :public,
    language: 'en',
    scheduled_at: scheduled_at
  )

  puts "scheduled_draft_id=#{draft_id} scheduled_status_id=#{scheduled.id} at=#{scheduled_at.utc.iso8601}"
end
RUBY
