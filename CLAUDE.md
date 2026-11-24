# pi-lab

Docker Compose homelab on one Raspberry Pi 5. Operator interface: `make help`.
Validate every change with `make check` (compose, shellcheck, promtool, systemd, bats);
CI runs the same script. Glossary: `GLOSSARY.md`. Decisions: `docs/adr/`.

## Agent skills

### Issue tracker

GitHub Issues on `gr8monk3ys/pi-lab`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical roles, label string equal to role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
