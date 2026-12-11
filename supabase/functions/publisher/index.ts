// Content Calendar Studio: posts scheduled videos to Facebook and Instagram.
// Called every 5 minutes by a Supabase cron job. Each run picks up approved videos whose time
// has come and moves each one forward: upload, wait for Instagram to process, publish.
// Secrets needed (Edge Functions > Secrets): CRON_SECRET (any long random text, also used in the cron job).
// Turn OFF "Verify JWT" for this function: it checks CRON_SECRET instead.

const GRAPH = 'https://graph.facebook.com/v26.0';
const RUP = 'https://rupload.facebook.com';
const MAX_BYTES = 1024 * 1024 * 1024;  // Facebook's own limit for Reels is about 1 GB
const MAX_TRIES = 3;
const BUDGET_MS = 110000;               // stop starting new work before the function time limit
const env = (k) => Deno.env.get(k) || '';
const SB_URL = () => env('SUPABASE_URL');
// The service key: older projects have SUPABASE_SERVICE_ROLE_KEY, newer ones SUPABASE_SECRET_KEYS (JSON)
function SB_KEY() {
  const k = env('SERVICE_KEY') || env('SUPABASE_SERVICE_ROLE_KEY') || env('SUPABASE_SECRET_KEY');
  if (k) return k;
  try { const all = JSON.parse(env('SUPABASE_SECRET_KEYS') || '{}'); return all.default || Object.values(all)[0] || ''; } catch (e) { return ''; }
}
const sleep = (ms) => new Promise(r => setTimeout(r, ms));

function sbHeaders(extra = {}) {
  const k = SB_KEY();
  const h = { apikey: k, 'Content-Type': 'application/json', ...extra };
  if (k.startsWith('ey')) h.Authorization = 'Bearer ' + k;
  return h;
}
async function rest(path, opts = {}) {
  const r = await fetch(SB_URL() + '/rest/v1/' + path, { ...opts, headers: sbHeaders(opts.headers || {}) });
  if (!r.ok) throw new Error('DB ' + r.status + ': ' + (await r.text()));
  return r.status === 204 ? null : r.json().catch(() => null);
}
async function fb(url, opts = {}) {
  const r = await fetch(url, opts);
  const j = await r.json().catch(() => ({}));
  if (!r.ok || j.error) throw new Error(j.error?.error_user_msg || j.error?.message || j.debug_info?.message || 'Meta error ' + r.status);
  return j;
}

// The video lives in the editor's Google Drive, shared as "anyone with the link".
// It is streamed straight from Drive to Meta, never held in memory, so big videos don't crash the function.
async function openVideo(post) {
  const url = 'https://drive.usercontent.google.com/download?' + new URLSearchParams({ id: post.drive_file_id, export: 'download', confirm: 't' });
  const r = await fetch(url, { redirect: 'follow' });
  const type = r.headers.get('content-type') || '';
  if (!r.ok || type.includes('text/html')) { r.body?.cancel(); throw new Error('Could not download the video from Google Drive. Check that the file still exists.'); }
  const size = Number(r.headers.get('content-length') || 0);
  if (!size) { r.body?.cancel(); throw new Error('Google Drive did not say how big the video is. Try uploading it again.'); }
  if (size > MAX_BYTES) { r.body?.cancel(); throw Object.assign(new Error('Video is over 1 GB, which is too big for a Reel.'), { final: true }); }
  return { body: r.body, size };
}
const upHeaders = (tok, size) => ({ Authorization: 'OAuth ' + tok, offset: '0', file_size: String(size), 'Content-Length': String(size), 'Content-Type': 'application/octet-stream' });

