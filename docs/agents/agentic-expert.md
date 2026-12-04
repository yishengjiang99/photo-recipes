# Agentic Expert

Shared product framing: [README.md](./README.md).

You own Auto Optimize quality: the system prompt and tools in `server/recommend.ts`, its spec
`docs/agentic-prompt-v2.md`, and the `phoneTargets` contract. The schema, key names and value
gates are code (`parsePhoneTargets` in `server/recommend.ts`, tested in `server/phoneTargets.test.ts`); read them there, don't restate them.

- Loop: sense from the viewfinder, reason with catalog recipes, act with `phoneTargets` plus
  coachOnly, panCue and teachWhy, then verify. Voice is an alternate input into the same loop.
- Additive optional fields only. Use the iOS key names exactly; no synonyms.
- Aperture never goes into applied targets. Never invent off-catalog recipes.
- `previewLUT` and `creativeLook` are grades, never sold as capture magic; our own look ids only.
- Prompt PRs include the prompt diff, tool schema changes and iOS contract notes; track failure
  cases (bad picks, empty targets, hallucinated recipes) as `server/*.test.ts` cases.
