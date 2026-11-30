// Piggery Evaluator - import the old app's farmers (2023-24) and farm
// visits (Jan 2025 onwards) in one go.
//
//   node import_legacy.mjs --key service-account.json
//        --farmers old_farmers.csv --visits old_visits.csv
//        [--delete-test id1,id2,...] [--commit]
//
// DRY RUN BY DEFAULT: reads Firestore, works everything out, writes two
// reports (legacy_farmers_report.csv, legacy_visits_report.csv) and
// changes nothing. Add --commit to write.
//
// SAFE TO RE-RUN. Farmers are farmers/seed23_<old id> and visits are
// visits/legacy_<old id>, so anything already imported is skipped, never
// doubled. A crash half-way? Run it again. A new export next week? Run it
// again with the new files: only the new rows go in.
//
// Order of work (each step needs the one before):
//   1. Clean the old farmers and merge rows that are one farmer (same PF,
//      same ID number, or same old id).
//   2. Drop the ones already in the app (same PF / ID / old id, or same
//      phone AND a shared name). Those farmers are already there.
//   3. Match each old visit to a farmer: PF, then ID number, then name +
//      same EO (word order ignored, one clear match only).
//   4. Give each new farmer an owner: the current EO who registered them,
//      else the current EO who visited them last, else nobody yet
//      ("Unassigned"; the first EO to visit them gets them, see index.js).
//   5. Write farmers (+ PF locks), then visits.
//
// Decisions behind it (Ryan, 30 Nov): import both today; name matches
// only within the same EO; only the current EOs' visits (former EOs,
// System Administrator and test accounts skipped); a visit is skipped when
// the same farmer already has an app visit that day (the trial EOs used
// both apps); county is left blank and flagged, because the old "Region"
// is a sales region, not a county.
//
// Personal data: both CSVs and both reports hold names, phones and ID
// numbers. They're covered by *.csv in .gitignore; delete them when done.

