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

render_unit "$UNIT_SRC_DIR/mastodon-onboarding-welcome.service" "$UNIT_DST_DIR/mastodon-onboarding-welcome.service"
cp "$UNIT_SRC_DIR/mastodon-onboarding-welcome.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-backup.service" "$UNIT_DST_DIR/mastodon-backup.service"
cp "$UNIT_SRC_DIR/mastodon-backup.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/appdata-backup.service" "$UNIT_DST_DIR/appdata-backup.service"
cp "$UNIT_SRC_DIR/appdata-backup.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-health.service" "$UNIT_DST_DIR/mastodon-health.service"
cp "$UNIT_SRC_DIR/mastodon-health.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-approval-alert.service" "$UNIT_DST_DIR/mastodon-approval-alert.service"
cp "$UNIT_SRC_DIR/mastodon-approval-alert.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-offsite-backup.service" "$UNIT_DST_DIR/mastodon-offsite-backup.service"
cp "$UNIT_SRC_DIR/mastodon-offsite-backup.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-restore-drill.service" "$UNIT_DST_DIR/mastodon-restore-drill.service"
cp "$UNIT_SRC_DIR/mastodon-restore-drill.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-weekly-report.service" "$UNIT_DST_DIR/mastodon-weekly-report.service"
cp "$UNIT_SRC_DIR/mastodon-weekly-report.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-weekly-drafts.service" "$UNIT_DST_DIR/mastodon-weekly-drafts.service"
cp "$UNIT_SRC_DIR/mastodon-weekly-drafts.timer" "$UNIT_DST_DIR/"

render_unit "$UNIT_SRC_DIR/mastodon-weekly-loop.service" "$UNIT_DST_DIR/mastodon-weekly-loop.service"
cp "$UNIT_SRC_DIR/mastodon-weekly-loop.timer" "$UNIT_DST_DIR/"

systemctl --user daemon-reload

systemctl --user enable --now pi-state-snapshot.timer
systemctl --user enable --now zeroclaw-health.timer
systemctl --user enable --now pi-secrets-backup.timer
systemctl --user enable --now pi-restore-drill.timer
systemctl --user enable --now mastodon-onboarding-welcome.timer
systemctl --user enable --now mastodon-backup.timer
systemctl --user enable --now appdata-backup.timer
systemctl --user enable --now mastodon-health.timer
systemctl --user enable --now mastodon-approval-alert.timer
systemctl --user enable --now mastodon-offsite-backup.timer
systemctl --user enable --now mastodon-restore-drill.timer
systemctl --user enable --now mastodon-weekly-report.timer
systemctl --user enable --now mastodon-weekly-drafts.timer
systemctl --user enable --now mastodon-weekly-loop.timer

systemctl --user start zeroclaw-health.service || true
systemctl --user start pi-secrets-backup.service || true
systemctl --user start mastodon-health.service || true
systemctl --user start mastodon-approval-alert.service || true

echo "Installed timers:"
systemctl --user list-timers --all | grep -E 'pi-state-snapshot|zeroclaw-health|pi-secrets-backup|pi-restore-drill|mastodon-onboarding-welcome|mastodon-backup|appdata-backup|mastodon-health|mastodon-approval-alert|mastodon-offsite-backup|mastodon-restore-drill|mastodon-weekly-report|mastodon-weekly-drafts|mastodon-weekly-loop' || true
