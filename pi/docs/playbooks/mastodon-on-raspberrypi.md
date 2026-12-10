# Mastodon on Raspberry Pi (pi-lab)

This playbook adds a production-style Mastodon stack to this repo using:

- `docker-compose.mastodon.yml` (overlay)
- Existing `homelab` Docker network
- Cloudflare Tunnel (recommended ingress)

The stack services are:

- `mastodon-db` (PostgreSQL: 17 for new installs, `MASTODON_POSTGRES_TAG`)
- `mastodon-redis` (Redis 7)
- `mastodon-web` (Rails + Puma)
- `mastodon-streaming` (Node streaming API)
- `mastodon-sidekiq` (background jobs)
- `mastodon-cloudflared` (Cloudflare tunnel connector)

## 1) Bootstrap in one command

From the repo root on the Pi (usually `~/homelab`):

```bash
./scripts/apps/mastodon_quickstart.sh \
  --domain social.example.com \
  --stream-domain stream.example.com \
  --admin-email you@example.com \
  --admin-user admin
```

What this does:

- Generates Mastodon secrets and keys
- Writes `MASTODON_*` values into `.env`
- Pulls images and starts DB/Redis
- Runs `rails db:prepare`
- Starts web/streaming/sidekiq
- Creates your first Owner admin account

## 2) Configure Cloudflare Tunnel (recommended)

One-time login (opens Cloudflare browser auth flow):

```bash
docker run --rm --user root -v $HOME/.cloudflared:/root/.cloudflared \
  cloudflare/cloudflared:latest tunnel login
```

Then configure tunnel + DNS + tokenized cloudflared service:

```bash
./scripts/apps/mastodon_cloudflare_tunnel.sh \
  --domain social.example.com \
  --stream-domain stream.example.com \
  --tunnel-name mastodon-social
```

Use a single-label streaming host (for example `stream.example.com`) unless you explicitly provision certificates for deeper labels like `stream.social.example.com`.

What this does:

- Creates (or reuses) named tunnel `mastodon-social`
- Configures tunnel ingress:
  - `social.example.com` -> `http://mastodon-web:3000`
  - `stream.example.com` -> `http://mastodon-streaming:4000`
- Updates Cloudflare DNS records to proxied CNAMEs (`<tunnel-id>.cfargotunnel.com`)
- Saves tunnel ID/token to `.env`
- Starts `mastodon-cloudflared` in docker compose

## 3) Alternative ingress: Nginx Proxy Manager

If you prefer direct port forwarding + NPM instead of Cloudflare Tunnel:

1. Add Proxy Host `social.example.com` -> `mastodon-web:3000`
2. Add Proxy Host `stream.example.com` -> `mastodon-streaming:4000`
3. Enable WebSocket support, SSL certificate, and Force SSL for both
4. Ensure router forwards inbound `80/443` to the Pi

## 4) Turn on the Mastodon jobs, then verify

```bash
make automation          # backups, health, approvals, onboarding, weekly loop, media cleanup
make status              # includes Mastodon once MASTODON_LOCAL_DOMAIN is set
make logs S=mastodon-web
```

Health endpoints:

- `https://social.example.com/health`
- `https://stream.example.com/api/v1/streaming/health`

## 5) Ongoing operations

Upgrade Mastodon:

1. `make mastodon-backup` (a restorable copy before any schema migration)
2. Set `MASTODON_IMAGE_TAG` in `.env` (for example to a newer stable tag)
3. Run:

```bash
scripts/ops/stack.sh pull
make up
scripts/ops/stack.sh run --rm mastodon-web bundle exec rails db:migrate
```

Upgrade Postgres to a new major version (14 reaches end of life in November
2026). A new major can't open the old data directory, so this dumps and
restores:

```bash
make mastodon-postgres-upgrade            # to 17.11-alpine; TO=<tag> for another
```

It takes a fresh `mastodon-backup` first, stops web/sidekiq/streaming, dumps,
moves `mastodon/postgres` aside to `mastodon/postgres-<old major>-<time>`,
restores into the new version, and checks row counts in the main tables match.
Any failure puts the old directory and version back and restarts Mastodon.
Mastodon is down for the dump and restore: minutes on a small instance. You
need about twice the database's size free on the disk. Once Mastodon has run
well for a few days, delete the kept directory
(`sudo rm -rf mastodon/postgres-14-*`).

Create another admin later:

```bash
scripts/ops/stack.sh run --rm mastodon-web \
  bin/tootctl accounts create <username> --email <email> --confirmed --approve --role Owner
```

Remote media (other instances' images and previews) is cached under
`mastodon/public-system/cache`, re-downloaded on demand and kept out of
backups. The weekly `mastodon-media-cleanup` job prunes it
(`MASTODON_MEDIA_RETENTION_DAYS`, default 7) so it can't fill the SD card.

## 6) Resource note for this Pi

Your snapshot from `2026-02-20` shows existing workload + swap pressure, so expect Mastodon to increase memory usage noticeably. If performance degrades, reduce or move other heavy services before scaling Mastodon traffic.
