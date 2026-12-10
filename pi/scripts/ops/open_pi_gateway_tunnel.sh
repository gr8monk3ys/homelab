#!/usr/bin/env bash
set -euo pipefail

LOCAL_GATEWAY_PORT="${LOCAL_GATEWAY_PORT:-13011}"
LOCAL_NTFY_PORT="${LOCAL_NTFY_PORT:-12586}"

if ssh -G pi-gw >/dev/null 2>&1; then
  echo "Opening tunnel via ssh alias 'pi-gw'..."
  echo "- ZeroClaw gateway: http://127.0.0.1:${LOCAL_GATEWAY_PORT}"
  echo "- ntfy endpoint:    http://127.0.0.1:${LOCAL_NTFY_PORT}"
  exec ssh -N pi-gw
fi

echo "Alias 'pi-gw' not found, using fallback forwards via 'pi'..."
echo "- ZeroClaw gateway: http://127.0.0.1:${LOCAL_GATEWAY_PORT}"
echo "- ntfy endpoint:    http://127.0.0.1:${LOCAL_NTFY_PORT}"
exec ssh -N \
  -L "${LOCAL_GATEWAY_PORT}:127.0.0.1:3011" \
  -L "${LOCAL_NTFY_PORT}:127.0.0.1:2586" \
  pi
