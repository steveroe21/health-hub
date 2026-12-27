// Sends the "feedback is in" notification to a person's phone.
//  - Called by the database timer (x-cron-secret) when coach feedback comes due.
//  - Called by the app (the person's own login) to send themselves a test.
// Notifications carry no health data, only a fixed line of text.
import { createClient } from 'npm:@supabase/supabase-js@2';
import webpush from 'npm:web-push@3.6.7';

function adminKey(): string {
  const legacy = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (legacy) return legacy;
  try { const k = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'); return k.default ?? String(Object.values(k)[0] ?? ''); } catch { return ''; }
}
const db = createClient(Deno.env.get('SUPABASE_URL') ?? '', adminKey(), { auth: { persistSession: false, autoRefreshToken: false } });
const CORS = { 'access-control-allow-origin': 'https://steveroe21.github.io', 'access-control-allow-headers': 'authorization, apikey, content-type, x-client-info', 'access-control-allow-methods': 'POST, OPTIONS', 'vary': 'origin' };
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...CORS, 'content-type': 'application/json' } });

async function sendTo(userId: string, msg: { title: string; body: string }) {
  const { data: subs, error } = await db.from('push_subscriptions').select('endpoint,p256dh,auth').eq('user_id', userId);
  if (error) throw error;
  let sent = 0, retry = 0; const codes: number[] = [];
  for (const s of subs ?? []) {
    try {
      const r = await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(msg), { TTL: 86400, urgency: 'high', timeout: 10000 });
      sent++; codes.push(r.statusCode);
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode ?? 0; codes.push(code);
      if (code === 404 || code === 410) await db.from('push_subscriptions').delete().eq('endpoint', s.endpoint);   // phone no longer subscribed
      else { console.error('push failed', code, (e as { body?: string }).body ?? String(e)); if (!code || code >= 500 || code === 429) retry++; }
    }
  }
  return { phones: (subs ?? []).length, sent, retry, codes };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return reply({ error: 'POST only' }, 405);
  try {
    const { data: cfg, error } = await db.from('push_config').select('*').single();
    if (error) throw error;
    const cron = req.headers.get('x-cron-secret');
    let userId = '';
    if (cron) { if (cron !== cfg.cron_secret) return reply({ error: 'Not allowed' }, 401); }
    else {
      const jwt = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
      const { data } = jwt ? await db.auth.getUser(jwt) : { data: { user: null } };
      if (!data?.user) return reply({ error: 'Log in first' }, 401);
      userId = data.user.id;
    }
    if (!cfg.vapid_private) {
      const k = webpush.generateVAPIDKeys();
      await db.from('push_config').update({ vapid_public: k.publicKey, vapid_private: k.privateKey }).eq('id', true).is('vapid_private', null);
      const again = await db.from('push_config').select('*').single(); Object.assign(cfg, again.data);
    }
    webpush.setVapidDetails('https://steveroe21.github.io/health-hub/', cfg.vapid_public, cfg.vapid_private);

    if (userId) return reply(await sendTo(userId, { title: 'Coach', body: 'Notifications are on. Now get back to work.' }));

    // claim the due rows first, so two overlapping runs can't both announce them
    const now = new Date();
    const { data: due, error: e2 } = await db.from('coach_feedback').update({ notified_at: now.toISOString() })
      .is('notified_at', null).lte('ready_at', now.toISOString()).gt('ready_at', new Date(+now - 2 * 864e5).toISOString()).select('user_id,week_end');
    if (e2) throw e2;
    const out = [];
    for (const row of due ?? []) {
      let r; try { r = await sendTo(row.user_id, { title: 'Coach', body: 'Feedback received on your check-in. Open up and read it.' }); } catch (e) { console.error(e); r = { phones: 0, sent: 0, retry: 1, codes: [] }; }
      if (!r.sent && r.retry) await db.from('coach_feedback').update({ notified_at: null }).eq('user_id', row.user_id).eq('week_end', row.week_end);   // push service trouble: next run tries again
      out.push(r);
    }
    return reply({ due: out.length, results: out });
  } catch (e) { console.error(e); return reply({ error: 'Something went wrong' }, 500); }
});
