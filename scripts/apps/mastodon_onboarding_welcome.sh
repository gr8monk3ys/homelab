#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init mastodon-onboarding-welcome
STATE_FILE_DEFAULT="$PILAB_STATE_DIR/mastodon-onboarding-welcome.state"
# Older versions kept the state inside the repo; carry it over once.
LEGACY_STATE_FILE="$REPO_DIR/mastodon/onboarding_welcome_state.env"
if [[ -f "$LEGACY_STATE_FILE" && ! -f "$STATE_FILE_DEFAULT" ]]; then
  mkdir -p "$PILAB_STATE_DIR"
  cp "$LEGACY_STATE_FILE" "$STATE_FILE_DEFAULT"
fi

BLUE='\033[0;34m'
GREEN='\033[0;32m'
NC='\033[0m'

info() { echo -e "${BLUE}[mastodon-onboarding]${NC} $*"; }
ok() { echo -e "${GREEN}[ok]${NC} $*"; }

usage() {
  cat <<'USAGE'
Send welcome DMs to newly created local Mastodon users from the admin account.

Usage:
  scripts/apps/mastodon_onboarding_welcome.sh [options]

Options:
  --seed-current          Seed state to current max local user ID and exit.
  --dry-run               Do not post messages; print what would happen.
  --limit N               Max users to process per run. Default: 20.
  --admin USERNAME        Admin username. Overrides env. Default: admin.
  --starters CSV          Comma-separated starter accounts. Overrides env.
  --state-file PATH       Optional state file path.
  -h, --help              Show this help.

Environment variables (optional, from .env):
  MASTODON_ONBOARDING_ENABLED=true|false
  MASTODON_ONBOARDING_ADMIN=admin
  MASTODON_ONBOARDING_STARTERS=admin
USAGE
}

SEED_CURRENT="false"
DRY_RUN="false"
LIMIT="20"
ADMIN_OVERRIDE=""
STARTERS_OVERRIDE=""
STATE_FILE="$STATE_FILE_DEFAULT"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --seed-current)
      SEED_CURRENT="true"
      shift
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    --limit)
      LIMIT="$2"
      shift 2
      ;;
    --admin)
      ADMIN_OVERRIDE="$2"
      shift 2
      ;;
    --starters)
      STARTERS_OVERRIDE="$2"
      shift 2
      ;;
    --state-file)
      STATE_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

for cmd in docker awk mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || die "Missing required command: $cmd"
done

if [[ ! -f "$ENV_FILE" ]]; then
  die "Missing .env file at $ENV_FILE"
fi

write_state() {
  local id="$1"
  mkdir -p "$(dirname "$STATE_FILE")"
  cat > "$STATE_FILE" <<STATE
LAST_WELCOMED_USER_ID=$id
UPDATED_AT_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
STATE
}

ONBOARDING_ENABLED="${MASTODON_ONBOARDING_ENABLED:-}"
if [[ -z "$ONBOARDING_ENABLED" ]]; then
  ONBOARDING_ENABLED="true"
fi

if [[ "$SEED_CURRENT" != "true" && "$ONBOARDING_ENABLED" != "true" ]]; then
  info "Onboarding automation disabled (MASTODON_ONBOARDING_ENABLED=$ONBOARDING_ENABLED)"
  exit 0
fi

ADMIN_USERNAME="${MASTODON_ONBOARDING_ADMIN:-}"
if [[ -z "$ADMIN_USERNAME" ]]; then
  ADMIN_USERNAME="admin"
fi
if [[ -n "$ADMIN_OVERRIDE" ]]; then
  ADMIN_USERNAME="$ADMIN_OVERRIDE"
fi

STARTERS_CSV="${MASTODON_ONBOARDING_STARTERS:-}"
if [[ -z "$STARTERS_CSV" ]]; then
  STARTERS_CSV="admin"
fi
if [[ -n "$STARTERS_OVERRIDE" ]]; then
  STARTERS_CSV="$STARTERS_OVERRIDE"
fi

if ! [[ "$LIMIT" =~ ^[0-9]+$ ]] || [[ "$LIMIT" -lt 1 ]]; then
  die "--limit must be a positive integer"
fi

if [[ "$SEED_CURRENT" == "true" ]]; then
  info "Seeding onboarding state to current max local user ID"
  MAX_ID="$({
    compose_mastodon exec -T mastodon-web bundle exec rails runner "puts(User.joins(:account).where(accounts: { domain: nil }).maximum(:id) || 0)"
  } | tail -n 1 | tr -d '\r')"
  [[ -n "$MAX_ID" ]] || MAX_ID="0"
  write_state "$MAX_ID"
  ok "Seeded LAST_WELCOMED_USER_ID=$MAX_ID at $STATE_FILE"
  exit 0
fi

LAST_ID="0"
if [[ -f "$STATE_FILE" ]]; then
  LAST_ID="$(awk -F= '/^LAST_WELCOMED_USER_ID=/{print $2; exit}' "$STATE_FILE")"
fi
if [[ -z "$LAST_ID" ]]; then
  LAST_ID="0"
fi
if ! [[ "$LAST_ID" =~ ^[0-9]+$ ]]; then
  warn "Invalid LAST_WELCOMED_USER_ID in $STATE_FILE; defaulting to 0"
  LAST_ID="0"
fi

info "Running welcome cycle (last_id=$LAST_ID, limit=$LIMIT, admin=$ADMIN_USERNAME, dry_run=$DRY_RUN)"

