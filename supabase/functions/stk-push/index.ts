// POST {device, phone, amount, kind, ref, payload} -> {checkout_id}
// Starts a real Safaricom Daraja STK push and records the intent as pending.
// The app then polls shk_payment_status (and shk_pay_status) until the callback says paid.
// MPESA_TEST_MODE=true short-circuits Daraja: no prompt is sent and nothing is charged.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json, preflight, normPhone, stamp } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';
const SANDBOX = env('MPESA_ENV') !== 'production';
const BASE = SANDBOX ? 'https://sandbox.safaricom.co.ke' : 'https://api.safaricom.co.ke';

Deno.serve(async (req) => {
  const pf = preflight(req);
  if (pf) return pf;
  if (req.method !== 'POST') return json(req, 405, { error: 'POST only' });

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json(req, 400, { error: 'bad_json' });
  }

  const phone = normPhone(body.phone);
  const amount = Math.round(Number(body.amount));
  const device = String(body.device ?? '').slice(0, 64);
  const kind = String(body.kind ?? '').slice(0, 32);
  const ref = String(body.ref ?? '').slice(0, 64);
  const payload = (body.payload && typeof body.payload === 'object') ? body.payload : {};

  if (!phone) return json(req, 400, { error: 'bad_phone' });
  if (!(amount >= 1 && amount <= 150000)) return json(req, 400, { error: 'bad_amount' });
  if (!device) return json(req, 400, { error: 'bad_device' });
  if (!kind) return json(req, 400, { error: 'bad_kind' });

  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));
  const checkout = 'SHK' + crypto.randomUUID().replace(/-/g, '').slice(0, 24).toUpperCase();

  // ---- test mode: never talks to Safaricom, never credits anything ----
  if (env('MPESA_TEST_MODE') === 'true') {
    await sb.rpc('shk_service_payment_pending', {
      p_checkout: checkout, p_device: device, p_kind: kind, p_ref: ref,
      p_amount: amount, p_payload: { ...payload, test: true },
    });
    return json(req, 200, {
      checkout_id: checkout, test: true,
      message: 'Test mode: no M-Pesa prompt was sent and nothing was charged.',
    });
  }

  const key = env('MPESA_KEY'), secret = env('MPESA_SECRET');
  const shortcode = env('MPESA_SHORTCODE'), passkey = env('MPESA_PASSKEY');
  const cbSecret = env('MPESA_CALLBACK_SECRET');
  if (!key || !secret || !shortcode || !passkey || !cbSecret) {
    return json(req, 500, { error: 'money_not_configured' });
  }

  try {
    const tr = await fetch(`${BASE}/oauth/v1/generate?grant_type=client_credentials`, {
      headers: { Authorization: 'Basic ' + btoa(`${key}:${secret}`) },
    });
    const tok = await tr.json();
    if (!tok.access_token) return json(req, 502, { error: 'daraja_auth' });

    const ts = stamp();
    const till = env('MPESA_TYPE') === 'till';
    const callback = `${env('SUPABASE_URL')}/functions/v1/mpesa-callback?k=${encodeURIComponent(cbSecret)}`;
    const res = await fetch(`${BASE}/mpesa/stkpush/v1/processrequest`, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + tok.access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        BusinessShortCode: shortcode,
        Password: btoa(shortcode + passkey + ts),
        Timestamp: ts,
        TransactionType: till ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline',
        Amount: amount,
        PartyA: phone,
        PartyB: env('MPESA_TILL') || shortcode,
        PhoneNumber: phone,
        CallBackURL: callback,
        AccountReference: 'Shikishaa',
        TransactionDesc: 'Shikishaa',
      }),
    });
    const d = await res.json();
    if (d.ResponseCode !== '0') {
      return json(req, 502, { error: d.errorMessage || d.ResponseDescription || 'stk_failed' });
    }

    await sb.rpc('shk_service_payment_pending', {
      p_checkout: d.CheckoutRequestID, p_device: device, p_kind: kind,
      p_ref: ref, p_amount: amount, p_payload: payload,
    });
    return json(req, 200, { checkout_id: d.CheckoutRequestID });
  } catch (_e) {
    return json(req, 500, { error: 'payment_service' });
  }
});
