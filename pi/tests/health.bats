#!/usr/bin/env bats
# scripts/monitor/container_health_check.sh: every container on the host,
# managed by this repo or not, against a stubbed docker.

load helpers

setup() {
  pilab_test_setup
  export STUB_DOCKER_PS=$'aaa\nbbb'
}

check() { bash "$REPO_ROOT/scripts/monitor/container_health_check.sh"; }

@test "healthy containers and clean stops raise nothing" {
  export STUB_DOCKER_INSPECT=$'/nextcloud|running|0|false|0|healthy\n/tor|exited|0|false|0|\n/trading-bot|exited|143|false|0|'
  run check
  [ "$status" -eq 0 ]
  [ "$(alerts_sent)" -eq 0 ]
}

@test "crash loops, crashes, OOM kills and unhealthy containers raise one alert" {
  export STUB_DOCKER_INSPECT=$'/github-follower|restarting|1|false|4|\n/trading-bot|exited|2|false|0|\n/paperless|exited|137|true|0|\n/jellyfin|running|0|false|0|unhealthy'
  run check
  [ "$status" -eq 0 ]
  [ "$(alerts_sent)" -eq 1 ]
  for want in "github-follower is crash-looping" "trading-bot exited with code 2" \
    "paperless was killed for running out of memory" "jellyfin is unhealthy"; do
    [[ "$output" == *"$want"* ]]
  done
}

@test "a restart count that grows between runs is reported" {
  export STUB_DOCKER_INSPECT='/redis|running|0|false|1|'
  check
  [ "$(alerts_sent)" -eq 0 ]
  export STUB_DOCKER_INSPECT='/redis|running|0|false|3|'
  run check
  [[ "$output" == *"redis restarted (1 -> 3)"* ]]
}

@test "ignored containers are left out" {
  export PI_LAB_HEALTH_IGNORE="trading-bot"
  export STUB_DOCKER_INSPECT='/trading-bot|exited|2|false|0|'
  run check
  [ "$status" -eq 0 ]
  [ "$(alerts_sent)" -eq 0 ]
}

@test "a host with no containers is fine" {
  export STUB_DOCKER_PS=""
  run check
  [ "$status" -eq 0 ]
}
