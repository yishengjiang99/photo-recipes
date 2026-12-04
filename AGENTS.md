# AGENTS.md

ProTune AI Camera (repo name photo-recipes). `ios/` is the iPhone app, `src/` the web landing and
Field Coach (Vite + React), `server/` the Node API, `blog/` posts for grepawk.com/blog.

Run `npm run check` before you push. CI runs the same checks: oxlint, typecheck and build, landing
SEO checks, repo rules, blog lint and server tests. When a rule can be checked, add it to
`scripts/checks/` instead of writing it here.
