/**
 * In-house funnel telemetry — POST /api/telemetry, GET /api/telemetry/funnels.
 * All events accepted; no photos/PII. Soft no-op when MySQL unset.
 */
import crypto from 'node:crypto'
import type { Express, Request, Response } from 'express'
import { getMysqlPool, isMysqlConfigured } from './mysql.ts'
import { REAL_APP, excludeDevTelemetrySql, isTestInstall, upsertInstallDevice } from './installDevices.ts'
import { appAnd, appLabel, iosOnlyScope, parseAppParam, type AppScope } from './appFilter.ts'

const BLOCKED_PROP_KEYS = /^(email|e_?mail|phone|password|token|authorization|cookie|image|photo|frame|base64|gps|lat|lng|longitude|latitude|ssn|name|full.?name)$/i
const MAX_PROP_KEYS = 64
const MAX_PROP_STRING = 200
/** 45-dim `%.2f` vectors are typically 224–269 chars; 512 leaves headroom. */
export const MAX_FEATURE_VECTOR_STRING = 512
const LONG_PROP_KEYS = new Set(['feature_vector'])
const MAX_ANON = 64
const MAX_SESSION = 64

export function maxPropStringChars(key: string): number {
  return LONG_PROP_KEYS.has(key) ? MAX_FEATURE_VECTOR_STRING : MAX_PROP_STRING
}

export function sanitizeProps(raw: unknown): Record<string, string | number | boolean> | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null
  const out: Record<string, string | number | boolean> = {}
  let n = 0
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    if (n >= MAX_PROP_KEYS) break
    if (BLOCKED_PROP_KEYS.test(k)) continue
    if (typeof v === 'string') {
      if (v.length > 4000) continue // likely payload
      if (/^data:image\//i.test(v) || /^[A-Za-z0-9+/=]{200,}$/.test(v)) continue
      out[k] = v.slice(0, maxPropStringChars(k))
      n++
    } else if (typeof v === 'number' && Number.isFinite(v)) {
      out[k] = v
      n++
    } else if (typeof v === 'boolean') {
      out[k] = v
      n++
    }
  }
  return Object.keys(out).length ? out : null
}

function clientIp(req: Request): string | null {
  const xf = req.headers['x-forwarded-for']
  if (typeof xf === 'string' && xf.trim()) return xf.split(',')[0]!.trim()
  if (Array.isArray(xf) && xf[0]) return xf[0].split(',')[0]!.trim()
  return req.socket.remoteAddress ?? null
}

function ipHash(req: Request): string | null {
  const ip = clientIp(req)
  if (!ip) return null
  const salt =
    process.env.TELEMETRY_IP_SALT?.trim() ||
    process.env.SESSION_SECRET?.trim() ||
    'dev-telemetry-salt'
  return crypto.createHash('sha256').update(`${salt}|${ip}`).digest('hex')
}

function readKeyOk(req: Request): boolean {
  const key = process.env.TELEMETRY_READ_KEY?.trim()
  if (!key) return false
  const hdr = req.headers['x-telemetry-read-key']
  const q = typeof req.query.key === 'string' ? req.query.key : undefined
  const val = (Array.isArray(hdr) ? hdr[0] : hdr) || q
  if (!val) return false
  try {
    const a = Buffer.from(val)
    const b = Buffer.from(key)
    if (a.length !== b.length) return false
    return crypto.timingSafeEqual(a, b)
  } catch {
    return false
  }
}

export type TelemetryRow = {
  app: string
  platform: string
  event: string
  anon_id: string
  session_id: string | null
  props: Record<string, string | number | boolean> | null
  ip_hash: string | null
}

export function tagTestTelemetry(row: TelemetryRow): TelemetryRow {
  const props = { ...(row.props ?? {}) }
  const appVersion = typeof props.app_version === 'string' ? props.app_version : null
  const build = props.build == null ? null : String(props.build)
  if (!isTestInstall({ anonId: row.anon_id, platform: row.platform, appVersion, build })) return row
  props.is_test = 1
  return { ...row, props }
}

