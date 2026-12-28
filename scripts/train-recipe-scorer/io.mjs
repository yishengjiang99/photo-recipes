/**
 * Load telemetry rows from JSON / JSONL dumps or MySQL.
 *
 * Accepted row shapes:
 * - { event, created_at, props }
 * - { event, created_at, props_json }   // MySQL telemetry_events
 * - { event, ts, props }
 */
import { readFileSync } from 'node:fs'
import { PIPELINE_EVENTS } from './contract.mjs'

export function parseTime(value) {
  if (value == null || value === '') return null
  if (typeof value === 'number' && Number.isFinite(value)) {
    return value < 1e12 ? value * 1000 : value
  }
  const ms = Date.parse(String(value))
  return Number.isFinite(ms) ? ms : null
}

export function parseProps(raw) {
  if (raw == null) return {}
  if (typeof raw === 'object' && !Array.isArray(raw)) return raw
  if (typeof raw === 'string') {
    const trimmed = raw.trim()
    if (!trimmed) return {}
    try {
      const parsed = JSON.parse(trimmed)
      return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {}
    } catch {
      return {}
    }
  }
  return {}
}

/** Unstamped local / CI / simulator iOS binaries report CFBundleVersion 50. */
export const UNSTAMPED_IOS_DEV_BUILD = '50'

export function isDevTelemetry(props) {
  const build = propString(props, 'build')
  if (build === UNSTAMPED_IOS_DEV_BUILD) return true
  const tagged = propString(props, 'is_test').toLowerCase()
  return tagged === '1' || tagged === 'true'
}

export function normalizeEvent(row) {
  if (!row || typeof row !== 'object') return null
  const event = String(row.event || '').trim()
  if (!event) return null
  const props = parseProps(row.props ?? row.props_json)
  if (isDevTelemetry(props)) return null
  const t = parseTime(row.created_at ?? row.ts ?? row.timestamp ?? row.t)
  return { event, t, props, raw: row }
}

export function loadEventsFromText(text) {
  const trimmed = text.trim()
  if (!trimmed) return []
  if (trimmed.startsWith('[')) {
    const arr = JSON.parse(trimmed)
    if (!Array.isArray(arr)) throw new Error('JSON telemetry dump must be an array')
    return arr.map(normalizeEvent).filter(Boolean)
  }
  const events = []
  for (const [i, line] of trimmed.split(/\r?\n/).entries()) {
    if (!line.trim()) continue
    try {
      const ev = normalizeEvent(JSON.parse(line))
      if (ev) events.push(ev)
    } catch (err) {
      throw new Error(`JSONL parse error on line ${i + 1}: ${err.message}`)
    }
  }
  return events
}

export function loadEventsFromFile(path) {
  return loadEventsFromText(readFileSync(path, 'utf8'))
}

export function propString(props, key) {
  const v = props?.[key]
  if (v == null) return ''
  return String(v)
}

export function propNumber(props, key) {
  const v = props?.[key]
  if (v == null || v === '') return null
  const n = typeof v === 'number' ? v : Number(String(v).replace(/^\+/, ''))
  return Number.isFinite(n) ? n : null
}

export async function loadEventsFromMysql({ days = 30, app = 'photo-recipes' } = {}) {
  const mysql = await import('mysql2/promise')
  const dotenv = await import('dotenv')
  const path = await import('node:path')
  const { fileURLToPath } = await import('node:url')
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
  dotenv.config({ path: path.join(root, '.env') })

  let config
  if (process.env.MYSQL_URL?.trim()) config = process.env.MYSQL_URL.trim()
  else if (process.env.MYSQL_HOST?.trim() && process.env.MYSQL_DATABASE?.trim()) {
    config = {
      host: process.env.MYSQL_HOST.trim(),
      port: Number(process.env.MYSQL_PORT || 3306),
      user: process.env.MYSQL_USER?.trim() || 'root',
      password: process.env.MYSQL_PASSWORD ?? '',
      database: process.env.MYSQL_DATABASE.trim(),
    }
  } else {
    throw new Error('MYSQL_URL or MYSQL_HOST+MYSQL_DATABASE required for --mysql')
  }

  const conn = await mysql.createConnection(config)
  try {
    const placeholders = PIPELINE_EVENTS.map(() => '?').join(',')
    const [rows] = await conn.query(
      `SELECT event, created_at, props_json
         FROM telemetry_events
        WHERE app = ?
          AND event IN (${placeholders})
          AND created_at >= (NOW() - INTERVAL ? DAY)
        ORDER BY created_at ASC, id ASC`,
      [app, ...PIPELINE_EVENTS, days],
    )
    return rows.map(normalizeEvent).filter(Boolean)
  } finally {
    await conn.end()
  }
}

export function parseArgv(argv) {
  const out = { _: [] }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--') {
      out._.push(...argv.slice(i + 1))
      break
    }
    if (a.startsWith('--')) {
      const key = a.slice(2)
      const next = argv[i + 1]
      if (next == null || next.startsWith('--')) out[key] = true
      else {
        out[key] = next
        i++
      }
    } else out._.push(a)
  }
  return out
}
