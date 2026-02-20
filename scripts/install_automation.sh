#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
UNIT_SRC_DIR="$REPO_DIR/scripts/systemd"
UNIT_DST_DIR="$HOME/.config/systemd/user"

mkdir -p "$UNIT_DST_DIR"

render_unit() {
  local src="$1"
  local dst="$2"
  sed "s|__REPO_DIR__|$REPO_DIR|g" "$src" > "$dst"
}

render_unit "$UNIT_SRC_DIR/pi-state-snapshot.service" "$UNIT_DST_DIR/pi-state-snapshot.service"
cp "$UNIT_SRC_DIR/pi-state-snapshot.timer" "$UNIT_DST_DIR/"
render_unit "$UNIT_SRC_DIR/zeroclaw-health.service" "$UNIT_DST_DIR/zeroclaw-health.service"
cp "$UNIT_SRC_DIR/zeroclaw-health.timer" "$UNIT_DST_DIR/"
render_unit "$UNIT_SRC_DIR/pi-secrets-backup.service" "$UNIT_DST_DIR/pi-secrets-backup.service"
cp "$UNIT_SRC_DIR/pi-secrets-backup.timer" "$UNIT_DST_DIR/"
render_unit "$UNIT_SRC_DIR/pi-restore-drill.service" "$UNIT_DST_DIR/pi-restore-drill.service"
cp "$UNIT_SRC_DIR/pi-restore-drill.timer" "$UNIT_DST_DIR/"

systemctl --user daemon-reload
systemctl --user enable --now pi-state-snapshot.timer
systemctl --user enable --now zeroclaw-health.timer
systemctl --user enable --now pi-secrets-backup.timer
systemctl --user enable --now pi-restore-drill.timer
systemctl --user start zeroclaw-health.service || true
systemctl --user start pi-secrets-backup.service || true

echo "Installed timers:"
systemctl --user list-timers --all | grep -E 'pi-state-snapshot|zeroclaw-health|pi-secrets-backup|pi-restore-drill' || true
