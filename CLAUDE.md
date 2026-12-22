# platform-apis

`Platform` API: child clusters on AWS only for now (ADR-0004). Read `docs/conventions.md` before editing.
These notes override the parent `LogisticsPet/CLAUDE.md`, which still describes CDKTF.

Plan: `../../documentation/docs/infrastructure/adr-implementation-plan.md`. Branch from `main`; changes go through PRs.

## Rules
- Never run against a cloud or cluster; say "verified offline" and no more.
- A composed resource that leaves desired state is DELETED. Keep it rendered when observed status is missing.
- `prune: false` on every Flux tier; no `postBuild` (templates use `$`).
- Package versions in `crossplane.yaml` and `install/` must match.
- New composed kinds go in `install/providers/activation-policy.yaml`.

## Check
`/test-abstractions`; review with the `composition-reviewer` agent.

## Flux skills
For Flux objects, install the Flux plugin once in Claude Code:

```
/plugin marketplace add fluxcd/agent-skills
/plugin install gitops-skills@fluxcd
```
