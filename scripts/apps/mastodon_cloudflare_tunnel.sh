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

info() { echo -e "${BLUE}[mastodon-cf]${NC} $*"; }
ok() { echo -e "${GREEN}[ok]${NC} $*"; }
warn() { echo -e "${YELLOW}[warn]${NC} $*"; }
die() { echo -e "${RED}[error]${NC} $*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Configure a Cloudflare named tunnel for Mastodon and run cloudflared in docker compose.

Usage:
  scripts/apps/mastodon_cloudflare_tunnel.sh [options]

Options:
  --domain DOMAIN        Optional. Defaults to MASTODON_LOCAL_DOMAIN from .env.
  --stream-domain DOMAIN Optional. Defaults to stream.<domain>.
  --tunnel-name NAME     Optional. Default: mastodon-social
  --skip-probes          Optional. Skip external HTTPS health probes.
  -h, --help             Show this help.

Prerequisite (one-time):
  docker run --rm --user root -v $HOME/.cloudflared:/root/.cloudflared \
    cloudflare/cloudflared:latest tunnel login
USAGE
}

DOMAIN=""
STREAM_DOMAIN=""
TUNNEL_NAME="mastodon-social"
SKIP_PROBES="false"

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
    --tunnel-name)
      TUNNEL_NAME="$2"
      shift 2
      ;;
    --skip-probes)
      SKIP_PROBES="true"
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

for cmd in docker python3 awk mktemp; do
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

if [[ -z "$DOMAIN" ]]; then
  DOMAIN="$(get_env_value "MASTODON_LOCAL_DOMAIN")"
fi
[[ -n "$DOMAIN" ]] || die "Domain not provided and MASTODON_LOCAL_DOMAIN is empty"

EXISTING_DOMAIN="$(get_env_value "MASTODON_LOCAL_DOMAIN")"
if [[ -n "$EXISTING_DOMAIN" && "$EXISTING_DOMAIN" != "social.example.com" && "$EXISTING_DOMAIN" != "$DOMAIN" ]]; then
  die "Existing MASTODON_LOCAL_DOMAIN is '$EXISTING_DOMAIN'. Refusing to re-point tunnel to '$DOMAIN'."
fi

