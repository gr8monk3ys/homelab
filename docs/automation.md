# Automation

Every recurring task on the Pi is a **Job**: a row in
[`scripts/systemd/jobs.conf`](../scripts/systemd/jobs.conf) plus a
`<job>.timer` holding its schedule. Every job runs through the same template
unit, `pi-lab-job@<job>.service`, which calls
[`scripts/run_job.sh`](../scripts/run_job.sh). The runner loads `.env`, takes
the job's lock and runs its script. If the script exits non-zero, the unit
fails and `pi-lab-job-failed@<job>.service` sends **one** ntfy Alert. It repeats
at most hourly while the job keeps failing, and re-arms after the next success.

```bash
make automation                 # install/refresh timers (idempotent)
make status                     # containers + timers
systemctl --user start pi-lab-job@appdata-backup   # run one job now
journalctl --user -u pi-lab-job@appdata-backup -n 50
```

## Jobs

| Job | Group | Schedule | What it does |
| --- | --- | --- | --- |
| `pi-state-snapshot` | core | daily 02:30 | Redacted host-state capture committed to the `pi-snapshots` branch (pushed unless `PI_LAB_SNAPSHOT_AUTO_PUSH=false`) |
| `pi-secrets-backup` | core | daily 03:15 | Offsite copy of the **secrets** set: `.env`, WireGuard, CrowdSec credentials, `n8n/config`, Nextcloud `config.php`, Syncthing identity, \*arr `config.xml`, `~/.zeroclaw` |
| `appdata-backup` | core | daily 04:10 | Local Nextcloud + Paperless DB dumps (validated with `pg_restore -l` in their own containers), online copies of Vaultwarden, NPM, Grafana and Uptime Kuma sqlite databases |
| `appdata-offsite-backup` | core | daily 04:50 | Offsite copy of the newest complete appdata backup |
| `pi-restore-drill` / `appdata-restore-drill` | core | monthly | Fetch, decrypt and validate the latest offsite copy |
| `container-health` | core | every 5 min | Every container on the host, this repo's or not: crash loops, crashes, OOM kills, failing healthchecks, restarts (`PI_LAB_HEALTH_IGNORE` to skip one) |
| `mastodon-backup` → `mastodon-offsite-backup` | mastodon | daily 03:40 / 04:20 | Local dump + media, then offsite copy |
| `mastodon-restore-drill` | mastodon | monthly | As above, for Mastodon |
| `mastodon-health` | mastodon | every 3 min | Endpoints, container health, backup freshness |
| `mastodon-approval-alert` | mastodon | every 5 min | New sign-ups waiting for approval |
| `mastodon-onboarding-welcome` | mastodon | every 5 min | Welcome DM for new users |
| `mastodon-weekly-drafts` / `mastodon-weekly-loop` | mastodon | Mondays | Draft pack; KPIs + moderation + backup ops loop |
| `mastodon-media-cleanup` | mastodon | Sundays | Prunes cached remote media (`MASTODON_MEDIA_RETENTION_DAYS`) |
| `zeroclaw-health` | zeroclaw | every 5 min | ZeroClaw service and doctors |

`make automation` enables the `core` group always. It enables `mastodon` when
`MASTODON_LOCAL_DOMAIN` is a real domain, and `zeroclaw` when the `zeroclaw`
CLI exists. Override with `PI_LAB_JOB_GROUPS="core mastodon"`. It also turns on
systemd lingering, so timers keep running while you are logged out.

**Adding a job:** add a row to `jobs.conf` and a `<job>.timer` whose
`Unit=pi-lab-job@<job>.service`, then run `make automation`. The test suite
checks that the table and timers agree.

## Alerts

Every Alert goes to the ntfy topic in `PI_LAB_ALERT_URL` (default
`http://127.0.0.1:2586/pi-lab-alerts`):

- **Job failures:** from the template unit, as above.
- **Health monitors** (`container-health`, `mastodon-health`, `zeroclaw-health`): these jobs de-duplicate their own alerts, and a
  recovery clears them. An unchanged problem repeats every
  `PI_LAB_ALERT_REPEAT_SECONDS` (default 3600) for `container-health` and `zeroclaw-health`, and every
  `MASTODON_ALERT_REPEAT_SECONDS` (1800) for `mastodon-health`. The approval
  alert fires on each new pending account, then every
  `MASTODON_APPROVAL_ALERT_REPEAT_SECONDS` (900) while the queue grows. A monitor
  that *found* a problem still exits 0, because the job itself worked.
