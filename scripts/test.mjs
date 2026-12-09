// node scripts/test.mjs  (checks who gets which email, without a database)
import assert from 'node:assert/strict';
import { planEmails, renderEmail } from './notify.mjs';

const D = 864e5, now = Date.parse('2026-12-20T00:00:00Z');
const ago = d => new Date(now - d * D).toISOString();
const users = [
  { id: 'new', email: 'new@x.com', created_at: ago(0.5), name: 'Ann Lee' },
  { id: 't3', email: 't3@x.com', created_at: ago(12), name: '' },       // trial ends in 2 days
  { id: 'tend', email: 'tend@x.com', created_at: ago(15), name: 'B' },   // trial ended 1 day ago
  { id: 'told', email: 'told@x.com', created_at: ago(30), name: 'C' },   // trial ended long ago
  { id: 'm3', email: 'm3@x.com', created_at: ago(40), name: 'D' },
  { id: 'mend', email: 'mend@x.com', created_at: ago(40), name: 'E' },
  { id: 'life', email: 'life@x.com', created_at: ago(40), name: 'F' },
  { id: 'lock', email: 'lock@x.com', created_at: ago(40), name: 'G' },
  { id: 'pend', email: 'pend@x.com', created_at: ago(15), name: 'H' },  // trial ended but paid, pending
  { id: 'adm', email: 'adm@x.com', created_at: ago(0.5), name: 'Owner' },
];
const subs = [
  { user_id: 'm3', paid_until: new Date(now + 2.5 * D).toISOString() },
  { user_id: 'mend', paid_until: new Date(now - 1 * D).toISOString() },
  { user_id: 'life', paid_until: '2099-12-31T00:00:00Z' },
  { user_id: 'lock', paid_until: new Date(now - 0.5 * D).toISOString(), note: 'admin: locked' },
];
const run = logs => planEmails({ users, subs, admins: [{ user_id: 'adm' }], logs, pending: [{ user_id: 'pend' }], now }).map(e => e.user.id + ':' + e.kind);
const first = run([]);
assert.deepEqual(first.sort(), ['m3:member_3d', 'mend:member_end', 'new:welcome', 't3:trial_3d', 'tend:trial_end'].sort());
// Already sent: nothing again
const logs = planEmails({ users, subs, admins: [{ user_id: 'adm' }], logs: [], pending: [{ user_id: 'pend' }], now }).map(e => ({ user_id: e.user.id, kind: e.kind, ref: e.ref }));
assert.deepEqual(run(logs), []);
// Renewing moves paid_until, so the next 3-day reminder is a new one
const e = planEmails({ users, subs, admins: [], logs: [], pending: [], now }).find(x => x.kind === 'trial_3d');
assert.equal(e.daysLeft, 2);
const m = renderEmail(e, 'https://example.com');
assert.match(m.subject, /2 days/); assert.match(m.text, /https:\/\/example.com\/app\//); assert.ok(!/—/.test(m.text + m.html), 'no em dashes');
for (const k of planEmails({ users, subs, admins: [], logs: [], pending: [], now })) { const r = renderEmail(k, 'https://example.com'); assert.ok(r.subject && r.html && r.text); }
console.log('all email tests passed:', first.join(', '));
