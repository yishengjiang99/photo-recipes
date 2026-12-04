# Agent-text ablation

- `INVENTORY.md`: every agent-facing text file, bytes before and after, and what replaced it.
- `PREREGISTRATION.md`: conditions, tasks, scoring and the prune rule, committed before any run.
- `results/BATCH1.md`: the one batch that ran (invalid for scoring) and its file-open audit.

Re-run: `./make-conditions.sh`, then `XAI_API_KEY=... python3 orchestrate.py run`, then
`python3 orchestrate.py judge`. Runs go to `/workspace/audit-photo-recipes-runs` (`RUNS_DIR`).
