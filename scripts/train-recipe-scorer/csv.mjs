import { CSV_COLUMNS, FEATURE_DIM } from './contract.mjs'

export function formatCsv(rows) {
  const lines = [CSV_COLUMNS.join(',')]
  for (const row of rows) {
    if (!row.include || !row.label) continue
    if (!row.features || row.features.length !== FEATURE_DIM) continue
    const feats = row.features.map((v) => Number(v).toFixed(4)).join(',')
    lines.push(`${feats},${row.label},${Number(row.weight).toFixed(6)}`)
  }
  return `${lines.join('\n')}\n`
}

export function parseCsv(text) {
  const lines = text.trim().split(/\r?\n/)
  if (!lines.length) return []
  const header = lines[0].split(',')
  const labelIdx = header.indexOf('label')
  const weightIdx = header.indexOf('weight')
  if (labelIdx < 0) throw new Error('CSV missing label column')
  const rows = []
  for (const line of lines.slice(1)) {
    if (!line.trim()) continue
    const cols = line.split(',')
    const features = cols.slice(0, FEATURE_DIM).map(Number)
    rows.push({
      features,
      label: cols[labelIdx],
      weight: weightIdx >= 0 ? Number(cols[weightIdx]) : 1,
    })
  }
  return rows
}

export function formatMetaJsonl(rows) {
  return rows
    .filter((r) => r.include)
    .map((r) =>
      JSON.stringify({
        run_id: r.runId,
        label: r.label,
        applied_recipe_id: r.appliedRecipeId,
        rule: r.rule,
        rule_weight: r.ruleWeight,
        ipw: r.ipw ?? 1,
        propensity: r.propensity ?? null,
        propensity_source: r.propensitySource ?? null,
        weight: r.weight,
        features_v: r.featuresV,
        coach_only: r.coachOnly,
        top3: r.top3,
      }),
    )
    .join('\n') + (rows.some((r) => r.include) ? '\n' : '')
}
