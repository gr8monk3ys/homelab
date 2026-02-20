# Pi-Lab Automation

This repository now includes automation for two recurring operations:

- Daily Raspberry Pi state snapshots committed to `snapshots/raspberrypi/`
- ZeroClaw health monitoring with alerting (service restarts, doctor failures, Telegram health)

## Scripts

- `scripts/ops/capture_pi_state.sh`
- `scripts/ops/capture_and_commit_snapshot.sh`
- `scripts/monitor/zeroclaw_health_check.sh`
- `scripts/install_automation.sh`

## Systemd User Units

- `scripts/systemd/pi-state-snapshot.service`
- `scripts/systemd/pi-state-snapshot.timer`
- `scripts/systemd/zeroclaw-health.service`
- `scripts/systemd/zeroclaw-health.timer`

## Install On Raspberry Pi

Run from the pi-lab checkout on the Pi (`~/homelab`):

```bash
cd ~/homelab
./scripts/install_automation.sh
```

## Schedules

- Snapshot timer: daily at `02:30` local time (`RandomizedDelaySec=10m`)
- Health timer: every `5 minutes`

## Alert Delivery

Health alerts are sent to NTFY by default:

- `http://127.0.0.1:2586/pi-lab-alerts`

Override via `.env`:

```dotenv
PI_LAB_ALERT_URL=http://127.0.0.1:2586/pi-lab-alerts
PI_LAB_ALERT_REPEAT_SECONDS=3600
```

## Snapshot Push Behavior

Snapshot automation can auto-push commits to `origin/main`.

Default behavior in timer service is push enabled (`--push`).
You can also set:

```dotenv
PI_LAB_SNAPSHOT_AUTO_PUSH=true
```

## Manual Commands

```bash
# Capture snapshot only
./scripts/ops/capture_pi_state.sh

# Capture + commit + push
./scripts/ops/capture_and_commit_snapshot.sh --push

# Health check (returns non-zero on failure)
./scripts/monitor/zeroclaw_health_check.sh
```
