// POST {device, phone, amount, kind, ref, payload} -> {checkout_id}
// Starts a real Safaricom Daraja STK push and records the intent as pending.
// The app then polls shk_payment_status / shk_pay_status until the callback says paid.
//
// Rules baked in here:
//   * never prompts the same phone twice inside the rate window (shk_service_rate_ok)
//   * never prompts for less than the server-side price of a wall milestone
//   * gifts have a KSh 50 floor, the same as the app shows
//   * the raw phone number is never stored; only a salted hash
//   * a failed prompt is reported to the app, never retried automatically
//
// TEST MONEY: POST {test:true, ...} + header x-test-key: MPESA_TEST_SECRET, with
// MPESA_TEST_MODE=true, records a HELD payment without ever calling Safaricom.
// Test rows are tagged is_test, are excluded from earnings and the night summary,
// and are cleared from the dashboard with one button. The rehearsal is real
// database, real ledger code, no money. While test mode is on, ordinary requests
// are refused (409) so nothing can be half-real.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json, preflight, normPhone, stamp } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';
const SANDBOX = env('MPESA_ENV') !== 'production';
const BASE = SANDBOX ? 'https://sandbox.safaricom.co.ke' : 'https://api.safaricom.co.ke';

/** One-way hash so a repeated prompt can be counted without keeping the number. */
async function phoneHash(phone: string): Promise<string> {
  const data = new TextEncoder().encode(phone + '|' + env('MPESA_PHONE_PEPPER'));
  const buf = await crypto.subtle.digest('SHA-256', data);
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('').slice(0, 32);
}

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

  const wantsTest = body.test === true;

  if (!phone && !wantsTest) return json(req, 400, { error: 'bad_phone' });
  if (!(amount >= 1 && amount <= 150000)) return json(req, 400, { error: 'bad_amount' });
  if (!device) return json(req, 400, { error: 'bad_device' });
  if (!kind) return json(req, 400, { error: 'bad_kind' });
  if (kind === 'gift' && amount < 50) return json(req, 400, { error: 'gift_min_50' });

  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));

  // ---- rehearsal: a held payment in the real ledger, no M-Pesa, no money ----
  if (wantsTest) {
    if (env('MPESA_TEST_MODE') !== 'true') return json(req, 403, { error: 'test_mode_off' });
    const testKey = env('MPESA_TEST_SECRET');
    if (!testKey || req.headers.get('x-test-key') !== testKey) {
      return json(req, 403, { error: 'test_key' });
    }
    const subj = String(body.subject ?? (payload as Record<string, unknown>).artist
      ?? (payload as Record<string, unknown>).to ?? '').slice(0, 40);
    const { data } = await sb.rpc('shk_service_test_payment', {
      p_kind: kind, p_amount: amount, p_subject: subj,
      p_device: device, p_ref: ref, p_payload: { ...payload, test: true },
    });
    if (!data || data.ok === false) {
      return json(req, 400, { error: (data && data.why) || 'test_failed' });
    }
    return json(req, 200, { ...data, test: true });
  }

  // a wall milestone is priced by the database, not by the phone
  if (kind === 'wall') {
    const { data: priced } = await sb.rpc('shk_service_wall_amount', { p_post: ref });
    const due = Number(priced ?? 0);
    if (!(due > 0)) return json(req, 400, { error: 'bad_wall_post' });
    if (amount !== due) return json(req, 400, { error: 'wall_price_mismatch', due });
  }

  // one prompt at a time per phone: 3 prompts per 10 minutes
  const hash = await phoneHash(phone);
  const { data: rate } = await sb.rpc('shk_service_rate_ok', {
    p_phone_hash: hash, p_device: device, p_max: 3, p_seconds: 600,
  });
  if (rate && rate.ok === false) {
    return json(req, 429, { error: 'too_many_prompts', max: rate.max ?? 3 });
  }

  const checkout = 'SHK' + crypto.randomUUID().replace(/-/g, '').slice(0, 24).toUpperCase();

  // rehearsal mode is on: never pretend a real payment happened
  if (env('MPESA_TEST_MODE') === 'true') {
    return json(req, 409, { error: 'test_mode_on' });
  }

  const key = env('MPESA_KEY'), secret = env('MPESA_SECRET');
  const passkey = env('MPESA_PASSKEY');
  const cbSecret = env('MPESA_CALLBACK_SECRET');
  // The Buy Goods till is registered by the director in the dashboard (shk_mpesa_config).
  // It is read first; the old env values stay as a fallback.
  let cfg: Record<string, string> | null = null;
  try {
    const { data } = await sb.rpc('shk_service_mpesa_config');
    if (data && typeof data === 'object') cfg = data as Record<string, string>;
  } catch (_e) { /* function not applied yet: use env */ }
  const tillMode = (cfg?.type || env('MPESA_TYPE')) === 'till';
  const shortcode = String(cfg?.shortcode || env('MPESA_SHORTCODE') || cfg?.till || '').replace(/\D/g, '');
  const till = String(cfg?.till || env('MPESA_TILL') || '').replace(/\D/g, '');
  const partyB = tillMode ? (till || shortcode) : shortcode;
  if (!key || !secret || !shortcode || !passkey || !cbSecret || (tillMode && !partyB)) {
    await sb.rpc('shk_service_alert', {
      p_kind: 'stk_not_configured',
      p_detail: { missing: [!key && 'MPESA_KEY', !secret && 'MPESA_SECRET',
        !shortcode && 'TILL_NUMBER (or MPESA_SHORTCODE)', !passkey && 'MPESA_PASSKEY',
        !cbSecret && 'MPESA_CALLBACK_SECRET', tillMode && !partyB && 'MPESA_TILL'].filter(Boolean) },
    });
    return json(req, 500, { error: 'money_not_configured' });
  }

  try {
    const tr = await fetch(`${BASE}/oauth/v1/generate?grant_type=client_credentials`, {
      headers: { Authorization: 'Basic ' + btoa(`${key}:${secret}`) },
    });
    const tok = await tr.json();
    if (!tok.access_token) {
      await sb.rpc('shk_service_alert', { p_kind: 'daraja_auth', p_detail: { stage: 'oauth' } });
      return json(req, 502, { error: 'daraja_auth' });
    }

    const ts = stamp();
    const callback = `${env('SUPABASE_URL')}/functions/v1/mpesa-callback?k=${encodeURIComponent(cbSecret)}`;
    const res = await fetch(`${BASE}/mpesa/stkpush/v1/processrequest`, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + tok.access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        BusinessShortCode: shortcode,
        Password: btoa(shortcode + passkey + ts),
        Timestamp: ts,
        TransactionType: tillMode ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline',
        Amount: amount,
        PartyA: phone,
        PartyB: partyB,
        PhoneNumber: phone,
        CallBackURL: callback,
        AccountReference: 'Shikishaa',
        TransactionDesc: 'Shikishaa',
      }),
    });
    const d = await res.json();
    if (d.ResponseCode !== '0') {
      // no automatic retry: the customer must not get a second prompt
      await sb.rpc('shk_service_alert', {
        p_kind: 'stk_rejected',
        p_detail: { error: d.errorMessage || d.ResponseDescription || 'stk_failed', kind },
      });
      return json(req, 502, { error: d.errorMessage || d.ResponseDescription || 'stk_failed' });
    }

    await sb.rpc('shk_service_payment_pending', {
      p_checkout: d.CheckoutRequestID, p_device: device, p_kind: kind,
      p_ref: ref, p_amount: amount, p_payload: { ...payload, phone_hash: hash },
    });
    return json(req, 200, { checkout_id: d.CheckoutRequestID });
  } catch (_e) {
    await sb.rpc('shk_service_alert', { p_kind: 'stk_exception', p_detail: { kind } });
    return json(req, 500, { error: 'payment_service' });
  }
});
