#!/usr/bin/env bash
# docker compose over the Stack this Pi runs: the main stack, plus Mastodon when
# it is configured (mastodon_enabled). `make up/down/status/logs` go through here.
#   scripts/ops/stack.sh up -d
#   scripts/ops/stack.sh --with-mastodon up -d   # Mastodon regardless (first setup)
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init stack
if [[ "${1:-}" == --with-mastodon ]]; then
  shift
  compose_mastodon "$@"
else
  stack_compose "$@"
  # `up` starts only the enabled profiles; a profile switched off keeps running
  # until its Services are stopped.
  [[ "${1:-}" != up ]] || stop_disabled_profiles
fi
