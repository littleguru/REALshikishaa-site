// POST {phone, amount} -> starts an M-Pesa STK push (Daraja) and records it as pending.
const BASE = process.env.MPESA_ENV === 'production' ? 'https://api.safaricom.co.ke' : 'https://sandbox.safaricom.co.ke';
const json = (code, body) => ({ statusCode: code, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });

const normPhone = p => {
  const d = String(p || '').replace(/\D/g, '');
  if (/^0[17]\d{8}$/.test(d)) return '254' + d.slice(1);
  if (/^254[17]\d{8}$/.test(d)) return d;
  return null;
};
const stamp = () => new Date(Date.now() + 3 * 3600e3).toISOString().replace(/\D/g, '').slice(0, 14); // Nairobi time YYYYMMDDHHmmss

exports.handler = async (event) => {
  if (event.httpMethod !== 'POST') return json(405, { ok: false, error: 'POST only' });
  const { MPESA_KEY, MPESA_SECRET, MPESA_SHORTCODE, MPESA_PASSKEY, CALLBACK_SECRET, FIREBASE_DB_URL } = process.env;
  if (!MPESA_KEY || !MPESA_SECRET || !MPESA_SHORTCODE || !MPESA_PASSKEY || !CALLBACK_SECRET || !FIREBASE_DB_URL)
    return json(500, { ok: false, error: 'Server is missing M-Pesa settings' });

  let body; try { body = JSON.parse(event.body || '{}'); } catch { return json(400, { ok: false, error: 'Bad JSON' }); }
  const phone = normPhone(body.phone), amount = Math.round(Number(body.amount));
  if (!phone) return json(400, { ok: false, error: 'Invalid phone number' });
  if (!(amount >= 1 && amount <= 150000)) return json(400, { ok: false, error: 'Invalid amount' });

  try {
    const tr = await fetch(`${BASE}/oauth/v1/generate?grant_type=client_credentials`, {
      headers: { Authorization: 'Basic ' + Buffer.from(`${MPESA_KEY}:${MPESA_SECRET}`).toString('base64') }
    });
    const { access_token } = await tr.json();
    if (!access_token) return json(502, { ok: false, error: 'Could not authenticate with Safaricom' });

    const Timestamp = stamp();
    const till = process.env.MPESA_TYPE === 'till'; // buy goods till vs paybill
    const origin = process.env.URL || `https://${event.headers.host}`;
    const res = await fetch(`${BASE}/mpesa/stkpush/v1/processrequest`, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        BusinessShortCode: MPESA_SHORTCODE,
        Password: Buffer.from(MPESA_SHORTCODE + MPESA_PASSKEY + Timestamp).toString('base64'),
        Timestamp,
        TransactionType: till ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline',
        Amount: amount,
        PartyA: phone,
        PartyB: process.env.MPESA_TILL || MPESA_SHORTCODE,
        PhoneNumber: phone,
        CallBackURL: `${origin}/.netlify/functions/mpesa-callback?k=${encodeURIComponent(CALLBACK_SECRET)}`,
        AccountReference: 'Shikishaa',
        TransactionDesc: 'Shikishaa'
      })
    });
    const d = await res.json();
    if (d.ResponseCode !== '0') return json(502, { ok: false, error: d.errorMessage || d.ResponseDescription || 'STK push failed' });

    const id = d.CheckoutRequestID;
    await fetch(`${FIREBASE_DB_URL.replace(/\/$/, '')}/tt/payments/${id}.json`, {
      method: 'PUT', body: JSON.stringify({ status: 'pending', amount, t: Date.now() })
    });
    return json(200, { ok: true, id });
  } catch (e) {
    return json(500, { ok: false, error: 'Payment service error' });
  }
};
