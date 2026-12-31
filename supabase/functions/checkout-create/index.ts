// POST /functions/v1/checkout-create
//   { probe: true }                                  -> which payment methods are switched on
//   { device, kind, ref, amount, payload, method }   -> start a real checkout
//
// M-Pesa (STK push) is handled by stk-push. This function handles the other
// real methods through a hosted checkout page, so the patron sees a normal
// company checkout: Card (Visa, Mastercard, Verve), Bank, PayPal, Apple Pay,
// Google Pay. Every provider is optional: a method is offered only when its
// keys are set in Supabase secrets. Nothing is ever simulated here.
//
// Secrets (set only the ones you use):
//   PAYSTACK_SECRET_KEY            cards + bank transfer (Kenya, KES)
//   FLUTTERWAVE_SECRET_KEY         cards + bank + Apple Pay + Google Pay
//   PAYPAL_CLIENT_ID, PAYPAL_CLIENT_SECRET, PAYPAL_ENV=sandbox|live
//   KES_PER_USD (optional, default 130)  PayPal does not settle in KES
//   BANK_NAME, BANK_ACCOUNT_NAME, BANK_ACCOUNT_NUMBER, BANK_BRANCH  manual bank transfer
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json, preflight } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';
const ORIGINS = (env('APP_ORIGINS') || 'https://realshikishaa-site.trapshikishaa.workers.dev,https://shikishaa.trapshikishaa.workers.dev')
  .split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean);
const APP_ORIGIN = ORIGINS[0];
const KES_PER_USD = Number(env('KES_PER_USD')) || 130;

const paystackOn = () => !!env('PAYSTACK_SECRET_KEY');
const flutterOn = () => !!env('FLUTTERWAVE_SECRET_KEY');
const paypalOn = () => !!(env('PAYPAL_CLIENT_ID') && env('PAYPAL_CLIENT_SECRET'));
const bankManualOn = () => !!(env('BANK_ACCOUNT_NUMBER') && env('BANK_NAME') && env('BANK_ACCOUNT_NAME'));

const KINDS = ['boost', 'stage', 'golden', 'mcvote', 'djvote', 'tip', 'tipdj', 'tipmc', 'tippatron', 'shout', 'shoutartist', 'gift', 'merch', 'wall', 'brand', 'promo', 'default'];

function channels() {
  const card = paystackOn() || flutterOn();
  const bank = paystackOn() || flutterOn() || bankManualOn();
  return [
    { id: 'mpesa', enabled: true, label: 'M-Pesa', note: 'Safaricom STK push to your phone' },
    { id: 'card', enabled: card, label: 'Card', note: card ? 'Visa · Mastercard · Verve · secure 3-D Secure page' : 'Add Paystack or Flutterwave keys to switch on cards' },
    { id: 'bank', enabled: bank, label: 'Bank', note: bank ? (paystackOn() || flutterOn() ? 'Bank transfer through the secure provider page' : 'Bank transfer with the club account details') : 'Add Paystack, Flutterwave or bank details to switch on bank payments' },
    { id: 'paypal', enabled: paypalOn(), label: 'PayPal', note: paypalOn() ? `PayPal balance or linked card · billed in USD (KSh ${KES_PER_USD} = $1)` : 'Add PayPal keys to switch on PayPal' },
    { id: 'applepay', enabled: flutterOn(), label: 'Apple Pay', note: flutterOn() ? 'One-tap Apple Pay' : 'Add Flutterwave keys to switch on Apple Pay' },
    { id: 'googlepay', enabled: flutterOn(), label: 'Google Pay', note: flutterOn() ? 'One-tap Google Pay' : 'Add Flutterwave keys to switch on Google Pay' },
  ];
}

