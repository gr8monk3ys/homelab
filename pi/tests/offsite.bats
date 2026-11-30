#!/usr/bin/env bats
# Offsite backup module (scripts/lib/offsite.sh): round-trips through a local
# bare git remote standing in for GitHub.

load helpers

setup() {
  pilab_test_setup
  export PI_LAB_BACKUP_PASSPHRASE="correct horse battery staple"
  export PI_LAB_BACKUP_REMOTE="$BATS_TEST_TMPDIR/remote.git"
  export PI_LAB_BACKUP_REPO_DIR="$BATS_TEST_TMPDIR/clone"
  git init -q --bare "$PI_LAB_BACKUP_REMOTE"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  git config --global init.defaultBranch main
  # shellcheck source=scripts/lib/offsite.sh
  source "$REPO_ROOT/scripts/lib/offsite.sh"
  SRC="$BATS_TEST_TMPDIR/src"
  mkdir -p "$SRC/nested"
  echo "API_KEY=abc" >"$SRC/.env"
  echo "hello" >"$SRC/nested/file.txt"
}

remote_files() { git -C "$PI_LAB_BACKUP_REMOTE" ls-tree -r --name-only secure-backups; }

@test "put then fetch_latest round-trips the directory contents" {
  run offsite_put secrets "$SRC" zeroclaw+env
  [ "$status" -eq 0 ]
  [[ "$output" == *"offsite_backup=ok"* ]]

  out="$BATS_TEST_TMPDIR/restored"
  run offsite_fetch_latest secrets "$out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"checksum=ok"* ]]
  [[ "$output" == *"source=zeroclaw+env"* ]]
  [ "$(cat "$out/.env")" = "API_KEY=abc" ]
  [ "$(cat "$out/nested/file.txt")" = hello ]
}

@test "the remote only ever holds ciphertext" {
  offsite_put secrets "$SRC"
  run bash -c "git -C '$PI_LAB_BACKUP_REMOTE' grep -l API_KEY secure-backups || true"
  [ -z "$output" ]
}

@test "sets live in separate directories with their own LATEST pointers" {
  offsite_put secrets "$SRC"
  offsite_put appdata "$SRC"
  host="$(hostname -s 2>/dev/null || hostname)"
  run remote_files
  [[ "$output" == *"secure-backups/$host/LATEST.txt"* ]]
  [[ "$output" == *"secure-backups/$host/appdata/LATEST-appdata.txt"* ]]
}

@test "large copies are split into chunks and reassembled" {
  export PI_LAB_BACKUP_CHUNK_SIZE=1k
  head -c 20000 /dev/urandom >"$SRC/blob.bin"
  offsite_put mastodon "$SRC"
  [ "$(remote_files | grep -c '\.part\.')" -gt 1 ]
  out="$BATS_TEST_TMPDIR/restored"
  offsite_fetch_latest mastodon "$out"
  cmp "$SRC/blob.bin" "$out/blob.bin"
}

@test "squash mode keeps the backup branch at a single commit" {
  offsite_put secrets "$SRC"
  offsite_put secrets "$SRC"
  [ "$(git -C "$PI_LAB_BACKUP_REMOTE" rev-list --count secure-backups)" -eq 1 ]
}

@test "history mode appends commits" {
  export PI_LAB_BACKUP_SQUASH=false
  offsite_put secrets "$SRC"
  sleep 1
  offsite_put secrets "$SRC"
  [ "$(git -C "$PI_LAB_BACKUP_REMOTE" rev-list --count secure-backups)" -eq 2 ]
}

@test "rotation drops copies older than the retention window by file-name date" {
  offsite_put secrets "$SRC"
  host="$(hostname -s 2>/dev/null || hostname)"
  dir="$PI_LAB_BACKUP_REPO_DIR/secure-backups/$host"
  old="pi-sensitive-2020-01-01T00-00-00Z.tar.gz.gpg"
  touch "$dir/$old.part.000" "$dir/$old.sha256"
  (cd "$PI_LAB_BACKUP_REPO_DIR" && git add -A && git commit -qm old && git push -q -f origin secure-backups)
  sleep 1 # copies are named to the second; a same-second put would overwrite the first
  offsite_put secrets "$SRC"
  run remote_files
  [[ "$output" != *"2020-01-01"* ]]
  [ "$(echo "$output" | grep -c '\.sha256$')" -eq 2 ]
}

@test "a placeholder passphrase is refused before anything is written" {
  export PI_LAB_BACKUP_PASSPHRASE=change-me
  run offsite_put secrets "$SRC"
  [ "$status" -ne 0 ]
  [[ "$output" == *"placeholder"* ]]
  run git -C "$PI_LAB_BACKUP_REMOTE" rev-parse -q --verify secure-backups
  [ "$status" -ne 0 ]
}

@test "a corrupted chunk fails the checksum" {
  offsite_put secrets "$SRC"
  host="$(hostname -s 2>/dev/null || hostname)"
  dir="$PI_LAB_BACKUP_REPO_DIR/secure-backups/$host"
  part="$(ls "$dir"/*.part.000)"
  printf 'x' >>"$part"
  (cd "$PI_LAB_BACKUP_REPO_DIR" && git commit -qam tamper && git push -q -f origin secure-backups)
  run offsite_fetch_latest secrets "$BATS_TEST_TMPDIR/restored"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch"* ]]
}

