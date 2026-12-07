// Public health check for uptime monitors. Deploy: supabase functions deploy health --no-verify-jwt
// Monitor https://YOURREF.supabase.co/functions/v1/health and alert when it is not 200 with ok:true.
import { createClient } from 'jsr:@supabase/supabase-js@2';

Deno.serve(async () => {
  const t0 = Date.now();
  try {
    const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!);
    const { data, error } = await sb.rpc('shk_health');
    if (error || !data?.ok) throw new Error('db');
    return new Response(JSON.stringify({ ok: true, live: data.live, db_ms: Date.now() - t0 }), {
      headers: { 'Content-Type': 'application/json' },
    });
  } catch (_e) {
    return new Response(JSON.stringify({ ok: false }), {
      status: 503, headers: { 'Content-Type': 'application/json' },
    });
  }
});
