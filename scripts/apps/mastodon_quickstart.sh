#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_DIR/.env}"

BLUE='\033[0;34m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

info() { echo -e "${BLUE}[mastodon]${NC} $*"; }
ok() { echo -e "${GREEN}[ok]${NC} $*"; }
warn() { echo -e "${YELLOW}[warn]${NC} $*"; }
die() { echo -e "${RED}[error]${NC} $*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Bootstrap Mastodon on pi-lab with generated secrets and first admin account.

Usage:
  scripts/apps/mastodon_quickstart.sh --domain social.example.com --admin-email you@example.com [options]

Options:
  --domain DOMAIN          Required. Mastodon primary domain (LOCAL_DOMAIN/WEB_DOMAIN).
  --stream-domain DOMAIN   Optional. Streaming domain. Default: stream.<domain>
  --admin-email EMAIL      Required unless --skip-admin.
  --admin-user USER        Optional. Default: admin
  --image-tag TAG          Optional. Default: v4.5.6
  --skip-admin             Optional. Skip admin user creation.
  -h, --help               Show this help.
USAGE
}

DOMAIN=""
STREAM_DOMAIN=""
ADMIN_EMAIL=""
ADMIN_USER="admin"
IMAGE_TAG="v4.5.6"
SKIP_ADMIN="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain)
      DOMAIN="$2"
      shift 2
      ;;
    --stream-domain)
      STREAM_DOMAIN="$2"
      shift 2
      ;;
    --admin-email)
      ADMIN_EMAIL="$2"
      shift 2
      ;;
    --admin-user)
      ADMIN_USER="$2"
      shift 2
      ;;
    --image-tag)
      IMAGE_TAG="$2"
      shift 2
      ;;
    --skip-admin)
      SKIP_ADMIN="true"
      shift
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

[[ -n "$DOMAIN" ]] || die "--domain is required"
if [[ "$SKIP_ADMIN" != "true" ]]; then
  [[ -n "$ADMIN_EMAIL" ]] || die "--admin-email is required unless --skip-admin is set"
fi

if [[ -z "$STREAM_DOMAIN" ]]; then
  STREAM_DOMAIN="stream.${DOMAIN}"
fi

for cmd in docker awk mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || die "Missing required command: $cmd"
done

if [[ ! -f "$ENV_FILE" ]]; then
  if [[ -f "$REPO_DIR/.env.example" ]]; then
    info "Creating $ENV_FILE from .env.example"
    cp "$REPO_DIR/.env.example" "$ENV_FILE"
  else
    die ".env not found and .env.example is missing"
  fi
fi

get_env_value() {
  local key="$1"
  awk -v k="$key" '
    $0 ~ ("^" k "=") {
      sub("^[^=]*=", "", $0)
      print $0
      exit
    }
  ' "$ENV_FILE"
}

set_env_value() {
  local key="$1"
  local value="$2"
  local tmp
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$value" '
    BEGIN { updated = 0 }
    $0 ~ ("^" k "=") { print k "=" v; updated = 1; next }
    { print }
    END {
      if (updated == 0) print k "=" v
    }
  ' "$ENV_FILE" > "$tmp"
  mv "$tmp" "$ENV_FILE"
}

generate_secret() {
  docker run --rm "ghcr.io/mastodon/mastodon:${IMAGE_TAG}" bundle exec rails secret | tr -d '\r\n'
}

is_unset_or_placeholder() {
  local value="$1"
  [[ -z "$value" || "$value" == "change-me" ]]
}

EXISTING_DOMAIN="$(get_env_value "MASTODON_LOCAL_DOMAIN")"
if [[ -n "$EXISTING_DOMAIN" && "$EXISTING_DOMAIN" != "social.example.com" && "$EXISTING_DOMAIN" != "$DOMAIN" ]]; then
  die "Existing MASTODON_LOCAL_DOMAIN is '$EXISTING_DOMAIN'. Refusing to change instance domain to '$DOMAIN'."
fi

SECRET_KEY_BASE="$(get_env_value "MASTODON_SECRET_KEY_BASE")"
OTP_SECRET="$(get_env_value "MASTODON_OTP_SECRET")"
DB_PASSWORD="$(get_env_value "MASTODON_DB_PASSWORD")"
VAPID_PRIVATE_KEY="$(get_env_value "MASTODON_VAPID_PRIVATE_KEY")"
VAPID_PUBLIC_KEY="$(get_env_value "MASTODON_VAPID_PUBLIC_KEY")"
ENCRYPTION_DETERMINISTIC_KEY="$(get_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY")"
ENCRYPTION_KEY_DERIVATION_SALT="$(get_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT")"
ENCRYPTION_PRIMARY_KEY="$(get_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY")"

info "Resolving Mastodon secrets using image ghcr.io/mastodon/mastodon:${IMAGE_TAG}"
if is_unset_or_placeholder "$SECRET_KEY_BASE"; then
  SECRET_KEY_BASE="$(generate_secret)"
fi
if is_unset_or_placeholder "$OTP_SECRET"; then
  OTP_SECRET="$(generate_secret)"
fi
if is_unset_or_placeholder "$DB_PASSWORD"; then
  DB_PASSWORD="$(generate_secret | cut -c1-48)"
fi

