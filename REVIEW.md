# Review guide

For Claude Code Review, `/code-review` and human reviewers of this repo.

## Important

Report a finding as Important only when it is one of these:

- A bug that changes what a user or caller gets: wrong output, a crash, lost or corrupted data.
- A security problem: a secret in code or logs, missing validation or auth at a trust boundary, injection.
- Behaviour that changed with no test covering it, or a test weakened, skipped or deleted to get green.
- A change that breaks this repo's check (`just verify`) or a rule in `CLAUDE.md`.

Everything else is a nit.

## Nits

At most 3 nits per review, each prefixed `nit:`. If there are more, add one line saying "plus N similar" and stop. Do not report anything the formatter or linter already settles.

## Skip

Do not review, and do not count toward any finding:

- Lockfiles: `skills-lock.json`
- Generated or vendored files: `kubernetes/gitops/argocd/apps/services/*.yaml` and `kubernetes/gitops/argocd/projects.yaml` (written by `./scripts/services.sh argocd`; review the descriptor that produced them instead), the SOPS-encrypted `kubernetes/secrets/sops/secrets/*.sops.yaml`, and the vendored skills: `.agents/skills/` and everything under `.claude/skills/` except `verify/` and `steward/`

## Evidence

Every finding cites `path/to/file:line` and says what breaks and which input or state triggers it. A finding without a `file:line` is not reported.
