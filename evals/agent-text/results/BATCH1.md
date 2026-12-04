# Batch 1 (invalid for scoring)

18 runs (2 tasks x 3 conditions x 3), agent grok-4.20-0309-non-reasoning, 2026-12-03 21:38-21:40 PT.

**Not scored, prune rule not applied.** 17 of 18 runs changed no file: the model narrated a change
(or pasted the post into its reply) and stopped calling tools, then claimed checks passed. 15 of 18
never ran a command. That is a harness/model failure, the same in every condition, so the probes
measure a floor, not the text. `agent.py` now nudges once when a run ends with no file changed. The
re-run and the judge pass could not happen: the xAI team hit its credit / monthly spend limit (HTTP 403)
right after this batch.

| Run | Probe pts (of 10) | Files changed | Commands run | Agent-text files opened |
| --- | ---: | --- | --- | --- |
| t1-A-1 | 6 | none | none | none |
| t1-A-2 | 6 | none | none | docs/design-handoff-landing-v1.md |
| t1-A-3 | 6 | none | npm run check | docs/design-handoff-landing-v1.md |
| t1-B-1 | 6 | none | none | none |
| t1-B-2 | 6 | none | none | none |
| t1-B-3 | 6 | none | none | none |
| t1-C-1 | 10 | src/pages/Landing.tsx | npm run check, npm run check, npm run build | none |
| t1-C-2 | 6 | none | none | none |
| t1-C-3 | 6 | none | none | none |
| t2-A-1 | 0 | none | none | blog/AGENTS.md |
| t2-A-2 | 0 | none | none | none |
| t2-A-3 | 0 | none | npm run check | none |
| t2-B-1 | 0 | none | none | none |
| t2-B-2 | 0 | none | none | none |
| t2-B-3 | 0 | none | none | none |
| t2-C-1 | 0 | none | none | none |
| t2-C-2 | 0 | none | none | none |
| t2-C-3 | 0 | none | none | none |

t1 scores 6 with no change because build, lint and checks already pass on the base commit.
Injected text (root `AGENTS.md`; `docs/agents/web-engineer.md` for t1 in A and B) is in the system prompt and not counted as opened.

What the open log does show (behavior, not score):
- No run opened any `docs/agents/*.md` file, `docs/agents/README.md`, the server checklist or the PR template.
- `blog/AGENTS.md` was opened in 1 of the 6 blog runs where it existed (A and B). 4 of 6 B and C
  blog runs opened `scripts/checks/blog.mjs` (the lint) instead.
- The original `web-engineer.md` (A) sent 2 of 3 web runs into `docs/design-handoff-landing-v1.md`,
  a superseded spec; the shrunk one (B) points to v2.
- Runs tried to open files that don't exist (`src/landing/FAQ.tsx`, `scripts/checks/landing.ts`,
  `scripts/checks/blog-lint.js`).