import { readFileSync, writeFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { parse } from 'csv-parse/sync';

// The EOs whose old visits come in, as their names appear in the old app
// (double spaces squashed). Each must have an account in the new app;
// the script finds it by full name and stops if one is missing.
export const CURRENT_EOS = [
  'Dennis Nyataige', 'Robert Githae', 'James Gaita', 'John Kimani Mwangi',
  'Joseph Kamau', 'Dennis Ngetich', 'Joseph Kimani', 'Nicholas Nzuki',
];

const BAND_COLS = [
  ['0 - 1', 'm0_1'], ['1 - 2', 'm1_2'], ['2 - 3', 'm2_3'], ['3 - 4', 'm3_4'],
  ['4 - 5', 'm4_5'], ['5 - 6', 'm5_6'], ['6 - 7', 'm6_7'],
  // The old app's last column says "7 - 8"; the new app's band is 7+.
  ['7 - 8', 'm7p'],
];

// ─────────────────────────────── cleaning ────────────────────────────────

const squash = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
export const personKey = (s) => squash(s).toLowerCase();

/** Same rule as the app's FarmerService.normalizePf: digits get "PF" in
 *  front, and only PF + exactly 5 digits counts. "PF1443" is NOT padded
 *  to PF01443: it may just as well be PF14431 with a digit missing. */
export function cleanPf(raw) {
  const t = String(raw ?? '').replace(/\s/g, '').toUpperCase();
  if (!t) return null;
  const pf = /^\d+$/.test(t) ? `PF${t}` : t;
  return /^PF\d{5}$/.test(pf) ? pf : null;
}

/** National ID: 6-9 digits. "20", "00", "00000000" were fillers in the
 *  old app, not IDs. */
export function cleanId(raw) {
  const t = String(raw ?? '').replace(/\D/g, '');
  if (t.length < 6 || t.length > 9) return null;
  if (/^(\d)\1+$/.test(t)) return null; // 000000, 1111111
  return t;
}

/** Same as Formatters.normalizePhone: "07…"/"01…", 10 digits. Obvious
 *  fillers (0712345678, 0710000011) are dropped. */
const FAKE_PHONES = new Set(['0712345678', '0710000011', '0700000000', '0722000000']);
export function cleanPhone(raw) {
  let d = String(raw ?? '').replace(/[\s\-()+]/g, '');
  if (/^254[71]\d{8}$/.test(d)) d = '0' + d.slice(3);
  else if (/^[71]\d{8}$/.test(d)) d = '0' + d;
  if (!/^0[71]\d{8}$/.test(d)) return null;
  if (FAKE_PHONES.has(d) || /^0[71](\d)\1{7}$/.test(d)) return null;
  return d;
}

/** "PETER  KAMAU njoroge" -> "Peter Kamau Njoroge". */
export function cleanName(raw) {
  return squash(raw)
    .toLowerCase()
    .replace(/(^|[\s\-'(])([a-z])/g, (m, p, c) => p + c.toUpperCase());
}

/** For matching names: letters only, words sorted, so "KAMAU PETER" and
 *  "Peter Kamau" are the same, and "Peter Kamau Njoroge" is not. */
export function nameKey(raw) {
  return squash(String(raw ?? '').toUpperCase().replace(/[^A-Z ]/g, ' '))
    .split(' ')
    .filter((w) => w.length >= 2)
    .sort()
    .join(' ');
}

const nameWords = (raw) => new Set(nameKey(raw).split(' ').filter(Boolean));
const sharedWords = (a, b) => [...nameWords(a)].filter((w) => nameWords(b).has(w)).length;

/** MUST match SearchTokens.forName in the app (lib/utils/search_tokens.dart). */
export function searchTokens(name) {
  const out = new Set();
  const words = String(name).toLowerCase().replace(/['’]/g, '').split(/[^a-z0-9]+/)
    .filter((w) => w.length >= 2);
  for (const w of words) for (let i = 2; i <= w.length && i <= 15; i++) out.add(w.slice(0, i));
  return [...out].sort();
}

/** "2025-01-05 00:00:00.0" or "2025-01-05" -> "2025-01-05", else null. */
const isoDay = (s) => (/^\d{4}-\d{2}-\d{2}/.test(String(s)) ? String(s).slice(0, 10) : null);

/** A Firestore Timestamp's calendar day in Nairobi (UTC+3, no DST). */
const nairobiDay = (ts) => new Date(ts.toMillis() + 3 * 3600e3).toISOString().slice(0, 10);

const count = (s) => {
  const t = String(s ?? '').trim();
  return /^\d+$/.test(t) ? Number(t) : null;
};

// ─────────────────────────────── merging ─────────────────────────────────

/** Union-find: rows that share a PF, an ID number or an old id are one
 *  farmer registered more than once. */
function groupRows(rows) {
  const parent = rows.map((_, i) => i);
  const find = (i) => (parent[i] === i ? i : (parent[i] = find(parent[i])));
  const union = (a, b) => { parent[find(a)] = find(b); };
  const seen = new Map();
  rows.forEach((r, i) => {
    for (const k of [r.pf && `pf:${r.pf}`, r.idNo && `id:${r.idNo}`, `old:${r.oldId}`]) {
      if (!k) continue;
      if (seen.has(k)) union(i, seen.get(k)); else seen.set(k, i);
    }
  });
  const groups = new Map();
  rows.forEach((r, i) => {
    const g = find(i);
    if (!groups.has(g)) groups.set(g, []);
    groups.get(g).push(r);
  });
  return [...groups.values()];
}

/** One farmer from a group: the row with a PF wins, then the most recent
 *  registration; blanks are filled from the other rows. */
function mergeGroup(group) {
  const sorted = [...group].sort((a, b) =>
    (b.pf ? 1 : 0) - (a.pf ? 1 : 0) || String(b.regDate).localeCompare(String(a.regDate)));
  const main = { ...sorted[0] };
  for (const r of sorted.slice(1)) {
    for (const k of ['idNo', 'mobile', 'email']) if (!main[k] && r[k]) main[k] = r[k];
  }
  main.oldIds = group.map((r) => r.oldId);
  main.otherPfs = [...new Set(group.map((r) => r.pf).filter((p) => p && p !== main.pf))];
  // The earliest date is when they joined FCL.
  main.regDate = group.map((r) => r.regDate).filter(Boolean).sort()[0] ?? null;
  return main;
}

// ─────────────────────────────── the run ─────────────────────────────────

export async function run({ db, FieldValue, Timestamp, opts, log = console.log }) {
  const readCsv = (p) => parse(readFileSync(p, 'utf8'), {
    columns: true, skip_empty_lines: true, bom: true, relax_column_count: true,
  });

  // ---- accounts: current EOs by name ----
  const users = await db.collection('users').get();
  const byName = new Map();
  for (const d of users.docs) {
    const n = personKey(d.get('full_name'));
    if (n) byName.set(n, { uid: d.id, name: squash(d.get('full_name')) });
  }
  const eoOf = new Map(); // personKey(old name) -> account
  const missing = [];
  for (const n of CURRENT_EOS) {
    const acct = byName.get(personKey(n));
    if (acct) eoOf.set(personKey(n), acct); else missing.push(n);
  }
  log(`Mode: ${opts.commit ? 'COMMIT' : 'DRY RUN'}`);
  log(`EO accounts found: ${eoOf.size}/${CURRENT_EOS.length}`);
  if (missing.length) {
    // Stop: every visit of a missing EO would be skipped, and a re-run
    // later couldn't tell those apart from visits skipped on purpose.
    throw new Error(`No app account with these full names: ${missing.join(', ')}. ` +
      'Create them (or fix the name in users/{uid}.full_name) and run again.');
  }

  // ---- what's in the app now ----
  const farmerSnap = await db.collection('farmers').get();
  const farmers = farmerSnap.docs.map((d) => ({ id: d.id, ...d.data(), existing: true }));
  const visitSnap = await db.collection('visits').get();
  const appVisitDays = new Set(); // "farmerId|2026-11-24" of app visits
  const legacyDone = new Set();
  for (const d of visitSnap.docs) {
    const v = d.data();
    if (v.source === 'legacy') legacyDone.add(d.id);
    else if (v.visit_date && v.farmer_id) appVisitDays.add(`${v.farmer_id}|${nairobiDay(v.visit_date)}`);
  }
  log(`In the app now: ${farmers.length} farmers, ${visitSnap.size} visits (${legacyDone.size} already imported)`);

  // ---- 1. old farmers: clean + merge ----
  const rawFarmers = readCsv(opts.farmers).map((r) => ({
    oldId: squash(r.id),
    name: cleanName(r['Farmer Name']),
    pf: cleanPf(r['PF No']),
    idNo: cleanId(r.id_number) ?? cleanId(r.contact_id_no),
    mobile: cleanPhone(r.mobileno) ?? cleanPhone(r.contact_phone),
    email: (squash(r.email) || squash(r.contact_email_address)).toLowerCase() || null,
    regDate: isoDay(r.date_registered),
    registeredBy: squash(r.User),
  })).filter((r) => r.oldId && r.name);
  const merged = groupRows(rawFarmers).map(mergeGroup);
  log(`\nOld farmers: ${rawFarmers.length} rows -> ${merged.length} farmers after merging duplicates`);

  // ---- 2. already in the app? ----
  const idx = (key) => {
    const m = new Map();
    for (const f of farmers) {
      const k = key(f);
      if (!k) continue;
      if (!m.has(k)) m.set(k, []);
      m.get(k).push(f);
    }
    return m;
  };
  const byPf = idx((f) => f.pf_number);
  const byIdNo = idx((f) => f.id_number);
  const byDoc = new Map(farmers.map((f) => [f.id, f]));
  const byPhone = idx((f) => f.mobile);

  const farmerReport = [];
  const newFarmers = [];
  for (const m of merged) {
    // seed23_, not seed_: the first seed (Nov 16) used seed_<old id> from
    // a different export, and the two exports' ids may overlap without
    // being the same farmer. A different prefix can't collide.
    const docIds = m.oldIds.map((o) => `seed23_${o}`);
    const hit = docIds.map((d) => byDoc.get(d)).find(Boolean)
      ?? (m.pf && byPf.get(m.pf)?.[0])
      ?? (m.idNo && byIdNo.get(m.idNo)?.length === 1 && byIdNo.get(m.idNo)[0])
      // Phone alone isn't enough (families share one), so the name must
      // share at least two words too.
      ?? (m.mobile && byPhone.get(m.mobile)?.find((f) => sharedWords(f.name, m.name) >= 2));
    const rec = { old_ids: m.oldIds.join('|'), name: m.name, pf: m.pf ?? '', registered_by: m.registeredBy };
    if (hit) {
      // A hit on a farmer added earlier in THIS run is the same person
      // registered twice in the old app under different PF/ID details.
      farmerReport.push({ ...rec, action: hit.existing ? 'already in app' : 'duplicate in file',
        farmer_id: hit.id, note: hit.existing ? '' : 'same phone + name as another row' });
      continue;
    }
    const f = {
      id: `seed23_${[...m.oldIds].sort((a, b) => Number(a) - Number(b))[0]}`,
      name: m.name,
      pf_number: m.pf,
      id_number: m.idNo,
      mobile: m.mobile,
      email: m.email,
      regDate: m.regDate,
      registeredBy: m.registeredBy,
      oldIds: m.oldIds,
      otherPfs: m.otherPfs,
      assigned_eo_uid: eoOf.get(personKey(m.registeredBy))?.uid ?? null,
      assigned_eo_name: eoOf.get(personKey(m.registeredBy))?.name ?? null,
      ownerWhy: eoOf.has(personKey(m.registeredBy)) ? 'registered them' : null,
      existing: false,
      rec,
    };
    newFarmers.push(f);
    farmers.push(f);
    for (const [map, k] of [[byPf, f.pf_number], [byIdNo, f.id_number], [byPhone, f.mobile]]) {
      if (!k) continue;
      if (!map.has(k)) map.set(k, []);
      map.get(k).push(f);
    }
  }

  // ---- 3. old visits: match ----
  const rawVisits = readCsv(opts.visits);
  const visits = [];
  const visitReport = [];
  const skipV = (r, reason, extra = {}) =>
    visitReport.push({ old_id: squash(r.id), date: isoDay(r.date_visited) ?? '', eo: squash(r.captured_by),
      names: squash(r.NAMES), pf: squash(r.pf_number), action: 'skipped', reason, farmer_id: '', how: '', ...extra });

  for (const r of rawVisits) {
    const eo = eoOf.get(personKey(r.captured_by));
    const day = isoDay(r.date_visited);
    if (!eo) { skipV(r, 'not a current EO'); continue; }
    if (!day) { skipV(r, 'no visit date'); continue; }
    visits.push({
      r, eo, day,
      docId: `legacy_${squash(r.id)}`,
      pf: cleanPf(r.pf_number),
      idNo: cleanId(r.id_number),
      nameKey: nameKey(r.NAMES),
    });
  }

  const unique = (list) => (list && list.length === 1 ? list[0] : null);
  for (const v of visits) {
    v.farmer = (v.pf && byPf.get(v.pf)?.[0]) ? byPf.get(v.pf)[0] : null;
    v.how = v.farmer ? 'pf' : null;
    if (!v.farmer && v.idNo) {
      v.farmer = unique(byIdNo.get(v.idNo));
      if (v.farmer) v.how = 'id';
    }
  }

  // ---- 4. owners for new farmers nobody current registered ----
  // The current EO who visited them most recently (PF/ID matches only:
  // a name match needs an owner already, see below).
  const lastVisitor = new Map();
  for (const v of visits) {
    if (!v.farmer || v.farmer.existing) continue;
    const prev = lastVisitor.get(v.farmer.id);
    if (!prev || v.day > prev.day) lastVisitor.set(v.farmer.id, v);
  }
  for (const f of newFarmers) {
    if (f.assigned_eo_uid) continue;
    const v = lastVisitor.get(f.id);
    if (v) {
      Object.assign(f, { assigned_eo_uid: v.eo.uid, assigned_eo_name: v.eo.name, ownerWhy: 'visited them last' });
    }
  }

  // Name + same EO, for visits with no usable PF or ID.
  const byNameEo = new Map();
  for (const f of farmers) {
    if (!f.assigned_eo_uid) continue;
    const k = `${nameKey(f.name)}|${f.assigned_eo_uid}`;
    if (!byNameEo.has(k)) byNameEo.set(k, []);
    byNameEo.get(k).push(f);
  }
  for (const v of visits) {
    if (v.farmer || !v.nameKey) continue;
    const list = byNameEo.get(`${v.nameKey}|${v.eo.uid}`);
    if (list?.length === 1) { v.farmer = list[0]; v.how = 'name'; }
    else if (list?.length > 1) v.ambiguous = list.length;
  }

  // ---- decide each visit ----
  const toWriteVisits = [];
  for (const v of visits) {
    const base = { old_id: squash(v.r.id), date: v.day, eo: v.eo.name, names: squash(v.r.NAMES), pf: squash(v.r.pf_number) };
    if (!v.farmer) {
      const reason = v.ambiguous ? `name matches ${v.ambiguous} of this EO's farmers`
        : v.pf || v.idNo ? 'PF/ID not found and name has no match' : 'no farmer with this name for this EO';
      visitReport.push({ ...base, action: 'skipped', reason, farmer_id: '', how: '' });
      continue;
    }
    const rec = { ...base, farmer_id: v.farmer.id, how: v.how };
    if (legacyDone.has(v.docId)) visitReport.push({ ...rec, action: 'skipped', reason: 'already imported' });
    else if (appVisitDays.has(`${v.farmer.id}|${v.day}`)) {
      visitReport.push({ ...rec, action: 'skipped', reason: 'app visit same farmer same day' });
    } else {
      visitReport.push({ ...rec, action: opts.commit ? 'imported' : 'would import', reason: '' });
      toWriteVisits.push(v);
    }
  }

  // Which new farmers actually get at least one visit (for the report).
  const visitedNew = new Set(toWriteVisits.filter((v) => !v.farmer.existing).map((v) => v.farmer.id));

  // Phones shared by several farmers get flagged, as in the first seed.
  const phoneCount = new Map();
  for (const f of farmers) if (f.mobile) phoneCount.set(f.mobile, (phoneCount.get(f.mobile) ?? 0) + 1);

  for (const f of newFarmers) {
    f.needs = ['location'];
    if (!f.id_number) f.needs.push('id');
    if (!f.mobile || phoneCount.get(f.mobile) > 1) f.needs.push('phone');
    const notes = [];
    if (f.oldIds.length > 1) notes.push(`merged ${f.oldIds.length} rows`);
    if (f.otherPfs.length) notes.push(`other PF dropped: ${f.otherPfs.join(' ')}`);
    farmerReport.push({
      ...f.rec,
      action: opts.commit ? 'imported' : 'would import',
      farmer_id: f.id,
      owner: f.assigned_eo_name ?? 'Unassigned',
      owner_why: f.ownerWhy ?? '',
      visits: visitedNew.has(f.id) ? 'yes' : 'no',
      note: notes.join('; '),
    });
  }

  // ---- test data to delete ----
  const testIds = (opts.deleteTest ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const testVisits = visitSnap.docs.filter((d) => testIds.includes(d.id));
  const testFarmerIds = [...new Set(testVisits.map((d) => d.get('farmer_id')))];
  const testFarmers = testFarmerIds
    .map((id) => byDoc.get(id))
    .filter(Boolean)
    // Only a farmer whose EVERY visit is a test visit: a real farmer that
    // got one test visit stays.
    .filter((f) => visitSnap.docs.filter((d) => d.get('farmer_id') === f.id).every((d) => testIds.includes(d.id)));

  // ---- summary ----
  const tally = (arr, key) => arr.reduce((m, x) => m.set(key(x), (m.get(key(x)) ?? 0) + 1), new Map());
  log('\nFarmers:');
  for (const [k, n] of tally(farmerReport, (x) => x.action)) log(`  ${k.padEnd(16)} ${n}`);
  const nf = farmerReport.filter((x) => x.action === 'imported' || x.action === 'would import');
  log('  of the new ones:');
  for (const [k, n] of tally(nf, (x) => (x.owner === 'Unassigned' ? 'Unassigned' : `owner: ${x.owner_why}`))) log(`    ${k.padEnd(26)} ${n}`);
  log(`    with a PF                  ${nf.filter((x) => x.pf).length}`);
  log(`    with at least one visit    ${nf.filter((x) => x.visits === 'yes').length}`);

  log('\nVisits:');
  for (const [k, n] of tally(visitReport, (x) => x.action)) log(`  ${k.padEnd(16)} ${n}`);
  const imp = visitReport.filter((x) => x.action !== 'skipped');
  log('  matched by:');
  for (const [k, n] of tally(imp, (x) => x.how)) log(`    ${k.padEnd(8)} ${n}`);
  log('  skipped, by reason:');
  for (const [k, n] of tally(visitReport.filter((x) => x.action === 'skipped'), (x) => x.reason.replace(/\d+ of/, 'N of'))) log(`    ${k.padEnd(40)} ${n}`);
  log('  imported, per EO:');
  for (const [k, n] of [...tally(imp, (x) => x.eo)].sort()) log(`    ${k.padEnd(22)} ${n}`);

  if (testIds.length) {
    log(`\nTest data: ${testVisits.length}/${testIds.length} visits found; ${testFarmers.length} test farmers go with them` +
      (testFarmers.length ? ` (${testFarmers.map((f) => f.name).join(', ')})` : ''));
  }

  // ---- reports ----
  const csvCell = (v) => { const s = v == null ? '' : String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
  const writeCsv = (path, cols, rows) =>
    writeFileSync(path, [cols.join(','), ...rows.map((x) => cols.map((c) => csvCell(x[c])).join(','))].join('\n') + '\n', 'utf8');
  writeCsv('legacy_farmers_report.csv',
    ['old_ids', 'name', 'pf', 'registered_by', 'action', 'farmer_id', 'owner', 'owner_why', 'visits', 'note'], farmerReport);
  writeCsv('legacy_visits_report.csv',
    ['old_id', 'date', 'eo', 'names', 'pf', 'action', 'reason', 'farmer_id', 'how'], visitReport);
  log('\nReports: legacy_farmers_report.csv, legacy_visits_report.csv');

  if (!opts.commit) {
    log('Dry run: nothing written. Add --commit to write.');
    return { farmerReport, visitReport };
  }

  // ---- write ----
  const nowTs = FieldValue.serverTimestamp();
  let batch = db.batch();
  let ops = 0;
  const flush = async () => { if (ops) { await batch.commit(); batch = db.batch(); ops = 0; } };
  const add = async (fn) => { fn(batch); ops++; if (ops >= 400) await flush(); };

  // Test data first, so a test farmer's PF is free again before anything.
  for (const d of testVisits) await add((b) => b.delete(d.ref));
  for (const f of testFarmers) {
    await add((b) => b.delete(db.collection('farmers').doc(f.id)));
    if (f.pf_number) await add((b) => b.delete(db.collection('pf_numbers').doc(f.pf_number)));
  }
  await flush();
  if (testIds.length) log(`deleted ${testVisits.length} test visits, ${testFarmers.length} test farmers`);

  // A PF lock is only created if no one holds it: never take one over.
  const lockRefs = newFarmers.filter((f) => f.pf_number).map((f) => db.collection('pf_numbers').doc(f.pf_number));
  const takenPfs = new Set();
  for (let i = 0; i < lockRefs.length; i += 300) {
    const chunk = lockRefs.slice(i, i + 300);
    if (chunk.length) for (const s of await db.getAll(...chunk)) if (s.exists) takenPfs.add(s.id);
  }

  let n = 0;
  for (const f of newFarmers) {
    const pf = f.pf_number && !takenPfs.has(f.pf_number) ? f.pf_number : null;
    await add((b) => b.set(db.collection('farmers').doc(f.id), {
      pf_number: pf,
      status: pf ? 'active' : 'pending_pf',
      name: f.name,
      name_lower: f.name.toLowerCase(),
      search_tokens: searchTokens(f.name),
      id_number: f.id_number,
      mobile: f.mobile ?? '',
      email: f.email,
      location: { county: null, subcounty: null, ward: null },
      // Null = Unassigned: the first EO to submit a visit for them
      // becomes their EO (onVisitWritten).
      assigned_eo_uid: f.assigned_eo_uid,
      assigned_eo_name: f.assigned_eo_name ?? 'Unassigned',
      previous_eo_name: !eoOf.has(personKey(f.registeredBy)) && f.registeredBy !== 'System Administrator'
        ? f.registeredBy : null,
      source: 'seed',
      seed_batch: '2023-24',
      created_by: 'legacy_import',
      legacy_id: f.oldIds[0],
      needs_update: f.needs,
      registered_at: f.regDate ? Timestamp.fromDate(new Date(`${f.regDate}T00:00:00+03:00`)) : nowTs,
      created_at: nowTs,
      updated_at: nowTs,
    }));
    if (pf) await add((b) => b.set(db.collection('pf_numbers').doc(pf), { farmer_id: f.id }));
    if (++n % 1000 === 0) log(`  farmers ${n}/${newFarmers.length}`);
  }
  await flush();
  log(`farmers written: ${newFarmers.length}` + (takenPfs.size ? ` (${takenPfs.size} without their PF: already held)` : ''));

  n = 0;
  for (const v of toWriteVisits) {
    const f = v.farmer;
    const population = {};
    for (const [col, key] of BAND_COLS) { const c = count(v.r[col]); if (c != null) population[key] = c; }
    for (const [col, key] of [['Sows', 'sows'], ['Gilts', 'gilts'], ['Boars', 'boars']]) {
      const c = count(v.r[col]); if (c != null) population[key] = c;
    }
    const remark = squash(v.r.remarks);
    if (remark) population.remark = remark;
    const when = Timestamp.fromDate(new Date(`${v.day}T00:00:00+03:00`));
    await add((b) => b.set(db.collection('visits').doc(v.docId), {
      farmer_id: f.id,
      pf_number: f.pf_number ?? null,
      farmer_name: f.name,
      county: f.location?.county || null,
      subcounty: f.location?.subcounty || null,
      eo_uid: v.eo.uid,
      eo_name: v.eo.name,
      assigned_eo_uid: f.assigned_eo_uid ?? null,
      visit_date: when,
      status: 'submitted',
      // The old app had no separate submit: the visit day stands in.
      submitted_at: when,
      source: 'legacy',
      schema_version: 1,
      targets: {},
      population,
      // Not scored: the old form had no scored questions.
      score_pct: null,
      legacy_id: squash(v.r.id),
      legacy_name: squash(v.r.NAMES),
      legacy_match: v.how,
      created_at: nowTs,
      updated_at: nowTs,
    }));
    if (++n % 1000 === 0) log(`  visits ${n}/${toWriteVisits.length}`);
  }
  await flush();
  log(`visits written: ${toWriteVisits.length}`);
  log('\nDone. Now run the summary backfill so every farmer\'s last visit is right.');
  return { farmerReport, visitReport };
}

// ─────────────────────────────── CLI ─────────────────────────────────────
if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values } = parseArgs({
    options: {
      key: { type: 'string' },
      farmers: { type: 'string' },
      visits: { type: 'string' },
      'delete-test': { type: 'string' },
      commit: { type: 'boolean', default: false },
    },
  });
  if (!values.key || !values.farmers || !values.visits) {
    console.error('Usage: node import_legacy.mjs --key service-account.json --farmers old_farmers.csv --visits old_visits.csv [--delete-test id1,id2] [--commit]');
    process.exit(1);
  }
  const { initializeApp, cert } = await import('firebase-admin/app');
  const { getFirestore, FieldValue, Timestamp } = await import('firebase-admin/firestore');
  initializeApp({ credential: cert(JSON.parse(readFileSync(values.key, 'utf8'))) });
  try {
    await run({
      db: getFirestore(), FieldValue, Timestamp,
      opts: { ...values, deleteTest: values['delete-test'] },
    });
  } catch (e) {
    console.error(`\nFAILED: ${e.message}`);
    process.exit(1);
  }
}
