#!/usr/bin/env bash
set -euo pipefail

exec ssh pi 'journalctl --user -u zeroclaw.service -f --no-pager'
