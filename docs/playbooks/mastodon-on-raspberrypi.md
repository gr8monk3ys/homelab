# Mastodon on Raspberry Pi (pi-lab)

This playbook adds a production-style Mastodon stack to this repo using:

- `docker-compose.mastodon.yml` (overlay)
- Existing `homelab` Docker network
- Cloudflare Tunnel (recommended ingress)

The stack services are:

- `mastodon-db` (PostgreSQL 14)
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

## 4) Verify

```bash
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml ps
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml logs -f mastodon-web
```

Health endpoints:

- `https://social.example.com/health`
- `https://stream.example.com/api/v1/streaming/health`

## 5) Ongoing operations

Upgrade Mastodon:

1. Set `MASTODON_IMAGE_TAG` in `.env` (for example to a newer stable tag)
2. Run:

```bash
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml pull
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml up -d
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml run --rm mastodon-web bundle exec rails db:migrate
```

Create another admin later:

```bash
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml run --rm mastodon-web \
  bin/tootctl accounts create <username> --email <email> --confirmed --approve --role Owner
```

## 6) Resource note for this Pi

Your snapshot from `2026-02-20` shows existing workload + swap pressure, so expect Mastodon to increase memory usage noticeably. If performance degrades, reduce or move other heavy services before scaling Mastodon traffic.
