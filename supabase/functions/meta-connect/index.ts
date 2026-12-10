// Content Calendar Studio: connect Facebook Pages (and their Instagram accounts) for auto-posting.
// The app sends the code Facebook returned after login. This function swaps it for tokens
// and saves them in social_pages, where the app itself can never read them.
// Secrets needed (Edge Functions > Secrets): META_APP_ID, META_APP_SECRET.
// Turn OFF "Verify JWT" for this function: it checks the signed-in user itself.

const GRAPH = 'https://graph.facebook.com/v26.0';
const env = (k) => Deno.env.get(k) || '';
const SB_URL = () => env('SUPABASE_URL');
// The service key: older projects have SUPABASE_SERVICE_ROLE_KEY, newer ones SUPABASE_SECRET_KEYS (JSON)
function SB_KEY() {
  const k = env('SERVICE_KEY') || env('SUPABASE_SERVICE_ROLE_KEY') || env('SUPABASE_SECRET_KEY');
  if (k) return k;
  try { const all = JSON.parse(env('SUPABASE_SECRET_KEYS') || '{}'); return all.default || Object.values(all)[0] || ''; } catch (e) { return ''; }
}

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const reply = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

function sbHeaders(extra = {}) {
  const k = SB_KEY();
  const h = { apikey: k, 'Content-Type': 'application/json', ...extra };
  if (k.startsWith('ey')) h.Authorization = 'Bearer ' + k;
  return h;
}

async function graph(path, params) {
  const r = await fetch(GRAPH + path + '?' + new URLSearchParams(params));
  const j = await r.json().catch(() => ({}));
  if (!r.ok || j.error) throw new Error(j.error?.message || 'Facebook error ' + r.status);
  return j;
}

export async function handle(req) {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return reply({ error: 'POST only' }, 405);
  try {
    // 1. Who is asking?
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const ur = await fetch(SB_URL() + '/auth/v1/user', { headers: { apikey: SB_KEY(), Authorization: 'Bearer ' + jwt } });
    if (!ur.ok) return reply({ error: 'Please sign in again.' }, 401);
    const user = await ur.json();
    if (!user?.id) return reply({ error: 'Please sign in again.' }, 401);

    const { code, redirect_uri } = await req.json();
    if (!code || !redirect_uri) return reply({ error: 'Missing code.' }, 400);
    const app = { client_id: env('META_APP_ID'), client_secret: env('META_APP_SECRET') };
    if (!app.client_id || !app.client_secret) return reply({ error: 'Auto-post is not set up yet (Meta app keys missing).' }, 500);

    // 2. Code -> short token -> long-lived token (about 60 days)
    const short = await graph('/oauth/access_token', { ...app, redirect_uri, code });
    const long = await graph('/oauth/access_token', { ...app, grant_type: 'fb_exchange_token', fb_exchange_token: short.access_token });
    const userToken = long.access_token || short.access_token;

    // 3. Pages this person picked, with their Page tokens (these don't expire) and linked Instagram
    const pages = [];
    let next = GRAPH + '/me/accounts?' + new URLSearchParams({ fields: 'id,name,access_token,instagram_business_account{id,username}', limit: '100', access_token: userToken });
    while (next && pages.length < 500) {
      const r = await fetch(next); const j = await r.json();
      if (j.error) throw new Error(j.error.message);
      pages.push(...(j.data || []));
      next = j.paging?.next || '';
    }
    if (!pages.length) return reply({ error: 'No Facebook Pages came back. In the Facebook window, make sure you tick at least one Page.' }, 400);

    const rows = pages.map(p => ({
      owner_id: user.id, page_id: p.id, page_name: p.name || '', page_token: p.access_token,
      ig_id: p.instagram_business_account?.id || null, ig_username: p.instagram_business_account?.username || null,
      user_token: userToken, connected_at: new Date().toISOString(),
    }));
    const w = await fetch(SB_URL() + '/rest/v1/social_pages?on_conflict=owner_id,page_id', {
      method: 'POST', headers: sbHeaders({ Prefer: 'resolution=merge-duplicates,return=minimal' }), body: JSON.stringify(rows),
    });
    if (!w.ok) throw new Error('Could not save: ' + (await w.text()));
    return reply({ pages: rows.map(r => ({ page_id: r.page_id, page_name: r.page_name, ig_username: r.ig_username })) });
  } catch (e) {
    return reply({ error: String(e.message || e) }, 400);
  }
}

if (typeof Deno !== 'undefined' && Deno.serve) Deno.serve(handle);
