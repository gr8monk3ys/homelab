#!/usr/bin/env bash
# Weekly Mastodon disk hygiene: drop cached remote media and link-preview cards
# older than MASTODON_MEDIA_RETENTION_DAYS (default 7). Mastodon re-downloads
# anything still needed, so this only reclaims SD-card space.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init mastodon-media-cleanup
require_cmds docker

days="${MASTODON_MEDIA_RETENTION_DAYS:-7}"
[[ "$days" =~ ^[0-9]+$ ]] || die "MASTODON_MEDIA_RETENTION_DAYS must be a number of days"
compose_mastodon exec -T mastodon-web bin/tootctl media remove --days "$days" || die "tootctl media remove failed"
compose_mastodon exec -T mastodon-web bin/tootctl preview_cards remove --days "$((days * 4))" ||
  die "tootctl preview_cards remove failed"
log "remote media older than ${days}d removed"
