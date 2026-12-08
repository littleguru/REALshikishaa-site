// Safaricom calls this when the customer pays, cancels, or the prompt times out.
// Deploy with --no-verify-jwt: Safaricom has no Supabase login, so the ?k= secret protects it.
// Always answers 200, fast, so Safaricom does not retry forever.
// All the thinking happens in shk_service_log_callback (idempotent, receipt-unique).
import { createClient } from 'jsr:@supabase/supabase-js@2';

const ok = () => new Response(JSON.stringify({ ResultCode: 0, ResultDesc: 'Accepted' }), {
  headers: { 'Content-Type': 'application/json' },
});

Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (url.searchParams.get('k') !== Deno.env.get('MPESA_CALLBACK_SECRET')) {
    return new Response('forbidden', { status: 403 });
  }
  let sb: ReturnType<typeof createClient> | null = null;
  try {
    const body = await req.json();
    const cb = body?.Body?.stkCallback;
    if (!cb?.CheckoutRequestID) return ok();
    const items: Array<{ Name: string; Value?: unknown }> = cb.CallbackMetadata?.Item ?? [];
    const get = (n: string) => items.find((i) => i.Name === n)?.Value;
    sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    // stored raw for disputes, then settled. Safe to repeat: Safaricom may resend.
    // The customer phone number is deliberately NOT stored.
    await sb.rpc('shk_service_log_callback', {
      p_checkout: cb.CheckoutRequestID,
      p_result: Number(cb.ResultCode),
      p_receipt: String(get('MpesaReceiptNumber') ?? ''),
      p_amount: Number(get('Amount') ?? 0),
      p_raw: {
        ResultCode: cb.ResultCode, ResultDesc: cb.ResultDesc,
        CheckoutRequestID: cb.CheckoutRequestID, MerchantRequestID: cb.MerchantRequestID,
      },
    });
  } catch (e) {
    // a callback we could not record is a payment we must chase by hand
    try {
      await sb?.rpc('shk_service_alert', {
        p_kind: 'callback_unrecorded',
        p_detail: { error: String((e as Error)?.message ?? e).slice(0, 200) },
      });
    } catch (_e) { /* alerts are best-effort */ }
  }
  return ok();
});
