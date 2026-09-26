#!/usr/bin/env bats
# State capture job: commits to its own branch, never to the deployment checkout.

load helpers

setup() {
  pilab_test_setup
  remote="$BATS_TEST_TMPDIR/remote.git"
  git init -q --bare "$remote"
  git -C "$REPO_DIR" init -q
  git -C "$REPO_DIR" remote add origin "$remote"
  mkdir -p "$REPO_DIR/scripts"
  cp -r "$REPO_ROOT/scripts/." "$REPO_DIR/scripts/"
}

@test "snapshots land on the pi-snapshots branch and main is untouched" {
  run bash "$REPO_DIR/scripts/ops/capture_and_commit_snapshot.sh" --push
  [ "$status" -eq 0 ]
  host="$(hostname -s 2>/dev/null || hostname)"
  git -C "$remote" ls-tree -r --name-only pi-snapshots | grep -q "^snapshots/$host/.*/uname.txt$"
  refute git -C "$remote" rev-parse -q --verify main
  [ -z "$(git -C "$REPO_DIR" status --porcelain -- snapshots)" ]
}

@test "without --push the snapshot is committed locally only" {
  PI_LAB_SNAPSHOT_AUTO_PUSH=false run bash "$REPO_DIR/scripts/ops/capture_and_commit_snapshot.sh"
  [ "$status" -eq 0 ]
  refute git -C "$remote" rev-parse -q --verify pi-snapshots
}
