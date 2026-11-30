#!/usr/bin/env bash
# The repo's validation suite: what `make check` and the validate workflow run.
#   compose  both stacks render with .env.example
#   shell    shellcheck over every script
#   python   ruff lint + format check
#   prom     promtool config + rule unit tests, amtool config (via their images)
#   systemd  systemd-analyze verify on the rendered units
#   bats     tests/*.bats
# Each step is skipped (not failed) when its tool is missing locally; CI has all.
# The K3s homelab (the rest of this repo) has its own suite, scripts/ci.sh at the repo root.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
failed=()
step() { printf '\n== %s\n' "$1"; }
run() { # <name> <cmd...>
  if "${@:2}"; then echo "ok: $1"; else
    echo "FAILED: $1"
    failed+=("$1")
  fi
}
have() { command -v "$1" >/dev/null 2>&1; }
# Validate with the exact versions the stack runs.
prom_image="$(awk '$1 == "image:" && $2 ~ /^prom\/prometheus:/ {print $2; exit}' docker-compose.yml)"
am_image="$(awk '$1 == "image:" && $2 ~ /^prom\/alertmanager:/ {print $2; exit}' docker-compose.yml)"

step compose
if have docker; then
  run compose-main docker compose --env-file .env.example -f docker-compose.yml config -q
  run compose-slim env COMPOSE_PROFILES= docker compose --env-file .env.example -f docker-compose.yml config -q
  run compose-mastodon docker compose --env-file .env.example -f docker-compose.yml -f docker-compose.mastodon.yml config -q
else echo "skip: docker not installed"; fi

step shell
if have shellcheck; then
  mapfile -t scripts < <(git ls-files '*.sh' ':!:.claude/**' ':!:k3s/**' | sort -u)
  run shellcheck shellcheck -x "${scripts[@]}"
else echo "skip: shellcheck not installed"; fi

step python
if have ruff; then
  run ruff-lint ruff check --extend-exclude k3s .
  run ruff-format ruff format --check --extend-exclude k3s .
else echo "skip: ruff not installed"; fi

step prometheus
if have docker && docker info >/dev/null 2>&1; then
  prom() { docker run --rm --entrypoint promtool -v "$PWD/prometheus:/etc/prometheus:ro" -w /etc/prometheus "$prom_image" "$@"; }
  run promtool-config prom check config prometheus.yml
  run promtool-rules prom test rules alerts.test.yml
  run amtool docker run --rm --entrypoint amtool -v "$PWD/prometheus:/c:ro" "$am_image" check-config /c/alertmanager.yml
else echo "skip: docker daemon not available"; fi

step systemd
if have systemd-analyze; then
  units="$(mktemp -d)"
  for f in scripts/systemd/*.service; do (REPO_DIR="$PWD" && source scripts/lib/common.sh && render_unit "$f" "$units/$(basename "$f")"); done
  cp scripts/systemd/*.timer "$units/"
  run systemd-verify systemd-analyze verify --man=no "$units"/*.service "$units"/*.timer
  rm -rf "$units"
else echo "skip: systemd-analyze not installed"; fi

step bats
if have bats; then
  run bats bats tests
else echo "skip: bats not installed"; fi

if ((${#failed[@]} > 0)); then
  printf '\nFAILED: %s\n' "${failed[*]}"
  exit 1
fi
printf '\nall checks passed\n'
