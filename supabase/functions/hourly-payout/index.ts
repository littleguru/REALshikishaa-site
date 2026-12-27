// POST or GET /functions/v1/hourly-payout?k=PAYOUT_SECRET
// Runs the hourly stakeholder payout and sends each queued line by M-Pesa B2C
// when the B2C secrets are set. Schedule every hour: "0 * * * *".
//
// 1. shk_service_hourly_payout() recognises delivered money and creates one
//    payout line per stakeholder for the hour (artist, dj, venue director,
//    shikishaa, main character, brand, promoter).
// 2. Lines with an M-Pesa number are sent with Safaricom B2C (BusinessPayment).
//    Safaricom calls mpesa-b2c-callback with the result, which marks the line
//    sent and moves the balance's paid_out.
// 3. Without B2C secrets the lines stay queued for the dashboard button.
//
// Secrets: PAYOUT_SECRET, MPESA_B2C_INITIATOR, MPESA_B2C_CREDENTIAL,
//          MPESA_B2C_SHORTCODE, MPESA_B2C_COMMAND_ID (default BusinessPayment)
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json, normPhone } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';
const SANDBOX = env('MPESA_ENV') !== 'production';
const BASE = SANDBOX ? 'https://sandbox.safaricom.co.ke' : 'https://api.safaricom.co.ke';

type Line = { line: string; party: string; subject: string; msisdn: string; amount: number; beneficiary: string };

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const key = url.searchParams.get('k') || req.headers.get('x-payout-key') || '';
  const secret = env('PAYOUT_SECRET');
  if (!secret) return json(req, 503, { error: 'payout_not_configured' });
  if (key !== secret) return json(req, 403, { error: 'forbidden' });

  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));

  const { data: run, error: runErr } = await sb.rpc('shk_service_hourly_payout', {
    p_min_kes: 10, p_trigger: 'edge',
  });
  if (runErr) return json(req, 500, { error: 'payout_run_failed', detail: runErr.message });

  const b2cReady = !!(env('MPESA_B2C_INITIATOR') && env('MPESA_B2C_CREDENTIAL') &&
    env('MPESA_B2C_SHORTCODE') && env('MPESA_CALLBACK_SECRET'));
  if (!b2cReady) {
    return json(req, 200, {
      ok: true, run, b2c: false,
      note: 'Lines are queued. Add MPESA_B2C_* secrets to send them automatically, or send from the dashboard.',
    });
  }

  const { data: pending } = await sb.rpc('shk_service_payout_lines_pending', { p_limit: 30 });
  const lines: Line[] = Array.isArray(pending) ? pending : [];
  if (!lines.length) return json(req, 200, { ok: true, run, b2c: true, sent: 0, queued: 0 });

  const key1 = env('MPESA_KEY'), sec1 = env('MPESA_SECRET');
  const tr = await fetch(`${BASE}/oauth/v1/generate?grant_type=client_credentials`, {
    headers: { Authorization: 'Basic ' + btoa(`${key1}:${sec1}`) },
  });
  const tok = await tr.json().catch(() => ({}));
  if (!tok.access_token) {
    await sb.rpc('shk_service_alert', { p_kind: 'daraja_auth', p_detail: { stage: 'payout' } });
    return json(req, 502, { ok: false, error: 'daraja_auth', run });
  }

  const cbBase = `${env('SUPABASE_URL')}/functions/v1/mpesa-b2c-callback?k=${encodeURIComponent(env('MPESA_CALLBACK_SECRET'))}`;
  let sent = 0, failed = 0;
  for (const l of lines) {
    const phone = normPhone(l.msisdn);
    if (!phone) {
      await sb.rpc('shk_service_payout_line_result', {
        p_line: l.line, p_status: 'failed', p_ref: '', p_error: 'bad_phone',
      });
      failed += 1;
      continue;
    }
    try {
      const r = await fetch(`${BASE}/mpesa/b2c/v1/paymentrequest`, {
        method: 'POST',
        headers: { Authorization: 'Bearer ' + tok.access_token, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          OriginatorConversationID: l.line,
          InitiatorName: env('MPESA_B2C_INITIATOR'),
          SecurityCredential: env('MPESA_B2C_CREDENTIAL'),
          CommandID: env('MPESA_B2C_COMMAND_ID') || 'BusinessPayment',
          Amount: l.amount,
          PartyA: env('MPESA_B2C_SHORTCODE'),
          PartyB: phone,
          Remarks: `Shikishaa ${l.party}`.slice(0, 100),
          QueueTimeOutURL: `${cbBase}&t=timeout`,
          ResultURL: cbBase,
          Occasion: 'Shikishaa payout',
        }),
      });
      const d = await r.json().catch(() => ({}));
      if (d.ConversationID) {
        await sb.rpc('shk_service_payout_line_result', {
          p_line: l.line, p_status: 'processing', p_ref: String(d.ConversationID), p_error: '',
        });
        sent += 1;
      } else {
        await sb.rpc('shk_service_payout_line_result', {
          p_line: l.line, p_status: 'failed', p_ref: '',
          p_error: String(d.errorMessage || d.ResponseDescription || 'b2c_rejected').slice(0, 300),
        });
        failed += 1;
      }
    } catch (e) {
      await sb.rpc('shk_service_payout_line_result', {
        p_line: l.line, p_status: 'failed', p_ref: '',
        p_error: String((e as Error)?.message ?? 'b2c_error').slice(0, 300),
      });
      failed += 1;
    }
  }
  return json(req, 200, { ok: true, run, b2c: true, queued: lines.length, sent, failed });
});
