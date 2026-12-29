/**
 * Push Experiment 1 — per-user prefs + APNs token registry (file-backed).
 * Store path: server/data/push-prefs.json (gitignored like entitlements/waitlist).
 */
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { isValidApnsDeviceToken } from './apns.ts'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const DATA_DIR = path.resolve(__dirname, 'data')
const STORE_PATH = path.join(DATA_DIR, 'push-prefs.json')

function storePath(): string {
  const override = process.env.PUSH_PREFS_PATH?.trim()
  return override || STORE_PATH
}


/** Default quiet hours (user local): 21:00–07:00 */
export const DEFAULT_QUIET = { start: '21:00', end: '07:00' } as const
export const DEFAULT_WEEKLY_CAP_FREE = 3
export const DEFAULT_WEEKLY_CAP_PRO = 5
/** Minutes before shoot window start to send the brief (inclusive window). */
export const BRIEF_LEAD_MIN = 60
export const BRIEF_LEAD_MAX = 90

export type ApnsEnvironment = 'sandbox' | 'production'

export type ApnsDeviceToken = {
  token: string
  platform: 'ios'
  bundleId: string
  environment: ApnsEnvironment
  appVersion?: string
  updatedAt: string
}

export type ShootWindow = {
  /** Local wall-clock HH:MM */
  start: string
  end: string
  /** Optional: weekdays 0=Sun … 6=Sat; omit = every day */
  daysOfWeek?: number[]
}

export type QuietHours = {
  start: string
  end: string
}

export type PushPrefs = {
  guestId: string
  shootWindow: ShootWindow | null
  quietHours: QuietHours
  /** User override; null → use Free/Pro defaults at send time */
  weeklyCap: number | null
  pushOptIn: boolean
  apnsDeviceTokens: ApnsDeviceToken[]
  /** Explicit holdout override; if true, never treat even when flag on */
  experimentHoldout: boolean
  /** IANA timezone, e.g. America/Los_Angeles */
  timezone: string
  /** ISO timestamps of Exp1 briefs sent this UTC week (for caps) */
  sentThisWeek: string[]
  /** Last Exp1 brief send ISO (dedupe same window) */
  lastBriefAt: string | null
  /** ISO when pushOptIn first became true (D1 / come-shoot timing) */
  optedInAt: string | null
  /** Last come-shoot / D1 nudge ISO (daily dedupe) */
  lastNudgeAt: string | null
  /** Copy of the last come-shoot / D1 nudge actually sent (rotation: never repeat it back-to-back) */
  lastNudgeCopy: { title: string; body: string } | null
  /**
   * Lifecycle: the app's anonymous telemetry install id (Analytics.anonId), sent with
   * /api/push/register so segments can read this install's first-party event counts.
   */
  telemetryAnonId?: string | null
  /**
   * Guideline 4.5.4: promotional pushes (re-engagement, offers, announcements) need an
   * explicit in-app opt-in. Default false; toggled in Settings → Notifications.
   */
  marketingOptIn?: boolean
  marketingOptInChangedAt?: string | null
  updatedAt: string
}

type Store = {
  prefs: Record<string, PushPrefs>
}

function ensureDataDir() {
  if (!fs.existsSync(DATA_DIR)) fs.mkdirSync(DATA_DIR, { recursive: true })
}

function emptyStore(): Store {
  return { prefs: {} }
}

function readStore(): Store {
  ensureDataDir()
  try {
    if (!fs.existsSync(storePath())) return emptyStore()
    const raw = fs.readFileSync(storePath(), 'utf8')
    const parsed = JSON.parse(raw) as Partial<Store>
    return { prefs: parsed.prefs ?? {} }
  } catch {
    return emptyStore()
  }
}

function writeStore(store: Store) {
  ensureDataDir()
  const tmp = `${storePath()}.${process.pid}.tmp`
  fs.writeFileSync(tmp, JSON.stringify(store, null, 2), 'utf8')
  fs.renameSync(tmp, storePath())
}

