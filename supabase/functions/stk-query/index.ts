// Recovery for a callback that never arrived.
// Safaricom's STK Push Query is asked about every prompt that is still pending
// after 90 seconds. Nothing is ever re-prompted here, so a patron cannot get a
// second PIN request.
//
// Deploy: supabase functions deploy stk-query --no-verify-jwt
// Schedule every 2 minutes (Supabase Cron / UptimeRobot): .../stk-query?k=QUERY_SECRET
//
// Result handling lives in shk_service_query_check:
//   0     -> paid, money recorded as held, flagged 'receipt_unconfirmed'
//            (the query carries no receipt number, so the director matches it
//             to the M-PESA statement before payout)
//   1032  -> cancelled   1037 -> expired   1 -> insufficient funds
//   2001  -> wrong PIN   anything else -> failed
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { stamp } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';
const SANDBOX = env('MPESA_ENV') !== 'production';
const BASE = SANDBOX ? 'https://sandbox.safaricom.co.ke' : 'https://api.safaricom.co.ke';

async function token(): Promise<string | null> {
  const r = await fetch(`${BASE}/oauth/v1/generate?grant_type=client_credentials`, {
    headers: { Authorization: 'Basic ' + btoa(`${env('MPESA_KEY')}:${env('MPESA_SECRET')}`) },
  });
  const d = await r.json();
  return d.access_token ?? null;
}

Deno.serve(async (req) => {
  if (new URL(req.url).searchParams.get('k') !== env('QUERY_SECRET')) {
    return new Response('forbidden', { status: 403 });
  }
  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));

  const { data: list } = await sb.rpc('shk_service_query_list', { p_min_seconds: 90 });
  const pending: Array<{ checkout: string }> = Array.isArray(list) ? list : [];
  if (!pending.length) {
    return new Response(JSON.stringify({ ok: true, checked: 0 }), {
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const tok = await token();
  if (!tok) {
    await sb.rpc('shk_service_alert', { p_kind: 'daraja_auth', p_detail: { stage: 'stk-query' } });
    return new Response(JSON.stringify({ ok: false, error: 'daraja_auth' }), {
      status: 502, headers: { 'Content-Type': 'application/json' },
    });
  }

  const shortcode = env('MPESA_SHORTCODE');
  let checked = 0;
  for (const item of pending.slice(0, 30)) {
    try {
      const ts = stamp();
      const r = await fetch(`${BASE}/mpesa/stkpushquery/v1/query`, {
        method: 'POST',
        headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          BusinessShortCode: shortcode,
          Password: btoa(shortcode + env('MPESA_PASSKEY') + ts),
          Timestamp: ts,
          CheckoutRequestID: item.checkout,
        }),
      });
      const d = await r.json();
      // 500.001.1001 = "still processing, the customer has not answered yet"
      if (d.errorCode === '500.001.1001') continue;
      const code = Number(d.ResultCode);
      if (Number.isFinite(code)) {
        await sb.rpc('shk_service_query_check', {
          p_checkout: item.checkout, p_result: code,
          p_desc: String(d.ResultDesc ?? d.errorMessage ?? ''),
        });
        checked += 1;
      }
    } catch (_e) {
      // transport trouble: leave the prompt pending, the next run picks it up
    }
  }

  return new Response(JSON.stringify({ ok: true, pending: pending.length, checked }), {
    headers: { 'Content-Type': 'application/json' },
  });
});
