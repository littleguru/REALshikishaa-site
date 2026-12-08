// Marks M-Pesa prompts nobody answered as failed so they never sit pending forever.
// Deploy: supabase functions deploy expire-pending --no-verify-jwt
// Schedule every 5 minutes (Supabase Cron or UptimeRobot) calling ...?k=EXPIRE_SECRET
import { createClient } from 'jsr:@supabase/supabase-js@2';

Deno.serve(async (req) => {
  if (new URL(req.url).searchParams.get('k') !== Deno.env.get('EXPIRE_SECRET')) {
    return new Response('forbidden', { status: 403 });
  }
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  let expired = 0;
  try {
    const a = await sb.rpc('shk_service_expire_pending');
    expired += Number(a.data ?? 0);
  } catch (_e) { /* the original night-level expirer is optional */ }
  try {
    const b = await sb.rpc('shk_service_expire_pay_intents');
    expired += Number(b.data ?? 0);
  } catch (_e) { /* payments not migrated yet */ }
  return new Response(JSON.stringify({ ok: true, expired }), {
    headers: { 'Content-Type': 'application/json' },
  });
});
