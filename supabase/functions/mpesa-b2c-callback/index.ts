// Safaricom B2C ResultURL / QueueTimeOutURL. Deploy with --no-verify-jwt.
// ?k=MPESA_CALLBACK_SECRET protects it (same secret as the STK callback).
// Marks the hourly payout line sent (with the M-Pesa receipt) or failed.
import { createClient } from 'jsr:@supabase/supabase-js@2';

const ok = () => new Response(JSON.stringify({ ResultCode: 0, ResultDesc: 'Accepted' }), {
  headers: { 'Content-Type': 'application/json' },
});

Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (url.searchParams.get('k') !== Deno.env.get('MPESA_CALLBACK_SECRET')) {
    return new Response('forbidden', { status: 403 });
  }
  try {
    const body = await req.json().catch(() => ({}));
    const res = body?.Result ?? body ?? {};
    const timedOut = url.searchParams.get('t') === 'timeout';
    const code = Number(res.ResultCode ?? -1);
    const conversation = String(res.ConversationID ?? res.OriginatorConversationID ?? '');
    const params: Array<{ Key: string; Value?: unknown }> = res.ResultParameters?.ResultParameter ?? [];
    const pick = (k: string) => params.find((p) => p.Key === k)?.Value;
    const receipt = String(res.TransactionID ?? pick('TransactionID') ?? pick('ReceiptNo') ?? pick('ConfirmedAmount') ?? '');
    const okResult = !timedOut && code === 0;
    const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    await sb.rpc('shk_service_payout_line_callback', {
      p_conversation: conversation,
      p_ok: okResult,
      p_receipt: okResult ? (receipt || conversation) : '',
      p_error: okResult ? '' : String(res.ResultDesc ?? (timedOut ? 'timeout' : `result_${code}`)).slice(0, 300),
    });
  } catch (e) {
    try {
      const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
      await sb.rpc('shk_service_alert', {
        p_kind: 'payout_callback_error',
        p_detail: { error: String((e as Error)?.message ?? e).slice(0, 200) },
      });
    } catch (_e) { /* best effort */ }
  }
  return ok();
});