function defaultPrefs(guestId: string): PushPrefs {
  const now = new Date().toISOString()
  return {
    guestId,
    shootWindow: null,
    quietHours: { ...DEFAULT_QUIET },
    weeklyCap: null,
    pushOptIn: false,
    apnsDeviceTokens: [],
    experimentHoldout: false,
    timezone: 'UTC',
    sentThisWeek: [],
    lastBriefAt: null,
    optedInAt: null,
    lastNudgeAt: null,
    lastNudgeCopy: null,
    telemetryAnonId: null,
    marketingOptIn: false,
    marketingOptInChangedAt: null,
    updatedAt: now,
  }
}

export function getPushPrefs(guestId: string): PushPrefs {
  const store = readStore()
  return store.prefs[guestId] ?? defaultPrefs(guestId)
}

export function listAllPushPrefs(): PushPrefs[] {
  return Object.values(readStore().prefs)
}

const HHMM = /^([01]\d|2[0-3]):([0-5]\d)$/

function parseHHMM(s: unknown): string | null {
  if (typeof s !== 'string' || !HHMM.test(s.trim())) return null
  return s.trim()
}

export function updatePushPrefs(
  guestId: string,
  patch: Partial<{
    shootWindow: ShootWindow | null
    quietHours: QuietHours
    weeklyCap: number | null
    pushOptIn: boolean
    experimentHoldout: boolean
    timezone: string
    marketingOptIn: boolean
  }>,
): PushPrefs {
  const store = readStore()
  const prev = store.prefs[guestId] ?? defaultPrefs(guestId)
  const next: PushPrefs = { ...prev, guestId, updatedAt: new Date().toISOString() }

  if ('shootWindow' in patch) {
    if (patch.shootWindow === null) {
      next.shootWindow = null
    } else if (patch.shootWindow) {
      const start = parseHHMM(patch.shootWindow.start)
      const end = parseHHMM(patch.shootWindow.end)
      if (!start || !end) throw new Error('shootWindow.start/end must be HH:MM (24h)')
      const days = patch.shootWindow.daysOfWeek
      if (days !== undefined) {
        if (
          !Array.isArray(days) ||
          !days.every((d) => Number.isInteger(d) && d >= 0 && d <= 6)
        ) {
          throw new Error('shootWindow.daysOfWeek must be integers 0–6')
        }
      }
      next.shootWindow = {
        start,
        end,
        ...(days && days.length ? { daysOfWeek: [...days] } : {}),
      }
    }
  }

  if (patch.quietHours) {
    const start = parseHHMM(patch.quietHours.start)
    const end = parseHHMM(patch.quietHours.end)
    if (!start || !end) throw new Error('quietHours.start/end must be HH:MM (24h)')
    next.quietHours = { start, end }
  }

  if ('weeklyCap' in patch) {
    if (patch.weeklyCap === null) {
      next.weeklyCap = null
    } else if (
      typeof patch.weeklyCap === 'number' &&
      Number.isInteger(patch.weeklyCap) &&
      patch.weeklyCap >= 0 &&
      patch.weeklyCap <= 21
    ) {
      next.weeklyCap = patch.weeklyCap
    } else {
      throw new Error('weeklyCap must be integer 0–21 or null')
    }
  }

  if (typeof patch.pushOptIn === 'boolean') {
    if (patch.pushOptIn && !prev.pushOptIn && !prev.optedInAt) {
      next.optedInAt = new Date().toISOString()
    }
    next.pushOptIn = patch.pushOptIn
  }
  if (typeof patch.experimentHoldout === 'boolean') {
    next.experimentHoldout = patch.experimentHoldout
  }
  if (typeof patch.marketingOptIn === 'boolean' && patch.marketingOptIn !== Boolean(prev.marketingOptIn)) {
    next.marketingOptIn = patch.marketingOptIn
    next.marketingOptInChangedAt = new Date().toISOString()
  }
  if (typeof patch.timezone === 'string' && patch.timezone.trim()) {
    // Basic validation — Intl will throw on bogus zones at format time
    const tz = patch.timezone.trim()
    try {
      Intl.DateTimeFormat('en-US', { timeZone: tz }).format(new Date())
      next.timezone = tz
    } catch {
      throw new Error(`Invalid timezone: ${tz}`)
    }
  }

  store.prefs[guestId] = next
  writeStore(store)
  return next
}

