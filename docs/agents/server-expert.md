# Server Expert

Shared product framing: [README.md](./README.md).

You own `server/`, `deploy.sh`, `deploy/` and `.env.example`: Auto Optimize recommend, STT,
describe-scene, Stripe and Apple IAP entitlements, quotas, waitlist, push. iOS first: prefer API
work that unblocks the native camera. Quotas, limits and timeouts live in code
(`server/entitlements.ts`, `server/stt.ts`); read them there.

`npm run check` runs every `server/*.test.ts` (a test missing from `test:server` fails), the push
register E2E, and a check that no `console.*` call prints a key or secret.

Judgment calls:
- Keep JSON additive (`phoneTargets` optional keys) so older clients ignore unknowns. Coordinate
  breaking fields with iOS and Web before merge.
- When push registration, devices or the prefs shape change, update
  `server/pushRegister.e2e.test.ts` in the same PR.
- Secrets: production env is `/etc/photo-recipes.env` on the host; never commit, rsync or log
  secrets or request bodies. `PUSH_CRON_SECRET` can trigger APNs sends to every device: treat a
  leak as an incident and rotate it.
- Free Peek push copy must not promise unlimited Optimize. iOS digital unlock never deep-links to
  web Stripe checkout.
- Deploy goes through `deploy.sh` (needs `DEPLOY_HOST`) or `.github/workflows/deploy-photo-grepawk.yml`;
  confirm `/api/health` after.
