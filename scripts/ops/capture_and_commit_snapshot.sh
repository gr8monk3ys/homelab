#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
PUSH_AFTER_CAPTURE="${PUSH_AFTER_CAPTURE:-false}"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--push]

Runs scripts/ops/capture_pi_state.sh, commits new snapshot changes,
and optionally pushes to origin/main.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --push)
      PUSH_AFTER_CAPTURE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ -f "$REPO_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_DIR/.env"
  set +a
fi

if [[ "${PI_LAB_SNAPSHOT_AUTO_PUSH:-}" == "true" ]]; then
  PUSH_AFTER_CAPTURE=true
fi

cd "$REPO_DIR"
SNAP_PATH="$($REPO_DIR/scripts/ops/capture_pi_state.sh)"
echo "snapshot created: $SNAP_PATH"

git add snapshots/raspberrypi

if git diff --cached --quiet; then
  echo "no snapshot changes to commit"
  exit 0
fi

COMMIT_MSG="chore(snapshot): $(hostname) state $(date -u +%Y-%m-%dT%H:%M:%SZ)"
git commit -m "$COMMIT_MSG"

if [[ "$PUSH_AFTER_CAPTURE" == "true" ]]; then
  git push origin main
fi
