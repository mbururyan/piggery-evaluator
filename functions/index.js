// Piggery Evaluator Cloud Functions (Phase 3).
//
// onVisitWritten keeps each farmer's `summary` (last visit, its score,
// pigs counted, visit count) in step with their visits, so farmer cards,
// sorts and the "Due for a visit" list work without the phone reading
// every visit. Phones can't write `summary` (the rules forbid it); only
// this function can, because it runs with admin rights.

import { initializeApp } from 'firebase-admin/app';
import { FieldValue, getFirestore } from 'firebase-admin/firestore';
import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { logger } from 'firebase-functions';

import { buildSummary, sameSummary } from './summary.js';

initializeApp();
const db = getFirestore();

// The function runs where the database is: a Firestore trigger must be in
// the database's region, and it keeps the reads local.
const REGION = 'africa-south1';

/** Recalculate one farmer's summary from all their visits. */
export async function refreshFarmer(farmerId) {
  const farmerRef = db.collection('farmers').doc(farmerId);
  // Equality filter only: no index needed. A farmer has a handful of
  // visits, so reading them all is cheap.
  const [farmerSnap, visitsSnap] = await Promise.all([
    farmerRef.get(),
    db.collection('visits').where('farmer_id', '==', farmerId).get(),
  ]);
  if (!farmerSnap.exists) {
    logger.warn('visit for a farmer that does not exist', { farmerId });
    return 'missing';
  }

  const next = buildSummary(visitsSnap.docs.map((d) => ({ id: d.id, ...d.data() })));

  // Unassigned farmers (30 Nov: 2023-24 farmers whose registering EO has
  // left and who had no visit by a current EO) go to the first EO who
  // visits them. Done here, on the server, because the rules only let an
  // EO edit their OWN farmers, so the phone can't claim one itself.
  const claim = !farmerSnap.get('assigned_eo_uid') && next?.last_eo_uid
    ? { assigned_eo_uid: next.last_eo_uid, assigned_eo_name: next.last_eo_name ?? '' }
    : null;

  if (!claim && sameSummary(farmerSnap.get('summary'), next)) return 'unchanged';

  await farmerRef.update({
    summary: next ?? FieldValue.delete(),
    // When the server last worked it out: helps when checking it by hand.
    summary_updated_at: FieldValue.serverTimestamp(),
    ...claim,
  });
  return claim ? 'assigned' : next ? 'updated' : 'cleared';
}

export const onVisitWritten = onDocumentWritten(
  { document: 'visits/{visitId}', region: REGION },
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();

    // Drafts are saved every time a section closes. Their edits can't
    // change a summary, so skip them unless the visit is, or was,
    // submitted (submit, an edit in the 7 days, or a delete).
    const matters = (v) => v && (v.status === 'submitted' || v.source === 'legacy');
    if (!matters(before) && !matters(after)) return;

    // Both sides, in case a visit ever moves farmer (admins can).
    const ids = new Set([before?.farmer_id, after?.farmer_id].filter(Boolean));
    for (const id of ids) {
      const result = await refreshFarmer(id);
      logger.info('summary', { farmerId: id, visitId: event.params.visitId, result });
    }
  },
);

// ── PF numbers typed without signal (26 Nov) ────────────────────────────
// An EO who registers a farmer offline, or adds a PF to a farmer who has
// none, can't check the PF is free, so the app saves it as `pf_reported`
// on a pending farmer. This claims it on the server once it syncs: if the
// PF is free it becomes the farmer's PF (lock + farmer in one
// transaction); if another farmer holds it, the farmer is flagged 'pf' in
// needs_update for an admin, and nothing is taken from anyone.
export const onFarmerWritten = onDocumentWritten(
  { document: 'farmers/{farmerId}', region: REGION },
  async (event) => {
    const after = event.data?.after?.data();
    // Most farmer writes (summaries, edits) have nothing to claim: leave
    // straight away, before any read.
    if (!after?.pf_reported || after.pf_number) return;

    const farmerId = event.params.farmerId;
    const pf = String(after.pf_reported).trim().toUpperCase();
    const farmerRef = db.collection('farmers').doc(farmerId);
    const lockRef = db.collection('pf_numbers').doc(pf);

    const result = await db.runTransaction(async (tx) => {
      // Read both again inside the transaction: the event's copy may be
      // stale if the farmer changed again a moment later.
      const [farmer, lock] = await Promise.all([tx.get(farmerRef), tx.get(lockRef)]);
      const f = farmer.data();
      if (!f || f.pf_number || f.pf_reported !== after.pf_reported) return 'already handled';

      if (!/^PF\d{5}$/.test(pf)) {
        tx.update(farmerRef, {
          pf_reported: FieldValue.delete(),
          needs_update: FieldValue.arrayUnion('pf'),
        });
        return 'bad format';
      }
      if (lock.exists && lock.get('farmer_id') !== farmerId) {
        tx.update(farmerRef, {
          pf_reported: FieldValue.delete(),
          pf_clash: { pf, held_by: lock.get('farmer_id') },
          needs_update: FieldValue.arrayUnion('pf'),
        });
        return 'taken';
      }
      if (!lock.exists) tx.create(lockRef, { farmer_id: farmerId });
      tx.update(farmerRef, {
        pf_number: pf,
        status: 'active',
        pf_reported: FieldValue.delete(),
        updated_at: FieldValue.serverTimestamp(),
      });
      return 'claimed';
    });
    // Each outcome writes the farmer again, which fires this function
    // once more; that run leaves at the first check (no pf_reported).
    logger.info('pf_reported', { farmerId, pf, result });
  },
);