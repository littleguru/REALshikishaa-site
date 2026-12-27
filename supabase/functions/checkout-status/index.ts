// POST /functions/v1/checkout-status  { checkout }
// Verifies a card / bank / PayPal checkout with the provider, then settles it
// into the same ledger row the M-Pesa callback writes (shk_service_provider_payment).
// The app polls this after the provider sends the patron back to the site.
// Safe to call again: the receipt is unique, so a payment can never land twice.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { json, preflight } from '../_shared/http.ts';

const env = (k: string) => Deno.env.get(k) ?? '';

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
  const checkout = String(body.checkout ?? '').slice(0, 64);
  if (!checkout) return json(req, 400, { error: 'bad_checkout' });

  const sb = createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'));
  const { data: intent } = await sb.from('shk_pay_intents')
    .select('checkout_id, device_id, kind, ref, amount_kes, status, receipt, payload')
    .eq('checkout_id', checkout).maybeSingle();
  if (!intent) return json(req, 404, { status: 'unknown' });

  const p = (intent.payload || {}) as Record<string, unknown>;
  const method = String(p.method ?? '');
  const provider = String(p.provider ?? '');
  const amount = Number(intent.amount_kes) || 0;
  const info = { method, amount, kind: intent.kind, ref: intent.ref };
  const title = String(p.title ?? p.to ?? p.artist ?? intent.kind ?? 'Shikishaa payment');

  if (intent.status === 'paid') return json(req, 200, { status: 'paid', receipt: intent.receipt, ...info, title });
  if (intent.status !== 'pending') return json(req, 200, { status: intent.status, ...info, title });

  let paid = false;
  let receipt = '';
  let raw: Record<string, unknown> = {};

  try {
    if (provider === 'paystack') {
      const r = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(checkout)}`, {
        headers: { Authorization: `Bearer ${env('PAYSTACK_SECRET_KEY')}` },
      });
      const d = await r.json().catch(() => ({}));
      raw = d;
      if (d.status && d.data?.status === 'success' && Number(d.data.amount) >= amount * 100) {
        paid = true;
        receipt = String(d.data.reference || checkout);
      }
    } else if (provider === 'flutterwave') {
      const r = await fetch(
        `https://api.flutterwave.com/v3/transactions/verify_by_reference?tx_ref=${encodeURIComponent(checkout)}`,
        { headers: { Authorization: `Bearer ${env('FLUTTERWAVE_SECRET_KEY')}` } },
      );
      const d = await r.json().catch(() => ({}));
      raw = d;
      const tx = d.data || {};
      if (d.status === 'success' && tx.status === 'successful' &&
          Number(tx.amount) + 0.5 >= amount && String(tx.currency || 'KES').toUpperCase() === 'KES') {
        paid = true;
        receipt = String(tx.id || tx.tx_ref || checkout);
      }
    } else if (provider === 'paypal') {
      const order = String(p.provider_order ?? '');
      const token = await paypalToken();
      if (!order || !token) throw new Error('paypal_missing');
      const base = env('PAYPAL_ENV') === 'live' ? 'https://api-m.paypal.com' : 'https://api-m.sandbox.paypal.com';
      let cap = await fetch(`${base}/v2/checkout/orders/${encodeURIComponent(order)}/capture`, {
        method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      });
      let d = await cap.json().catch(() => ({}));
      if (!cap.ok) {
        // already captured earlier: read the order instead
        const g = await fetch(`${base}/v2/checkout/orders/${encodeURIComponent(order)}`, {
          headers: { Authorization: `Bearer ${token}` },
        });
        d = await g.json().catch(() => ({}));
      }
      raw = d;
      if (String(d.status || '').toUpperCase() === 'COMPLETED') {
        paid = true;
        const capId = d.purchase_units?.[0]?.payments?.captures?.[0]?.id;
        receipt = String(capId || order);
      }
    } else if (provider === 'bank_manual') {
      return json(req, 200, {
        status: 'pending', ...info, title, manual: true,
        instructions: {
          bank_name: env('BANK_NAME'), account_name: env('BANK_ACCOUNT_NAME'),
          account_number: env('BANK_ACCOUNT_NUMBER'), branch: env('BANK_BRANCH'),
          reference: checkout, amount_kes: amount,
          note: 'Send the exact amount and put the reference in the bank narration. Your item is released when the club confirms the transfer.',
        },
      });
    }
  } catch (e) {
    return json(req, 200, { status: 'pending', ...info, title, note: String((e as Error)?.message ?? 'verify_error') });
  }

  if (!paid) return json(req, 200, { status: 'pending', ...info, title });

  const { data: settled, error } = await sb.rpc('shk_service_provider_payment', {
    p_checkout: checkout, p_method: method || provider, p_receipt: receipt, p_amount: amount, p_raw: raw,
  });
  if (error || (settled && settled.ok === false)) {
    return json(req, 500, { status: 'pending', ...info, title, error: 'settle_failed' });
  }
  return json(req, 200, { status: 'paid', receipt, ...info, title });
});