@test "fetch_latest reads legacy single-file copies" {
  host="$(hostname -s 2>/dev/null || hostname)"
  legacy="$BATS_TEST_TMPDIR/legacy"
  mkdir -p "$legacy/secure-backups/$host"
  tar -C "$SRC" -czf "$BATS_TEST_TMPDIR/a.tar.gz" .
  printf '%s' "$PI_LAB_BACKUP_PASSPHRASE" | gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 \
    --symmetric --output "$legacy/secure-backups/$host/pi-sensitive-old.tar.gz.gpg" "$BATS_TEST_TMPDIR/a.tar.gz"
  (cd "$legacy/secure-backups/$host" && sha256sum pi-sensitive-old.tar.gz.gpg >pi-sensitive-old.tar.gz.gpg.sha256)
  printf 'file=pi-sensitive-old.tar.gz.gpg\nchecksum=pi-sensitive-old.tar.gz.gpg.sha256\ntimestamp=2026-02-20T03-15-00Z\n' \
    >"$legacy/secure-backups/$host/LATEST.txt"
  (cd "$legacy" && git init -q && git checkout -qb secure-backups && git add -A && git commit -qm legacy &&
    git push -q "$PI_LAB_BACKUP_REMOTE" secure-backups)
  run offsite_fetch_latest secrets "$BATS_TEST_TMPDIR/restored"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/restored/.env")" = "API_KEY=abc" ]
}

@test "offsite_latest_field reads the local pointer without fetching" {
  [ -z "$(offsite_latest_field secrets timestamp)" ]
  offsite_put secrets "$SRC" label-x
  [ "$(offsite_latest_field secrets source)" = label-x ]
  [[ "$(offsite_latest_field secrets timestamp)" == 20*Z ]]
}

@test "unknown sets are rejected" {
  run offsite_put photos "$SRC"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown backup set or field: photos"* ]]
}

@test "a rejected push fails the backup instead of reporting ok" {
  printf '#!/bin/sh\necho "denied by hook" >&2\nexit 1\n' >"$PI_LAB_BACKUP_REMOTE/hooks/pre-receive"
  chmod +x "$PI_LAB_BACKUP_REMOTE/hooks/pre-receive"
  run offsite_put secrets "$SRC"
  [ "$status" -ne 0 ]
  [[ "$output" != *"offsite_backup=ok"* ]]
  [[ "$output" == *"NOT published"* ]]
}

@test "an unreachable remote is an error, never an empty branch" {
  offsite_put appdata "$SRC"
  mv "$PI_LAB_BACKUP_REMOTE" "$PI_LAB_BACKUP_REMOTE.away"
  run offsite_put secrets "$SRC"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot reach"* ]]
  mv "$PI_LAB_BACKUP_REMOTE.away" "$PI_LAB_BACKUP_REMOTE"
  # The appdata copy survives the failed attempt and the next successful publish.
  offsite_put secrets "$SRC"
  host="$(hostname -s 2>/dev/null || hostname)"
  run remote_files
  [[ "$output" == *"secure-backups/$host/appdata/LATEST-appdata.txt"* ]]
}

@test "a remote branch deleted since the last run starts over cleanly" {
  offsite_put secrets "$SRC"
  git -C "$PI_LAB_BACKUP_REMOTE" branch -D secure-backups >/dev/null
  run offsite_put secrets "$SRC"
  [ "$status" -eq 0 ]
  [ "$(git -C "$PI_LAB_BACKUP_REMOTE" rev-list --count secure-backups)" -eq 1 ]
}

@test "a wrong passphrase is reported as a decryption failure" {
  offsite_put secrets "$SRC"
  export PI_LAB_BACKUP_PASSPHRASE="not the passphrase"
  run offsite_fetch_latest secrets "$BATS_TEST_TMPDIR/restored"
  [ "$status" -ne 0 ]
  [[ "$output" == *"decryption failed"* ]]
}

@test "squashed-away copies are pruned from the local clone too" {
  offsite_put secrets "$SRC"
  host="$(hostname -s 2>/dev/null || hostname)"
  part_file=("$PI_LAB_BACKUP_REPO_DIR/secure-backups/$host"/*.part.000)
  first_part="$(git -C "$PI_LAB_BACKUP_REPO_DIR" rev-parse "HEAD:secure-backups/$host/$(basename "${part_file[0]}")")"
  export PI_LAB_BACKUP_KEEP_DAYS=0
  sleep 1
  offsite_put secrets "$SRC"
  refute git -C "$PI_LAB_BACKUP_REPO_DIR" cat-file -e "$first_part"
}

@test "offsite_latest_field reads each set's own branch, not the clone's checkout" {
  export MASTODON_BACKUP_BRANCH=mastodon-backups
  offsite_put mastodon "$SRC" from-mastodon
  offsite_put secrets "$SRC" from-secrets
  [ "$(offsite_latest_field mastodon source)" = from-mastodon ]
  [ "$(offsite_latest_field secrets source)" = from-secrets ]
}