- **Prometheus rules** ([`prometheus/alerts.yml`](../prometheus/alerts.yml)):
  Alertmanager forwards these through ntfy's `alertmanager` template. The rules
  are instance down, any disk (root or a USB `MEDIA_ROOT`) > 85% or predicted full within 24 h, memory > 90%,
  swap < 5% free, sustained load, and SoC temperature > 80 °C. Each rule has a
  unit test in [`alerts.test.yml`](../prometheus/alerts.test.yml).

Script building blocks live in [`scripts/lib/common.sh`](../scripts/lib/common.sh):
`notify`, `alert_once`, `with_lock`, `env_get`/`env_set`, `compose_mastodon`,
`mastodon_rails` and others. The interface is documented at the top of that
file and tested in `tests/common.bats`.

## Backups

**Local backups** (`appdata`, `mastodon`) go through
[`scripts/lib/local_backup.sh`](../scripts/lib/local_backup.sh). Each lands in a
timestamped directory with a manifest and SHA256SUMS, and becomes `LATEST` only
once complete. Offsite pushes and monitors read `LATEST`, so they never see a
half-written backup.

The offsite module ([`scripts/lib/offsite.sh`](../scripts/lib/offsite.sh)) is
the only code that encrypts, publishes, rotates and fetches offsite copies:

- Each copy is AES-256 GPG with `PI_LAB_BACKUP_PASSPHRASE`, split into chunks
  under 100 MB, and checksummed.
- It is published to branch `PI_LAB_BACKUP_BRANCH` of `PI_LAB_BACKUP_REMOTE`
  (default: this repo's origin, but **use a private repo**).
- The branch is squashed to one commit per publish, so rotated copies really
  leave the remote.
- Retention is `*_KEEP_DAYS`, judged by the date in each file name.

Why git is the transport is recorded in
[ADR-0001](adr/0001-offsite-backups-on-an-encrypted-git-branch.md).

```bash
make backup                          # secrets + appdata now
make restore-drill SET=mastodon      # verify the latest copy end to end
scripts/backup/restore_drill.sh appdata --extract-to /tmp/restore   # real restore
```

`scripts/backup/bootstrap_backup_passphrase.sh` (run by `make env`) generates
the passphrase when it is missing or still a placeholder. Store it in your
password manager. The module refuses to encrypt with a placeholder.

## Memory budget

The Pi has 8 GB. State captures from 2026-02 show about 5.6 GB used and swap 100%
full, so memory is the constraint to watch (`SwapExhausted` alerts on it).
The compose `mem_limit`s add up to more than physical RAM on purpose: they are
ceilings that stop one runaway container from taking the host, not
reservations. The largest ceilings are:

| Service | Limit | Note |
| --- | --- | --- |
| mastodon-web / sidekiq / db | 1.5 GB / 1 GB / 1 GB | Mastodon is the heaviest optional piece |
| paperless, jellyfin | 1 GB each | OCR and transcoding spikes |
| nextcloud | 768 MB | |

**Not in this repo, but on the Pi:** github-follower (three workers plus its
Redis and cloudflared) and trading-bot (two containers) come from their own
repositories. Their memory counts against the same 8 GB. They get no
`mem_limit` from here, but `container-health` alerts when they crash or
restart. Each daily State capture records `docker-stats.txt`: real memory per
container, for all of them. Read that before deciding what to cut.

**Syncthing and Nextcloud** both stay, for different jobs. Syncthing keeps
folders mirrored between devices (no server-side copy needed, tiny footprint).
Nextcloud is for things you open from a browser or share by link, plus
calendars and contacts. If `docker-stats.txt` shows you never use one of them,
stop it (`docker compose stop <service>`, then `PI_LAB_HEALTH_IGNORE`) before
retiring it.

If `SwapExhausted` or `MemoryPressureHigh` fires, first stop what you don't
use (`docker compose stop <service>`). Then lower `MASTODON_WEB_CONCURRENCY` / `MASTODON_SIDEKIQ_CONCURRENCY`.
`docker stats --no-stream` shows who is using what.

## From a laptop

`make remote-status`, `remote-backup`, `remote-restore-drill`,
`remote-state-capture`, `remote-timers`, `remote-tunnel`, `remote-zeroclaw-logs` and
`remote-zeroclaw-health` drive the Pi over `ssh $(PI_HOST)` (default alias
`pi`). Suggested `~/.ssh/config`:

```sshconfig
Host pi
  HostName 172.16.0.20
  Port 2222
  IdentityFile ~/.ssh/id_ed25519
Host pi-gw
  HostName 172.16.0.20
  Port 2222
  LocalForward 13011 127.0.0.1:3011   # ZeroClaw gateway
  LocalForward 12586 127.0.0.1:2586   # ntfy
```
