#!/usr/bin/env bats
# scripts/ops/update.sh: deploys keep runtime files that leave git, drop files
# deleted upstream, and touch nothing when a fast-forward is impossible.

load helpers

setup() {
  pilab_test_setup
  upstream="$BATS_TEST_TMPDIR/upstream"
  git init -q -b main "$upstream"
  mkdir -p "$upstream/n8n" "$upstream/scripts" "$upstream/old"
  echo '{"encryptionKey":"original"}' >"$upstream/n8n/config"
  echo retired >"$upstream/old/retired.timer"
  printf '# ignores\n' >"$upstream/.gitignore"
  cp -r "$REPO_ROOT/scripts/." "$upstream/scripts/"
  printf 'services: {}\n' >"$upstream/docker-compose.yml"
  git -C "$upstream" add -A && git -C "$upstream" commit -qm init
  git clone -q "$upstream" "$REPO_DIR"
  # Upstream: n8n/config becomes an ignored runtime file; old/ is deleted outright.
  git -C "$upstream" rm -q --cached n8n/config
  git -C "$upstream" rm -q -r old
  printf 'n8n/config\n' >>"$upstream/.gitignore"
  git -C "$upstream" add .gitignore
  git -C "$upstream" commit -qm "untrack n8n/config, drop old/"
  export STUB_DOCKER_PS=n8n
}

deploy() { bash "$REPO_DIR/scripts/ops/update.sh"; }

@test "a runtime file that becomes ignored is kept, even when locally modified" {
  echo '{"encryptionKey":"live"}' >"$REPO_DIR/n8n/config"
  run deploy
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(git -C "$REPO_DIR" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)" ]
  [ "$(cat "$REPO_DIR/n8n/config")" = '{"encryptionKey":"live"}' ]
  refute git -C "$REPO_DIR" ls-files --error-unmatch n8n/config
}

@test "files deleted upstream stay deleted" {
  run deploy
  [ "$status" -eq 0 ]
  [ ! -e "$REPO_DIR/old/retired.timer" ]
}

@test "the owning container is stopped before the fast-forward and started again" {
  run deploy
  [ "$status" -eq 0 ]
  grep -q "^docker stop n8n$" "$STUB_LOG"
  grep -q "^docker start n8n$" "$STUB_LOG"
}

@test "stopped containers come back even when the post-merge image pull fails" {
  printf '#!/usr/bin/env bash\nprintf "docker %%s\\n" "$*" >>"$STUB_LOG"\n[[ " $* " == " ps "* ]] && echo n8n\n[[ "$*" == *" pull "* ]] && exit 1\nexit 0\n' >"$STUB_BIN/docker"
  run deploy
  [ "$status" -ne 0 ]
  grep -q "^docker start n8n$" "$STUB_LOG"
  [ "$(cat "$REPO_DIR/n8n/config")" = '{"encryptionKey":"original"}' ]
}

@test "retired services still on the host are reported, never removed" {
  export STUB_DOCKER_PS=$'n8n\ntor'
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"retired services still present: tor"* ]]
  refute grep -q "^docker rm" "$STUB_LOG"
}

@test "a diverged checkout is refused before anything is stopped or reset" {
  echo '{"encryptionKey":"live"}' >"$REPO_DIR/n8n/config"
  git -C "$REPO_DIR" -c user.name=t -c user.email=t@t commit -qam "local snapshot commit"
  echo '{"encryptionKey":"live-2"}' >"$REPO_DIR/n8n/config"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"local commits on main that are not on origin/main"* ]]
  [[ "$output" == *"Do NOT 'git reset --hard'"* ]]
  [ "$(cat "$REPO_DIR/n8n/config")" = '{"encryptionKey":"live-2"}' ]
  refute grep -q "docker stop" "$STUB_LOG"
}

@test "local edits to a file upstream changes abort before anything is stopped" {
  echo "upstream edit" >>"$upstream/docker-compose.yml"
  git -C "$upstream" commit -qam "compose change"
  echo "local edit" >>"$REPO_DIR/docker-compose.yml"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"local edits to files upstream changed: docker-compose.yml"* ]]
  refute grep -q "docker stop" "$STUB_LOG"
}

@test "local-only snapshot commits are moved aside, not a blocker" {
  mkdir -p "$REPO_DIR/snapshots/raspberrypi/2026-03-01"
  echo state >"$REPO_DIR/snapshots/raspberrypi/2026-03-01/uname.txt"
  git -C "$REPO_DIR" add snapshots
  git -C "$REPO_DIR" -c user.name=t -c user.email=t@t commit -qm "chore(snapshot): state"
  run deploy
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(git -C "$REPO_DIR" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)" ]
  kept="$(git -C "$REPO_DIR" branch --list 'pi-snapshots-local-*' --format='%(refname:short)')"
  [ -n "$kept" ]
  git -C "$REPO_DIR" show "$kept:snapshots/raspberrypi/2026-03-01/uname.txt" | grep -qx state
  [ "$(cat "$REPO_DIR/n8n/config")" = '{"encryptionKey":"original"}' ]
}

@test "a file untracked in favour of a near-identical .example is still kept" {
  mkdir -p "$upstream/authelia"
  printf 'jwt_secret: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nsession: x\nport: 9091\n' >"$upstream/authelia/configuration.yml"
  git -C "$upstream" add authelia && git -C "$upstream" commit -qm "authelia config"
  git -C "$REPO_DIR" pull -q
  echo "jwt_secret: live-secret" >"$REPO_DIR/authelia/configuration.yml"
  git -C "$upstream" mv authelia/configuration.yml authelia/configuration.example.yml
  printf 'authelia/configuration.yml\n' >>"$upstream/.gitignore"
  git -C "$upstream" add .gitignore && git -C "$upstream" commit -qm "untrack authelia config"
  run deploy
  [ "$status" -eq 0 ]
  [ "$(cat "$REPO_DIR/authelia/configuration.yml")" = "jwt_secret: live-secret" ]
}
