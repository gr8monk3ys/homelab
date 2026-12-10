#!/usr/bin/env bats
# scripts/ops/update.sh when the stack is the pi/ folder of a bigger checkout
# (the homelab repo): git work happens at the checkout root but only for pi/,
# and runtime files are kept by the rules in pi/.gitignore.

load helpers

setup() {
  pilab_test_setup
  upstream="$BATS_TEST_TMPDIR/upstream"
  checkout="$BATS_TEST_TMPDIR/homelab"
  git init -q -b main "$upstream"
  mkdir -p "$upstream/kubernetes" "$upstream/pi/n8n" "$upstream/pi/scripts" "$upstream/pi/old"
  echo 'kind: List' >"$upstream/kubernetes/app.yaml"
  printf '# root ignores\n' >"$upstream/.gitignore"
  echo '{"encryptionKey":"original"}' >"$upstream/pi/n8n/config"
  echo retired >"$upstream/pi/old/retired.timer"
  printf '# pi ignores\n' >"$upstream/pi/.gitignore"
  cp -r "$REPO_ROOT/scripts/." "$upstream/pi/scripts/"
  printf 'services: {}\n' >"$upstream/pi/docker-compose.yml"
  git -C "$upstream" add -A && git -C "$upstream" commit -qm init
  rm -rf "$REPO_DIR"
  git clone -q "$upstream" "$checkout"
  export REPO_DIR="$checkout/pi" ENV_FILE="$checkout/pi/.env"
  # Upstream: pi/n8n/config becomes ignored by pi/.gitignore, pi/old/ is deleted,
  # and the K3s side changes too.
  git -C "$upstream" rm -q --cached pi/n8n/config
  git -C "$upstream" rm -q -r pi/old
  printf 'n8n/config\n' >>"$upstream/pi/.gitignore"
  echo 'kind: Deployment' >"$upstream/kubernetes/app.yaml"
  git -C "$upstream" add -A
  git -C "$upstream" commit -qm "untrack n8n/config, drop old/, k3s change"
  export STUB_DOCKER_PS=n8n
}

deploy() { bash "$checkout/pi/scripts/ops/update.sh"; }

@test "nested: a runtime file ignored by pi/.gitignore is kept and the checkout fast-forwards" {
  echo '{"encryptionKey":"live"}' >"$checkout/pi/n8n/config"
  run deploy
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)" ]
  [ "$(cat "$checkout/pi/n8n/config")" = '{"encryptionKey":"live"}' ]
  [ ! -e "$checkout/pi/old/retired.timer" ]
  grep -qx 'kind: Deployment' "$checkout/kubernetes/app.yaml"
}

@test "nested: the owning container is named from the path inside pi/" {
  run deploy
  [ "$status" -eq 0 ]
  grep -q "^docker stop n8n$" "$STUB_LOG"
  grep -q "^docker start n8n$" "$STUB_LOG"
}

@test "nested: found from the script's own location when REPO_DIR is unset" {
  unset REPO_DIR
  echo '{"encryptionKey":"live"}' >"$checkout/pi/n8n/config"
  run deploy
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$checkout/pi/n8n/config")" = '{"encryptionKey":"live"}' ]
}

@test "nested: local-only snapshot commits under pi/snapshots are moved aside" {
  mkdir -p "$checkout/pi/snapshots/raspberrypi"
  echo state >"$checkout/pi/snapshots/raspberrypi/uname.txt"
  git -C "$checkout" add pi/snapshots
  git -C "$checkout" -c user.name=t -c user.email=t@t commit -qm "chore(snapshot): state"
  run deploy
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)" ]
  [ -n "$(git -C "$checkout" branch --list 'pi-snapshots-local-*')" ]
}