const EXPECTED_BUNDLE = 'com.ragnus.mvp'

export function registerApnsToken(
  guestId: string,
  input: {
    token: string
    platform: string
    bundleId: string
    environment: string
    appVersion?: string
    /** IANA zone from the device (TimeZone.current) — avoids storing guests as UTC. */
    timezone?: string
    /** Optional: anonymous telemetry install id (lifecycle segments). */
    anonId?: string
  },
): PushPrefs {
  if (input.platform !== 'ios') throw new Error('platform must be "ios"')
  const token = typeof input.token === 'string' ? input.token.trim() : ''
  if (!isValidApnsDeviceToken(token)) {
    throw new Error('token must be even-length hex device token (≥64 chars)')
  }
  const bundleId =
    typeof input.bundleId === 'string' ? input.bundleId.trim() : ''
  if (bundleId !== EXPECTED_BUNDLE) {
    throw new Error(`bundleId must be ${EXPECTED_BUNDLE}`)
  }
  if (input.environment !== 'sandbox' && input.environment !== 'production') {
    throw new Error('environment must be "sandbox" or "production"')
  }

  const store = readStore()
  const prev = store.prefs[guestId] ?? defaultPrefs(guestId)
  const entry: ApnsDeviceToken = {
    token: token.toLowerCase(),
    platform: 'ios',
    bundleId,
    environment: input.environment,
    ...(typeof input.appVersion === 'string' && input.appVersion.trim()
      ? { appVersion: input.appVersion.trim() }
      : {}),
    updatedAt: new Date().toISOString(),
  }
  const others = prev.apnsDeviceTokens.filter((t) => t.token !== entry.token)
  const tz = normalizeTimezone(input.timezone)
  const anon = normalizeAnonId(input.anonId)
  const next: PushPrefs = {
    ...prev,
    ...(tz ? { timezone: tz } : {}),
    ...(anon ? { telemetryAnonId: anon } : {}),
    guestId,
    apnsDeviceTokens: [...others, entry],
    // Registering a real device token implies opt-in for Exp1 (iOS also PUTs prefs).
    pushOptIn: true,
    optedInAt: prev.optedInAt ?? new Date().toISOString(),
    lastNudgeAt: prev.lastNudgeAt ?? null,
    updatedAt: new Date().toISOString(),
  }
  store.prefs[guestId] = next
  writeStore(store)
  return next
}

/** Anonymous telemetry install id: UUID-ish token only; anything else → null (keep prior). */
export function normalizeAnonId(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const v = raw.trim()
  return /^[A-Za-z0-9-]{8,64}$/.test(v) ? v : null
}

/** Valid IANA zone → trimmed id; anything else → null (keep prior). */
export function normalizeTimezone(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const tz = raw.trim()
  if (!tz || tz.length > 64) return null
  try {
    Intl.DateTimeFormat('en-US', { timeZone: tz }).format(new Date())
    return tz
  } catch {
    return null
  }
}

/** Remove a token from one guest (unregister / smoke cleanup). Returns remaining count. */
export function removeApnsToken(guestId: string, token: string): number {
  const store = readStore()
  const prev = store.prefs[guestId]
  if (!prev) return 0
  const t = token.trim().toLowerCase()
  const remaining = prev.apnsDeviceTokens.filter((x) => x.token !== t)
  if (remaining.length !== prev.apnsDeviceTokens.length) {
    store.prefs[guestId] = {
      ...prev,
      apnsDeviceTokens: remaining,
      updatedAt: new Date().toISOString(),
    }
    writeStore(store)
  }
  return remaining.length
}