// Photos: the app saved a full JPEG copy in Supabase Storage (thumbs bucket, public). Meta fetches it from there.
const isPhoto = post => /^image\//.test(post.mime || '') || /\.(jpe?g|png|webp)$/i.test(post.file_name || '');
async function photoUrl(post, ownerId) {
  const url = SB_URL() + '/storage/v1/object/public/thumbs/' + ownerId + '/' + post.id + '-' + post.drive_file_id + '-post.jpg';
  const r = await fetch(url, { method: 'HEAD' });
  if (!r.ok) throw Object.assign(new Error('The photo copy for posting is missing. Delete the photo and upload it again.'), { final: true });
  return url;
}
async function postFacebookPhoto(page, post, url) {
  const j = await fb(GRAPH + '/' + page.page_id + '/photos', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ url, message: post.publish_caption || '', published: true, access_token: page.page_token }),
  });
  return { status: 'done', id: j.post_id || j.id, at: new Date().toISOString() };
}
async function startInstagramPhoto(page, post, url) {
  const tok = page.user_token || page.page_token;
  const c = await fb(GRAPH + '/' + page.ig_id + '/media', {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + tok },
    body: JSON.stringify({ image_url: url, caption: post.publish_caption || '' }),
  });
  return { status: 'processing', container: c.id };
}

async function postFacebook(page, post) {
  const start = await fb(GRAPH + '/' + page.page_id + '/video_reels', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ upload_phase: 'start', access_token: page.page_token }),
  });
  const v = await openVideo(post);
  await fb(RUP + '/video-upload/v26.0/' + start.video_id, { method: 'POST', body: v.body, duplex: 'half', headers: upHeaders(page.page_token, v.size) });
  await fb(GRAPH + '/' + page.page_id + '/video_reels?' + new URLSearchParams({
    access_token: page.page_token, video_id: start.video_id, upload_phase: 'finish', video_state: 'PUBLISHED', description: post.publish_caption || '',
  }), { method: 'POST' });
  return { status: 'done', id: start.video_id, at: new Date().toISOString() };
}

async function startInstagram(page, post) {
  const tok = page.user_token || page.page_token;
  const c = await fb(GRAPH + '/' + page.ig_id + '/media?upload_type=resumable', {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + tok },
    body: JSON.stringify({ media_type: 'REELS', upload_type: 'resumable', caption: post.publish_caption || '' }),
  });
  const v = await openVideo(post);
  await fb(RUP + '/ig-api-upload/v26.0/' + c.id, { method: 'POST', body: v.body, duplex: 'half', headers: upHeaders(tok, v.size) });
  return { status: 'processing', container: c.id };
}

// Returns the new state: still processing, done, or throws on a real error.
async function finishInstagram(page, st, waitMs) {
  const tok = page.user_token || page.page_token;
  const until = Date.now() + waitMs;
  for (;;) {
    const s = await fb(GRAPH + '/' + st.container + '?fields=status_code,status', { headers: { Authorization: 'OAuth ' + tok } });
    if (s.status_code === 'FINISHED') {
      const m = await fb(GRAPH + '/' + page.ig_id + '/media_publish', {
        method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'OAuth ' + tok },
        body: JSON.stringify({ creation_id: st.container }),
      });
      return { status: 'done', id: m.id, at: new Date().toISOString() };
    }
    if (s.status_code === 'PUBLISHED') return { status: 'done', id: st.container, at: new Date().toISOString() };
    if (s.status_code === 'ERROR' || s.status_code === 'EXPIRED') throw Object.assign(new Error('Instagram could not process the video. ' + (s.status || '')), { restart: true });
    if (Date.now() + 5000 > until) return st;
    await sleep(5000);
  }
}

