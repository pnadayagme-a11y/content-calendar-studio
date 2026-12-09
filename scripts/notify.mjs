// Content Calendar Studio: automatic emails and weekly backup.
// Runs on GitHub Actions (see .github/workflows/emails.yml). Never runs in the browser.
//
//   TASK=emails  welcome email for new sign-ups, and reminders before and when a
//                free trial or membership ends. Each email is sent once (logged in email_log).
//   TASK=backup  emails a gzipped JSON copy of the whole database to GMAIL_USER.
//
// Needs these environment variables (GitHub > Settings > Secrets and variables > Actions):
//   SUPABASE_SERVICE_KEY  Supabase secret key (Project Settings > API Keys). Keep private.
//   GMAIL_USER            contentcalendarstudio2026@gmail.com
//   GMAIL_APP_PASSWORD    16-letter Google app password for that Gmail
// Set DRY_RUN=1 to only print what would be sent.

import { gzipSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';

export const TRIAL_DAYS = 14;
export const PRICE = '₱299/month';
const DAY = 864e5;
const LIFETIME = 10 * 365 * DAY;
const MAX_PER_RUN = 300; // Gmail allows about 500 a day

const dayKey = t => new Date(t).toISOString().slice(0, 10);

// Decide which emails to send. Pure function so it can be tested without a database.
export function planEmails({ users, subs, admins, logs, pending, now = Date.now() }) {
  const sub = new Map(subs.map(s => [s.user_id, s]));
  const isAdmin = new Set(admins.map(a => a.user_id));
  const sent = new Set(logs.map(l => l.user_id + '|' + l.kind + '|' + l.ref));
  const hasPending = new Set(pending.map(p => p.user_id));
  const out = [];
  const add = (u, kind, ref, extra = {}) => { if (!sent.has(u.id + '|' + kind + '|' + ref)) out.push({ user: u, kind, ref, ...extra }); };
  for (const u of users) {
    if (!u.email || isAdmin.has(u.id)) continue;
    const created = Date.parse(u.created_at);
    if (now - created < 2 * DAY) add(u, 'welcome', 'once');
    const s = sub.get(u.id);
    if (!s) {
      const end = created + TRIAL_DAYS * DAY, left = end - now;
      if (left > 0 && left <= 3 * DAY) add(u, 'trial_3d', dayKey(end), { daysLeft: Math.ceil(left / DAY), end });
      else if (left <= 0 && -left <= 3 * DAY && !hasPending.has(u.id)) add(u, 'trial_end', dayKey(end), { end });
    } else {
      const end = Date.parse(s.paid_until), left = end - now;
      if (left > LIFETIME) continue;
      if (left > 0 && left <= 3 * DAY) add(u, 'member_3d', dayKey(end), { daysLeft: Math.ceil(left / DAY), end });
      else if (left <= 0 && -left <= 3 * DAY && s.note !== 'admin: locked' && !hasPending.has(u.id)) add(u, 'member_end', dayKey(end), { end });
    }
  }
  return out;
}

const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const niceDate = t => new Date(t).toLocaleDateString('en-US', { month: 'long', day: 'numeric', year: 'numeric', timeZone: 'Asia/Manila' });

// Email text for each kind
export function renderEmail(e, appUrl) {
  const name = (e.user.name || '').trim().split(' ')[0] || 'there';
  const app = appUrl.replace(/\/$/, '') + '/app/';
  const days = n => n + (n === 1 ? ' day' : ' days');
  const T = {
    welcome: {
      subject: 'Welcome to Content Calendar Studio 🎉',
      lines: [
        `Hi ${name},`,
        `Your ${TRIAL_DAYS}-day free trial has started. Here is how to get your first client approval:`,
        ['Connect Google Drive. Your videos are saved in your own Drive.', 'Upload a video on any day in the calendar.', 'Copy your client link and send it. Your client watches, comments and approves, no login needed.'],
        'Need help setting up? Just reply to this email.',
      ],
      button: 'Open my board',
    },
    trial_3d: {
      subject: `Your free trial ends in ${days(e.daysLeft)}`,
      lines: [
        `Hi ${name},`,
        `Your free trial ends on ${niceDate(e.end)}.`,
        `Subscribe now to keep uploading without a break. As a founding member you pay ${PRICE}, locked in for life.`,
        'Tap Subscribe at the top of your board. You can pay through InstaPay from GCash, Maya or any bank app.',
      ],
      button: 'Subscribe',
    },
    trial_end: {
      subject: 'Your free trial has ended',
      lines: [
        `Hi ${name},`,
        'Your free trial has ended, so uploading is paused for now.',
        'Your boards, videos and client links still work, so your clients can keep reviewing.',
        `Subscribe for ${PRICE} (founding member price, locked in for life) to start uploading again.`,
      ],
      button: 'Subscribe',
    },
    member_3d: {
      subject: `Your membership ends in ${days(e.daysLeft)}`,
      lines: [
        `Hi ${name},`,
        `Your Content Calendar Studio membership is active until ${niceDate(e.end)}.`,
        'Renew now so uploads keep working without a break. Renewing early adds 30 days on top of your remaining days.',
        'Tap Renew at the top of your board.',
      ],
      button: 'Renew',
    },
    member_end: {
      subject: 'Your membership has ended',
      lines: [
        `Hi ${name},`,
        'Your membership has ended, so uploading is paused for now.',
        'Your boards, videos and client links still work.',
        'Renew to keep your founding member price and start uploading again.',
      ],
      button: 'Renew',
    },
  }[e.kind];
  const text = T.lines.map(l => Array.isArray(l) ? l.map((x, i) => `${i + 1}. ${x}`).join('\n') : l).join('\n\n') +
    `\n\n${T.button}: ${app}\n\nContent Calendar Studio\n`;
  const html = `<!DOCTYPE html><html><body style="margin:0;background:#f4f5f7;font-family:Arial,Helvetica,sans-serif;color:#11141a">
<div style="max-width:520px;margin:0 auto;padding:28px 16px">
<div style="background:#fff;border-radius:14px;padding:28px;border:1px solid #e3e5ea">
<div style="font-weight:bold;font-size:18px;margin-bottom:18px"><span style="color:#ff4d6d">▶</span> Content Calendar Studio</div>
${T.lines.map(l => Array.isArray(l)
    ? '<ol style="padding-left:20px;margin:0 0 16px;line-height:1.6">' + l.map(x => `<li style="margin-bottom:6px">${esc(x)}</li>`).join('') + '</ol>'
    : `<p style="margin:0 0 16px;line-height:1.6;font-size:15px">${esc(l)}</p>`).join('\n')}
<p style="margin:24px 0 8px"><a href="${esc(app)}" style="display:inline-block;background:#ff4d6d;color:#fff;text-decoration:none;font-weight:bold;padding:12px 22px;border-radius:10px">${esc(T.button)}</a></p>
</div>
<p style="color:#6b7280;font-size:12px;text-align:center;margin-top:16px">You are getting this because you have a Content Calendar Studio account. Questions? Reply to this email.</p>
</div></body></html>`;
  return { subject: T.subject, text, html };
}

async function main() {
  if (!process.env.SUPABASE_SERVICE_KEY || !process.env.GMAIL_APP_PASSWORD) { console.log('Not set up yet: add the SUPABASE_SERVICE_KEY, GMAIL_USER and GMAIL_APP_PASSWORD secrets. Skipping.'); return; }
  const { createClient } = await import('@supabase/supabase-js');
  const nodemailer = (await import('nodemailer')).default;
  const env = k => { const v = process.env[k]; if (!v) throw new Error('Missing ' + k); return v; };
  const DRY = !!process.env.DRY_RUN;
  const TASK = process.env.TASK || 'emails';
  const APP_URL = process.env.APP_URL || 'https://content-calendar-studio-lime.vercel.app';
  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_KEY'), { auth: { persistSession: false, autoRefreshToken: false } });
  const from = env('GMAIL_USER');
  const mail = DRY ? null : nodemailer.createTransport({ service: 'gmail', auth: { user: from, pass: env('GMAIL_APP_PASSWORD').replace(/\s+/g, '') } });

  const all = async (table, cols = '*') => {
    const rows = [];
    for (let i = 0; ; i += 1000) {
      const { data, error } = await sb.from(table).select(cols).range(i, i + 999);
      if (error) throw new Error(table + ': ' + error.message);
      rows.push(...data); if (data.length < 1000) return rows;
    }
  };
  const allUsers = async () => {
    const out = [];
    for (let page = 1; ; page++) {
      const { data, error } = await sb.auth.admin.listUsers({ page, perPage: 1000 });
      if (error) throw new Error('users: ' + error.message);
      out.push(...data.users); if (data.users.length < 1000) return out;
    }
  };

  const users = await allUsers();
  console.log(`${users.length} users`);

  if (TASK === 'backup') {
    const tables = ['profiles', 'boards', 'posts', 'comments', 'day_entries', 'pools', 'subscriptions', 'payment_requests', 'admins', 'email_log'];
    const dump = { made_at: new Date().toISOString(), users: users.map(u => ({ id: u.id, email: u.email, created_at: u.created_at, last_sign_in_at: u.last_sign_in_at, providers: u.app_metadata?.providers })) };
    for (const t of tables) { try { dump[t] = await all(t); } catch (e) { dump[t] = { error: e.message }; } console.log(t, Array.isArray(dump[t]) ? dump[t].length : dump[t].error); }
    let gz = gzipSync(JSON.stringify(dump));
    if (gz.length > 20e6 && Array.isArray(dump.profiles)) { // Gmail limit is 25 MB: leave out profile pictures if needed
      dump.profiles = dump.profiles.map(({ avatar, cover, ...p }) => p); dump.note = 'Profile pictures and covers left out to fit the email size limit.';
      gz = gzipSync(JSON.stringify(dump));
    }
    const name = `content-calendar-studio-backup-${dayKey(Date.now())}.json.gz`;
    console.log(`backup ${name}: ${(gz.length / 1e6).toFixed(2)} MB`);
    if (DRY) return;
    await mail.sendMail({
      from: `Content Calendar Studio <${from}>`, to: from, subject: `Weekly backup ${dayKey(Date.now())} (${users.length} users)`,
      text: 'Weekly backup of the Content Calendar Studio database is attached. Keep this email. Receipt screenshots and videos are not included (videos are in each editor\'s Google Drive).',
      attachments: [{ filename: name, content: gz }],
    });
    console.log('backup emailed');
    return;
  }

  const [subs, admins, logs, pending, profiles] = await Promise.all([
    all('subscriptions', 'user_id, paid_until, note'), all('admins', 'user_id'), all('email_log', 'user_id, kind, ref'),
    sb.from('payment_requests').select('user_id').eq('status', 'pending').then(r => { if (r.error) throw r.error; return r.data; }),
    all('profiles', 'id, display_name'),
  ]);
  const names = new Map(profiles.map(p => [p.id, p.display_name]));
  const list = planEmails({
    users: users.map(u => ({ id: u.id, email: u.email, created_at: u.created_at, name: names.get(u.id) || u.user_metadata?.full_name || '' })),
    subs, admins, logs, pending,
  }).slice(0, MAX_PER_RUN);
  console.log(`${list.length} emails to send`);
  for (const e of list) {
    const m = renderEmail(e, APP_URL);
    console.log(`${DRY ? '[dry run] ' : ''}${e.kind} -> ${e.user.email}: ${m.subject}`);
    if (DRY) continue;
    try {
      await mail.sendMail({ from: `Content Calendar Studio <${from}>`, to: e.user.email, replyTo: from, subject: m.subject, text: m.text, html: m.html });
      const { error } = await sb.from('email_log').insert({ user_id: e.user.id, kind: e.kind, ref: e.ref });
      if (error) console.error('log failed', e.user.email, error.message);
    } catch (err) { console.error('send failed', e.user.email, err.message); }
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main().catch(e => { console.error(e.message || e); process.exit(1); });
