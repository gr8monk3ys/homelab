# pi-lab

A self-hosted homelab on one Raspberry Pi: DNS and ad-blocking, VPN, SSO,
passwords, files, documents, media, automation and monitoring. It runs as a
Docker Compose stack, with encrypted offsite backups, restore drills and push
alerts. Everything is operated through `make`.

**The host it runs on** (from `snapshots/`): Raspberry Pi 5, 8 GB RAM, 128 GB
microSD, Raspberry Pi OS (Debian 13 "trixie", arm64).

```
make help        # every operator command
make check       # the validation suite CI runs on every PR
```

## Quick start (fresh Pi)

```bash
curl -fsSL https://raw.githubusercontent.com/gr8monk3ys/pi-lab/main/init.sh | bash
```

`init.sh` installs the prerequisites (Docker included) and clones the repo to
`~/homelab`. It then creates `.env` and waits for you to fill in the
`change-me` values it lists (Mastodon's come later, from `make
mastodon-quickstart`, only if you run it). Finally it runs `make bootstrap`. That generates the backup
passphrase, hardens SSH/UFW/journald, starts the stack and installs the
automation jobs. For the manual follow-ups (TLS, proxy hosts, first logins),
see [docs/playbooks/first-boot.md](docs/playbooks/first-boot.md).

## Moving a Pi from the pi-lab repo to this one

A Pi set up from the old pi-lab repository keeps deploying from that checkout
until it is moved. Run this once on the Pi, as the user that owns the stack:

```bash
OLD=~/pi-lab                      # the old pi-lab checkout; check: ls "$OLD/docker-compose.yml"
NEW=~/src/homelab                 # where the homelab checkout goes
cd "$OLD" && make down            # stop the stack; data and volumes stay
git clone "$(git -C "$OLD" remote get-url origin | sed 's#/pi-lab\(\.git\)\{0,1\}$#/homelab#')" "$NEW"
rsync -a --ignore-existing --exclude .git --exclude k3s/ "$OLD"/ "$NEW"/pi/   # .env and runtime data
grep -q '^COMPOSE_PROJECT_NAME=' "$NEW/pi/.env" ||
  echo "COMPOSE_PROJECT_NAME=$(basename "$OLD")" >>"$NEW/pi/.env"           # keep the old volume names
cd "$NEW/pi" && make automation && make up && make status
make backup                       # first offsite copy and state snapshot in the new repo
```

The Pi's GitHub access must reach the homelab repo with write access (backups and
state snapshots push branches to it). If it uses a deploy key, add that key to
the homelab repo first. After the move, deploy with `make update` from
`$NEW/pi`; the old checkout can be deleted once `make status` looks right, and
the pi-lab repo archived. Earlier offsite copies stay readable in pi-lab.

## Deploying to an existing Pi

Deploy with `make update` rather than `git pull`. It stops the services whose
runtime files are leaving git, keeps their live copies, fast-forwards, and then
restarts the stack and refreshes the automation. A checkout that predates
`make update` bootstraps it once:

```bash
cd ~/homelab && git fetch origin && git show origin/main:scripts/ops/update.sh | bash
```

What that first Deploy of the Job-runner version does, and what is left to you:

- Commits the old State capture job left on the Pi's `main` are moved
  to a local `pi-snapshots-local-*` branch; any other local commit stops the
  Deploy with instructions. Never `git reset --hard` this checkout: it deletes
  the runtime files the Deploy keeps (n8n's `n8n/config` holds its encryption key).
- Local edits to `homepage/services.yaml` stop the Deploy: `git stash` them.
  The widget API keys now come from `.env` (`HOMEPAGE_*_KEY`, see `.env.example`).
- If `PI_LAB_BACKUP_PASSPHRASE` is still `change-me`, offsite backups are refused
  until you run `scripts/backup/bootstrap_backup_passphrase.sh` (and store the new
  passphrase). Copies made with `change-me` were effectively unencrypted; decrypt
  one if needed with `scripts/backup/decrypt_sensitive_backup.sh`.
- Point `PI_LAB_BACKUP_REMOTE` at a private repository.
- Unbound, Tor, Privoxy, Watchtower, Scrutiny and Authelia left the stack: none
  was in use by it (Authelia had no access rules and could not be upgraded
  without HTTPS), and Privoxy and Tor were open proxies on the LAN. The Deploy names
  any of their containers still present instead of deleting them. Check that
  nothing of yours still points at ports 9050/8118, then `docker rm -f` them.
- After the Deploy, `docker logs crowdsec --since 10m` should show no errors
  (CrowdSec moved to 1.8; its credentials only exist on the Pi, so the new
  version could not be fully started here).
- Pi-hole now takes its password from `PIHOLE_WEBPASSWORD` again (v6 ignored the
  old variable), so its admin login becomes that value.

## Services

Defined in `docker-compose.yml` (LAN port in parentheses). Hosts, domain,
timezone and ids come from `.env`, and [`homepage/`](homepage/) (port 3000) links them all.

| Area | Services |
| --- | --- |
| Network / DNS | Pi-hole (53, admin 8053), dnscrypt-proxy (5053), WireGuard (51820/udp) |
| Edge / security | Nginx Proxy Manager (80, 443, admin 81), CrowdSec (LAPI 127.0.0.1:8181) |
| Productivity | Vaultwarden (8080), Nextcloud (8081) + Postgres, Paperless-ngx (8000) + Postgres + Redis, Actual Budget (5006), FreshRSS (7070), n8n (5678), Syncthing (8384) |
| Media | Jellyfin (8096), Sonarr (8989), Radarr (7878), Lidarr (8686), Prowlarr (9696), qBittorrent (8090), Calibre-Web (8083) |
| Monitoring | Prometheus (9090) + Alertmanager (127.0.0.1:9093), Grafana (3003), node/pihole exporters, Uptime Kuma (3001), Speedtest Tracker (8765), ntfy (2586) |
| Optional | Mastodon (`docker-compose.mastodon.yml`, published through a Cloudflare tunnel): [playbook](docs/playbooks/mastodon-on-raspberrypi.md) |

All services share one policy through the `x-service` anchor in the compose
file: restart unless stopped, `no-new-privileges`, a memory limit, and
json-file logs rotated at 3 × 10 MB so logs cannot fill the SD card. Every
image is pinned (`make check` enforces it), and Dependabot proposes tag bumps
weekly. To update, raise a tag, run `make check`, then run `make update` on
the Pi. Never roll a database-backed app back to an older
version than the one that last touched its data.

**Held-back upgrades** (each needs a decision or a migration, not just a tag):

| Service | Pinned | Newer | Why it waits |
| --- | --- | --- | --- |
| Uptime Kuma | 1.23.17 | 2.x | 2.x migrates its database one way. Take an `appdata` backup, then bump. |
| Nextcloud | 34.0.x | 35.x | A new major: wait for 35.0.2+ and for your apps to support it. Majors go one at a time. |
| Mastodon Postgres | 14 (existing installs) | 17 | Postgres 14 support ends 2026-11. Run `make mastodon-postgres-upgrade` on the Pi: it dumps, restores into 17, checks row counts and rolls back on failure. New installs start on 17. |
| Postgres 15, Redis 7.4 | | 18, 8.x | Same: dump and restore for Postgres; Redis 8 changes the licence and modules. |

**Profiles (a slimmer Pi):** two parts of the main stack are optional compose
profiles, both on by default: `media` (the Media row) and `docs` (Nextcloud and
Paperless with their databases). Together they hold about 6.5 GB of the stack's
memory limits. To run them somewhere else, set `COMPOSE_PROFILES` in `.env` to
the ones this Pi keeps (`COMPOSE_PROFILES=docs`, or empty for neither) and run
`make up`: the Services of a profile that is off are stopped, and their
containers and data stay on disk. With `docs` off, the `appdata` backup and its
restore drill leave the Nextcloud and Paperless dumps out. Homepage still lists
the stopped apps. Use `make up`/`make status` rather than bare `docker compose`,
which treats a missing `COMPOSE_PROFILES` line as "no profiles".

**Media storage:** Jellyfin, Calibre-Web, qBittorrent and the \*arr apps
read and write under `MEDIA_ROOT` (default `./media`, on the SD card).
Torrenting wears SD cards out, so point it at a USB disk once you have one:
mount the disk (e.g. `/mnt/media`, with `nofail` in `/etc/fstab`), copy
`./media` across, set `MEDIA_ROOT=/mnt/media` in `.env`, and run `make up`. The
disk alerts cover the new filesystem automatically.

**DNS chain:** clients → Pi-hole → dnscrypt-proxy (encrypted upstreams), with
`1.1.1.1` as Pi-hole's fallback. WireGuard clients are forced to Pi-hole.

## Operations

| What | How |
| --- | --- |
| Stack | `make up` / `down` / `status` / `logs S=…` run compose over the main stack, plus Mastodon once `MASTODON_LOCAL_DOMAIN` is set |
| Automation | Systemd `--user` timers, one per Job in [`scripts/systemd/jobs.conf`](scripts/systemd/jobs.conf), all run by `scripts/run_job.sh`. A failed job raises one ntfy alert. See [docs/automation.md](docs/automation.md). |
| Alerts | Everything lands on the ntfy topic `pi-lab-alerts`: failed jobs, health monitors, and Prometheus rules via Alertmanager (instance down, disk, memory, swap, SoC temperature). |
| Backups | Three Backup sets (secrets, appdata, mastodon) are encrypted and published offsite daily, with restore drills every month. `make backup` and `make restore-drill SET=appdata`. See [ADR-0001](docs/adr/0001-offsite-backups-on-an-encrypted-git-branch.md). |
| Restore | [docs/playbooks/restore-raspberrypi.md](docs/playbooks/restore-raspberrypi.md) |
| TLS | `make tls ACME_DNS_PROVIDER=dns_cf`: a wildcard cert via acme.sh DNS-01, with renewals installed straight into NPM |
| State capture | Daily redacted record of the host, committed to the `pi-snapshots` branch (the old ones stay in `snapshots/`) |

**Not backed up, by design:** Nextcloud user files (`nextcloud/data`),
Paperless documents (`paperless/media`) and media libraries. They are too
large for the git-branch offsite store; cover them with Syncthing or a USB
disk.

## Security notice: rotate previously committed credentials

Several credentials were committed to this repository in the past. They are
untracked now, but **they remain in git history until the history is
scrubbed** (e.g. `git filter-repo`, a force-push decision left to the owner).
Treat all of the following as compromised and rotate them:

- **WireGuard** server private key and peer preshared keys (regenerate, reissue peers).
- **Authelia** secrets (the service is retired: delete `authelia/` on the Pi once you no longer want its data).
- **CrowdSec** LAPI password.
- **\*arr / Jellyfin API keys**: in `sonarr|radarr|prowlarr|lidarr/config.xml`, `syncthing/config/config.xml`, and the Homepage widget keys that sat in `homepage/services.yaml` (now `HOMEPAGE_*_KEY` in `.env`).
- **n8n `encryptionKey`** (`n8n/config`): rotating it means re-entering n8n credentials.
- Also previously tracked: Syncthing TLS/device keys, \*arr data-protection keys, `mealie/.secret`, `calibre-web/.key`, `calibre-web/client_secrets.json`, `dendrite/matrix_key.pem`, and Vaultwarden's SQLite WAL (vault items are end-to-end encrypted).

## Repository layout

```
docker-compose.yml            main stack          docker-compose.mastodon.yml  optional Mastodon
.env.example                  every setting       Makefile                     operator interface
scripts/lib/                  Ops library (common.sh), Local backup (local_backup.sh), Offsite (offsite.sh)
scripts/{backup,monitor,apps,ops,host}/   jobs and tools     scripts/systemd/  job table, timers, templates
prometheus/                   rules, rule tests, Alertmanager    homepage/  dashboard
tests/                        bats + config consistency tests    docs/      playbooks, ADRs
GLOSSARY.md                    domain glossary     .claude/skills/  vendored agent skills
```

The K3s homelab is the rest of this repository (see [../README.md](../README.md)); this folder is the Docker Compose stack for the Pi.

## Docs

- [docs/automation.md](docs/automation.md): jobs, schedules, alerting, memory budget
- [docs/crowdsec.md](docs/crowdsec.md): CrowdSec wiring and adding a bouncer
- [docs/playbooks/](docs/playbooks/): first boot, restore, Mastodon setup and moderation
- [docs/adr/](docs/adr/): architecture decisions
- [SECURITY.md](SECURITY.md): vulnerability reporting
