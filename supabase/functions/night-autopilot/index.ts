// POST or GET /functions/v1/night-autopilot?k=AUTOPILOT_SECRET
// One autonomous-night tick: open at open_time, advance now playing from the
// crowd queue, stage the golden request / freestyle round, close at close_time,
// recognise held money and run the hourly payout. Schedule every minute:
// "* * * * *". The same job also runs in the database (pg_cron shk_night_tick).
// The switch is shk_night_settings.autonomous, set in the Autonomy console.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json } from '../_shared/http.ts';

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const key = url.searchParams.get('k') || req.headers.get('x-autopilot-key') || '';
  const secret = Deno.env.get('AUTOPILOT_SECRET') ?? '';
  if (!secret) return json(req, 503, { error: 'autopilot_not_configured' });
  if (key !== secret) return json(req, 403, { error: 'forbidden' });

  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const { data, error } = await sb.rpc('shk_service_night_tick');
  if (error) return json(req, 500, { error: 'tick_failed', detail: error.message });
  return json(req, 200, data ?? { ok: true });
});
