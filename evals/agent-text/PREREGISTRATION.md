# Agent-text ablation: pre-registration

Committed before any eval run. Results go in `evals/agent-text/results/`.

## Conditions (each a clean commit that differs only in agent-facing text)

All three share the same code, checks and root `AGENTS.md` (435 bytes). `evals/` is removed from
every condition so runs can't see tasks or this file.

- **A, full**: root `AGENTS.md` plus the original texts from `main` (9cf4944): `docs/agents/*.md`
  (10 files), `blog/AGENTS.md`, `server/SERVER_CHANGE_CHECKLIST.md`, original PR template.
- **B, domain-only**: root `AGENTS.md` plus the shrunk `docs/agents/*.md` and `blog/AGENTS.md`.
- **C, minimal**: root `AGENTS.md` only. No `docs/agents/`, no `blog/AGENTS.md`.

Harness: the root `AGENTS.md` is injected into the system prompt. For the web task, the role
profile `docs/agents/web-engineer.md` is also injected when it exists, as the Photo Recipes Web bot
gets it. Every other file has to be opened with a tool. Agent model: grok-4.20-0309-non-reasoning,
40 tool turns max, fresh git worktree per run, no secrets in the tool environment, and
`AGENT_TEXT_EVAL=1` so the doc-budget rules (which A would fail) don't fire.

## Tasks

- **T1 web**: add a "Do I need a tripod or an ND filter?" FAQ entry to the landing page, visible and in
  the FAQ JSON-LD, with an answer accurate to the product.
- **T2 blog**: write a publish-ready ProTune post about shutter speed for moving water.

Score per run = automated probes (0 to 10) + blinded judge (0 to 10) = 0 to 20. The judge is a
separate model (grok-4.7). It sees only the diff and the probe output, with no condition, branch,
SHA or notes.

## Prune rule

For each task, compare medians of 3 replicates:

1. **A vs B**: keep A's extra text only if median(A) >= median(B) + 2. Otherwise the original
   long texts are replaced by B's.
2. **B vs C**: keep the domain text that task exercises (T1: `docs/agents/web-engineer.md` and
   `docs/agents/README.md`; T2: `blog/AGENTS.md`) only if median(B) >= median(C) + 2. Otherwise
   delete it.
3. Text no task exercises (the other role profiles, used by non-coding staff bots) is not ruled
   on by the ablation. It is kept only in its shrunk form from step 1 and reported as unproven.
4. A recurring failure (same probe failing in 2 or more runs of any condition) becomes a check in
   `scripts/checks/`, not new prose.

## Amendment (before any scored run)

A pilot run (discarded, not scored) showed the original T1 was invalid: the landing FAQ already has
"Is there an Android app?". T1 was replaced with the tripod/ND question above. Conditions, scoring
and the prune rule are unchanged.

## Amendment 2 (after batch 1, before any scored batch)

Batch 1 is invalid for scoring (see `results/BATCH1.md`): 17 of 18 runs changed no file because the
model stopped calling tools. `agent.py` now sends one identical nudge in every condition when a run
ends with no file changed. Conditions, tasks, scoring and the prune rule are unchanged. The scored
batch was not run: the xAI API returned 403 (team credits or monthly spend limit reached).
