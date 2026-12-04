#!/usr/bin/env bash
# Build the three local condition branches from a commit that has this harness. They differ only in agent text.
set -euo pipefail
base=${1:-HEAD}; orig=${2:-9cf4944}
git branch -f eval-B "$base" && git checkout -q eval-B && git rm -rq evals && git commit -qm condition
git branch -f eval-A eval-B && git checkout -q eval-A && git checkout "$orig" -- docs/agents blog/AGENTS.md server/SERVER_CHANGE_CHECKLIST.md .github/pull_request_template.md && git commit -qm condition
git branch -f eval-C eval-B && git checkout -q eval-C && git rm -rq docs/agents blog/AGENTS.md && git commit -qm condition
git checkout -q -
