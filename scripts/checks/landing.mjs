// Post-build checks on the prerendered landing page (dist/index.html). Run after `npm run build`.
// Each check replaces a prose rule that used to live in docs/agents/*.md.
import { existsSync, readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
// Locked hero H1. Changing it is a Marketing decision: update this constant in the same PR.
export const LOCKED_H1 = 'The AI camera that sets shutter, ISO and focus for you'

const decode = (s) => s.replace(/&amp;/g, '&').replace(/&#x27;|&#39;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&nbsp;/g, ' ')
const text = (s) => decode(s.replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim()

export function checkLanding(html) {
  const errors = []
  const need = (ok, msg) => { if (!ok) errors.push(msg) }
  need(/<title>[^<]{10,}<\/title>/.test(html), 'missing <title>')
  need(/<meta name="description" content="[^"]{50,}"/.test(html), 'missing meta description')
  need(/rel="canonical" href="https:\/\/[^"]+"/.test(html), 'missing canonical link')
  need(/property="og:image" content="https:\/\/[^"]+"/.test(html), 'missing og:image')
  const h1s = [...html.matchAll(/<h1\b[^>]*>([\s\S]*?)<\/h1>/g)].map((m) => text(m[1]))
  need(h1s.length === 1, `expected exactly one <h1>, found ${h1s.length}`)
  need(h1s[0] === LOCKED_H1, `hero H1 changed to "${h1s[0]}" (locked: "${LOCKED_H1}"); coordinate with Marketing and update LOCKED_H1`)
  const hero = /<section class="landing-hero-glow"[\s\S]*?<\/section>/.exec(html)
  need(!!hero, 'hero section not found')
  if (hero) need(!/\b(voice|speak|microphone|mic)\b/i.test(text(hero[0])), 'hero mentions voice/speak; voice is secondary and must not lead the landing hero')
  need(!/href="https?:\/\/(www\.)?github\.com/i.test(html), 'no GitHub links/CTAs on the marketing landing')
  // FAQ structured data must match the visible FAQ.
  let faq = null
  for (const m of html.matchAll(/<script type="application\/ld\+json"[^>]*>([\s\S]*?)<\/script>/g)) {
    try {
      const j = JSON.parse(m[1])
      const nodes = Array.isArray(j) ? j : j['@graph'] ? j['@graph'] : [j]
      faq = nodes.find((n) => n['@type'] === 'FAQPage') || faq
    } catch (e) { errors.push(`invalid JSON-LD: ${e.message}`) }
  }
  need(!!faq, 'missing FAQPage JSON-LD')
  if (faq) {
    const section = /<section id="faq"[\s\S]*?<\/section>/.exec(html)
    const visible = section ? text(section[0]) : ''
    need(faq.mainEntity.length >= 1, 'FAQPage has no questions')
    for (const q of faq.mainEntity) need(visible.includes(decode(q.name)), `FAQ JSON-LD question not visible in #faq: "${q.name}"`)
  }
  return errors
}

export function checkStripeReturn() {
  const app = readFileSync(path.join(root, 'src/App.tsx'), 'utf8')
  const stripe = readFileSync(path.join(root, 'server/stripe.ts'), 'utf8')
  const errors = []
  for (const m of stripe.matchAll(/(success|cancel)_url:\s*`\$\{base\}(\/[\w/]*)/g)) {
    const [, kind, p] = m
    const [parent, child] = p.split('/').filter(Boolean)
    const ok = app.includes(`path="/${parent}"`) && (!child || app.includes(`path="${child}"`))
    if (!ok) errors.push(`Stripe ${kind}_url ${p} has no matching route in src/App.tsx`)
  }
  return errors
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const f = path.join(root, 'dist/index.html')
  if (!existsSync(f)) { console.error('dist/index.html missing; run npm run build first'); process.exit(1) }
  const errors = [...checkLanding(readFileSync(f, 'utf8')), ...checkStripeReturn()]
  for (const e of errors) console.error(`ERROR landing: ${e}`)
  if (errors.length) process.exit(1)
  console.log('landing check: ok')
}
