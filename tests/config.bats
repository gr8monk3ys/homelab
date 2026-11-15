#!/usr/bin/env bats
# Static consistency of the stack's configuration files.

load helpers

# No pilab_test_setup: these tests need the real docker CLI, not the stub.
setup() {
  COMPOSE_JSON="$BATS_TEST_TMPDIR/compose.json"
  docker compose --env-file "$REPO_ROOT/.env.example" -f "$REPO_ROOT/docker-compose.yml" config --format json >"$COMPOSE_JSON" 2>/dev/null ||
    skip "docker compose unavailable"
}

@test "homepage links and containers match the compose stack" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML unavailable"
  run python3 "$REPO_ROOT/tests/check_catalogue.py" "$REPO_ROOT/homepage/services.yaml" "$COMPOSE_JSON"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "every service rotates its logs" {
  run python3 -c '
import json, sys
bad = [n for n, s in json.load(open(sys.argv[1]))["services"].items()
       if s.get("logging", {}).get("options", {}).get("max-size") is None]
print(bad); sys.exit(1 if bad else 0)' "$COMPOSE_JSON"
  [ "$status" -eq 0 ]
}

@test "every service has a memory limit and a pinned image" {
  run python3 -c '
import json, sys
bad = []
for n, s in json.load(open(sys.argv[1]))["services"].items():
    if not s.get("mem_limit"): bad.append(n + ": no mem_limit")
    img = s.get("image", "")
    if img and (":" not in img or img.endswith(":latest")): bad.append(n + ": unpinned " + img)
    host = img.split("/")[0] if "/" in img and "." in img.split("/")[0] else "docker.io"
    if img and host not in ("docker.io", "ghcr.io", "lscr.io"):
        bad.append(n + ": " + host + " is unreachable for Dependabot, pull the same image from Docker Hub or ghcr.io")
print(bad); sys.exit(1 if bad else 0)' "$COMPOSE_JSON"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "no service sets an option its image no longer reads" {
  # Pi-hole v6 reads FTLCONF_webserver_api_password, not WEBPASSWORD; Vaultwarden
  # 1.29+ serves websockets on its main port; n8n 1.0 dropped basic auth.
  run python3 -c '
import json, sys
dead = {"WEBPASSWORD", "WEBSOCKET_ENABLED", "N8N_BASIC_AUTH_ACTIVE", "N8N_BASIC_AUTH_USER", "N8N_BASIC_AUTH_PASSWORD"}
bad = [n + ": " + k for n, s in json.load(open(sys.argv[1]))["services"].items()
       for k in (s.get("environment") or {}) if k in dead]
print(bad); sys.exit(1 if bad else 0)' "$COMPOSE_JSON"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "retired services are gone from the stack" {
  retired="$(sed -nE 's/^RETIRED_SERVICES=\((.*)\)$/\1/p' "$REPO_ROOT/scripts/ops/update.sh")"
  [ -n "$retired" ]
  for name in $retired; do
    refute grep -qE "^  $name:" "$REPO_ROOT/docker-compose.yml" "$REPO_ROOT/docker-compose.mastodon.yml"
  done
}

@test "Alertmanager posts to the same ntfy topic as the jobs" {
  topic="$(grep -E '^PI_LAB_ALERT_URL=' "$REPO_ROOT/.env.example" | sed -E 's#.*/##')"
  grep -q "url: http://ntfy/$topic?template=alertmanager" "$REPO_ROOT/prometheus/alertmanager.yml"
}

@test "every variable the stacks interpolate is documented in .env.example" {
  missing=()
  while read -r var; do
    grep -qE "^#?[[:space:]]*$var=" "$REPO_ROOT/.env.example" || missing+=("$var")
  done < <(grep -ohE '\$\{[A-Z_][A-Z0-9_]*' "$REPO_ROOT/docker-compose.yml" "$REPO_ROOT/docker-compose.mastodon.yml" | sed 's/^\${//' | sort -u)
  echo "missing: ${missing[*]}"
  [ "${#missing[@]}" -eq 0 ]
}

@test "every setting the scripts read is documented in .env.example" {
  missing=()
  while read -r var; do
    grep -qE "^#?[[:space:]]*$var=" "$REPO_ROOT/.env.example" || missing+=("$var")
  done < <(grep -rhoE '\$\{(PI_LAB|MASTODON|APPDATA|HOMEPAGE|ACME|SSH_PORT|LAN_SUBNET)[A-Z0-9_]*' \
    "$REPO_ROOT/scripts" "$REPO_ROOT/init.sh" | sed 's/^\${//' | sort -u)
  echo "missing: ${missing[*]}"
  [ "${#missing[@]}" -eq 0 ]
}