/** Drop a dead token from every guest (APNs BadDeviceToken / Unregistered). */
export function removeApnsTokenEverywhere(token: string): number {
  const store = readStore()
  const t = token.trim().toLowerCase()
  let removed = 0
  for (const [gid, p] of Object.entries(store.prefs)) {
    const remaining = p.apnsDeviceTokens.filter((x) => x.token !== t)
    if (remaining.length !== p.apnsDeviceTokens.length) {
      removed += p.apnsDeviceTokens.length - remaining.length
      store.prefs[gid] = { ...p, apnsDeviceTokens: remaining, updatedAt: new Date().toISOString() }
    }
  }
  if (removed) writeStore(store)
  return removed
}

/** UTC ISO week key YYYY-Www */
export function utcWeekKey(d = new Date()): string {
  const date = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()))
  const dayNum = date.getUTCDay() || 7
  date.setUTCDate(date.getUTCDate() + 4 - dayNum)
  const yearStart = new Date(Date.UTC(date.getUTCFullYear(), 0, 1))
  const weekNo = Math.ceil(((date.getTime() - yearStart.getTime()) / 86400000 + 1) / 7)
  return `${date.getUTCFullYear()}-W${String(weekNo).padStart(2, '0')}`
}

export function pruneSentThisWeek(prefs: PushPrefs, now = new Date()): string[] {
  const key = utcWeekKey(now)
  return (prefs.sentThisWeek || []).filter((iso) => {
    try {
      return utcWeekKey(new Date(iso)) === key
    } catch {
      return false
    }
  })
}

export function recordBriefSent(guestId: string, at = new Date()): PushPrefs {
  const store = readStore()
  const prev = store.prefs[guestId] ?? defaultPrefs(guestId)
  const iso = at.toISOString()
  const sentThisWeek = [...pruneSentThisWeek(prev, at), iso]
  const next: PushPrefs = {
    ...prev,
    guestId,
    sentThisWeek,
    lastBriefAt: iso,
    updatedAt: iso,
  }
  store.prefs[guestId] = next
  writeStore(store)
  return next
}

/** Record a come-shoot / D1 nudge (counts toward weekly cap + daily dedupe). When the sent copy is
 * passed, it is kept as lastNudgeCopy so the next nudge can rotate away from it. */
export function recordNudgeSent(guestId: string, at = new Date(), copy?: { title: string; body: string }): PushPrefs {
  const store = readStore()
  const prev = store.prefs[guestId] ?? defaultPrefs(guestId)
  const iso = at.toISOString()
  const sentThisWeek = [...pruneSentThisWeek(prev, at), iso]
  const next: PushPrefs = {
    ...prev,
    guestId,
    sentThisWeek,
    lastNudgeAt: iso,
    lastNudgeCopy: copy ? { title: copy.title, body: copy.body } : prev.lastNudgeCopy,
    lastBriefAt: prev.lastBriefAt,
    updatedAt: iso,
  }
  store.prefs[guestId] = next
  writeStore(store)
  return next
}

export function publicPrefsView(p: PushPrefs) {
  return {
    guestId: p.guestId,
    shootWindow: p.shootWindow,
    quietHours: p.quietHours,
    weeklyCap: p.weeklyCap,
    pushOptIn: p.pushOptIn,
    experimentHoldout: p.experimentHoldout,
    timezone: p.timezone,
    tokenCount: p.apnsDeviceTokens.length,
    sentThisWeekCount: pruneSentThisWeek(p).length,
    lastBriefAt: p.lastBriefAt,
    optedInAt: p.optedInAt ?? null,
    lastNudgeAt: p.lastNudgeAt ?? null,
    marketingOptIn: Boolean(p.marketingOptIn),
    activityLinked: Boolean(p.telemetryAnonId),
    updatedAt: p.updatedAt,
  }
}

/** Test-only: wipe prefs file (use with PUSH_PREFS_PATH isolation). */
export function clearPushPrefsStoreForTests() {
  const p = storePath()
  try {
    if (fs.existsSync(p)) fs.unlinkSync(p)
  } catch {
    /* ignore */
  }
}
