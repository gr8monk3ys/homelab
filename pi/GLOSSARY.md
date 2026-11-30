# pi-lab glossary

Terms used across the code, docs and alerts. Use these words; avoid the
listed alternatives.

**Pi**: the single host everything runs on (Raspberry Pi 5, 8 GB).
_Avoid_: server, node, box.

**Stack**: the set of containers one compose invocation manages. The *main
stack* is `docker-compose.yml`; the *Mastodon stack* adds
`docker-compose.mastodon.yml` to it. Both share one compose project.

**Service**: one entry in a Stack (one container).
_Avoid_: app (fine in prose, not in code), component.

**Profile**: an optional part of the main stack that Site config switches on
or off: `media`, `docs`. Both are on unless `COMPOSE_PROFILES` says otherwise.
_Avoid_: group (reserved for Job group), tier.

**Site config**: the facts that differ per installation (LAN IP, domain,
timezone, uid/gid, secrets), all kept in `.env`.
_Avoid_: settings, variables (too vague).

**Job**: a recurring task on the Pi. It is one row in `jobs.conf`, runs on a
timer, and goes through the Job runner.
_Avoid_: cron, service (a systemd service is how a Job runs, not what it is).

**Job group**: the switch that decides which Jobs are enabled on a host:
`core`, `mastodon`, `zeroclaw`.

**Alert**: a push notification to the ntfy topic. It comes from a failing
Job, a health monitor, or a Prometheus rule.
_Avoid_: notification (the ntfy mechanism), alarm.

**Backup set**: a named group of data backed up and restored together:
`secrets`, `appdata`, `mastodon`.

**Local backup**: a timestamped directory of one Backup set on the Pi. `LATEST`
points at the newest *complete* one.
_Avoid_: snapshot (reserved for State capture).

**Offsite copy**: an encrypted, chunked, checksummed archive of a Backup set,
published to the backup branch.

**Restore drill**: fetching the latest Offsite copy and validating it end to
end without touching live data.
_Avoid_: restore test, backup check.

**State capture**: a redacted record of the host's configuration and health
(OS, containers, zeroclaw), committed to the `pi-snapshots` branch.
_Avoid_: snapshot in code and prose outside `snapshots/` history.

**Deploy**: bringing the Pi to the latest `main` with `make update`.
_Avoid_: git pull, upgrade (reserved for image version bumps).
