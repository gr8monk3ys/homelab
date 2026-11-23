#!/usr/bin/env python3
"""Cross-check homepage/services.yaml against the rendered compose config.

Every `container:` must be a compose service's container_name, and every
http://{{HOMEPAGE_VAR_LAN_IP}}:<port> link must hit a port that container publishes,
and every icon must be a local file in homepage/icons (no CDN at runtime).
Usage: check_catalogue.py <services.yaml> <compose-config.json>
"""

import json
import os
import re
import sys

import yaml

services_yaml, compose_json = sys.argv[1], sys.argv[2]
with open(compose_json) as f:
    compose = json.load(f)["services"]
published = {}
for svc in compose.values():
    name = svc.get("container_name")
    published[name] = {
        str(p.get("published")) for p in svc.get("ports", []) if p.get("published")
    }
    published[name].add("")  # no explicit port = 80 on the host, checked below

errors = []
with open(services_yaml) as f:
    groups = yaml.safe_load(f)
for group in groups:
    for entries in group.values():
        for entry in entries:
            for title, cfg in entry.items():
                container = cfg.get("container")
                if container not in published:
                    errors.append(
                        f"{title}: container {container!r} is not in docker-compose.yml"
                    )
                    continue
                m = re.match(
                    r"http://\{\{HOMEPAGE_VAR_LAN_IP\}\}(?::(\d+))?",
                    cfg.get("href", ""),
                )
                if m:
                    port = m.group(1) or "80"
                    if port not in published[container]:
                        errors.append(
                            f"{title}: links to port {port} but {container} publishes {sorted(published[container] - {''})}"
                        )
                icon = cfg.get("icon", "")
                icon_file = os.path.join(
                    os.path.dirname(services_yaml), "icons", os.path.basename(icon)
                )
                if not icon.startswith("/icons/") or not os.path.isfile(icon_file):
                    errors.append(f"{title}: icon {icon!r} is not a local /icons/ file")
                if re.search(r"key:\s*[0-9a-f]{20,}", yaml.safe_dump(cfg)):
                    errors.append(
                        f"{title}: literal API key; use a {{{{HOMEPAGE_VAR_*}}}} placeholder"
                    )

print("\n".join(errors) or "catalogue ok")
sys.exit(1 if errors else 0)
