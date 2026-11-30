// Piggery Evaluator - the visit score, in JavaScript.
//
// A copy of the scoring in lib/constants/visit_template.dart, for scripts
// that run on a laptop (rescore_visits.mjs now, the legacy visit import
// next). The phone stays the source of truth: if a rule changes there,
// change it here too, or a rescore would put the old rule back.
//
// Rules as of 30 Nov 2026 (EO feedback):
//   - a point for every green OR amber answer (Housing "Fair" counts);
//   - out of the SCORED questions that were ANSWERED: a blank question
//     is left out of both sides, so it can never pull a score down;
//   - not scored at all: Population, Recommendations, Monthly sales to
//     FCL, Commercial feeds, Follows FCL feeding programme, Source of
//     breeds, Synchronisation, Uses AI.

/** Checklist sections: each row's id -> the stored values that earn a point.
 *  A row missing here isn't scored; a stored value not listed for its row
 *  and not in `fails` is treated as unanswered, as the phone does. */
const CHECKLISTS = {
  biosecurity: yesNo(['wheel_dip', 'foot_bath', 'shower_area', 'ppe']),
  herd_health: Object.fromEntries(
    ['piglets', 'weaners', 'growers', 'sow_condition', 'parasite_control']
      .map((id) => [id, { earns: ['okay'], fails: ['needs_attention'] }]),
  ),
  records: yesNo(['sow_id', 'pen', 'vaccination', 'treatment', 'feeding']),
  feeds: {
    ...yesNo(['fcl_feeds', 'piglets_fed', 'water_24_7']),
    // Swill: "No" is the good answer (ASF risk).
    swill: { earns: [false], fails: [true] },
    // commercial and fcl_program: recorded, not scored (30 Nov).
  },
  housing: Object.fromEntries(
    ['structures', 'creep_area', 'ventilation', 'spacing', 'feeders', 'hygiene', 'waste']
      .map((id) => [id, { earns: ['good', 'fair'], fails: ['poor'] }]),
  ),
  // Only the replacement programme is scored in Breeding since 30 Nov.
  breeding: yesNo(['replacement_program', 'synchronization']),
};

function yesNo(ids) {
  return Object.fromEntries(ids.map((id) => [id, { earns: [true], fails: [false] }]));
}

/** Production KPIs that have a target. Monthly sales has none: never scored. */
const KPIS = {
  born_alive: 'higher',
  pre_wean_mortality_pct: 'lower',
  post_wean_mortality_pct: 'lower',
  weaning_age_days: 'lower',
  weaning_weight_kg: 'higher',
  slaughter_age_weeks: 'lower',
  finish_weight_kg: 'higher',
  pigs_per_sow_year: 'higher',
};

const isNum = (v) => typeof v === 'number' && Number.isFinite(v);

function scoreChecklist(rows, data) {
  let good = 0;
  let of = 0;
  if (!data || typeof data !== 'object') return { good, of };
  for (const [id, rule] of Object.entries(rows)) {
    const v = data[id];
    if (rule.earns.includes(v)) { good++; of++; } else if (rule.fails.includes(v)) { of++; }
  }
  return { good, of };
}

function scoreProduction(data, targets) {
  let good = 0;
  let of = 0;
  if (!data || typeof data !== 'object') return { good, of };
  for (const [id, way] of Object.entries(KPIS)) {
    const actual = data[id];
    const target = targets?.[id];
    // The visit's own targets snapshot, never today's settings: a visit
    // is judged against the targets it was done under.
    if (!isNum(actual) || !isNum(target)) continue;
    of++;
    // "Meets" includes equal, as on the phone.
    if (way === 'higher' ? actual >= target : actual <= target) good++;
  }
  return { good, of };
}

/**
 * The two stored score fields for a visit document, exactly as the phone
 * writes them on submit: { score_pct, scores_by_section }.
 * scores_by_section always has all seven scored sections, {good:0, of:0}
 * when nothing in one was answered (the phone does the same).
 */
export function scoreFields(visit) {
  const bySection = {
    production: scoreProduction(visit.production, visit.targets),
  };
  for (const [key, rows] of Object.entries(CHECKLISTS)) {
    bySection[key] = scoreChecklist(rows, visit[key]);
  }
  let good = 0;
  let of = 0;
  for (const s of Object.values(bySection)) { good += s.good; of += s.of; }
  return {
    score_pct: of === 0 ? null : Math.round((100 * good) / of),
    scores_by_section: bySection,
  };
}

/** True when the stored fields already say the same thing. */
export function sameScores(visit, next) {
  if ((visit.score_pct ?? null) !== next.score_pct) return false;
  const stored = visit.scores_by_section ?? {};
  for (const [key, s] of Object.entries(next.scores_by_section)) {
    if (stored[key]?.good !== s.good || stored[key]?.of !== s.of) return false;
  }
  return true;
}
