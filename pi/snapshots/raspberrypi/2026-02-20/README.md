# Raspberry Pi State Snapshot (2026-02-20)

Captured from host `raspberrypi` over SSH (`gr8monk3ys@172.16.0.20:2222`) on `2026-02-19T22:10:48-08:00`.

## Scope

This snapshot records the current machine/app state so it can be reviewed or reconstructed later:

- OS/kernel identity and host resources
- Network interface state
- Running Docker containers
- ZeroClaw systemd user service status
- ZeroClaw config (sanitized) and diagnostics
- APT source definitions (to preserve package-state context)

## Redaction

Sensitive values were intentionally removed before storing:

- `api_key` in `zeroclaw-config.redacted.toml`
- `bot_token` in `zeroclaw-config.redacted.toml`

No plaintext OpenRouter or Telegram token values are stored in this snapshot.

## Files

- `hostname.txt`
- `captured_at.txt`
- `uname.txt`
- `os-release.txt`
- `resources.txt`
- `network-interfaces.txt`
- `docker-ps.txt`
- `apt-sources.txt`
- `zeroclaw-service-status.txt`
- `zeroclaw-doctor.txt`
- `zeroclaw-channel-list.txt`
- `zeroclaw-channel-doctor.txt`
- `zeroclaw-config.redacted.toml`

## Notes

- ZeroClaw gateway is configured for `127.0.0.1:3001` (port `3000` was already in use by Docker).
- Telegram channel is configured and restricted to user ID `8307539608`.
