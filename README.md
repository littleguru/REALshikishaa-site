# Shikishaa

**The crowd picks the music. The club gets paid for it.**

Shikishaa is a mobile web app for clubs and events in Kenya. Party-goers scan a QR code on the club screens and, from their own phones, request songs, vote on what plays next, vote for which artist hits the stage, send shout-outs, celebrate birthdays and milestones, and tip the DJ, all paid through M-Pesa. The DJ gets a private booth screen with a live, crowd-ranked queue, and a big-screen "wall" shows the best of it to the whole room.

**Live:** https://shikishaa.trapshikishaa.workers.dev

## Pages

| Route | File | What it is |
|---|---|---|
| `/` | `index.html` | The whole patron + DJ app |
| `/wall` | `wall.html` | The club big-screen display |
| `/community` | `community.html` | Artists, Q&A, Jaba rooms, creative store, challenges |
| `/venue-dashboard` | `venue-dashboard.html` | Venue management, finance, merch fulfilment |
| `/artist.html?a=<slug>` | `artist.html` + `artists.json` | Artist profiles for The Trap House roster, with each artist's own YouTube media |

Extensionless routes work on Cloudflare (static asset hosting serves `wall.html` for `/wall`). Keep the files at the repo root and keep `_headers`.

## What it does

**For party-goers (no install, no sign-up)**
- Search any song (Deezer catalogue plus the DJ's own crate) and request it
- One free vote per track, or boost with M-Pesa (every KES 50 counts as a vote)
- Vote for which artist goes on stage next
- Celebrations: put a birthday, anniversary or graduation on the screen; friends send gifts
- Shout-outs to the DJ or any artist, with an optional tip to get noticed first
- Tip the DJ directly
- **Shop**: artist art and merch, paid with M-Pesa. One order record per purchase; the door marks it collected
- **Tip an artist** from their card or profile, with M-Pesa, showing exactly what the money buys
- **Artist profiles** for the artists on The Trap House roster who agreed to one. The current roster is Badcult (Dann 56), Mwao, Khalif, Mlami Official and Gatchy, each with the uploads from their own channel: playable on the profile, thumbnails straight from the video
- **Wall milestones** priced by the club: a shout-out, a birthday or graduation spotlight, an anniversary, or a proposal / big moment with a photo, DJ announcement and a dedicated song
- **Who's here**: switch the patron radar on and tell the room your vibe and where you are (90 minutes, opt-in)
- **BPM** beside Deezer results: every track is looked up for its tempo. Deezer publishes no tempo for many tracks, so the DJ taps the beat four times in the booth and it is saved
- Installable as a home-screen app (PWA), works on weak signal and syncs when back online

**For the DJ (PIN-protected booth screen)**
- Live queue ranked by crowd votes, with BPM, boosts and Played / Skip
- Upload a crate (CSV from Serato, rekordbox or Traktor) so requests match what the DJ actually owns
- **📺 Wall** on any track, shout-out or celebration puts it on the club screens instantly
- **Cast to club screen** opens the wall for the venue display; **Clear DJ pick** removes it
- Tonight's earnings: DJ and artist take-home, tips, per-artist totals, plus requests, votes, boosts and played/skipped counts
- Profanity filter on everything that can reach the wall

**For the club screens (`/wall`)**
Full-screen rotation of: DJ's pick, artist vote leaderboard, crowd-voted queue, approved shout-outs, celebrations, sponsor slide, merch QR while artists are on stage, and the QR call-to-action. Only items the DJ approves appear. No top strip: the wall is edge-to-edge panels over a lit room. Transitions are CSS-only (a curtain wipe between scenes, panels gliding in) so a mini PC can run the wall all night.

**For the venue (`/venue-dashboard`)**
Sign in with a Supabase email/password account to see finance, engagement, top tracks, moderation, event operations — and **merch orders**, with a "Mark collected" action for the door.

## Project layout

| Path | Purpose |
|---|---|
| `index.html` | Patron screens, DJ booth, payments sheet, shop, patron radar |
| `artist.html`, `artists.json` | Artist profiles (roster of artists who agreed), their merch and crate tracks |
| `wall.html` | Club-screen display, wall transitions, merch QR |
| `community.html`, `venue-dashboard.html` | Community page and venue management |
| `manifest.webmanifest`, `sw.js`, `icon-*.png`, `apple-touch-icon.png` | PWA install and icons |
| `brand/` | Shikishaa and The Trap House SVG marks and wordmarks |
| `supabase-config.js` | Shared Supabase URL + publishable key |
| `_headers` | Security headers and CSP served by Cloudflare — **do not load any new external script, it will be blocked** |
| `sql/` | Database migrations (run by hand in the Supabase SQL editor) |
| `supabase/functions/` | M-Pesa edge functions (server-side only — never served by the static host) |

## Configuration (top of the `<script>` in `index.html`)

| Constant | What it does |
|---|---|
| `SUPABASE_URL` | Project root only, e.g. `https://YOURREF.supabase.co` — **do not** append `/rest/v1` |
| `SUPABASE_ANON_KEY` | Publishable/anon key. Public by design; RPCs and RLS protect data |
| `WHO` | DJ and artist names for shout-outs and stage votes |
| `THEMES` | Jaba room themes: name, palettes and the line that sells the room |

RPC calls go to `SUPABASE_URL + /rest/v1/rpc/shk_*`. Auth is `SUPABASE_URL + /auth/v1`. A doubled `/rest/v1/rest/v1` path returns PostgREST `PGRST125`.

In `wall.html`: `URL_TXT` (the fallback line when no door QR is live), `SPONSOR` (change per night). The wall theme follows `?theme=<id>`, otherwise the venue's theme from the board.

Run `sql/shikishaa_network.sql` to enable multi-venue persistence, and `sql/2026-12-07_pay_and_merch.sql` for M-Pesa payment records, merch pick-ups and the patron radar. Both are additive; neither drops anything.

## Money flow

Percentages live in one table, `shk_share_rules`, so a change is one row, not a code edit.

- Track boosts: **60% DJ, 30% club, 10% Shikishaa**
- Stage votes: **60% artist, 30% DJ, 10% Shikishaa**
- Tips: **90% artist, 10% Shikishaa**
- Shout-outs: **90% DJ, 10% Shikishaa**
- Gifts and wall milestones: **90% club, 10% Shikishaa**
- Artist merch: **90% artist, 10% Shikishaa**

Money is **held** the moment M-Pesa confirms it, and only becomes **earned** when the thing is delivered — the song plays, the tip is read, the wall post is approved. Until then it sits in `shk_payments` and can still be refunded.

The DJ screen shows only the DJ's and artists' net earnings. Gross takings and Shikishaa's share are intentionally not displayed there. The director dashboard shows gross, held, earned, failed, refunded and the party split.

## Wall milestone prices

Priced on the server, in `shk_wall_prices`, so the phone can never name its own price. Every post is reviewed before it shows, and a rejected post is queued for refund automatically.

| Milestone | Price | On the wall |
|---|---|---|
| Shout-out | KSh 100 | 10 seconds |
| Birthday, promotion or graduation | KSh 300 | 20 seconds |
| Anniversary | KSh 500 | 30 seconds |
| Proposal or big moment (photo, DJ announcement, a dedicated song) | KSh 2,000 | 60 seconds |
| Gift | sender chooses, KSh 50 minimum | gift code, redeemed at the venue |

## Payments (one route: Supabase edge functions)

The app posts to `SUPABASE_URL + /functions/v1/stk-push` and then polls `shk_payment_status`, falling back to `shk_pay_status`.

1. `stk-push` — rate-limits by phone (3 prompts per 10 minutes, hashed number only), checks wall prices server-side, starts a Safaricom Daraja STK push, records the prompt as pending, returns `checkout_id`. It never retries a prompt: a second PIN request is a second bad experience
2. `mpesa-callback` — Safaricom calls it; answers 200 immediately, stores the raw callback, then records the money as **held**. The M-Pesa receipt is unique in `shk_payments`, so a repeated callback cannot pay twice
3. `stk-query` — recovery for a callback that never arrived. Every prompt still pending after 90 seconds is checked with Safaricom's STK Push Query and settled from that answer. Nothing is re-prompted (schedule every 2 minutes)
4. `expire-pending` — marks prompts nobody answered as expired (schedule every 5 minutes)
5. `health` — public uptime check for monitors

Failures are routed by who can act on them:

| Failure | Who hears about it | What happens |
|---|---|---|
| Cancelled, timed out, wrong PIN, low balance | Patron | Plain message and a **Try again** button |
| Bad credentials, missing callback, API error | Director (admin alert) | Fix and re-query; the alert stays open until cleared |
| Refund fails three times | Director + refund list | Manual refund by hand with phone, amount and receipt |

The director dashboard has `Close the night`, which recognises every payment still held, then balances can be paid out with an M-Pesa reference. `shk_reconcile()` takes the evening's statement and flags any receipt the database does not know, or any amount that does not match.

Deploy:

```bash
supabase functions deploy stk-push
supabase functions deploy mpesa-callback --no-verify-jwt
supabase functions deploy stk-query --no-verify-jwt
supabase functions deploy expire-pending --no-verify-jwt
supabase functions deploy health --no-verify-jwt
supabase secrets set MPESA_ENV=production MPESA_KEY=... MPESA_SECRET=... \
  MPESA_SHORTCODE=... MPESA_PASSKEY=... MPESA_TYPE=paybill \
  MPESA_CALLBACK_SECRET=... MPESA_PHONE_PEPPER=... \
  QUERY_SECRET=... EXPIRE_SECRET=... \
  APP_ORIGINS=https://shikishaa.trapshikishaa.workers.dev
```

`MPESA_TEST_MODE=true` makes `stk-push` record a prompt and return `test: true` without contacting Safaricom — the app says plainly that nothing was charged and credits nothing. Never enable a fake "paid" path: a payment is only ever credited by a real callback with a receipt.

## Deploy

Static hosting on **Cloudflare**, serving the repo root. No build step, no framework, no bundler. `artists.json` is edited by hand as artists confirm their details.

1. Push to `github.com/littleguru/shikishaa` (branch `master`).
2. Cloudflare serves the repo root as static assets; `_headers` applies the CSP and security headers.
3. Data lives in **Supabase**. Server-side M-Pesa code lives in `supabase/functions/` and is deployed with the Supabase CLI — it is never part of the static deploy.

## Environment variables (values only, never in the repo)

| Where | Name | Purpose |
|---|---|---|
| Supabase secrets | `MPESA_ENV` | `sandbox` or `production` |
| Supabase secrets | `MPESA_KEY`, `MPESA_SECRET` | Daraja consumer key/secret |
| Supabase secrets | `MPESA_SHORTCODE`, `MPESA_PASSKEY` | Paybill/till number and Lipa na M-Pesa passkey |
| Supabase secrets | `MPESA_TYPE`, `MPESA_TILL` | `till` for Buy Goods, otherwise Paybill |
| Supabase secrets | `MPESA_CALLBACK_SECRET` | Secret in the callback URL |
| Supabase secrets | `MPESA_PHONE_PEPPER` | Salt for the one-way phone hash used by the prompt limit. Any long random string; changing it only resets today's counters |
| Supabase secrets | `QUERY_SECRET` | Secret for the stk-query recovery job |
| Supabase secrets | `EXPIRE_SECRET` | Secret for the expire-pending job |
| Supabase secrets | `APP_ORIGINS` | Comma-separated origins allowed to call the functions |
| Supabase (automatic) | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ANON_KEY` | Provided to edge functions by Supabase |

## Going live today (the only four things left)

1. **Run the SQL.** In the Supabase SQL editor, run `sql/2026-12-07_pay_and_merch.sql`, then `sql/2026-12-08_money_ledger.sql`. The second one ends with probes; all of them should answer without an error.
2. **Put your Paybill into Supabase secrets** (`MPESA_SHORTCODE`, `MPESA_PASSKEY`, `MPESA_KEY`, `MPESA_SECRET`) with `MPESA_ENV=production`, and set `MPESA_CALLBACK_SECRET` and `QUERY_SECRET` to long random strings. Deploy the five functions above.
3. **Set the callback URL in Daraja** to `https://<project>.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>` — the same secret as the Supabase one, or callbacks are refused.
4. **Schedule `stk-query` every 2 minutes** and `expire-pending` every 5 minutes (Supabase Cron or a free uptime pinger). Then sign in on `/venue-dashboard`, make one KSh 10 test payment to yourself, and confirm it appears under **Money tonight** as held.

Payments stay `off` in the app until `payments_mode` is set to `live` in the database. Nothing in this repo can move money on its own.

## Tech

Plain HTML/CSS/JavaScript (no build step), Supabase (Postgres + RPC + Auth) over REST, Deezer search API for the catalogue, Safaricom Daraja via Supabase edge functions for M-Pesa, Cloudflare static hosting.
