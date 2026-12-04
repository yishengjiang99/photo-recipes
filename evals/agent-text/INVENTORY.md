# Agent-facing text inventory (main @ 9cf4944)

Each claim was sorted into: restates code or another doc (deleted), mechanically enforceable
(turned into a check, prose deleted), or judgment (kept, shortened).

| File | Bytes before | After | What happened |
| --- | ---: | ---: | --- |
| `AGENTS.md` (root) | 0 | 435 | New. Repo map + `npm run check`. |
| `docs/agents/README.md` | 2043 | 1781 | The 8-line product framing now lives only here. |
| `docs/agents/web-engineer.md` | 2192 | 1019 | Build clean, SEO tags, locked H1, voice-led hero, Stripe return routes: now checks. |
| `docs/agents/server-expert.md` | 5811 | 1339 | Quotas, limits, timeouts, env list and deploy flow restated code; secret logging + test list now checks. |
| `docs/agents/agentic-expert.md` | 3960 | 1022 | `phoneTargets` key list restated `parsePhoneTargets`; trademark look names already tested. |
| `docs/agents/marketing-expert.md` | 4554 | 883 | Learnings repeated anti-patterns; price claims now checked. |
| `docs/agents/designer.md` | 3871 | 846 | No-GitHub-CTA and locked H1 now checks. |
| `docs/agents/ad-designer.md` | 3418 | 883 | Learnings repeated working style. |
| `docs/agents/chief-of-staff.md` | 2797 | 807 | Framing and collaborator lists dropped. |
| `docs/agents/ios-expert.md` | 2280 | 580 | Framing dropped. |
| `docs/agents/biz-dev.md` | 2238 | 633 | Framing dropped. |
| `blog/AGENTS.md` | 10326 | 2048 | Front matter, slug, style, leak, image and video rules are `npm run lint:blog` (finalcut's lint, vendored, with a drift check in CI). |
| `server/SERVER_CHANGE_CHECKLIST.md` | 1448 | 0 | Deleted. CI already gated `test:server`; the 2 judgment lines moved to server-expert.md. |
| `.github/pull_request_template.md` | 258 | 123 | Points at `npm run check`. |
| **Total** | **45196** | **12399** | **-73%** |

The biggest single cut: the same 8-line product framing block was copied into all 9 role files.

Not agent instructions, so not pruned here: 85 other `docs/**/*.md` files (726,870 bytes of
design handoffs, marketing, biz memos, ad notes, funnel reports). No agent harness loads them;
`docs/funnel-reports/funnel-history.md` alone is 192 KB of daily generated snapshots. The eval
logs which of them runs actually opened.
