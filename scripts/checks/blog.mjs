// Blog post checks: the rules finalcut's build enforces when it publishes blog/ to grepawk.com/blog,
// run here so a bad post fails in this repo's CI instead of breaking the finalcut deploy.
// Usage: node scripts/checks/blog.mjs [blogDir]   |   --upstream  (fail if the vendored lint drifted)
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { lintPost, titleCaseHeadings } from './vendor/blog-lint.mjs'
import { parseFrontMatter } from './vendor/frontmatter.mjs'

const DATE = /^\d{4}-\d{2}-\d{2}$/
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
const RESERVED = new Set(['reference', 'tag', 'media', 'rss', 'index'])
const PRODUCT = 'protune'
const MAX_IMAGE_BYTES = 1.5 * 1024 * 1024
const AI_EXTRA = /\b(?:unlock(?:s|ing)?|unleash\w*|supercharg\w*|empower\w*)\b/i

/** Lint one post folder. Returns { errors, warnings } as `rule: detail` strings. */
export function checkPost(dir) {
  const slug = path.basename(dir)
  const errors = []
  const warnings = []
  const file = path.join(dir, 'index.md')
  if (!existsSync(file)) return { errors: [`missing ${slug}/index.md (one post per folder)`], warnings }
  const raw = readFileSync(file, 'utf8')
  const { data: p, body } = parseFrontMatter(raw)
  if (!SLUG.test(slug)) errors.push(`slug "${slug}" must be lowercase-with-dashes`)
  if (RESERVED.has(slug)) errors.push(`slug "${slug}" is reserved`)
  for (const k of ['title', 'description', 'date', 'product']) if (!p[k]) errors.push(`front matter "${k}" is required`)
  if (p.publish !== true && p.draft !== true) errors.push('front matter needs "publish: true" (or "draft: true" to keep it unpublished)')
  if (p.product && p.product !== PRODUCT) errors.push(`product must be "${PRODUCT}" in this repo (got "${p.product}")`)
  if (p.date && !DATE.test(p.date)) errors.push('date must be YYYY-MM-DD')
  if (p.updated && !DATE.test(p.updated)) errors.push('updated must be YYYY-MM-DD')
  if (p.description && (p.description.length < 70 || p.description.length > 160)) errors.push(`description is ${p.description.length} chars (want 70-160)`)
  if (p.canonical && !/^https:\/\//.test(p.canonical)) errors.push('canonical must be an absolute https URL')
  if (p.hero && !(p.heroAlt || p.image_alt)) errors.push('hero needs heroAlt (what the image shows)')
  if (p.hero && !existsSync(path.join(dir, p.hero))) errors.push(`hero "${p.hero}" not found in blog/${slug}/`)
  for (const f of [...lintPost(raw), ...titleCaseHeadings(body, p.properNouns || [])]) errors.push(f)
  const extra = AI_EXTRA.exec(body)
  if (extra) errors.push(`AI vocabulary: "${extra[0]}"`)
  if (/^#\s/m.test(body)) errors.push('no "# " heading in the body; the title is the h1')
  if (/<\s*(iframe|script)\b/i.test(body)) errors.push('no raw iframe or script tags (use a youtube / x / video block)')
  for (const m of body.matchAll(/!\[([^\]]*)\]\(([^)\s]+)[^)]*\)/g)) {
    const [, alt, src] = m
    if (!alt.trim()) errors.push(`image "${src}" needs alt text`)
    if (/^https?:/i.test(src)) { errors.push(`remote image "${src}" (put the file in the post folder)`); continue }
    const f = path.join(dir, src)
    if (!existsSync(f)) errors.push(`image "${src}" not found in blog/${slug}/`)
    else if (statSync(f).size > MAX_IMAGE_BYTES) errors.push(`image "${src}" is over 1.5 MB`)
  }
  for (const m of body.matchAll(/```video\n([\s\S]*?)```/g)) {
    if (!/^title:\s*\S/m.test(m[1])) errors.push('video block needs "title:"')
    if (!/^poster:\s*\S/m.test(m[1])) errors.push('video block needs "poster:"')
  }
  if (/\]\((https?:\/\/[^)]+\.(?:mp4|mov|webm))\)/i.test(body)) errors.push('link to a video file; use a video block so it plays inline')
  // SEO warnings (finalcut warns, does not fail)
  if (!p.keyword) warnings.push('missing "keyword" (the one search phrase the post targets)')
  else {
    const kw = String(p.keyword).toLowerCase()
    if (!String(p.title || '').toLowerCase().includes(kw)) warnings.push(`keyword "${p.keyword}" is not in the title`)
    if (!body.split('\n').some((l) => /^#{2,4} /.test(l) && l.toLowerCase().includes(kw))) warnings.push(`keyword "${p.keyword}" is not in any ## heading`)
  }
  if (!p.hero) warnings.push('missing "hero" share image')
  return { errors, warnings }
}

export function checkBlog(blogDir) {
  const out = []
  for (const name of readdirSync(blogDir).sort()) {
    const dir = path.join(blogDir, name)
    if (name.startsWith('_') || !statSync(dir).isDirectory()) continue
    out.push({ slug: name, ...checkPost(dir) })
  }
  return out
}

async function upstream() {
  const base = 'https://raw.githubusercontent.com/yishengjiang99/finalcut/main/scripts/blog/'
  const here = path.dirname(fileURLToPath(import.meta.url))
  let drift = 0
  for (const [up, local] of [['lint.mjs', 'blog-lint.mjs'], ['frontmatter.mjs', 'frontmatter.mjs']]) {
    const res = await fetch(base + up)
    if (!res.ok) { console.warn(`::warning::could not fetch finalcut ${up} (${res.status})`); continue }
    const remote = await res.text()
    const mine = readFileSync(path.join(here, 'vendor', local), 'utf8').split('\n').slice(1).join('\n')
    if (remote !== mine) { console.error(`vendored ${local} differs from finalcut main scripts/blog/${up}; re-vendor it`); drift++ }
  }
  process.exit(drift ? 1 : 0)
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  if (process.argv.includes('--upstream')) await upstream()
  else {
    const blogDir = process.argv[2] || path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../blog')
    let failed = 0
    for (const r of checkBlog(blogDir)) {
      for (const w of r.warnings) console.warn(`warn  blog/${r.slug}: ${w}`)
      for (const e of r.errors) console.error(`ERROR blog/${r.slug}: ${e}`)
      failed += r.errors.length
    }
    if (failed) { console.error(`blog check: ${failed} error(s)`); process.exit(1) }
    console.log('blog check: ok')
  }
}
