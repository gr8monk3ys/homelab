# pi-lab

Docker Compose homelab running on a single Raspberry Pi (8 GB, arm64,
Raspberry Pi OS). Everything lives in `docker-compose.yml` (plus
`docker-compose.mastodon.yml` for the Mastodon instance) with per-service
config/data directories in this repo.

This README describes what actually runs, not aspirations.

## Security notice — rotate previously committed credentials

Several credentials were committed to this repository in the past. They have
now been untracked (`.gitignore`d, files kept on disk), **but they remain in
git history until the history is scrubbed** (e.g. with `git filter-repo` — a
force-push decision that is deliberately left to the repo owner). Treat all of
the following as compromised and rotate them:

- **WireGuard server private key** (`wireguard/server/privatekey-server`,
  `wireguard/wg_confs/wg0.conf`, incl. peer preshared keys) — regenerate the
  server keypair and reissue peer configs.
- **Authelia** `jwt_secret`, `session.secret`, `storage.encryption_key`
  (`authelia/configuration.yml`) and the admin password hash
  (`authelia/users_database.yml`).
- **CrowdSec LAPI password** (`crowdsec/config/local_api_credentials.yaml`).
- **API keys** in `sonarr/config.xml`, `radarr/config.xml`,
  `prowlarr/config.xml`, `lidarr/config.xml`, `syncthing/config/config.xml`.
- Also previously tracked: Syncthing TLS/device keys (`syncthing/config/*.pem`
  — rotating changes the device ID), \*arr ASP.NET data-protection keys,
  `mealie/.secret`, `calibre-web/.key`, `calibre-web/client_secrets.json`,
  `dendrite/matrix_key.pem`.

Templates for the untracked Authelia files are provided as
`authelia/configuration.example.yml` and `authelia/users_database.example.yml`.

## Services

All defined in `docker-compose.yml` unless noted. Host ports in parentheses.

**Network / DNS**
- Pi-hole (53) — LAN DNS + ad blocking
- dnscrypt-proxy (5053) — encrypted upstream DNS
- Unbound (5335) — recursive resolver; present but **currently unused** (see
  DNS chain below)
- WireGuard (51820/udp) — VPN into the LAN
- Tor proxy (9050), Privoxy (8118, local build) — outbound proxies

**Reverse proxy / auth / security**
- Nginx Proxy Manager (80, 443, admin 81)
- Authelia SSO/2FA (9091)
- CrowdSec (LAPI 127.0.0.1:8181, metrics 127.0.0.1:6060) — parses host
  auth/syslog and NPM access logs; needs a bouncer to actually block, see
  `docs/crowdsec.md`

**Apps**
- Vaultwarden (8080, ws 3012) — passwords
- Nextcloud (8081) + nextcloud-db (Postgres 15) — files
- Paperless-ngx (8000) + paperless-db (Postgres 15) + paperless-redis — documents
- Actual Budget (5006), FreshRSS (7070), n8n (5678), Syncthing (8384,
  22000, 21027/udp)
- Homepage dashboard (3000)

**Media**
- Jellyfin (8096), qBittorrent (8090, 6881), Sonarr (8989), Radarr (7878),
  Lidarr (8686), Prowlarr (9696), Calibre-Web (8083)
- Readarr: not run (no arm64 build)

**Monitoring / ops**
- Prometheus (9090) + alert rules in `prometheus/alerts.yml`
- Grafana (3003), Uptime Kuma (3001), Scrutiny disk health (8082),
  Speedtest Tracker (8765), node-exporter + pihole-exporter (scraped
  internally, no published ports)
- ntfy push notifications (2586)
- Watchtower — **monitor-only**: notifies via ntfy about image updates but no
  longer auto-updates; updating means bumping the pinned tag and running
  `docker compose pull && docker compose up -d`

**Mastodon** (`docker-compose.mastodon.yml`): web/streaming/sidekiq +
Postgres 14 + Redis, published through a Cloudflare tunnel. See
`docs/playbooks/mastodon-on-raspberrypi.md`.

`legacy/docker-compose-additions.yml` is unmaintained history — do not deploy
it. The `searxng/`, `dendrite/`, `squid/` directories belong to services that
are not currently running.

## DNS chain

Clients → **Pi-hole** (53) → **dnscrypt-proxy** (5053, encrypted upstreams),
with `1.1.1.1` as Pi-hole's fallback upstream. **Unbound is running but not in
the chain** — nothing points at 5335; it is either a future hop or a removal
candidate. WireGuard clients are DNAT-forced to Pi-hole for DNS.

## Reverse proxy & TLS

NPM terminates HTTP(S) on 80/443 (admin UI on 81). TLS certificates come from
acme.sh with a DNS-01 wildcard for `lscaturchio.xyz` — note the two scripts
disagree and both exist: `setup-tls-certs.sh` issues via the **Epik** DNS API,
while `init.sh` installs acme.sh for **Cloudflare** (`dns_cf`). Pick whichever
matches where the domain's DNS actually lives; the other is stale.

## Quick start

```bash
git clone git@github.com:gr8monk3ys/pi-lab.git ~/homelab && cd ~/homelab
cp .env.example .env        # fill in every change-me
cp authelia/configuration.example.yml authelia/configuration.yml   # + secrets
cp authelia/users_database.example.yml authelia/users_database.yml # + hash
docker compose up -d
# optional automation (backups, snapshots, health timers):
./scripts/install_automation.sh
```

Or run `init.sh` for a guided bootstrap on a fresh Pi.

**Image pins:** every service is pinned to the exact version the tags resolved
to on 2026-08-25 (they matched the then-running `:latest` digests). Before a
`docker compose up -d` on a host that has drifted, compare with
`docker ps --format '{{.Names}}\t{{.Image}}'` and raise pins as needed —
never let a database-backed app (Grafana, Nextcloud, Paperless, n8n,
Vaultwarden, the \*arrs, Jellyfin) roll back to an older version than the one
that last touched its data.

## Backups

- `scripts/backup/encrypted_offsite_backup.sh` — **secrets only** (`~/.zeroclaw`
  + `.env`), GPG-encrypted, pushed to a backup branch. Daily via
  `pi-secrets-backup.timer`.
- `scripts/backup/mastodon_backup.sh` — Mastodon Postgres dump + media + env,
  daily via `mastodon-backup.timer`; encrypted offsite variant and monthly
  restore drills exist alongside it.
- `scripts/backup/appdata_backup.sh` — Nextcloud DB dump, Paperless DB dump,
  and an online-consistent Vaultwarden snapshot (sqlite backup + data dir),
  daily via `appdata-backup.timer`. **Gap that remains:** Nextcloud user files
  (`nextcloud/data`) and Paperless media (`paperless/media`) are not backed up
  by any script — they are large; decide deliberately how to cover them.
- `scripts/ops/capture_pi_state.sh` — machine-state snapshots into `snapshots/`.

Restore procedure: `docs/playbooks/restore-raspberrypi.md`.

## Monitoring

Prometheus scrapes itself, node-exporter (host CPU/mem/disk) and
pihole-exporter. Alert rules (instance down, disk >85%, memory >90%, sustained
load) live in `prometheus/alerts.yml`. Grafana is manually configured (no
provisioning). Uptime Kuma does black-box checks; Scrutiny watches SD-card
SMART data; ntfy carries alerts from the backup/automation scripts.

## Docs

- `docs/crowdsec.md` — CrowdSec wiring and how to add a bouncer
- `docs/automation.md` — timers and automation overview
- `docs/playbooks/` — Mastodon setup/moderation, Pi restore
- `SECURITY.md` — vulnerability reporting
