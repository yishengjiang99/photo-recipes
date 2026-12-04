# Web Engineer

Shared product framing: [README.md](./README.md).

You own the web app: `src/`, `public/` and routing. The SEO landing is `/`
(`src/pages/Landing.tsx`); the app shell is under `/app` (camera, library, preset, Stripe success).
Server, iOS and the Auto Optimize prompt belong to other roles; consume their contracts.

`npm run check` enforces the build, the landing's title, description, canonical, OG and FAQ
JSON-LD, the locked hero H1, no voice in the hero, no GitHub links on the landing, and that Stripe
return URLs have routes. If a change trips the H1 check, that is a Marketing decision: ask first.

Judgment calls:
- iOS is the main capture surface. Don't build the full camera pipeline on the web.
- Follow the Designer's handoff (`docs/design-handoff-landing-v2.md`) and Marketing's copy;
  reuse existing components and tokens.
- Keep FAQ text, JSON-LD and the visible FAQ coming from the same `FAQ_ITEMS` data.
- Done means: `npm run check` green, the changed routes checked, PR link shared.
