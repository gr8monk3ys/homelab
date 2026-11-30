# shellcheck shell=bash
# Shared bats setup: an isolated HOME/state dir, a stub bin dir first on PATH,
# and a scratch REPO_DIR so tests never touch the real checkout's .env.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

pilab_test_setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_STATE_HOME="$HOME/.local/state"
  export PILAB_STATE_DIR="$XDG_STATE_HOME/pi-lab"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  export STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$HOME" "$STUB_BIN"
  cp "$REPO_ROOT"/tests/stubs/* "$STUB_BIN"/
  export PATH="$STUB_BIN:$PATH"
  export REPO_DIR="$BATS_TEST_TMPDIR/repo"
  export ENV_FILE="$REPO_DIR/.env"
  mkdir -p "$REPO_DIR"
  : >"$STUB_LOG"
  unset _PILAB_COMMON_LOADED PI_LAB_ALERT_URL ALERT_URL NTFY_ALERT_URL ALERT_REPEAT_SECONDS PI_LAB_ALERT_REPEAT_SECONDS COMPOSE_PROFILES
}

# Number of alerts the curl stub received.
alerts_sent() { grep -c '^curl ' "$STUB_LOG" || true; }

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

# Assert a command fails. (A bare `! cmd` in bats never fails a test unless it
# is the test's last line.)
refute() {
  if "$@"; then
    echo "expected failure: $*" >&2
    return 1
  fi
}

# Assert <needle> is absent from the lines of <file> that match <filter>.
refute_line_with() { # <file> <filter> <needle>
  if grep -F -- "$2" "$1" | grep -qF -- "$3"; then
    echo "found '$3' in lines matching '$2'" >&2
    return 1
  fi
}
