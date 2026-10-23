// Safaricom calls this when the customer pays, cancels or times out.
exports.handler = async (event) => {
  const accepted = { statusCode: 200, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ResultCode: 0, ResultDesc: 'Accepted' }) };
  const key = (event.queryStringParameters || {}).k;
  if (!process.env.CALLBACK_SECRET || key !== process.env.CALLBACK_SECRET) return { statusCode: 403, body: 'Forbidden' };
  try {
    const cb = JSON.parse(event.body || '{}').Body.stkCallback;
    const id = cb.CheckoutRequestID;
    const items = (cb.CallbackMetadata && cb.CallbackMetadata.Item) || [];
    const get = n => (items.find(i => i.Name === n) || {}).Value;
    const rec = cb.ResultCode === 0
      ? { status: 'paid', amount: get('Amount'), receipt: get('MpesaReceiptNumber'), t: Date.now() }
      : { status: cb.ResultCode === 1032 ? 'cancelled' : 'failed', reason: cb.ResultDesc, t: Date.now() };
    await fetch(`${process.env.FIREBASE_DB_URL.replace(/\/$/, '')}/tt/payments/${id}.json`, { method: 'PATCH', body: JSON.stringify(rec) });
  } catch (e) { /* always acknowledge so Safaricom does not keep retrying */ }
  return accepted;
};
