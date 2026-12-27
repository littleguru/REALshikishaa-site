// Shared CORS + JSON helpers for the Shikishaa edge functions.
// Only the club app origins may call these functions from a browser.
const ALLOWED = (Deno.env.get('APP_ORIGINS') ||
  'https://realshikishaa-site.trapshikishaa.workers.dev,https://shikishaa.trapshikishaa.workers.dev')
  .split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean);

export function cors(req: Request): Record<string, string> {
  const origin = req.headers.get('origin') || '';
  const ok = ALLOWED.includes(origin) || ALLOWED.includes('*');
  return {
    'Access-Control-Allow-Origin': ok ? origin : ALLOWED[0],
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
    'Access-Control-Max-Age': '86400',
    Vary: 'Origin',
  };
}

export function json(req: Request, code: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: code,
    headers: { ...cors(req), 'Content-Type': 'application/json' },
  });
}

export function preflight(req: Request): Response | null {
  return req.method === 'OPTIONS' ? new Response(null, { status: 204, headers: cors(req) }) : null;
}

/** 0712345678 / +254712345678 / 254712345678 -> 254712345678 */
export function normPhone(input: unknown): string | null {
  const d = String(input ?? '').replace(/\D/g, '');
  if (/^0[17]\d{8}$/.test(d)) return '254' + d.slice(1);
  if (/^254[17]\d{8}$/.test(d)) return d;
  return null;
}

/** Nairobi timestamp YYYYMMDDHHmmss for Daraja. */
export function stamp(): string {
  return new Date(Date.now() + 3 * 3600e3).toISOString().replace(/\D/g, '').slice(0, 14);
}
