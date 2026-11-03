// Marks M-Pesa prompts nobody answered (older than 10 minutes) as failed, so they never sit in 'pending' forever.
// Deploy:  supabase functions deploy expire-pending --no-verify-jwt
// Schedule it every 5 minutes: Supabase dashboard > Integrations > Cron, or call it from UptimeRobot with the secret below.
// Set a secret first:  supabase secrets set EXPIRE_SECRET=$(openssl rand -hex 16)   then call  .../expire-pending?k=THAT_SECRET
import { createClient } from 'jsr:@supabase/supabase-js@2';
Deno.serve(async (req) => {
  if (new URL(req.url).searchParams.get('k') !== Deno.env.get('EXPIRE_SECRET')) return new Response('forbidden', { status: 403 });
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const { data, error } = await sb.rpc('shk_service_expire_pending');
  return new Response(JSON.stringify({ ok: !error, expired: data ?? 0 }), { headers: { 'Content-Type': 'application/json' } });
});
