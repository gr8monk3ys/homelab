#!/usr/bin/env bash
# State capture job: record a redacted State capture of the Pi and commit it
# to the PI_LAB_SNAPSHOT_BRANCH branch (default pi-snapshots) in a dedicated
# clone, so the deployment checkout's main never diverges from GitHub.
#
#   scripts/ops/capture_and_commit_snapshot.sh [--push]
# Pushes when --push is given or PI_LAB_SNAPSHOT_AUTO_PUSH=true (the default).
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init state-capture
require_cmds git

push="${PI_LAB_SNAPSHOT_AUTO_PUSH:-true}"
case "${1:-}" in
  --push) push=true ;;
  "") ;;
  *) die "usage: capture_and_commit_snapshot.sh [--push]" ;;
esac

branch="${PI_LAB_SNAPSHOT_BRANCH:-pi-snapshots}"
clone="${PI_LAB_SNAPSHOT_REPO_DIR:-$PILAB_STATE_DIR/snapshots-repo}"
remote="${PI_LAB_SNAPSHOT_REMOTE:-$(git -C "$REPO_DIR" remote get-url origin)}"
host="$(host_short)"

branch_checkout "$clone" "$remote" "$branch" write
capture="$(bash "$REPO_DIR/scripts/ops/capture_pi_state.sh" --snapshot-root "$clone/snapshots/$host")"
log "captured $capture"

git -C "$clone" add -A snapshots
if git -C "$clone" diff --cached --quiet; then
  log "no State capture changes to commit"
  exit 0
fi
git -C "$clone" commit -q -m "chore(state-capture): $host $(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [[ "$push" == true ]]; then
  git -C "$clone" push -q origin "$branch"
  log "pushed to $branch"
fi