if is_unset_or_placeholder "$VAPID_PRIVATE_KEY" || is_unset_or_placeholder "$VAPID_PUBLIC_KEY"; then
  VAPID_OUTPUT="$(docker run --rm "ghcr.io/mastodon/mastodon:${IMAGE_TAG}" bundle exec rails mastodon:webpush:generate_vapid_key)"
  VAPID_PRIVATE_KEY="$(printf '%s\n' "$VAPID_OUTPUT" | awk -F= '/^VAPID_PRIVATE_KEY=/{print $2; exit}')"
  VAPID_PUBLIC_KEY="$(printf '%s\n' "$VAPID_OUTPUT" | awk -F= '/^VAPID_PUBLIC_KEY=/{print $2; exit}')"
fi

if is_unset_or_placeholder "$ENCRYPTION_DETERMINISTIC_KEY" || is_unset_or_placeholder "$ENCRYPTION_KEY_DERIVATION_SALT" || is_unset_or_placeholder "$ENCRYPTION_PRIMARY_KEY"; then
  ENCRYPTION_OUTPUT="$(docker run --rm "ghcr.io/mastodon/mastodon:${IMAGE_TAG}" bundle exec rails db:encryption:init)"
  ENCRYPTION_DETERMINISTIC_KEY="$(printf '%s\n' "$ENCRYPTION_OUTPUT" | awk -F= '/^ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY=/{print $2; exit}')"
  ENCRYPTION_KEY_DERIVATION_SALT="$(printf '%s\n' "$ENCRYPTION_OUTPUT" | awk -F= '/^ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT=/{print $2; exit}')"
  ENCRYPTION_PRIMARY_KEY="$(printf '%s\n' "$ENCRYPTION_OUTPUT" | awk -F= '/^ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY=/{print $2; exit}')"
fi

[[ -n "$VAPID_PRIVATE_KEY" ]] || die "Failed to generate VAPID private key"
[[ -n "$VAPID_PUBLIC_KEY" ]] || die "Failed to generate VAPID public key"
[[ -n "$ENCRYPTION_DETERMINISTIC_KEY" ]] || die "Failed to generate DB encryption deterministic key"
[[ -n "$ENCRYPTION_KEY_DERIVATION_SALT" ]] || die "Failed to generate DB encryption key derivation salt"
[[ -n "$ENCRYPTION_PRIMARY_KEY" ]] || die "Failed to generate DB encryption primary key"

info "Writing Mastodon values into $ENV_FILE"
set_env_value "MASTODON_IMAGE_TAG" "$IMAGE_TAG"
set_env_value "MASTODON_LOCAL_DOMAIN" "$DOMAIN"
set_env_value "MASTODON_WEB_DOMAIN" "$DOMAIN"
set_env_value "MASTODON_STREAMING_API_BASE_URL" "wss://${STREAM_DOMAIN}"
set_env_value "MASTODON_DB_PASSWORD" "$DB_PASSWORD"
set_env_value "MASTODON_SECRET_KEY_BASE" "$SECRET_KEY_BASE"
set_env_value "MASTODON_OTP_SECRET" "$OTP_SECRET"
set_env_value "MASTODON_VAPID_PRIVATE_KEY" "$VAPID_PRIVATE_KEY"
set_env_value "MASTODON_VAPID_PUBLIC_KEY" "$VAPID_PUBLIC_KEY"
set_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY" "$ENCRYPTION_DETERMINISTIC_KEY"
set_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT" "$ENCRYPTION_KEY_DERIVATION_SALT"
set_env_value "MASTODON_ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY" "$ENCRYPTION_PRIMARY_KEY"
set_env_value "MASTODON_SMTP_FROM_ADDRESS" "notifications@${DOMAIN}"

COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

cd "$REPO_DIR"

info "Ensuring Mastodon data directories exist"
mkdir -p "$REPO_DIR/mastodon/postgres" "$REPO_DIR/mastodon/redis" "$REPO_DIR/mastodon/public-system"

info "Pulling Mastodon images"
docker compose "${COMPOSE_ARGS[@]}" pull mastodon-db mastodon-redis mastodon-web mastodon-streaming mastodon-sidekiq

info "Starting Mastodon database and Redis"
docker compose "${COMPOSE_ARGS[@]}" up -d mastodon-db mastodon-redis

info "Preparing Mastodon database schema"
docker compose "${COMPOSE_ARGS[@]}" run --rm mastodon-web bundle exec rails db:prepare

info "Starting Mastodon app services"
docker compose "${COMPOSE_ARGS[@]}" up -d mastodon-web mastodon-streaming mastodon-sidekiq

if [[ "$SKIP_ADMIN" != "true" ]]; then
  info "Creating initial Mastodon admin user (${ADMIN_USER})"
  set +e
  ADMIN_CREATE_OUTPUT="$(
    docker compose "${COMPOSE_ARGS[@]}" run --rm mastodon-web \
      bin/tootctl accounts create "$ADMIN_USER" \
      --email "$ADMIN_EMAIL" \
      --confirmed \
      --approve \
      --role Owner 2>&1
  )"
  ADMIN_CREATE_STATUS=$?
  set -e
  printf '%s\n' "$ADMIN_CREATE_OUTPUT"
  if [[ $ADMIN_CREATE_STATUS -ne 0 ]]; then
    warn "Admin creation returned non-zero status (the user may already exist)."
  fi
fi

ok "Mastodon bootstrap complete."
echo
echo "Next steps:"
echo "1. Recommended: run ./scripts/apps/mastodon_cloudflare_tunnel.sh --domain ${DOMAIN} --stream-domain ${STREAM_DOMAIN}"
echo "2. Alternative: In Nginx Proxy Manager, proxy ${DOMAIN} -> mastodon-web:3000 and ${STREAM_DOMAIN} -> mastodon-streaming:4000 with WebSocket support."
echo "3. Ensure public DNS records match whichever ingress option you choose."
