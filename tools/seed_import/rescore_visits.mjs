// Piggery Evaluator - rescore every submitted visit with today's rules.
//
//   node rescore_visits.mjs --key service-account.json [--commit]
//
// Why: each visit stores its score (score_pct, scores_by_section) when
// it's submitted. When the scoring rules change (30 Nov: Fair earns a
// point, five questions stopped scoring), old visits keep the old score
// until they're worked out again. This does that, so this month and last
// month are compared on the same rules.
//
// RUN IT ONLY AFTER every EO has the new APK. A phone on the old app
// that edits a visit (7-day window) or submits one writes an old-rule
// score back. It's safe to run again later to catch those: a visit whose
// score is already right isn't touched.
//
// What it writes: score_pct, scores_by_section and rescored_at. It does
// NOT touch updated_at / edited_at / edit_count: a rescore isn't an EO
// editing the visit, and the office shouldn't see it as one.
// Each write wakes onVisitWritten, which refreshes the farmer's summary
// (last score) on its own.
//
// DRY RUN BY DEFAULT: prints what would change. Add --commit to write.

import { readFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { scoreFields, sameScores } from './scoring.mjs';

const { values } = parseArgs({
  options: {
    key: { type: 'string' },
    commit: { type: 'boolean', default: false },
  },
});
if (!values.key) {
  console.error('Usage: node rescore_visits.mjs --key service-account.json [--commit]');
  process.exit(1);
}

const { initializeApp, cert } = await import('firebase-admin/app');
const { getFirestore, FieldValue } = await import('firebase-admin/firestore');
initializeApp({ credential: cert(JSON.parse(readFileSync(values.key, 'utf8'))) });
const db = getFirestore();

// Drafts are left alone: the phone scores them when they're submitted.
const snap = await db.collection('visits').where('status', '==', 'submitted').get();

const changes = [];
for (const doc of snap.docs) {
  const v = doc.data();
  const next = scoreFields(v);
  if (sameScores(v, next)) continue;
  changes.push({ doc, v, next });
}

// The list, worst-first by how much the score moved, so a surprising jump
// is near the top where you'll see it.
changes.sort((a, b) =>
  Math.abs((b.next.score_pct ?? 0) - (b.v.score_pct ?? 0)) -
  Math.abs((a.next.score_pct ?? 0) - (a.v.score_pct ?? 0)));

const fmt = (p) => (p == null ? '—' : `${p}%`);
for (const { doc, v, next } of changes) {
  const date = v.visit_date?.toDate?.().toISOString().slice(0, 10) ?? '????-??-??';
  console.log(
    `${date}  ${String(v.farmer_name ?? '').padEnd(28).slice(0, 28)}  ` +
    `${String(v.eo_name ?? '').padEnd(18).slice(0, 18)}  ` +
    `${fmt(v.score_pct).padStart(4)} -> ${fmt(next.score_pct).padStart(4)}   (${doc.id})`,
  );
}

const ups = changes.filter((c) => (c.next.score_pct ?? 0) > (c.v.score_pct ?? 0)).length;
console.log(
  `\n${snap.size} submitted visits; ${changes.length} change ` +
  `(${ups} up, ${changes.length - ups} down or same %), ` +
  `${snap.size - changes.length} already right.`,
);

if (!values.commit) {
  console.log('\nDry run: nothing written. Add --commit to write these.');
  process.exit(0);
}

// 400 per batch: under Firestore's 500-write limit with room to spare.
for (let i = 0; i < changes.length; i += 400) {
  const batch = db.batch();
  for (const { doc, next } of changes.slice(i, i + 400)) {
    batch.update(doc.ref, { ...next, rescored_at: FieldValue.serverTimestamp() });
  }
  await batch.commit();
  console.log(`written ${Math.min(i + 400, changes.length)} / ${changes.length}`);
}
console.log('Done. Farmer summaries update by themselves over the next minute.');