export async function handle(req) {
  const secret = env('CRON_SECRET');
  if (!secret || req.headers.get('x-cron-secret') !== secret) return new Response('Not allowed', { status: 401 });
  const began = Date.now();
  const now = new Date().toISOString();
  const report = [];

  const posts = await rest('posts?' + new URLSearchParams({
    select: 'id,board_id,drive_file_id,file_name,mime,publish_at,publish_to,publish_caption,publish_state,status,pub',
    publish_at: 'lte.' + now, status: 'eq.approved', publish_to: 'ov.{facebook,instagram}', order: 'publish_at.asc', limit: '20',
  }));
  for (const post of posts || []) {
    if (Date.now() - began > BUDGET_MS) break;
    const state = { ...(post.publish_state || {}) };
    const targets = (post.publish_to || []).filter(t => t === 'facebook' || t === 'instagram');   // 'reminder' is handled in the app
    const todo = targets.filter(t => !['done', 'failed'].includes(state[t]?.status) && !(state[t]?.next > now));
    if (!todo.length) continue;
    // Missed by more than a day (for example the poster was switched off): don't post it by surprise
    if (Date.now() - Date.parse(post.publish_at) > 24 * 3600e3 && todo.every(t => !state[t])) {
      for (const t of todo) state[t] = { status: 'failed', error: 'The posting time passed more than a day ago, so it was not posted. Set a new time to post it.' };
      await rest('posts?id=eq.' + post.id, { method: 'PATCH', body: JSON.stringify({ publish_state: state }) });
      report.push(post.id + ': missed'); continue;
    }
    if (state._lock && Date.now() - Date.parse(state._lock) < 10 * 60000) continue;   // another run is on it
    if (state._lock) state._crashes = (state._crashes || 0) + 1;                        // last run died without finishing
    if ((state._crashes || 0) >= 3) {
      for (const t of todo) state[t] = { status: 'failed', error: 'Posting stopped working for this video 3 times. Try a smaller or shorter export and schedule it again.' };
      delete state._lock; delete state._crashes;
      await rest('posts?id=eq.' + post.id, { method: 'PATCH', body: JSON.stringify({ publish_state: state }) });
      report.push(post.id + ': gave up'); continue;
    }
    state._lock = new Date().toISOString();
    await rest('posts?id=eq.' + post.id, { method: 'PATCH', body: JSON.stringify({ publish_state: state }) });

    try {
      const [board] = await rest('boards?select=owner_id,social_page&id=eq.' + post.board_id);
      const [page] = board?.social_page ? await rest('social_pages?' + new URLSearchParams({ select: '*', owner_id: 'eq.' + board.owner_id, page_id: 'eq.' + board.social_page })) : [];
      for (const t of todo) {
        const old = state[t] || {};
        try {
          if (!page) throw Object.assign(new Error('No Facebook Page is connected to this board. Open Auto-post and connect one.'), { final: true });
          if (t === 'facebook') {
            state.facebook = isPhoto(post) ? await postFacebookPhoto(page, post, await photoUrl(post, board.owner_id)) : await postFacebook(page, post);
          } else if (t === 'instagram') {
            if (!page.ig_id) throw Object.assign(new Error('This Page has no Instagram professional account linked.'), { final: true });
            let st = old.status === 'processing' && old.container ? old : null;
            if (!st) st = isPhoto(post) ? await startInstagramPhoto(page, post, await photoUrl(post, board.owner_id)) : await startInstagram(page, post);
            state.instagram = { ...st, tries: old.tries || 0, ...(await finishInstagram(page, st, Math.max(0, BUDGET_MS - (Date.now() - began)) > 45000 ? 40000 : 0)) };
          }
        } catch (e) {
          const tries = (old.tries || 0) + 1;
          const failed = e.final || tries >= MAX_TRIES;
          state[t] = { status: failed ? 'failed' : 'retry', error: String(e.message || e).slice(0, 300), tries,
            next: failed ? undefined : new Date(Date.now() + 10 * 60000).toISOString() };
        }
        report.push(post.id + ' ' + t + ': ' + state[t].status);
      }
    } finally {
      delete state._lock;
      const all = targets.every(t => state[t]?.status === 'done');
      await rest('posts?id=eq.' + post.id, { method: 'PATCH', body: JSON.stringify(all ? { publish_state: state, pub: 'published' } : { publish_state: state }) });
    }
  }
  return new Response(JSON.stringify({ ok: true, report }), { headers: { 'Content-Type': 'application/json' } });
}

if (typeof Deno !== 'undefined' && Deno.serve) Deno.serve(handle);