async function paypalToken(): Promise<string | null> {
  const base = env('PAYPAL_ENV') === 'live' ? 'https://api-m.paypal.com' : 'https://api-m.sandbox.paypal.com';
  const r = await fetch(`${base}/v1/oauth2/token`, {
    method: 'POST',
    headers: {
      Authorization: 'Basic ' + btoa(`${env('PAYPAL_CLIENT_ID')}:${env('PAYPAL_CLIENT_SECRET')}`),
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: 'grant_type=client_credentials',
  });
  const d = await r.json().catch(() => ({}));
  return d.access_token ?? null;
}

Deno.serve(async (req) => {
  const pf = preflight(req);
  if (pf) return pf;
  if (req.method !== 'POST') return json(req, 405, { error: 'POST only' });

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json(req, 400, { error: 'bad_json' }); }

  if (body.probe === true) {
    return json(req, 200, { ok: true, channels: channels(), test_mode: env('MPESA_TEST_MODE') === 'true' });
  }

  const method = String(body.method ?? 'card').toLowerCase();
  const device = String(body.device ?? '').slice(0, 64);
  const kind = String(body.kind ?? '').slice(0, 32);
  const ref = String(body.ref ?? '').slice(0, 64);
  const amount = Math.round(Number(body.amount));
  const payload = (body.payload && typeof body.payload === 'object') ? body.payload as Record<string, unknown> : {};

  if (!device) return json(req, 400, { error: 'bad_device' });
  if (!KINDS.includes(kind)) return json(req, 400, { error: 'bad_kind' });
  if (!(amount >= 1 && amount <= 150000)) return json(req, 400, { error: 'bad_amount' });
  if (kind === 'gift' && amount < 50) return json(req, 400, { error: 'gift_min_50' });
  if (method === 'mpesa') return json(req, 400, { error: 'use_stk_push' });
  // M-Pesa test mode only affects stk-push. PayPal, bank and card checkouts still run.

  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));

  // a wall milestone is priced by the database, not by the phone
  if (kind === 'wall') {
    const { data: priced } = await sb.rpc('shk_service_wall_amount', { p_post: ref });
    const due = Number(priced ?? 0);
    if (!(due > 0)) return json(req, 400, { error: 'bad_wall_post' });
    if (amount !== due) return json(req, 400, { error: 'wall_price_mismatch', due });
  }

  if (!channels().find((c) => c.id === method)?.enabled) {
    return json(req, 400, { error: 'method_not_configured', method });
  }

  const originHeader = (req.headers.get('origin') || '').replace(/\/+$/, '');
  const siteOrigin = (originHeader && (ORIGINS.includes(originHeader) || ORIGINS.includes('*'))) ? originHeader : APP_ORIGIN;
  const checkout = 'SHK' + crypto.randomUUID().replace(/-/g, '').slice(0, 24).toUpperCase();
  const returnUrl = `${siteOrigin}/?checkout=${checkout}&method=${method}`;
  let provider = '';
  let redirect = '';
  let providerOrder = '';
  let amountUsd = '';
  let instructions: Record<string, unknown> | null = null;

  try {
    if (method === 'card' || method === 'bank') {
      if (paystackOn()) {
        provider = 'paystack';
        const r = await fetch('https://api.paystack.co/transaction/initialize', {
          method: 'POST',
          headers: { Authorization: `Bearer ${env('PAYSTACK_SECRET_KEY')}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            email: `${device}@pay.shikishaa.app`,
            amount: amount * 100,
            currency: 'KES',
            reference: checkout,
            callback_url: returnUrl,
            channels: method === 'bank' ? ['bank_transfer', 'bank'] : ['card'],
            metadata: { kind, device },
          }),
        });
        const d = await r.json().catch(() => ({}));
        if (!d.status || !d.data?.authorization_url) throw new Error(d.message || 'paystack_failed');
        redirect = d.data.authorization_url;
      } else if (flutterOn()) {
        provider = 'flutterwave';
        const r = await fetch('https://api.flutterwave.com/v3/payments', {
          method: 'POST',
          headers: { Authorization: `Bearer ${env('FLUTTERWAVE_SECRET_KEY')}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({
            tx_ref: checkout, amount, currency: 'KES', redirect_url: returnUrl,
            customer: { email: `${device}@pay.shikishaa.app`, name: 'Shikishaa guest' },
            payment_options: method === 'bank' ? 'banktransfer' : 'card',
            customizations: { title: 'Shikishaa', description: kind },
          }),
        });
        const d = await r.json().catch(() => ({}));
        if (d.status !== 'success' || !d.data?.link) throw new Error(d.message || 'flutterwave_failed');
        redirect = d.data.link;
      } else if (method === 'bank' && bankManualOn()) {
        provider = 'bank_manual';
        instructions = {
          bank_name: env('BANK_NAME'), account_name: env('BANK_ACCOUNT_NAME'),
          account_number: env('BANK_ACCOUNT_NUMBER'), branch: env('BANK_BRANCH'),
          reference: checkout, amount_kes: amount,
          note: 'Send the exact amount and put the reference in the bank narration. Your item is released when the club confirms the transfer.',
        };
      } else {
        throw new Error('method_not_configured');
      }
    } else if (method === 'paypal') {
      provider = 'paypal';
      const token = await paypalToken();
      if (!token) throw new Error('paypal_auth');
      const base = env('PAYPAL_ENV') === 'live' ? 'https://api-m.paypal.com' : 'https://api-m.sandbox.paypal.com';
      const usd = Math.max(0.01, Math.round((amount / KES_PER_USD) * 100) / 100).toFixed(2);
      amountUsd = usd;
      const r = await fetch(`${base}/v2/checkout/orders`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          intent: 'CAPTURE',
          purchase_units: [{
            reference_id: checkout, custom_id: checkout,
            description: `Shikishaa ${kind}`.slice(0, 127),
            amount: { currency_code: 'USD', value: usd },
          }],
          application_context: {
            brand_name: 'Shikishaa', user_action: 'PAY_NOW',
            return_url: `${returnUrl}&paypal=return`,
            cancel_url: `${siteOrigin}/?checkout=${checkout}&method=paypal&cancelled=1`,
          },
        }),
      });
      const d = await r.json().catch(() => ({}));
      const link = (d.links || []).find((l: { rel: string; href: string }) => l.rel === 'approve');
      if (!d.id || !link) throw new Error(d.message || 'paypal_failed');
      providerOrder = d.id;
      redirect = link.href;
    } else if (method === 'applepay' || method === 'googlepay') {
      if (!flutterOn()) throw new Error('method_not_configured');
      provider = 'flutterwave';
      const r = await fetch('https://api.flutterwave.com/v3/payments', {
        method: 'POST',
        headers: { Authorization: `Bearer ${env('FLUTTERWAVE_SECRET_KEY')}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tx_ref: checkout, amount, currency: 'KES', redirect_url: returnUrl,
          customer: { email: `${device}@pay.shikishaa.app`, name: 'Shikishaa guest' },
          payment_options: method,
          customizations: { title: 'Shikishaa', description: kind },
        }),
      });
      const d = await r.json().catch(() => ({}));
      if (d.status !== 'success' || !d.data?.link) throw new Error(d.message || 'flutterwave_failed');
      redirect = d.data.link;
    } else {
      throw new Error('bad_method');
    }

    const fullPayload = { ...payload, method, provider, ...(providerOrder ? { provider_order: providerOrder } : {}) };
    const { error: recErr } = await sb.rpc('shk_service_payment_pending', {
      p_checkout: checkout, p_device: device, p_kind: kind, p_ref: ref,
      p_amount: amount, p_payload: fullPayload,
    });
    if (recErr) throw new Error('record_failed');

    return json(req, 200, {
      ok: true, checkout_id: checkout, method, provider, amount,
      ...(amountUsd ? { amount_usd: amountUsd } : {}),
      redirect: redirect || null, manual: !!instructions, instructions,
    });
  } catch (e) {
    try {
      await sb.rpc('shk_service_payment_pending', {
        p_checkout: checkout, p_device: device, p_kind: kind, p_ref: ref,
        p_amount: amount, p_payload: { ...payload, method, provider },
      });
      await sb.from('shk_pay_intents').update({ status: 'failed', updated_at: new Date().toISOString() }).eq('checkout_id', checkout);
    } catch (_e) { /* best effort */ }
    await sb.rpc('shk_service_alert', {
      p_kind: 'provider_checkout_failed',
      p_detail: { method, provider, error: String((e as Error)?.message ?? e).slice(0, 200) },
    });
    const msg = String((e as Error)?.message ?? 'checkout_failed');
    return json(req, 502, { error: msg === 'method_not_configured' ? msg : 'provider_failed', detail: msg });
  }
});
