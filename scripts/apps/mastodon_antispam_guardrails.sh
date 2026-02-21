#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_DIR/.env}"
MODE="baseline"

usage() {
  cat <<'USAGE'
Apply Mastodon anti-spam guardrails.

Usage:
  scripts/apps/mastodon_antispam_guardrails.sh [--mode baseline|elevated]

Modes:
  baseline  Keep registrations open, require invite text, enable captcha only if keys exist.
  elevated  Require manual approval for new registrations, keep invite text required, enable captcha if keys exist.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="$2"
      shift 2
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

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing env file: $ENV_FILE" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

case "$MODE" in
  baseline)
    TARGET_REGISTRATION_MODE="open"
    CLOSED_MESSAGE=""
    ;;
  elevated)
    TARGET_REGISTRATION_MODE="approved"
    CLOSED_MESSAGE="Registrations are reviewed manually to reduce spam. Share what you want to contribute and you will be approved quickly."
    ;;
  *)
    echo "Invalid mode: $MODE" >&2
    exit 1
    ;;
esac

CAPTCHA_READY="false"
if [[ -n "${HCAPTCHA_SITE_KEY:-}" && -n "${HCAPTCHA_SECRET_KEY:-}" ]]; then
  CAPTCHA_READY="true"
fi

COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

echo "[mastodon-antispam] mode=$MODE registrations_mode=$TARGET_REGISTRATION_MODE captcha_ready=$CAPTCHA_READY"

docker compose "${COMPOSE_ARGS[@]}" exec -T \
  -e ANTI_SPAM_REG_MODE="$TARGET_REGISTRATION_MODE" \
  -e ANTI_SPAM_CLOSED_MESSAGE="$CLOSED_MESSAGE" \
  -e ANTI_SPAM_CAPTCHA_READY="$CAPTCHA_READY" \
  mastodon-web bundle exec rails runner - <<'RUBY'
reg_mode = ENV.fetch('ANTI_SPAM_REG_MODE')
closed_message = ENV.fetch('ANTI_SPAM_CLOSED_MESSAGE', '')
captcha_ready = ENV.fetch('ANTI_SPAM_CAPTCHA_READY', 'false') == 'true'

Setting.registrations_mode = reg_mode
Setting.require_invite_text = true
Setting.closed_registrations_message = closed_message
Setting.captcha_enabled = captcha_ready

puts "registrations_mode=#{Setting.registrations_mode}"
puts "require_invite_text=#{Setting.require_invite_text}"
puts "captcha_enabled=#{Setting.captcha_enabled}"
puts "closed_registrations_message=#{Setting.closed_registrations_message}"
RUBY

if [[ "$CAPTCHA_READY" != "true" ]]; then
  echo "[mastodon-antispam] hCaptcha keys are not configured; captcha remains disabled."
  echo "[mastodon-antispam] Add HCAPTCHA_SITE_KEY and HCAPTCHA_SECRET_KEY to .env, then restart mastodon-web and rerun this script."
fi