if [[ -z "$STREAM_DOMAIN" ]]; then
  STREAM_FROM_ENV="$(get_env_value "MASTODON_STREAMING_API_BASE_URL")"
  if [[ "$STREAM_FROM_ENV" == wss://* ]]; then
    STREAM_DOMAIN="${STREAM_FROM_ENV#wss://}"
  else
    STREAM_DOMAIN="stream.${DOMAIN}"
  fi
fi

CERT_FILE="$HOME/.cloudflared/cert.pem"
if [[ ! -r "$CERT_FILE" ]]; then
  warn "Cloudflare cert token is not readable at $CERT_FILE"
  if command -v sudo >/dev/null 2>&1 && [[ -f "$CERT_FILE" ]]; then
    sudo chown "$USER:$(id -gn)" "$CERT_FILE" || true
  fi
fi
[[ -r "$CERT_FILE" ]] || die "Missing readable $CERT_FILE. Run cloudflared tunnel login first."

read -r ZONE_ID ACCOUNT_ID API_TOKEN < <(
  CERT_FILE="$CERT_FILE" python3 - <<'PY'
import base64
import json
import os
import sys

cert_file = os.environ["CERT_FILE"]
with open(cert_file, "r", encoding="utf-8") as f:
    lines = [line.strip() for line in f if line.strip()]
payload = "".join(line for line in lines if not line.startswith("-----"))

try:
    meta = json.loads(base64.b64decode(payload + "==").decode())
except Exception as exc:
    print(f"Failed to parse cloudflared cert payload: {exc}", file=sys.stderr)
    sys.exit(1)

for required in ("zoneID", "accountID", "apiToken"):
    if not meta.get(required):
        print(f"Missing required field in cert payload: {required}", file=sys.stderr)
        sys.exit(1)

print(meta["zoneID"], meta["accountID"], meta["apiToken"])
PY
)

[[ -n "$ZONE_ID" && -n "$ACCOUNT_ID" && -n "$API_TOKEN" ]] || die "Failed to extract Cloudflare token data"

info "Ensuring Cloudflare tunnel '${TUNNEL_NAME}' with hostnames ${DOMAIN}, ${STREAM_DOMAIN}"
API_RESULT="$(
  ZONE_ID="$ZONE_ID" \
  ACCOUNT_ID="$ACCOUNT_ID" \
  API_TOKEN="$API_TOKEN" \
  DOMAIN="$DOMAIN" \
  STREAM_DOMAIN="$STREAM_DOMAIN" \
  TUNNEL_NAME="$TUNNEL_NAME" \
  python3 - <<'PY'
import base64
import json
import os
import secrets
import urllib.parse
import urllib.request
import urllib.error

zone_id = os.environ["ZONE_ID"]
account_id = os.environ["ACCOUNT_ID"]
api_token = os.environ["API_TOKEN"]
domain = os.environ["DOMAIN"]
stream_domain = os.environ["STREAM_DOMAIN"]
tunnel_name = os.environ["TUNNEL_NAME"]

headers = {
    "Authorization": f"Bearer {api_token}",
    "Content-Type": "application/json",
}

def cf_call(method, url, payload=None):
    body = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            raw = res.read().decode()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode()
        raise RuntimeError(f"{method} {url} failed ({exc.code}): {detail}") from None

def require_success(response, context):
    if not response.get("success"):
        raise RuntimeError(f"{context}: {response}")

list_url = f"https://api.cloudflare.com/client/v4/accounts/{account_id}/cfd_tunnel?is_deleted=false"
list_response = cf_call("GET", list_url)
require_success(list_response, "list tunnels")

tunnel = next((t for t in list_response.get("result", []) if t.get("name") == tunnel_name), None)
created = False

if tunnel is None:
    created = True
    create_url = f"https://api.cloudflare.com/client/v4/accounts/{account_id}/cfd_tunnel"
    create_payload = {
        "name": tunnel_name,
        "tunnel_secret": base64.b64encode(secrets.token_bytes(32)).decode(),
        "config_src": "cloudflare",
    }
    create_response = cf_call("POST", create_url, create_payload)
    require_success(create_response, "create tunnel")
    tunnel = create_response["result"]

tunnel_id = tunnel["id"]

config_url = f"https://api.cloudflare.com/client/v4/accounts/{account_id}/cfd_tunnel/{tunnel_id}/configurations"
config_payload = {
    "config": {
        "ingress": [
            {"hostname": domain, "service": "http://mastodon-web:3000"},
            {"hostname": stream_domain, "service": "http://mastodon-streaming:4000"},
            {"service": "http_status:404"},
        ]
    }
}
config_response = cf_call("PUT", config_url, config_payload)
require_success(config_response, "update tunnel config")

token_url = f"https://api.cloudflare.com/client/v4/accounts/{account_id}/cfd_tunnel/{tunnel_id}/token"
token_response = cf_call("GET", token_url)
require_success(token_response, "fetch tunnel token")
tunnel_token = token_response.get("result")
if not tunnel_token:
    raise RuntimeError("fetch tunnel token returned empty token")

def upsert_dns(hostname):
    quoted = urllib.parse.quote(hostname, safe="")
    query_url = f"https://api.cloudflare.com/client/v4/zones/{zone_id}/dns_records?name={quoted}"
    query_response = cf_call("GET", query_url)
    require_success(query_response, f"query dns record for {hostname}")

    dns_payload = {
        "type": "CNAME",
        "name": hostname,
        "content": f"{tunnel_id}.cfargotunnel.com",
        "ttl": 1,
        "proxied": True,
    }
    existing = query_response.get("result", [])
    if existing:
        record_id = existing[0]["id"]
        update_url = f"https://api.cloudflare.com/client/v4/zones/{zone_id}/dns_records/{record_id}"
        update_response = cf_call("PUT", update_url, dns_payload)
        require_success(update_response, f"update dns record for {hostname}")
    else:
        create_url = f"https://api.cloudflare.com/client/v4/zones/{zone_id}/dns_records"
        create_response = cf_call("POST", create_url, dns_payload)
        require_success(create_response, f"create dns record for {hostname}")

upsert_dns(domain)
upsert_dns(stream_domain)

print(json.dumps({
    "tunnel_id": tunnel_id,
    "tunnel_token": tunnel_token,
    "created": created,
}))
PY
)"

TUNNEL_ID="$(printf '%s' "$API_RESULT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tunnel_id"])')"
TUNNEL_TOKEN="$(printf '%s' "$API_RESULT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tunnel_token"])')"
TUNNEL_CREATED="$(printf '%s' "$API_RESULT" | python3 -c 'import json,sys; print("true" if json.load(sys.stdin)["created"] else "false")')"

[[ -n "$TUNNEL_ID" ]] || die "Tunnel ID is empty"
[[ -n "$TUNNEL_TOKEN" ]] || die "Tunnel token is empty"

info "Saving tunnel values to $ENV_FILE"
set_env_value "MASTODON_CF_TUNNEL_ID" "$TUNNEL_ID"
set_env_value "MASTODON_CF_TUNNEL_TOKEN" "$TUNNEL_TOKEN"

DESIRED_STREAM_URL="wss://${STREAM_DOMAIN}"
CURRENT_STREAM_URL="$(get_env_value "MASTODON_STREAMING_API_BASE_URL")"
RELOAD_MASTODON="false"
if [[ "$CURRENT_STREAM_URL" != "$DESIRED_STREAM_URL" ]]; then
  info "Updating MASTODON_STREAMING_API_BASE_URL to ${DESIRED_STREAM_URL}"
  set_env_value "MASTODON_STREAMING_API_BASE_URL" "$DESIRED_STREAM_URL"
  RELOAD_MASTODON="true"
fi

COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")

cd "$REPO_DIR"
if [[ "$RELOAD_MASTODON" == "true" ]]; then
  info "Reloading Mastodon app services for streaming URL change"
  docker compose "${COMPOSE_ARGS[@]}" up -d mastodon-web mastodon-streaming mastodon-sidekiq
fi

info "Starting mastodon-cloudflared service"
docker compose "${COMPOSE_ARGS[@]}" up -d mastodon-cloudflared

docker compose "${COMPOSE_ARGS[@]}" ps mastodon-cloudflared

if [[ "$SKIP_PROBES" != "true" ]]; then
  info "Checking public HTTPS health endpoints via Cloudflare (retrying up to 90s)"
  ENDPOINTS=(
    "https://${DOMAIN}/health"
    "https://${STREAM_DOMAIN}/api/v1/streaming/health"
  )

  for endpoint in "${ENDPOINTS[@]}"; do
    success="false"
    for _ in $(seq 1 18); do
      if curl -fsS --max-time 8 "$endpoint" >/dev/null 2>&1; then
        success="true"
        break
      fi
      sleep 5
    done
    if [[ "$success" == "true" ]]; then
      ok "Healthy: $endpoint"
    else
      warn "Health probe failed (may still be propagating): $endpoint"
    fi
  done
fi

if [[ "$TUNNEL_CREATED" == "true" ]]; then
  ok "Created Cloudflare tunnel '$TUNNEL_NAME' ($TUNNEL_ID)"
else
  ok "Reused Cloudflare tunnel '$TUNNEL_NAME' ($TUNNEL_ID)"
fi
ok "Mastodon Cloudflare Tunnel setup complete."
