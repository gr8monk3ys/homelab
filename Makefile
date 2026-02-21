REPO_DIR := $(shell dirname $(realpath $(firstword $(MAKEFILE_LIST))))

.PHONY: help ops-tunnel ops-logs ops-health ops-snapshot ops-backup ops-restore-drill ops-timers apps-mastodon-quickstart apps-mastodon-cloudflare-tunnel apps-mastodon-status

help:
	@echo "Pi-lab operator commands"
	@echo "  make ops-tunnel   # Open local tunnel to Pi gateway + ntfy"
	@echo "  make ops-logs     # Tail zeroclaw service logs from Pi"
	@echo "  make ops-health   # Run zeroclaw + channel doctor on Pi"
	@echo "  make ops-snapshot # Trigger immediate state snapshot service"
	@echo "  make ops-backup   # Trigger immediate encrypted offsite backup"
	@echo "  make ops-restore-drill # Validate decrypt + extract restore path"
	@echo "  make ops-timers   # Show relevant Pi automation timers"
	@echo "  make apps-mastodon-quickstart DOMAIN=social.example.com ADMIN_EMAIL=you@example.com [STREAM_DOMAIN=...] [ADMIN_USER=admin]"
	@echo "  make apps-mastodon-cloudflare-tunnel [DOMAIN=social.example.com] [STREAM_DOMAIN=stream.social.example.com] [TUNNEL_NAME=mastodon-social]"
	@echo "  make apps-mastodon-status # Show Mastodon compose service status"

ops-tunnel:
	@bash $(REPO_DIR)/scripts/ops/open_pi_gateway_tunnel.sh

ops-logs:
	@bash $(REPO_DIR)/scripts/ops/pi_zeroclaw_logs.sh

ops-health:
	@ssh pi 'export PATH="$$HOME/.cargo/bin:$$PATH"; zeroclaw doctor; zeroclaw channel doctor'

ops-snapshot:
	@ssh pi 'set -e; unit=pi-state-snapshot.service; systemctl --user start "$$unit"; result=$$(systemctl --user show "$$unit" --property=Result --value); systemctl --user status "$$unit" --no-pager -n 40 || true; test "$$result" = "success"'

ops-backup:
	@ssh pi 'set -e; unit=pi-secrets-backup.service; systemctl --user start "$$unit"; result=$$(systemctl --user show "$$unit" --property=Result --value); systemctl --user status "$$unit" --no-pager -n 50 || true; test "$$result" = "success"'

ops-restore-drill:
	@bash $(REPO_DIR)/scripts/ops/pi_restore_drill.sh

ops-timers:
	@ssh pi 'systemctl --user list-timers --all | grep -E "pi-state-snapshot|zeroclaw-health|pi-secrets-backup|pi-restore-drill" || true'

apps-mastodon-quickstart:
	@test -n "$(DOMAIN)" || (echo "DOMAIN is required, e.g. make $@ DOMAIN=social.example.com ADMIN_EMAIL=you@example.com"; exit 1)
	@test -n "$(ADMIN_EMAIL)" || (echo "ADMIN_EMAIL is required, e.g. make $@ DOMAIN=social.example.com ADMIN_EMAIL=you@example.com"; exit 1)
	@bash $(REPO_DIR)/scripts/apps/mastodon_quickstart.sh \
		--domain "$(DOMAIN)" \
		--stream-domain "$${STREAM_DOMAIN:-stream.$(DOMAIN)}" \
		--admin-email "$(ADMIN_EMAIL)" \
		--admin-user "$${ADMIN_USER:-admin}"

apps-mastodon-cloudflare-tunnel:
	@bash $(REPO_DIR)/scripts/apps/mastodon_cloudflare_tunnel.sh \
		$(if $(DOMAIN),--domain "$(DOMAIN)",) \
		$(if $(STREAM_DOMAIN),--stream-domain "$(STREAM_DOMAIN)",) \
		$(if $(TUNNEL_NAME),--tunnel-name "$(TUNNEL_NAME)",)

apps-mastodon-status:
	@cd $(REPO_DIR) && docker compose -f docker-compose.yml -f docker-compose.mastodon.yml ps