export async function insertTelemetry(row: TelemetryRow): Promise<boolean> {
  const pool = getMysqlPool()
  if (!pool) return false
  try {
    const tagged = tagTestTelemetry(row)
    const appVersion =
      tagged.props && typeof tagged.props.app_version === 'string'
        ? String(tagged.props.app_version).slice(0, 32)
        : null
    await pool.execute(
      `INSERT INTO telemetry_events
        (app, platform, event, anon_id, session_id, app_version, props_json, ip_hash)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        tagged.app,
        tagged.platform,
        tagged.event,
        tagged.anon_id,
        tagged.session_id,
        appVersion,
        tagged.props ? JSON.stringify(tagged.props) : null,
        tagged.ip_hash,
      ],
    )
    try {
      await upsertInstallDevice(pool, tagged)
    } catch (err) {
      console.warn('[install_devices] upsert failed:', err instanceof Error ? err.message : err)
    }
    return true
  } catch (err) {
    console.warn(
      '[telemetry] insert failed:',
      err instanceof Error ? err.message : err,
    )
    return false
  }
}

/**
 * THE canonical ProTune funnel — single source of truth is
 * docs/telemetry-funnels.md. Do not redefine it elsewhere.
 * Unit: distinct session_id. Stages: sessions (any telemetry event) →
 * camera_open → auto_optimize_start → auto_optimize_success.
 * Window: trailing complete days, America/Los_Angeles (today excluded).
 * Scope: app = 'photo-recipes' (REAL_APP) only — telemetry_events is shared
 * with other apps (omr-sheet-cam, grepawk-photos, …) whose rows never count.
 * All platforms. Compare only like-for-like (same unit/stages/window/tz/scope).
 */
export const CANONICAL_FUNNEL_TIMEZONE = 'America/Los_Angeles'
export const CANONICAL_FUNNEL_DAYS = 7
export const CANONICAL_FUNNEL_STAGES = [
  'sessions',
  'camera_open',
  'auto_optimize_start',
  'auto_optimize_success',
] as const
export type CanonicalFunnelStage = (typeof CANONICAL_FUNNEL_STAGES)[number]
export const CANONICAL_FUNNEL_DEFINITION =
  'Canonical ProTune funnel: unit = distinct session_id (rows with NULL/empty session_id excluded); ' +
  'stages = sessions (sessions with any telemetry event) → camera_open → auto_optimize_start → auto_optimize_success; ' +
  'window = trailing complete days in America/Los_Angeles (PT calendar days, midnight–midnight, today excluded); ' +
  "scope = app 'photo-recipes' only (telemetry_events is shared with other apps; their rows never count); " +
  'all platforms. Like-for-like only: never compare against raw event counts or distinct-anon_id (user-level) cuts.'

/**
 * Revenue labelling for every purchase figure derived from telemetry:
 * purchase_success rows are first-party telemetry events, NOT a sales ledger.
 */
export const PURCHASE_TELEMETRY_NOTE =
  'purchase_success counts are first-party telemetry events (iOS purchases carry props source=storekit). ' +
  'Web Stripe sales do not emit purchase_success into telemetry, so they are never counted here. ' +
  'App Store Connect is the sales ledger for StoreKit purchases and Stripe is the ledger for web sales — ' +
  'never quote telemetry purchase counts as total sales.'

/** Alternate cut (NOT the canonical funnel): raw event counts, rolling window. */
const FUNNEL_WEB_ACTIVATION = [
  'landing_view',
  'landing_cta_camera',
  'camera_open',
  'auto_optimize_start',
  'auto_optimize_success',
] as const

/** Alternate cut (NOT the canonical funnel): raw event counts, iOS only, rolling window. */
const FUNNEL_IOS_CAPTURE = [
  'camera_open',
  'auto_optimize_success',
  'capture_success',
] as const

/** Alternate cut (NOT the canonical funnel): the monetization funnel, by plan. */
export const FUNNEL_MONETIZATION = [
  'paywall_view',
  'paywall_dismiss',
  'paywall_plan_select',
  'purchase_start',
  'purchase_cancelled',
  'purchase_pending',
  'purchase_failed',
  'purchase_fail', // legacy (iOS ≤ 1.4); superseded by purchase_failed
  'checkout_redirect',
  'purchase_success',
] as const

async function countEvents(
  days: number,
  events: readonly string[],
  platform?: string,
  app: AppScope = null,
): Promise<Record<string, number>> {
  const pool = getMysqlPool()
  const out: Record<string, number> = {}
  for (const e of events) out[e] = 0
  if (!pool) return out
  const inApp = appAnd('app', app)
  try {
    const [rows] = await pool.query(
      `SELECT event, COUNT(*) AS c
       FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL ? DAY)
         AND event IN (${events.map(() => '?').join(',')})
         ${platform ? 'AND platform = ?' : ''}${inApp.and}
       GROUP BY event`,
      platform ? [days, ...events, platform, ...inApp.params] : [days, ...events, ...inApp.params],
    )
    for (const r of rows as Array<{ event: string; c: number }>) {
      out[r.event] = Number(r.c) || 0
    }
  } catch (err) {
    console.warn('[telemetry] funnel count failed:', err instanceof Error ? err.message : err)
  }
  return out
}

async function dauWau(days: number, app: AppScope = null): Promise<{ dau: number; wau: number; events: number }> {
  const pool = getMysqlPool()
  if (!pool) return { dau: 0, wau: 0, events: 0 }
  const inApp = appAnd('app', app)
  try {
    const [[dauRow]] = (await pool.query(
      `SELECT COUNT(DISTINCT anon_id) AS n FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL 1 DAY)${inApp.and}`,
      inApp.params,
    )) as unknown as [Array<{ n: number }>]
    const [[wauRow]] = (await pool.query(
      `SELECT COUNT(DISTINCT anon_id) AS n FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL 7 DAY)${inApp.and}`,
      inApp.params,
    )) as unknown as [Array<{ n: number }>]
    const [[evRow]] = (await pool.query(
      `SELECT COUNT(*) AS n FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL ? DAY)${inApp.and}`,
      [days, ...inApp.params],
    )) as unknown as [Array<{ n: number }>]
    return {
      dau: Number(dauRow?.n) || 0,
      wau: Number(wauRow?.n) || 0,
      events: Number(evRow?.n) || 0,
    }
  } catch {
    return { dau: 0, wau: 0, events: 0 }
  }
}

async function conversionByPlan(days: number, app: AppScope = null) {
  const pool = getMysqlPool()
  if (!pool) return []
  const inApp = appAnd('app', app)
  try {
    const [rows] = await pool.query(
      `SELECT
         COALESCE(JSON_UNQUOTE(JSON_EXTRACT(props_json, '$.plan')), 'unknown') AS plan,
         SUM(event = 'paywall_view') AS paywall_view,
         SUM(event = 'purchase_success') AS purchase_success,
         SUM(event = 'checkout_redirect') AS checkout_redirect
       FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL ? DAY)
         AND event IN ('paywall_view','purchase_success','checkout_redirect','purchase_start','paywall_plan_select')${inApp.and}
       GROUP BY plan`,
      [days, ...inApp.params],
    )
    return rows
  } catch {
    return []
  }
}

/** purchase_success split by props.source (storekit / stripe / unknown), same rolling window as conversionByPlan. */
async function purchaseSuccessBySource(days: number, app: AppScope = null) {
  const pool = getMysqlPool()
  if (!pool) return [] as Array<{ source: string; purchases: number }>
  const inApp = appAnd('app', app)
  try {
    const [rows] = await pool.query(
      `SELECT
         COALESCE(JSON_UNQUOTE(JSON_EXTRACT(props_json, '$.source')), 'unknown') AS source,
         COUNT(*) AS c
       FROM telemetry_events
       WHERE created_at >= (NOW(3) - INTERVAL ? DAY)
         AND event = 'purchase_success'${inApp.and}
       GROUP BY source
       ORDER BY c DESC`,
      [days, ...inApp.params],
    )
    return (rows as Array<{ source: string; c: number }>).map((r) => ({
      source: r.source || 'unknown',
      purchases: Number(r.c) || 0,
    }))
  } catch {
    return []
  }
}

export function telemetryHealthSnippet(): {
  telemetry: boolean
  telemetryMysql: boolean
} {
  return {
    telemetry: true,
    telemetryMysql: isMysqlConfigured() && Boolean(getMysqlPool()),
  }
}


export type ApiErrorLogInput = {
  /** Default api_error; use optimize_error for Auto Optimize / recommend+vision failures. */
  event?: 'api_error' | 'optimize_error'
  route: string
  status: number
  message: string
  method?: string
  platform?: string
  contentLength?: string | number | null
}

function platformFromReq(req: Request): string {
  const hdr = req.headers['x-client-platform']
  const raw = Array.isArray(hdr) ? hdr[0] : hdr
  if (typeof raw === 'string') {
    const p = raw.trim().toLowerCase()
    if (['ios', 'web', 'android', 'server'].includes(p)) return p
  }
  const ua = (req.headers['user-agent'] || '').toLowerCase()
  if (ua.includes('iphone') || ua.includes('ipad') || ua.includes('cfnetwork')) return 'ios'
  if (ua.includes('android')) return 'android'
  return 'server'
}

/**
 * Persist an API/upload failure to telemetry_events (soft no-op without MySQL).
 * Never pass image bytes or raw bodies — message is truncated.
 */
export function logApiError(req: Request | null, info: ApiErrorLogInput): void {
  const event = info.event ?? 'api_error'
  const route = String(info.route || '/').slice(0, 200)
  const message = String(info.message || 'error').slice(0, 200)
  const status = Number(info.status) || 0
  const method = (info.method || req?.method || '').toString().slice(0, 16)
  const platform = info.platform || (req ? platformFromReq(req) : 'server')
  const cl =
    info.contentLength != null
      ? String(info.contentLength).slice(0, 32)
      : req?.headers['content-length']
        ? String(req.headers['content-length']).slice(0, 32)
        : undefined

  const props: Record<string, string | number | boolean> = {
    route,
    status,
    message,
  }
  if (method) props.method = method
  if (cl) props.content_length = cl

  console.error(`[${event}]`, status, method, route, message)

  void insertTelemetry({
    app: 'photo-recipes',
    platform,
    event,
    anon_id: 'server-api-error',
    session_id: null,
    props,
    ip_hash: req ? ipHash(req) : null,
  })
}

export type RecentApiError = {
  createdAt: string
  event: string
  platform: string
  route: string
  status: number | null
  message: string
  method: string | null
  contentLength: string | null
}

/** Recent api_error / optimize_error rows for the admin dashboard. */
export async function fetchRecentApiErrors(
  limit = 40,
  app: AppScope = null,
): Promise<RecentApiError[]> {
  const pool = getMysqlPool()
  if (!pool) return []
  const lim = Math.min(100, Math.max(1, limit))
  const inApp = appAnd('app', app)
  try {
    const [rows] = await pool.query(
      `SELECT created_at, event, platform, props_json
       FROM telemetry_events
       WHERE event IN ('api_error', 'optimize_error')${inApp.and}
       ORDER BY created_at DESC
       LIMIT ?`,
      [...inApp.params, lim],
    )
    return (rows as Array<{
      created_at: Date | string
      event: string
      platform: string
      props_json: unknown
    }>).map((r) => {
      let props: Record<string, unknown> = {}
      const raw = r.props_json
      if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
        props = raw as Record<string, unknown>
      } else if (typeof raw === 'string') {
        try {
          props = JSON.parse(raw) as Record<string, unknown>
        } catch {
          props = {}
        }
      }
      const statusRaw = props.status
      const status =
        typeof statusRaw === 'number'
          ? statusRaw
          : typeof statusRaw === 'string' && Number.isFinite(Number(statusRaw))
            ? Number(statusRaw)
            : null
      const created =
        r.created_at instanceof Date
          ? r.created_at.toISOString()
          : String(r.created_at)
      return {
        createdAt: created,
        event: r.event,
        platform: r.platform,
        route: typeof props.route === 'string' ? props.route : '',
        status,
        message: typeof props.message === 'string' ? props.message : '',
        method: typeof props.method === 'string' ? props.method : null,
        contentLength:
          props.content_length != null ? String(props.content_length) : null,
      }
    })
  } catch (err) {
    console.warn(
      '[telemetry] recent api errors failed:',
      err instanceof Error ? err.message : err,
    )
    return []
  }
}


/** Hourly active users for the admin histogram.
 * Active = COUNT(DISTINCT anon_id) with ≥1 telemetry row in that clock hour
 * (same identity as admin DAU/WAU KPIs). Buckets are integer epoch seconds:
 *   UNIX_TIMESTAMP(created_at) DIV 3600 * 3600
 * so JS keys by number (no Date/string key mismatch) and gap-fills by +3600.
 * created_at is TIMESTAMP(3) on prod; UNIX_TIMESTAMP is session-tz independent.
 * Hours are tz-neutral; the UI labels them in PT (America/Los_Angeles).
 */
export type HourBucket = { bucket: number; users: number }

export const ACTIVE_HISTOGRAM_TIMEZONE = 'America/Los_Angeles'

/** Epoch-second hour buckets ending at the current hour (oldest first). */
export function hourBuckets(hours: number, nowMs = Date.now()): number[] {
  const end = Math.floor(nowMs / 1000 / 3600) * 3600
  const out: number[] = []
  for (let b = end - (hours - 1) * 3600; b <= end; b += 3600) out.push(b)
  return out
}

/** Gap-fill SQL rows onto the bucket grid; keys are numbers on both sides. */
export function fillHourBuckets(
  rows: Array<{ bucket: number | string; users: number | string }>,
  buckets: number[],
): HourBucket[] {
  const byBucket = new Map<number, number>()
  for (const r of rows) {
    const b = Number(r.bucket)
    if (Number.isFinite(b)) byBucket.set(b, Number(r.users) || 0)
  }
  return buckets.map((bucket) => ({ bucket, users: byBucket.get(bucket) ?? 0 }))
}

export async function fetchHourlyActiveUsers(
  hours = 168,
  app: AppScope = null,
): Promise<{
  hours: number
  timezone: string
  definition: string
  series: HourBucket[]
  error?: string
}> {
  const windowHours = Math.min(24 * 30, Math.max(1, Math.floor(hours)))
  const definition =
    `Active users (${appLabel(app)}) = distinct anon_id with ≥1 telemetry event in that hour (UNIX_TIMESTAMP(created_at) DIV 3600 * 3600). Same identity as DAU/WAU KPIs. Axis in PT.`
  const inApp = appAnd('app', app)
  const buckets = hourBuckets(windowHours)
  const base = { hours: windowHours, timezone: ACTIVE_HISTOGRAM_TIMEZONE, definition }
  const zeros = buckets.map((bucket) => ({ bucket, users: 0 }))

  const pool = getMysqlPool()
  if (!pool) return { ...base, series: zeros }

  try {
    // Grouping by the bucket alias is valid under ONLY_FULL_GROUP_BY (prod sql_mode).
    const [rows] = await pool.query(
      `SELECT UNIX_TIMESTAMP(created_at) DIV 3600 * 3600 AS bucket,
              COUNT(DISTINCT anon_id) AS users
       FROM telemetry_events
       WHERE created_at >= FROM_UNIXTIME(?)${inApp.and}
       GROUP BY bucket
       ORDER BY bucket`,
      [buckets[0], ...inApp.params],
    )
    return {
      ...base,
      series: fillHourBuckets(rows as Array<{ bucket: number; users: number }>, buckets),
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err)
    console.warn('[telemetry] hourly active histogram failed:', msg)
    return { ...base, series: zeros, error: 'query_failed' }
  }
}

export function dailyActiveDefinition(app: AppScope): string {
  const who =
    app === REAL_APP
      ? 'real iOS ProTune installs (anon_id, app=photo-recipes, platform=ios, install_devices.is_test=0)'
      : app === null
        ? 'real installs across all apps and platforms (anon_id × app × platform, install_devices.is_test=0)'
        : `real installs of app=${app} on any platform (anon_id × platform, install_devices.is_test=0)`
  const excl =
    app === REAL_APP
      ? 'Excludes web, other apps (FinalCap/omr), server pseudo-ids and iOS build-50 dev builds.'
      : 'Excludes server pseudo-ids and iOS build-50 dev builds.'
  return `DAU = distinct ${who} with ≥1 event that PT calendar day (midnight–midnight America/Los_Angeles, DST-aware). New = install first seen that PT day; returning = first seen earlier. ${excl} anon_id is a per-install UUID in UserDefaults (resets on reinstall).`
}

/** PT (America/Los_Angeles) UTC offset in seconds at epoch `tsSec` (e.g. -25200 PDT). */
export function ptOffsetSec(tsSec: number): number {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: ACTIVE_HISTOGRAM_TIMEZONE,
    hourCycle: 'h23',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
  }).formatToParts(new Date(tsSec * 1000))
  const v = (k: string) => Number(parts.find((x) => x.type === k)?.value)
  const wall = Date.UTC(v('year'), v('month') - 1, v('day'), v('hour'), v('minute'), v('second')) / 1000
  return Math.round((wall - Math.floor(tsSec)) / 60) * 60
}

/**
 * Offset regime for [fromSec, toSec]: PT changes offset at most once in ≤90 days.
 * Returns { switchAt, before, after }; switchAt = first epoch hour using `after`
 * (0 and before===after when no DST transition in range).
 */
export function ptOffsetRegime(fromSec: number, toSec: number) {
  const before = ptOffsetSec(fromSec)
  const after = ptOffsetSec(toSec)
  if (before === after) return { switchAt: 0, before, after }
  let lo = Math.floor(fromSec / 3600)
  let hi = Math.ceil(toSec / 3600)
  while (hi - lo > 1) {
    const mid = Math.floor((lo + hi) / 2)
    if (ptOffsetSec(mid * 3600) === before) lo = mid
    else hi = mid
  }
  return { switchAt: hi * 3600, before, after }
}

/** PT calendar date key as epoch seconds of 00:00 UTC on that date (step 86400, no DST gaps). */
export function ptDayBucket(tsSec: number): number {
  return Math.floor((tsSec + ptOffsetSec(tsSec)) / 86400) * 86400
}

export type DayBucket = { bucket: number; day: string; users: number; newUsers: number; returning: number }

export function dayBuckets(days: number, nowMs = Date.now()): number[] {
  const today = ptDayBucket(Math.floor(nowMs / 1000))
  const out: number[] = []
  for (let b = today - (days - 1) * 86400; b <= today; b += 86400) out.push(b)
  return out
}

export function fillDayBuckets(
  rows: Array<{ bucket: number | string; users: number | string; new_users?: number | string }>,
  buckets: number[],
): DayBucket[] {
  const byBucket = new Map<number, { users: number; newUsers: number }>()
  for (const r of rows) {
    const b = Number(r.bucket)
    if (Number.isFinite(b))
      byBucket.set(b, { users: Number(r.users) || 0, newUsers: Number(r.new_users) || 0 })
  }
  return buckets.map((bucket) => {
    const v = byBucket.get(bucket) ?? { users: 0, newUsers: 0 }
    return {
      bucket,
      day: new Date(bucket * 1000).toISOString().slice(0, 10),
      users: v.users,
      newUsers: v.newUsers,
      returning: Math.max(0, v.users - v.newUsers),
    }
  })
}

/** Daily active users by PT calendar day.
 * bucket = (UNIX_TIMESTAMP(created_at) + pt_offset) DIV 86400 * 86400 → PT date key
 * (epoch of 00:00 UTC on the PT date). pt_offset is computed in Node (prod MySQL
 * has no tz tables) and switches at the DST instant if the window crosses one.
 */
export async function fetchDailyActiveUsers(
  days = 30,
  app: AppScope = REAL_APP,
): Promise<{
  days: number
  timezone: string
  definition: string
  series: DayBucket[]
  error?: string
}> {
  const windowDays = Math.min(90, Math.max(1, Math.floor(days)))
  const definition = dailyActiveDefinition(app)
  const inApp = appAnd('e.app', app)
  const platSql = iosOnlyScope(app) ? " AND e.platform = 'ios'" : ''
  const buckets = dayBuckets(windowDays)
  const base = { days: windowDays, timezone: ACTIVE_HISTOGRAM_TIMEZONE, definition }
  const zeros = fillDayBuckets([], buckets)

  const pool = getMysqlPool()
  if (!pool) return { ...base, series: zeros }

  const nowSec = Math.floor(Date.now() / 1000)
  // PT midnight of the first day ≈ dateKey - offset; pad 1h, extras dropped by the grid.
  const fromSec = buckets[0]! - ptOffsetSec(buckets[0]!) - 3600
  const { switchAt, before, after } = ptOffsetRegime(fromSec, nowSec)
  try {
    const [rows] = await pool.query(
      `SELECT (UNIX_TIMESTAMP(e.created_at)
                + IF(UNIX_TIMESTAMP(e.created_at) >= ?, ?, ?)) DIV 86400 * 86400 AS bucket,
              COUNT(DISTINCT e.anon_id) AS users,
              COUNT(DISTINCT IF(
                (UNIX_TIMESTAMP(d.first_seen_at)
                  + IF(UNIX_TIMESTAMP(d.first_seen_at) >= ?, ?, ?)) DIV 86400
                = (UNIX_TIMESTAMP(e.created_at)
                  + IF(UNIX_TIMESTAMP(e.created_at) >= ?, ?, ?)) DIV 86400,
                e.anon_id, NULL)) AS new_users
       FROM telemetry_events e
       JOIN install_devices d
         ON d.anon_id = e.anon_id AND d.app = e.app AND d.platform = e.platform
       WHERE e.created_at >= FROM_UNIXTIME(?)
         AND d.is_test = 0${platSql}${inApp.and}
       GROUP BY bucket
       ORDER BY bucket`,
      [switchAt, after, before, switchAt, after, before, switchAt, after, before, fromSec, ...inApp.params],
    )
    return {
      ...base,
      series: fillDayBuckets(rows as Array<{ bucket: number; users: number }>, buckets),
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err)
    console.warn('[telemetry] daily active histogram failed:', msg)
    return { ...base, series: zeros, error: 'query_failed' }
  }
}

/** Real epoch seconds of PT midnight on a PT date key (see ptDayBucket). */
export function ptMidnightEpochSec(dayBucketSec: number): number {
  const guess = dayBucketSec - ptOffsetSec(dayBucketSec)
  return dayBucketSec - ptOffsetSec(guess)
}

export type CanonicalFunnelWindow = {
  days: number
  timezone: string
  startSec: number
  endSec: number
  startDay: string
  endDayExclusive: string
}

/**
 * Trailing complete PT days: [PT midnight of (today − days), PT midnight of
 * today). Today is a partial day and is always excluded.
 */
export function canonicalFunnelWindow(
  days: number = CANONICAL_FUNNEL_DAYS,
  nowMs: number = Date.now(),
): CanonicalFunnelWindow {
  const windowDays = Math.min(90, Math.max(1, Math.floor(days) || CANONICAL_FUNNEL_DAYS))
  const todayBucket = ptDayBucket(Math.floor(nowMs / 1000))
  const startDayBucket = todayBucket - windowDays * 86400
  return {
    days: windowDays,
    timezone: CANONICAL_FUNNEL_TIMEZONE,
    startSec: ptMidnightEpochSec(startDayBucket),
    endSec: ptMidnightEpochSec(todayBucket),
    startDay: new Date(startDayBucket * 1000).toISOString().slice(0, 10),
    endDayExclusive: new Date(todayBucket * 1000).toISOString().slice(0, 10),
  }
}

export type CanonicalFunnel = {
  name: 'canonical'
  unit: 'distinct session_id'
  timezone: string
  days: number
  windowStart: string
  windowEndExclusive: string
  windowStartDay: string
  windowEndDayExclusive: string
  definition: string
  stages: readonly string[]
  counts: Record<CanonicalFunnelStage, number>
  conversions: {
    sessionsToCamera: number | null
    cameraToOptimizeStart: number | null
    optimizeStartToSuccess: number | null
  }
  error?: string
}

const ratio = (a: number, b: number): number | null => (b > 0 ? a / b : null)

export type SessionStageStep = {
  stage: string
  sessions: number
  /** sessions(this stage) / sessions(previous stage); null for the first stage or when the previous stage is 0. */
  conversionFromPrev: number | null
  /** sessions(this stage) / sessions(first stage); null for the first stage or when the first stage is 0. */
  conversionFromFirst: number | null
}

export type SessionStageFunnel = {
  unit: 'distinct session_id'
  timezone: string
  days: number
  windowStart: string
  windowEndExclusive: string
  windowStartDay: string
  windowEndDayExclusive: string
  stages: readonly string[]
  counts: Record<string, number>
  steps: SessionStageStep[]
  error?: string
}

/**
 * Generic distinct-session stage funnel over telemetry_events — the counting
 * engine behind the canonical ProTune funnel, parameterized by stage list
 * and app scope. The pseudo-stage 'sessions' counts sessions with ANY event;
 * every other stage counts distinct session_id rows carrying that event.
 * Other apps' funnels (e.g. FinalCap, app='finalcap' — see
 * server/finalcapFunnels.ts) reuse this engine with their own stage lists;
 * numbers for any scope/stage list other than the canonical ones are NOT
 * the canonical funnel. Event names are always bound parameters — only the
 * number of count columns varies with the stage list.
 */
export async function fetchSessionStageFunnel(
  days: number,
  app: AppScope,
  stages: readonly string[],
  nowMs: number = Date.now(),
  poolArg?: ReturnType<typeof getMysqlPool>,
): Promise<SessionStageFunnel> {
  const w = canonicalFunnelWindow(days, nowMs)
  const counts: Record<string, number> = {}
  for (const s of stages) counts[s] = 0
  const base: SessionStageFunnel = {
    unit: 'distinct session_id',
    timezone: w.timezone,
    days: w.days,
    windowStart: new Date(w.startSec * 1000).toISOString(),
    windowEndExclusive: new Date(w.endSec * 1000).toISOString(),
    windowStartDay: w.startDay,
    windowEndDayExclusive: w.endDayExclusive,
    stages,
    counts,
    steps: stages.map((stage) => ({
      stage,
      sessions: 0,
      conversionFromPrev: null,
      conversionFromFirst: null,
    })),
  }
  const pool = poolArg === undefined ? getMysqlPool() : poolArg
  if (!pool) return base
  const eventStages = stages.filter((s) => s !== 'sessions')
  const inApp = appAnd('app', app)
  try {
    const selectCols = eventStages
      .map((_, i) => `COUNT(DISTINCT IF(event = ?, session_id, NULL)) AS s${i}`)
      .join(',\n         ')
    const [[row]] = (await pool.query(
      `SELECT
         COUNT(DISTINCT session_id) AS sessions${eventStages.length ? `,\n         ${selectCols}` : ''}
       FROM telemetry_events
       WHERE session_id IS NOT NULL AND session_id <> ''
         AND created_at >= FROM_UNIXTIME(?) AND created_at < FROM_UNIXTIME(?)${inApp.and}
         AND ${excludeDevTelemetrySql('')}`,
      [...eventStages, w.startSec, w.endSec, ...inApp.params],
    )) as unknown as [Array<Record<string, number>>]
    if (row) {
      let ei = 0
      for (const s of stages) {
        counts[s] = s === 'sessions' ? Number(row.sessions) || 0 : Number(row[`s${ei++}`]) || 0
      }
    }
    const first = stages.length ? counts[stages[0]!]! : 0
    const steps = stages.map((stage, i) => ({
      stage,
      sessions: counts[stage]!,
      conversionFromPrev: i === 0 ? null : ratio(counts[stage]!, counts[stages[i - 1]!]!),
      conversionFromFirst: i === 0 ? null : ratio(counts[stage]!, first),
    }))
    return { ...base, counts, steps }
  } catch (err) {
    console.warn('[telemetry] stage funnel failed:', err instanceof Error ? err.message : err)
    return { ...base, error: 'query_failed' }
  }
}

/**
 * The canonical funnel (see CANONICAL_FUNNEL_DEFINITION). All platforms.
 * App scope defaults to REAL_APP ('photo-recipes') — the canonical funnel is
 * ProTune-only by definition; callers pass another scope (or null = all apps)
 * only explicitly, and numbers produced that way are not the canonical funnel.
 */
export async function fetchCanonicalFunnel(
  days: number = CANONICAL_FUNNEL_DAYS,
  app: AppScope = REAL_APP,
  nowMs: number = Date.now(),
): Promise<CanonicalFunnel> {
  const f = await fetchSessionStageFunnel(days, app, CANONICAL_FUNNEL_STAGES, nowMs)
  const counts: Record<CanonicalFunnelStage, number> = {
    sessions: f.counts.sessions ?? 0,
    camera_open: f.counts.camera_open ?? 0,
    auto_optimize_start: f.counts.auto_optimize_start ?? 0,
    auto_optimize_success: f.counts.auto_optimize_success ?? 0,
  }
  return {
    name: 'canonical',
    unit: f.unit,
    timezone: f.timezone,
    days: f.days,
    windowStart: f.windowStart,
    windowEndExclusive: f.windowEndExclusive,
    windowStartDay: f.windowStartDay,
    windowEndDayExclusive: f.windowEndDayExclusive,
    definition: CANONICAL_FUNNEL_DEFINITION,
    stages: CANONICAL_FUNNEL_STAGES,
    counts,
    conversions: {
      sessionsToCamera: ratio(counts.camera_open, counts.sessions),
      cameraToOptimizeStart: ratio(counts.auto_optimize_start, counts.camera_open),
      optimizeStartToSuccess: ratio(counts.auto_optimize_success, counts.auto_optimize_start),
    },
    ...(f.error ? { error: f.error } : {}),
  }
}

export function mountTelemetryRoutes(app: Express) {
  app.post('/api/telemetry', (req: Request, res: Response) => {
    void (async () => {
      const body = (req.body ?? {}) as Record<string, unknown>
      const event = typeof body.event === 'string' ? body.event.trim() : ''
      if (!event) {
        res.status(400).json({ error: 'missing_event' })
        return
      }
      const anon =
        typeof body.anon_id === 'string' ? body.anon_id.trim().slice(0, MAX_ANON) : ''
      if (!anon || anon.length < 8) {
        res.status(400).json({ error: 'anon_id_required' })
        return
      }
      const platformRaw =
        typeof body.platform === 'string' ? body.platform.trim().toLowerCase() : 'web'
      const platform = ['ios', 'web', 'android', 'server'].includes(platformRaw)
        ? platformRaw
        : 'web'
      const session_id =
        typeof body.session_id === 'string'
          ? body.session_id.trim().slice(0, MAX_SESSION) || null
          : null
      const appName =
        typeof body.app === 'string' && body.app.trim()
          ? body.app.trim().slice(0, 64)
          : 'photo-recipes'
      const props = sanitizeProps(body.props)

      const stored = await insertTelemetry({
        app: appName,
        platform,
        event,
        anon_id: anon,
        session_id,
        props,
        ip_hash: ipHash(req),
      })

      res.status(202).json({
        ok: true,
        stored,
        mysql: isMysqlConfigured(),
      })
    })()
  })

  app.get('/api/telemetry/funnels', (req: Request, res: Response) => {
    void (async () => {
      if (!readKeyOk(req)) {
        res.status(401).json({ error: 'unauthorized', hint: 'X-Telemetry-Read-Key or ?key=' })
        return
      }
      const days = Math.min(90, Math.max(1, Number(req.query.days) || 7))
      // Optional ?app=<name>; absent = photo-recipes (REAL_APP), the canonical
      // ProTune scope — telemetry_events is shared with other apps, so the old
      // all-apps default mixed their sessions/purchases into every figure.
      // `all` (every app) or another app name only when passed explicitly.
      const parsedApp = parseAppParam(req.query.app, REAL_APP)
      if (!parsedApp.ok) {
        res.status(400).json({ error: 'invalid_app' })
        return
      }
      const app = parsedApp.app
      const [canonical, webActivation, iosCapture, monetization, activity, byPlan, purchasesBySource] =
        await Promise.all([
          fetchCanonicalFunnel(days, app),
          countEvents(days, FUNNEL_WEB_ACTIVATION, undefined, app),
          countEvents(days, FUNNEL_IOS_CAPTURE, 'ios', app),
          countEvents(days, FUNNEL_MONETIZATION, undefined, app),
          dauWau(days, app),
          conversionByPlan(days, app),
          purchaseSuccessBySource(days, app),
        ])
      res.json({
        ok: true,
        days,
        app: app ?? 'all',
        mysql: isMysqlConfigured() && Boolean(getMysqlPool()),
        activity,
        revenueNote: PURCHASE_TELEMETRY_NOTE,
        canonicalFunnel: canonical,
        funnels: {
          canonical,
          purchase_success_by_source: purchasesBySource,
          // Alternate cuts below — NOT the canonical funnel. They are raw
          // event counts over a rolling NOW()-window (activity/byPlan are
          // user-level, distinct anon_id). Never compare them against
          // `canonical`; see docs/telemetry-funnels.md.
          web_activation: webActivation,
          ios_capture: iosCapture,
          monetization,
          conversion_by_plan: byPlan,
        },
        alternateCuts: {
          web_activation:
            'Alternate cut: raw event counts, rolling window, all platforms — not the canonical funnel.',
          ios_capture:
            'Alternate cut: raw event counts, rolling window, iOS only — not the canonical funnel.',
          monetization:
            'Alternate cut: monetization funnel by plan, raw event counts, rolling window — not the canonical funnel. purchase_success figures are first-party telemetry events only — see revenueNote.',
          activity:
            'Alternate cut: user-level activity (distinct anon_id), rolling window — not the canonical funnel.',
        },
      })
    })()
  })
}
