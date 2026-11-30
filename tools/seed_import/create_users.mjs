// Piggery Evaluator - create accounts (EOs or admins) from a CSV, or change
// the role of accounts that already exist.
//
//   node create_users.mjs --key service-account.json --csv users.csv [--commit]
//
// users.csv, header row exactly:
//   full_name,username,email,phone,role
//   Jane Wanjiku,jwanjiku,jane.w@farmerschoice.co.ke,0712345678,admin
//
// For each row:
//   - username free  -> creates the login (Firebase Auth), users/{uid} and
//                       usernames/{username}, the same three things the app's
//                       sign-up makes, with a RANDOM temporary password that
//                       is printed once, here, and nowhere else.
//   - username taken -> leaves the account alone, except that a different
//                       role in the CSV is applied (e.g. eo -> admin).
//
// DRY RUN BY DEFAULT: prints what it would do. Add --commit to do it.
// Runs with the service-account key, so the Firestore rules don't apply;
// treat the key like a password. The CSV holds people's emails and phones:
// it's covered by the *.csv line in .gitignore; delete it when done.

import { randomInt } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { parseArgs } from 'node:util';

const { values } = parseArgs({
  options: {
    key: { type: 'string' },
    csv: { type: 'string' },
    commit: { type: 'boolean', default: false },
  },
});
if (!values.key || !values.csv) {
  console.error('Usage: node create_users.mjs --key service-account.json --csv users.csv [--commit]');
  process.exit(1);
}

const { initializeApp, cert } = await import('firebase-admin/app');
const { getAuth } = await import('firebase-admin/auth');
const { getFirestore, FieldValue } = await import('firebase-admin/firestore');
initializeApp({ credential: cert(JSON.parse(readFileSync(values.key, 'utf8'))) });
const auth = getAuth();
const db = getFirestore();

// ── read the CSV (simple: no commas inside fields) ──────────────────────
const lines = readFileSync(values.csv, 'utf8').replace(/^﻿/, '').split(/\r?\n/).filter((l) => l.trim());
const header = lines.shift().split(',').map((h) => h.trim().toLowerCase());
const want = ['full_name', 'username', 'email', 'phone', 'role'];
if (want.some((h, i) => header[i] !== h)) {
  console.error(`Header must be exactly: ${want.join(',')}`);
  process.exit(1);
}

/** Same rule as Formatters.normalizePhone in the app: 07…/01…, 10 digits. */
function normalizePhone(raw) {
  const d = String(raw ?? '').replace(/[\s\-()]/g, '');
  if (/^\+254[71]\d{8}$/.test(d)) return '0' + d.slice(4);
  if (/^254[71]\d{8}$/.test(d)) return '0' + d.slice(3);
  if (/^[71]\d{8}$/.test(d)) return '0' + d;
  return d;
}

/** 10 characters from a set with no look-alikes (no 0/O, 1/l/I). */
function tempPassword() {
  const chars = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let p = '';
  for (let i = 0; i < 10; i++) p += chars[randomInt(chars.length)];
  return p;
}

console.log(`Mode: ${values.commit ? 'COMMIT' : 'DRY RUN'}\n`);
const created = [];
let problems = 0;

for (const [n, line] of lines.entries()) {
  const [full_name, usernameRaw, emailRaw, phoneRaw, roleRaw] = line.split(',').map((x) => (x ?? '').trim());
  const username = usernameRaw.toLowerCase();
  const email = emailRaw.toLowerCase();
  const role = roleRaw.toLowerCase();
  const row = `row ${n + 2} (${username || '?'})`;

  if (!full_name || !username || !email || !['eo', 'admin'].includes(role)) {
    console.log(`  ✗ ${row}: needs full_name, username, email and role eo|admin`);
    problems++;
    continue;
  }
  if (!/^[a-z0-9._]{3,30}$/.test(username)) {
    console.log(`  ✗ ${row}: username may only use a-z 0-9 . _ (3–30 characters)`);
    problems++;
    continue;
  }

  const taken = await db.collection('usernames').doc(username).get();
  if (taken.exists) {
    // Existing account: only the role can change here.
    const uid = taken.get('uid');
    const user = await db.collection('users').doc(uid).get();
    const current = user.get('role');
    if (current === role) {
      console.log(`  = ${row}: exists, already ${role}`);
    } else {
      console.log(`  ↑ ${row}: exists, role ${current} -> ${role}`);
      if (values.commit) {
        await db.collection('users').doc(uid).update({ role, updated_at: FieldValue.serverTimestamp() });
      }
    }
    continue;
  }

  console.log(`  + ${row}: new ${role}, ${full_name} <${email}>`);
  if (!values.commit) continue;

  const password = tempPassword();
  let uid;
  try {
    uid = (await auth.createUser({ email, password, displayName: full_name })).uid;
  } catch (e) {
    console.log(`    ✗ login not created: ${e.code ?? e.message}`);
    problems++;
    continue;
  }
  // Profile + username claim together, like the app's sign-up: both land
  // or neither does.
  const batch = db.batch();
  batch.set(db.collection('users').doc(uid), {
    full_name,
    username,
    email,
    phone: normalizePhone(phoneRaw), // text: keeps the leading 0
    role,
    active: true,
    created_at: FieldValue.serverTimestamp(),
    created_by: 'create_users',
  });
  batch.create(db.collection('usernames').doc(username), { email, uid });
  try {
    await batch.commit();
    created.push({ username, password });
  } catch (e) {
    // Lost a race for the username: remove the orphaned login.
    await auth.deleteUser(uid);
    console.log(`    ✗ not created: ${e.message}`);
    problems++;
  }
}

if (created.length) {
  // Printed once, on this screen only. Hand each person theirs privately
  // and have them use Change password in the drawer straight away.
  console.log('\nTemporary passwords (shown once, not saved anywhere):');
  for (const c of created) console.log(`  ${c.username.padEnd(16)} ${c.password}`);
}
console.log(`\n${problems ? `${problems} problem(s), see ✗ above. ` : ''}` +
  (values.commit ? 'Done.' : 'Dry run: nothing written. Add --commit to do it.'));
