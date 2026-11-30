#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
SNAP_ROOT="${SNAP_ROOT:-$REPO_DIR/snapshots/raspberrypi}"
TIMESTAMP="${TIMESTAMP:-$(date -u +%Y-%m-%dT%H-%M-%SZ)}"
SNAP_DIR="$SNAP_ROOT/$TIMESTAMP"
HOSTNAME_STR="$(hostname)"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--timestamp RFC3339-safe] [--repo-dir PATH] [--snapshot-root PATH]

Captures a sanitized Raspberry Pi state snapshot into:
  snapshots/raspberrypi/<timestamp>/
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --timestamp)
      TIMESTAMP="$2"
      SNAP_DIR="$SNAP_ROOT/$TIMESTAMP"
      shift 2
      ;;
    --repo-dir)
      REPO_DIR="$2"
      SNAP_ROOT="$REPO_DIR/snapshots/raspberrypi"
      SNAP_DIR="$SNAP_ROOT/$TIMESTAMP"
      shift 2
      ;;
    --snapshot-root)
      SNAP_ROOT="$2"
      SNAP_DIR="$SNAP_ROOT/$TIMESTAMP"
      shift 2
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

# Scrub secrets from captured command output before it touches the repo.
# Journal lines from zeroclaw have logged the full Telegram bot API URL
# (https://api.telegram.org/bot<id>:<token>/...) on transport errors, and a
# live token was committed that way in 2026-02. Covers Telegram bot tokens,
# Bearer headers, and generic token=/api_key=/secret= style values.
redact_secrets() {
  sed -E \
    -e 's#bot[0-9]+:[A-Za-z0-9_-]{20,}#bot<REDACTED>#g' \
    -e 's#(Bearer[[:space:]]+)[A-Za-z0-9._~+/=-]+#\1<REDACTED>#g' \
    -e 's#((token|api[_-]?key|secret|password)[[:space:]]*[=:][[:space:]]*"?)[^"[:space:]&]+#\1<REDACTED>#Ig'
}

mkdir -p "$SNAP_DIR"

echo "$HOSTNAME_STR" > "$SNAP_DIR/hostname.txt"
date -Is > "$SNAP_DIR/captured_at.txt"
uname -a > "$SNAP_DIR/uname.txt"
cat /etc/os-release > "$SNAP_DIR/os-release.txt"
{
  uptime -p
  echo
  free -h
  echo
  media="${MEDIA_ROOT:-./media}"
  [[ "$media" == /* ]] || media="$REPO_DIR/${media#./}"
  { df -h / "$media" 2>/dev/null || df -h /; } | awk '!seen[$0]++'
} > "$SNAP_DIR/resources.txt"
{ ip -brief addr 2>/dev/null || echo "ip unavailable"; } > "$SNAP_DIR/network-interfaces.txt"

if command -v docker >/dev/null 2>&1; then
  docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' > "$SNAP_DIR/docker-ps.txt" || true
  # Real memory per container (every container, managed here or not): the
  # compose mem_limits are ceilings, this is what the 8 GB actually goes to.
  docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.CPUPerc}}' \
    > "$SNAP_DIR/docker-stats.txt" 2>/dev/null || true
else
  echo "docker not installed" > "$SNAP_DIR/docker-ps.txt"
fi

if command -v zeroclaw >/dev/null 2>&1; then
  zeroclaw doctor 2>&1 | redact_secrets > "$SNAP_DIR/zeroclaw-doctor.txt" || true
  zeroclaw channel doctor 2>&1 | redact_secrets > "$SNAP_DIR/zeroclaw-channel-doctor.txt" || true
  zeroclaw channel list 2>&1 | redact_secrets > "$SNAP_DIR/zeroclaw-channel-list.txt" || true
else
  echo "zeroclaw not installed" > "$SNAP_DIR/zeroclaw-doctor.txt"
  echo "zeroclaw not installed" > "$SNAP_DIR/zeroclaw-channel-doctor.txt"
  echo "zeroclaw not installed" > "$SNAP_DIR/zeroclaw-channel-list.txt"
fi

if systemctl --user list-unit-files >/dev/null 2>&1; then
  {
    systemctl --user is-enabled zeroclaw.service || true
    systemctl --user is-active zeroclaw.service || true
    systemctl --user status zeroclaw.service --no-pager -n 80 || true
  } 2>&1 | redact_secrets > "$SNAP_DIR/zeroclaw-service-status.txt"
else
  echo "systemd user session not available" > "$SNAP_DIR/zeroclaw-service-status.txt"
fi

if [[ -f "$HOME/.zeroclaw/config.toml" ]]; then
  sed -E 's/(^api_key[[:space:]]*=[[:space:]]*").*(")/\1REDACTED\2/' "$HOME/.zeroclaw/config.toml" \
    | sed -E 's/(^bot_token[[:space:]]*=[[:space:]]*").*(")/\1REDACTED\2/' \
    | redact_secrets > "$SNAP_DIR/zeroclaw-config.redacted.toml"
else
  echo "\$HOME/.zeroclaw/config.toml not found" > "$SNAP_DIR/zeroclaw-config.redacted.toml"
fi

{
  ls -1 /etc/apt/sources.list.d 2>/dev/null || true
  echo
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [[ -f "$f" ]] || continue
    echo "===== $f ====="
    sed -n '1,200p' "$f"
    echo
  done
} > "$SNAP_DIR/apt-sources.txt"

cat > "$SNAP_DIR/README.md" <<README
# Raspberry Pi State Snapshot

- Host: $HOSTNAME_STR
- Captured at: $(cat "$SNAP_DIR/captured_at.txt")
- Snapshot path: $SNAP_DIR

## Redaction

- OpenRouter/API key values are replaced with REDACTED
- Telegram bot token values are replaced with REDACTED
- Service/journal output is scrubbed of bot tokens, Bearer headers and token=/api_key= values
README

ln -sfn "$TIMESTAMP" "$SNAP_ROOT/latest"

echo "$SNAP_DIR"
