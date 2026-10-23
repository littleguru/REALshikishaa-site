// GET ?id=<CheckoutRequestID> -> {status: pending|paid|cancelled|failed, receipt}
exports.handler = async (event) => {
  const id = ((event.queryStringParameters || {}).id || '').replace(/[^A-Za-z0-9_-]/g, '');
  const out = (code, b) => ({ statusCode: code, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(b) });
  if (!id) return out(400, { status: 'unknown' });
  try {
    const r = await fetch(`${process.env.FIREBASE_DB_URL.replace(/\/$/, '')}/tt/payments/${id}.json`);
    const d = await r.json();
    return out(200, d ? { status: d.status, receipt: d.receipt || null, amount: d.amount || null } : { status: 'unknown' });
  } catch (e) { return out(500, { status: 'unknown' }); }
};