RUN_OUTPUT="$({
  compose_mastodon exec -T \
    -e ONBOARDING_LAST_ID="$LAST_ID" \
    -e ONBOARDING_LIMIT="$LIMIT" \
    -e ONBOARDING_ADMIN="$ADMIN_USERNAME" \
    -e ONBOARDING_STARTERS="$STARTERS_CSV" \
    -e ONBOARDING_DRY_RUN="$DRY_RUN" \
    -e ONBOARDING_INSTANCE_NAME="${MASTODON_INSTANCE_NAME:-${MASTODON_LOCAL_DOMAIN:-our instance}}" \
    -e ONBOARDING_MAIN_SITE="${MASTODON_MAIN_SITE_URL:-}" \
    mastodon-web bundle exec rails runner - <<'RUBY'
require 'json'

last_id = Integer(ENV.fetch('ONBOARDING_LAST_ID', '0'))
limit = Integer(ENV.fetch('ONBOARDING_LIMIT', '20'))
admin_username = ENV.fetch('ONBOARDING_ADMIN', 'admin')
starters_csv = ENV.fetch('ONBOARDING_STARTERS', 'admin')
dry_run = ENV.fetch('ONBOARDING_DRY_RUN', 'false') == 'true'
instance_name = ENV.fetch('ONBOARDING_INSTANCE_NAME', 'our instance')
main_site = ENV.fetch('ONBOARDING_MAIN_SITE', '')

admin = Account.find_by(username: admin_username, domain: nil)
raise "admin account not found: #{admin_username}" if admin.nil?

starter_mentions = starters_csv.split(',').map(&:strip).reject(&:empty?).uniq.map do |acct|
  account = if acct.include?('@')
    username, domain = acct.split('@', 2)
    Account.find_by(username: username, domain: domain)
  else
    Account.find_by(username: acct, domain: nil)
  end

  if account
    account.domain.present? ? "@#{account.username}@#{account.domain}" : "@#{account.username}"
  else
    acct.start_with?('@') ? acct : "@#{acct}"
  end
end

starter_mentions = ['@admin'] if starter_mentions.empty?
starter_block = starter_mentions.first(8).map { |h| "- #{h}" }.join("\n")

scope = User.includes(:account)
  .where('users.id > ?', last_id)
  .approved
  .enabled
  .order(id: :asc)
  .limit(limit)

welcomed = 0
max_processed_id = last_id
errors = 0

scope.each do |user|
  account = user.account
  next if account.nil?
  next if account.id == admin.id
  next if account.domain.present?
  next if account.unavailable? || account.memorial?

  mention = "@#{account.username}"
  text = <<~MSG.strip
    #{mention} welcome to #{instance_name}.

    Quick start:
    - Set up your profile and bio
    - Make an intro post with your interests
    - Keep discussions constructive and respectful

    Starter follows:
    #{starter_block}
  MSG
  text += "\n\nMain site: #{main_site}" unless main_site.empty?

  begin
    if dry_run
      puts "DRY_RUN user_id=#{user.id} username=#{account.username}"
    else
      status = PostStatusService.new.call(admin, text: text, visibility: :direct, language: 'en')
      puts "WELCOMED user_id=#{user.id} username=#{account.username} status_id=#{status.id}"

      unless admin.following?(account) || admin.requested?(account)
        FollowService.new.call(admin, account, bypass_locked: true)
        puts "FOLLOWED user_id=#{user.id} username=#{account.username}"
      end
    end

    welcomed += 1
    max_processed_id = user.id
  rescue => e
    errors += 1
    warn "ERROR user_id=#{user.id} username=#{account.username} #{e.class}: #{e.message}"
  end
end

puts "RESULT last_id=#{last_id} new_last_id=#{max_processed_id} welcomed=#{welcomed} errors=#{errors} dry_run=#{dry_run}"
RUBY
} 2>&1)"

printf '%s\n' "$RUN_OUTPUT"

RESULT_LINE="$(printf '%s\n' "$RUN_OUTPUT" | awk '/^RESULT /{line=$0} END{print line}')"
if [[ -z "$RESULT_LINE" ]]; then
  die "Welcome run did not produce RESULT line"
fi

NEW_LAST_ID="$(printf '%s\n' "$RESULT_LINE" | awk '{for(i=1;i<=NF;i++){if($i ~ /^new_last_id=/){split($i,a,"="); print a[2]}}}')"
WELCOMED_COUNT="$(printf '%s\n' "$RESULT_LINE" | awk '{for(i=1;i<=NF;i++){if($i ~ /^welcomed=/){split($i,a,"="); print a[2]}}}')"
ERROR_COUNT="$(printf '%s\n' "$RESULT_LINE" | awk '{for(i=1;i<=NF;i++){if($i ~ /^errors=/){split($i,a,"="); print a[2]}}}')"

[[ -n "$NEW_LAST_ID" ]] || NEW_LAST_ID="$LAST_ID"
[[ -n "$WELCOMED_COUNT" ]] || WELCOMED_COUNT="0"
[[ -n "$ERROR_COUNT" ]] || ERROR_COUNT="0"

if [[ "$NEW_LAST_ID" =~ ^[0-9]+$ ]] && [[ "$NEW_LAST_ID" -ge "$LAST_ID" ]]; then
  if [[ "$NEW_LAST_ID" -gt "$LAST_ID" ]]; then
    write_state "$NEW_LAST_ID"
    ok "Updated state: LAST_WELCOMED_USER_ID=$NEW_LAST_ID"
  else
    info "No new users processed; state unchanged"
  fi
else
  warn "Did not update state due to invalid new_last_id='$NEW_LAST_ID'"
fi

if [[ "$ERROR_COUNT" -gt 0 ]]; then
  warn "Welcome cycle completed with errors=$ERROR_COUNT"
else
  ok "Welcome cycle completed (welcomed=$WELCOMED_COUNT)"
fi
