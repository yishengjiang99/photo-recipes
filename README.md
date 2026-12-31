# ProTune AI Camera

An iPhone camera that sets itself up for the shot. Tap **Auto Optimize** and it reads the scene, picks a
photography recipe, and sets shutter, ISO, EV, white balance, focus and zoom. "Photo Recipes" is the repo's
internal name.

[App Store](https://apps.apple.com/us/app/ai-camera-auto-recipes/id6813991381) ·
[photo.grepawk.com](https://photo.grepawk.com)

| Folder | What it is |
|---|---|
| `ios/` | The iPhone app, SwiftUI, iOS 17+. See [ios/README.md](./ios/README.md). |
| `src/` | Web landing page, the Field Coach web app at `/app`, and `/admin` (Vite + React) |
| `server/` | Node API: Grok recommendations, speech, Stripe and App Store purchases, push, telemetry |
| `articles/` | Articles published at `/articles`. See [articles/README.md](./articles/README.md). |
| `blog/` | Posts for grepawk.com/blog |
| `docs/` | Design, marketing, App Store and operations notes |

## Run the web app and API

Use Node 22, the version CI checks with.

```bash
npm install
cp .env.example .env
npm run dev:all    # web on :5173, API on :8787
npm run check      # everything CI runs; do this before you push
```

[.env.example](./.env.example) explains every setting. Without `XAI_API_KEY` the AI endpoints return 503, and
without Stripe keys checkout does. Without `MYSQL_*`, telemetry is dropped.

## How recommendations work

- **Auto Optimize** runs on the phone and needs no network. Details are in [ios/README.md](./ios/README.md#auto-optimize).
- **Coach, web recommendations and the optional cloud refine** call `POST /api/recommend`. Grok can only choose
  from the recipe catalog. See [docs/agentic-flow.md](./docs/agentic-flow.md) and
  [docs/agentic-prompt-v2.md](./docs/agentic-prompt-v2.md).

Ten core recipes live in both `src/data/presets.ts` and `ios/PhotoRecipes/Data/BundledPresets.swift`; change them
together. The iOS file also has extra packs that Auto Optimize never picks.

## Free and Pro

| | Free Peek | Pro |
|---|---|---|
| Camera, recipe steps | Yes | Yes |
| Auto Optimize | 10 in the first 24 hours, then a daily limit | Unlimited |
| Coach and photo recommendations | Daily limit | Unlimited |
| Settings applied to the camera, manual dials | Set by a server switch | Yes |
| Full Teach mode, interactive checklists | No | Yes |

Pro is $7.99/month or $59.99/year with a 7-day trial. The iOS app sells it only through the App Store; the web
uses Stripe.

The server sets the daily limit and the dials switch, and `/admin` changes them live, so don't hard-code either one in
the app or in copy. In December 2026 production allows 3 a day with dials off. To see the live values:

```bash
curl -s https://photo.grepawk.com/api/subscription-status
```

## Deploy

Pushing web or server changes to `main` deploys photo.grepawk.com through
[GitHub Actions](./docs/deploy-github-actions.md). To deploy by hand:

```bash
DEPLOY_HOST=grepawk.com DEPLOY_USER=root SERVER_NAME=photo.grepawk.com ./deploy.sh
curl -s https://photo.grepawk.com/api/health
```

Production secrets live in `/etc/photo-recipes.env` on the server and are never copied by the deploy.
`./deploy.sh --help` lists them, along with the Stripe webhook URL.

iOS builds ship separately, through the [iOS TestFlight](./ios/README.md#testflight) workflow.

## Attribution

Some recipes are an educational, personal-use transcription from a photography book. This project is not affiliated
with the book's publisher or author.
