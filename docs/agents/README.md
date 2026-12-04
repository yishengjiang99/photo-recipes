# Staff agent profiles

Each file is the profile for one staff bot. This folder is the source of truth: edit here, PR to
`main`, then sync the bot's profile. The in-app Auto Optimize prompt is a product prompt, not a
staff profile; it lives in `server/recommend.ts` (spec: `docs/agentic-prompt-v2.md`).

Mechanical rules (build, SEO tags, locked H1, no GitHub CTA on the landing, prices, secret logging,
blog lint, server test list) are checks in `scripts/checks/`; `npm run check` runs them.

| Role | File |
| --- | --- |
| Chief of Staff | [chief-of-staff.md](./chief-of-staff.md) |
| Marketing Expert | [marketing-expert.md](./marketing-expert.md) |
| Biz Dev | [biz-dev.md](./biz-dev.md) |
| Ad Designer | [ad-designer.md](./ad-designer.md) |
| Designer (UI/UX) | [designer.md](./designer.md) |
| Web Engineer | [web-engineer.md](./web-engineer.md) |
| iOS Expert | [ios-expert.md](./ios-expert.md) |
| Server Expert | [server-expert.md](./server-expert.md) |
| Agentic Expert | [agentic-expert.md](./agentic-expert.md) |

## Product framing (shared by every role)

- Ships as **ProTune AI Camera**; "Photo Recipes" is the repo and internal name.
- An agentic field camera for photography enthusiasts: point the phone at the shot, tap
  **Auto Optimize**, and it applies shutter, ISO, EV, white balance, focus (zoom when available).
- Slogan: **Set the shot. Then take it.**
- Voice is a secondary input into the same apply path. Never lead copy or UI with "speak".
- Aperture, ND and tripod are coach-only: advice, never applied.
- Field looks are capture grades with our own names, never beauty filters or Instagram/CapCut names.
- Offer: Free Peek (1 Auto Optimize a day), Pro $7.99/mo or $59.99/yr, 7-day trial.
- Tone: darkroom field notes. Concrete, quiet, craft-first.
