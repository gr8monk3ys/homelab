# Pi-Lab Automation

This repository now includes automation for recurring operations:

- Daily Raspberry Pi state snapshots committed to `snapshots/raspberrypi/`
- ZeroClaw health monitoring with alerting (service restarts, doctor failures, Telegram health)
- Encrypted secret backups (`~/.zeroclaw` + `~/homelab/.env`) pushed off-device to branch `secure-backups`
- Monthly restore drill verification (decrypt + extract + integrity checks) with failure alerting

## Scripts

- `scripts/ops/capture_pi_state.sh`
- `scripts/ops/capture_and_commit_snapshot.sh`
- `scripts/ops/open_pi_gateway_tunnel.sh`
- `scripts/ops/pi_restore_drill.sh`
- `scripts/ops/pi_zeroclaw_logs.sh`
- `scripts/backup/bootstrap_backup_passphrase.sh`
- `scripts/backup/restore_drill_local.sh`
- `scripts/backup/encrypted_offsite_backup.sh`
- `scripts/backup/decrypt_sensitive_backup.sh`
- `scripts/monitor/pi_restore_drill_check.sh`
- `scripts/monitor/zeroclaw_health_check.sh`
- `scripts/install_automation.sh`

## Systemd User Units

- `scripts/systemd/pi-state-snapshot.service`
- `scripts/systemd/pi-state-snapshot.timer`
- `scripts/systemd/zeroclaw-health.service`
- `scripts/systemd/zeroclaw-health.timer`
- `scripts/systemd/pi-secrets-backup.service`
- `scripts/systemd/pi-secrets-backup.timer`
- `scripts/systemd/pi-restore-drill.service`
- `scripts/systemd/pi-restore-drill.timer`

## Install On Raspberry Pi

Run from the pi-lab checkout on the Pi (`~/homelab`):

```bash
cd ~/homelab
# one-time: generate backup passphrase in .env if missing
./scripts/backup/bootstrap_backup_passphrase.sh

# install/enable all timers
./scripts/install_automation.sh
```

## Schedules

- Snapshot timer: daily at `02:30` local time (`RandomizedDelaySec=10m`)
- Health timer: every `5 minutes`
- Secret backup timer: daily at `03:15` local time (`RandomizedDelaySec=15m`)
- Restore drill timer: monthly on day 1 at `04:45` local time (`RandomizedDelaySec=30m`)

## Alert Delivery

Health alerts are sent to NTFY by default:

- `http://127.0.0.1:2586/pi-lab-alerts`

Override via `.env`:

```dotenv
PI_LAB_ALERT_URL=http://127.0.0.1:2586/pi-lab-alerts
PI_LAB_ALERT_REPEAT_SECONDS=3600
PI_LAB_RESTORE_DRILL_NOTIFY_SUCCESS=false
```

## Snapshot Push Behavior

Snapshot automation can auto-push commits to `origin/main`.

Default behavior in timer service is push enabled (`--push`).
You can also set:

```dotenv
PI_LAB_SNAPSHOT_AUTO_PUSH=true
```

## Encrypted Offsite Secret Backups

Backup scope:

- `~/.zeroclaw` (runtime config/state)
- `~/homelab/.env` (infrastructure secrets)

Encryption:

- Symmetric GPG AES256 with `PI_LAB_BACKUP_PASSPHRASE`
- Off-device destination: `origin` branch `secure-backups`
- Path format: `secure-backups/<hostname>/...`

Required `.env` values:

```dotenv
PI_LAB_BACKUP_PASSPHRASE=change-me
PI_LAB_BACKUP_BRANCH=secure-backups
PI_LAB_BACKUP_KEEP_DAYS=30
```

## Manual Commands

```bash
# Capture snapshot only
./scripts/ops/capture_pi_state.sh

# Capture + commit + push
./scripts/ops/capture_and_commit_snapshot.sh --push

# Health check (returns non-zero on failure)
./scripts/monitor/zeroclaw_health_check.sh

# Open local tunnel to Pi gateway + ntfy
./scripts/ops/open_pi_gateway_tunnel.sh

# Tail zeroclaw daemon logs from laptop
./scripts/ops/pi_zeroclaw_logs.sh

# Run encrypted secret backup now
./scripts/backup/encrypted_offsite_backup.sh

# Run restore drill against latest encrypted backup (Pi-side decrypt/extract)
./scripts/ops/pi_restore_drill.sh

# Monthly restore drill check script (called by systemd service)
./scripts/monitor/pi_restore_drill_check.sh

# Decrypt an offsite backup (example)
./scripts/backup/decrypt_sensitive_backup.sh \
  secure-backups/raspberrypi/pi-sensitive-<timestamp>.tar.gz.gpg \
  --extract /tmp/pi-restore
```

## Make Targets (from laptop)

```bash
cd ~/code/pi-lab
make ops-tunnel
make ops-logs
make ops-health
make ops-snapshot
make ops-backup
make ops-restore-drill
make ops-timers
```

## Local SSH Aliases

Recommended local aliases in `~/.ssh/config`:

- `pi`: standard shell access to `172.16.0.20:2222`
- `pi-gw`: same host plus local forwards
  - `127.0.0.1:13011 -> Pi 127.0.0.1:3011` (ZeroClaw gateway)
  - `127.0.0.1:12586 -> Pi 127.0.0.1:2586` (ntfy)
