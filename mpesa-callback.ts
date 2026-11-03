// Supabase Edge Function: Safaricom calls this when the customer pays, cancels or the prompt times out.
// NOT RUN AGAINST SAFARICOM: test it in the Daraja sandbox first.
// Deploy:  supabase functions deploy mpesa-callback --no-verify-jwt     (Safaricom has no Supabase login; the secret in the URL protects it)
import { createClient } from 'jsr:@supabase/supabase-js@2';

const ok = () => new Response(JSON.stringify({ ResultCode: 0, ResultDesc: 'Accepted' }), { headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  const url = new URL(req.url);
  // only Safaricom (and you) know the secret in the callback URL
  if (url.searchParams.get('k') !== Deno.env.get('MPESA_CALLBACK_SECRET')) return new Response('forbidden', { status: 403 });
  try {
    const body = await req.json();
    const cb = body?.Body?.stkCallback;
    if (!cb?.CheckoutRequestID) return ok();
    const items: Array<{ Name: string; Value?: unknown }> = cb.CallbackMetadata?.Item ?? [];
    const get = (n: string) => items.find((i) => i.Name === n)?.Value;
    const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    // every callback is stored raw (for disputes), then processed. Safe to repeat: Safaricom may send the same one twice.
    await sb.rpc('shk_service_log_callback', {
      p_checkout: cb.CheckoutRequestID,
      p_result: Number(cb.ResultCode),
      p_receipt: String(get('MpesaReceiptNumber') ?? ''),
      p_amount: Number(get('Amount') ?? 0),
      p_raw: { ResultCode: cb.ResultCode, ResultDesc: cb.ResultDesc, CheckoutRequestID: cb.CheckoutRequestID, MerchantRequestID: cb.MerchantRequestID },
    });   // note: the phone number in the callback is deliberately NOT stored
  } catch (_e) { /* always answer 200 so Safaricom does not retry forever; unmatched callbacks are ignored */ }
  return ok();
});
