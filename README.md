# Shikishaa

**The crowd picks the music. The club gets paid for it.**

Shikishaa is a mobile web app for clubs and events in Kenya. Party-goers scan a QR code on the club screens and, from their own phones, request songs, vote on what plays next, vote for which artist hits the stage, send shout-outs, celebrate birthdays and milestones, and tip the DJ, all paid through M-Pesa. The DJ gets a private booth screen with a live, crowd-ranked queue, and a big-screen "wall" shows the best of it to the whole room.

**Live:** https://realshikishaa-site.trapshikishaa.workers.dev

## Pages

| Route | File | What it is |
|---|---|---|
| `/` | `index.html` | The whole patron + DJ app |
| `/wall` | `wall.html` | The club big-screen display |
| `/community` | `community.html` | Artists, Q&A, Jaba rooms, creative store, challenges |
| `/venue-dashboard` | `venue-dashboard.html` | Venue management, finance, merch fulfilment |
| `/artist.html?a=<slug>` | `artist.html` + `artists.json` | Artist profiles for The Trap House roster, with each artist's own YouTube media |
| `/experience` | `experience.html` | Experiences console: culture themes, create a night, campaigns, audience intelligence for venues, promoters and brands |

`/autonomy` is the staff-only Shikishaa AI console. It requires an owner sign-in and is not linked from the patron app. Run `sql/2026-12-16_lock_ai_rpc.sql` after the autonomy SQL to revoke anon access and lock the AI write RPCs.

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
- **Artist profiles** for the artists on The Trap House roster who agreed to one. The current roster is Baldcult (Dann 56), MWAOO AHUH and Mlami Official, each with the uploads from their own channel: playable on the profile, thumbnails straight from the video
- **Connect and Chat are one tab**: rooms, shows, tonight's show, cross-venue dedications and gifts sit in the **Chat** tab with the Jaba rooms and artist messages
- **Next event in Songs**: the next upcoming event sits at the top of the Songs tab with a countdown; the Events sheet lists all upcoming and live events
- **Live room counters**: the app shows how many phones are in the room now, how many phones came in through the QR code, and your own place in the room (for example, “You are #6 in the room”)
- **QR scan counting**: every QR code adds `?qr=1`. When a phone opens the site from a scan, `shk_qr_scan` records that phone once for the night.
- **Test room (staff console)**: Night & Venue has a Room simulation control. It clears tonight's live data and fills the room with simulated people and songs. With 5 simulated people the real phone joins as #6. With 190 it checks how the room runs at scale. The `shk_sim_tick` cron keeps simulated people present and adds a small vote drift (about 20 votes an hour). Simulated phones never count as QR scans (`qr = false`) and never set `sim` on real devices. Use Clear test data (or `shk_sim_room(0)`) to stop it.
- **Artist roster**: the stage cards, leaderboard, shout-out targets, freestyle picks and set scoring read names from `shikishaa.artists` (sent in `shk_board.stage`). Guests vote by artist name through `shk_vote_artist_name(p_device, p_artist)`, so a vote always lands on the artist shown. `WHO` in `index.html` is only a fallback until the first board load.
- **Wall milestones** priced by the club: a shout-out, a birthday or graduation spotlight, an anniversary, or a proposal / big moment with a photo, DJ announcement and a dedicated song
- **In the club** (Pulse tab): a patron switches the radar on in this club for 90 minutes. They pick the **music they want**, add an optional **face photo**, and the room sees the other patrons: face or name, music, vibe and spot. Patrons can **invite another patron to come**, or **ask them to buy a drink**. A drink invite opens the normal gift checkout at KSh 300 (90% venue, 10% Shikishaa). The DJ console shows **Music the room wants**.
- **BPM** beside Deezer results: every track is looked up for its tempo. Deezer sends a tempo for many tracks. When it sends 0, the app measures the 30-second preview once in the browser and keeps the answer, so the DJ does not tap the beat. The booth tap stays as the last resort, and a tapped tempo is kept too.
- Installable as a home-screen app (PWA), works on weak signal and syncs when back online

**For the DJ (PIN-protected booth screen)**
- Live queue ranked by crowd votes, with BPM, boosts and Played / Skip
- Upload a crate or playlist (Rekordbox XML, Serato CSV/M3U or Traktor CSV) so requests match what the DJ actually owns
- **Serato DJ Pro**: a real Serato crate export (`.crate` binary files inside `_Serato_/Subcrates/`, with a readme and tonight's queue as `.m3u8` in one ZIP), plus **Link Serato folder**: pick your `_Serato_` folder once (Chrome/Edge) and Shikishaa keeps the crates and tonight's queue updated in it as the booth changes. You can also load a `.crate` file back into Shikishaa. Rekordbox XML and M3U export stay
- **Shikishaa AI suggestions** arrive in the staff inbox for the signed-in role; the AI itself runs in the background
- **📺 Wall** on any track, shout-out or celebration puts it on the club screens instantly
- **Cast to club screen** opens the wall for the venue display; **Clear DJ pick** removes it
- Tonight's earnings: DJ and artist take-home, tips, per-artist totals, plus requests, votes, boosts and played/skipped counts
- Profanity filter on everything that can reach the wall

**For the club screens (`/wall`)**
The wall refuses to open on phones and tablets (patrons use the app instead). The staff link (`#k=`), the console preview and `?screen=1` always show the wall, including on touch screens and Android/Fire TV. Set the wall to automatic in the DJ console so the song playing, leaderboard, QR and other panels rotate; "brand slides only" hides them. Takeovers never cover the poster or the QR rotation. All QR codes point to the live site, `https://realshikishaa-site.trapshikishaa.workers.dev`.
Full-screen rotation of: DJ's pick, artist vote leaderboard, crowd-voted queue, approved shout-outs, celebrations, sponsor slide, merch QR while artists are on stage, and the QR call-to-action. The automatic cycle is **club wall panels for 10 minutes → the QR poster for 20 minutes → the other poster for 6 minutes**. The QR poster is the campaign design (Trap House logo, **GET IN THE ROOM**, the SHIKISHAA QR card, a yellow arrow and **SCAN ME**) with no dates. Its QR opens `https://realshikishaa-site.trapshikishaa.workers.dev/?qr=1`, so a scan goes straight to Shikishaa. Only items the DJ approves appear. No top strip: the wall is edge-to-edge panels over a lit room. Transitions are CSS-only (a curtain wipe between scenes, panels gliding in) so a mini PC can run the wall all night.

**For the venue (`/venue-dashboard`)**
Sign in with a Supabase email/password account to see finance, engagement, top tracks, moderation, event operations — and **merch orders**, with a "Mark collected" action for the door.

New panels in the dashboard:

- **M-Pesa · Buy Goods till**: enter the till number and the business name, then **Register till & go live**. The till is saved in `shk_mpesa_config` and `payments_mode` becomes `live`, so the next prompt is a real Buy Goods STK push (`CustomerBuyGoodsOnline`) that pays that till. Daraja keys stay in Supabase secrets.
- **Hourly stakeholder payouts**: the last batches with every line (shikishaa, artist, DJ, venue, main character, brand, promoter), their amount, status and reference. **Run the hour now** runs the same function the hourly cron runs. **Send & record** enters the M-Pesa code for a queued line when B2C is not set up.
- **Stakeholders**: add each role once with its ledger name and M-Pesa number. The panel also shows the split table from `shk_share_rules`.
- **Fully autonomous night**: the on/off switch (type `RUN THE NIGHT` to turn it on), open/close times in Nairobi time, minutes per track, and the live state. The same switch is on `/autonomy`.
- **Card / bank / PayPal checkouts waiting**: confirm a bank transfer or provider payment by hand with its receipt code.

## Project layout

| Path | Purpose |
|---|---|
| `index.html` | Patron screens, DJ booth, payments sheet, shop, patron radar |
| `artist.html`, `artists.json` | Artist profiles (roster of artists who agreed), their merch and crate tracks |
| `wall.html` | Club-screen display, wall transitions, merch QR |
| `community.html`, `venue-dashboard.html` | Community page and venue management |
| `street-colaa.js` | Street Colaa vibe simulation. The Trap House prize. Only the winner opens it (`shk_sponsored_my_win`). Run `sql/2026-12-24_street_colaa.sql` in Supabase to rename the live prize and switch on the winner check |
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
| `WHO` | Fallback DJ and artist names; the live roster is loaded from `shikishaa.artists` on first board poll |
| `THEMES` | Jaba room themes: name, palettes and the line that sells the room |

RPC calls go to `SUPABASE_URL + /rest/v1/rpc/shk_*`. Auth is `SUPABASE_URL + /auth/v1`. A doubled `/rest/v1/rest/v1` path returns PostgREST `PGRST125`.

In `wall.html`: `URL_TXT` (the fallback line when no door QR is live), `SPONSOR` (change per night). The wall theme follows `?theme=<id>`, otherwise the venue's theme from the board.

Run `sql/shikishaa_network.sql` to enable multi-venue persistence, and `sql/2026-12-07_pay_and_merch.sql` for M-Pesa payment records, merch pick-ups and the patron radar. Run `sql/2026-12-17_live_room.sql` for QR scan counting, live room counters, next-event display and the test-room simulator. All are additive; none drop anything.

## Money flow

Percentages live in one table, `shk_share_rules`, so a change is one row, not a code edit.

- Track boosts, stage votes and golden requests: **40% venue, 30% DJ, 30% Shikishaa** (kinds `boost`, `stage`, `golden`)
- Change a split by editing one row in `shk_share_rules`; nothing is hard-coded. Run `sql/2026-12-24_splits_and_stk.sql` to apply the current splits to an existing database.
- Tips to an artist: **90% artist, 10% Shikishaa** (kind `tip`)
- Tips to the DJ: **90% DJ, 10% Shikishaa** (kind `tipdj`)
- Tip the main character: **90% main character, 10% Shikishaa** (kind `tipmc`)
- Gift to a patron celebrating: **90% patron, 10% Shikishaa** (kind `tippatron`)
- Shout-out tip to the DJ: **90% DJ, 10% Shikishaa** (kind `shout`)
- Gifts of a shot and wall milestones: **90% venue, 10% Shikishaa**
- Artist merch: **90% artist, 10% Shikishaa**
- Brand deal: **70% brand, 10% promoter, 10% venue, 10% Shikishaa** (kind `brand`)
- Promoter deal: **70% promoter, 10% DJ, 10% venue, 10% Shikishaa** (kind `promo`)

The full split for every kind is visible in the dashboard (`shk_share_rules_list`) and each row can be changed with `shk_share_rule_set`.

### Hourly payouts

- `shk_service_hourly_payout` (pg_cron **every hour at :00**, or the dashboard button) first recognises every delivered payment older than one minute (wall posts still wait for review), then creates one batch for the hour and one payout line per stakeholder in `shk_balances` with money earned and not yet paid or queued. Lines below KSh 10 wait for a later hour.
- Each line matches a stakeholder in `shk_stakeholders` by role and ledger name to get the M-Pesa number (or till). With no match the line stays queued for the dashboard.
- `hourly-payout` edge function (scheduled at `0 * * * *`, protected by `PAYOUT_SECRET`) sends queued lines. With `MPESA_PAYOUT_MODE=simulate` (or while the B2C secrets are missing) it simulates: every queued line is marked sent with a `SIM-...` reference and no money moves. With `MPESA_PAYOUT_MODE=live` (or empty) and the `MPESA_B2C_*` secrets set, it picks queued lines that have an M-Pesa number and sends Safaricom B2C. The callback `mpesa-b2c-callback` clears the line and records the payout in `shk_payouts` and `shk_balances`. The dashboard button **Send & record** clears a line by hand with the M-Pesa code.
- Payout lines are never paid twice: the line moves from `queued` to `processing` to `sent`, and a sent line leaves the balance math.

### Autonomous night (no one in the room)

`shk_night_settings` holds one switch. When it is on, `shk_service_night_tick` runs every minute (pg_cron, and the `night-autopilot` function can call it): it opens the room at the open time, plays the crowd's top requests as `now_playing` every few minutes (rotating the top 5 queued tracks), opens the golden request and 3-word freestyle round on a timer, optionally approves clean wall posts after 2 minutes, closes the room and `now_playing` at the close time, recognises all held money and runs the hour's payout. The room's own window is Nairobi time and survives midnight (for example 19:00 to 04:00). Every step goes to `shk_event_log`. The dashboard and `/autonomy` show the state and the switch (`RUN THE NIGHT` to turn it on).

### Artist merch photo

The artists-with-merchandise photo is used in two places: the **Shop** tab when the filter is Baldcult or MWAOO AHUH, and on the artist profile pages above the merch rows.

- Save the original photo as **`artists/merch-artists.jpg`**.
- If it is missing, the pages fall back to `artists/merch-artists.svg` (built from the two artist photos and the tee designs), so nothing breaks before the file is added.

Money is **held** the moment M-Pesa confirms it, and only becomes **earned** when the thing is delivered — the song plays, the tip is read, the wall post is approved. Until then it sits in `shk_payments` and can still be refunded.

The DJ screen shows no earnings. Gross takings, net earnings and the party split show only in the director dashboard.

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
supabase login
supabase link --project-ref eygqsukulturxmbjhaxq
supabase functions deploy stk-push --no-verify-jwt
supabase functions deploy mpesa-callback --no-verify-jwt
supabase functions deploy stk-query --no-verify-jwt
supabase functions deploy expire-pending --no-verify-jwt
supabase functions deploy health --no-verify-jwt
supabase functions deploy checkout-create --no-verify-jwt
supabase functions deploy checkout-status --no-verify-jwt
supabase functions deploy hourly-payout --no-verify-jwt
supabase functions deploy mpesa-b2c-callback --no-verify-jwt
supabase functions deploy night-autopilot --no-verify-jwt
supabase secrets set MPESA_ENV=production MPESA_KEY=... MPESA_SECRET=... \
  MPESA_SHORTCODE=... MPESA_PASSKEY=... MPESA_TYPE=till MPESA_TILL=... \
  MPESA_CALLBACK_SECRET=... MPESA_PHONE_PEPPER=... \
  QUERY_SECRET=... EXPIRE_SECRET=... PAYOUT_SECRET=... AUTOPILOT_SECRET=... \
  MPESA_PAYOUT_MODE=simulate \
  APP_ORIGINS=https://realshikishaa-site.trapshikishaa.workers.dev
```

Optional keys turn on the other checkout methods:

```bash
supabase secrets set \
  PAYSTACK_SECRET_KEY=sk_live_... \
  FLUTTERWAVE_SECRET_KEY=FLWSECK-... \
  PAYPAL_CLIENT_ID=... PAYPAL_CLIENT_SECRET=... PAYPAL_ENV=live KES_PER_USD=130 \
  BANK_NAME="..." BANK_ACCOUNT_NAME="..." BANK_ACCOUNT_NUMBER="..." BANK_BRANCH="..." \
  MPESA_B2C_INITIATOR=... MPESA_B2C_CREDENTIAL=... MPESA_B2C_SHORTCODE=... MPESA_B2C_COMMAND_ID=BusinessPayment
```

### Company-style checkout

`checkout-create` returns the methods that are switched on for this project, and the checkout sheet shows a clear method list: **M-Pesa**, **PayPal** and **Bank transfer**. Each button is tagged **REAL** or **SIMULATED**. The sheet asks the server first (`probe: true`); a method with no keys is shown as unavailable, never faked. The old card, Apple Pay and Google Pay code stays in the function but the sheet no longer shows those buttons.

- **M-Pesa (real STK prompt)**: `MPESA_SIMULATED = false` in `index.html`. The sheet asks for the patron's number and calls `stk-push`. Safaricom sends a payment prompt to the patron's phone; the patron enters their M-Pesa PIN. The page polls `shk_payment_status` until the callback records the payment, then shows the M-Pesa code. This needs `stk-push`, `mpesa-callback`, `stk-query` and `expire-pending` deployed, plus the Daraja secrets and a registered till (or `MPESA_SHORTCODE`/`MPESA_TILL` fallback).
- **PayPal (real)**: PayPal Orders API (USD at `KES_PER_USD`). The patron redirects to PayPal, pays, comes back to `/?checkout=<id>&method=paypal`, and `checkout-status` captures the order and writes the receipt.
- **Bank transfer (real)**: Paystack/Flutterwave bank transfer when those keys are set, or the club's own bank details from `BANK_NAME`, `BANK_ACCOUNT_NAME`, `BANK_ACCOUNT_NUMBER`, `BANK_BRANCH`. With the manual bank flow the sheet shows the account details and a reference, plus **I have sent the transfer · Check payment**, which polls `checkout-status`. The club confirms the transfer in the dashboard (*Card / bank / PayPal checkouts waiting*) with the receipt code; the sheet then shows the paid receipt.
- **Card** (Visa, Mastercard, Verve, 3-D Secure) and **Apple Pay / Google Pay**: still available in `checkout-create` through Paystack or Flutterwave, but not shown in the pay sheet.

Splits from `shk_share_rules` (see `sql/2026-12-24_splits_and_stk.sql`): song and stage boosts (`boost`, `stage`, `golden`), the MC go-home/stay vote (`mcvote`) and the DJ set score (`djvote`) pay **40% venue, 30% DJ, 30% Shikishaa**. Tips pay **90% to the receiver, 10% to Shikishaa**: `tip` to the artist, `tipdj` to the DJ, `tipmc` to the main character, `tippatron` to a patron celebrating, and `shout` to the DJ. Gifts of a shot and wall posts stay 90% venue / 10% Shikishaa; merch stays 90% artist / 10% Shikishaa.

PayPal, bank transfer and M-Pesa STK do not depend on `payments_mode` or `MPESA_TEST_MODE`. They run whenever their keys are set.

After the provider redirects back to `/?checkout=<id>&method=<m>`, the page calls `checkout-status`, which asks the provider (Paystack verify, Flutterwave verify, PayPal capture) and, only on a real paid result, writes the payment through `shk_service_provider_payment` into the same `shk_payments` ledger as M-Pesa. That row is **held**; the hourly payout recognises it like any other payment. If the browser closes before the return, reopen the app: the pending checkout is resumed from local storage (`resumeCheckout`).

No payment is ever marked paid without the provider's own confirmation or a staff receipt code.

Set the keys in Supabase before deploying (the sheet shows methods without keys as off):

```bash
supabase secrets set \
  PAYPAL_CLIENT_ID=... PAYPAL_CLIENT_SECRET=... PAYPAL_ENV=live KES_PER_USD=130 \
  BANK_NAME="..." BANK_ACCOUNT_NAME="..." BANK_ACCOUNT_NUMBER="..." BANK_BRANCH="..." \
  APP_ORIGINS=https://realshikishaa-site.trapshikishaa.workers.dev
```

To make PayPal and bank transfer run:

1. Run `sql/2026-12-24_checkout_payouts_autopilot.sql` in the Supabase SQL editor. It adds `shk_service_provider_payment`, `shk_provider_payment_confirm` and `shk_provider_intents_pending`.
2. Deploy `checkout-create` and `checkout-status` with `--no-verify-jwt` (command above). The browser sends the publishable key in `apikey`; the functions check the amount and use the service role inside.
3. Set the PayPal keys, bank details and `APP_ORIGINS` (command above). For live PayPal you need a PayPal Business account and live app credentials from PayPal Developer → Apps & Credentials. Keep `PAYPAL_ENV=sandbox` first to test.
4. Reload the app. The pay sheet probe switches PayPal and Bank transfer to **REAL** when the keys are present.

**Hourly B2C payouts**: the `hourly-payout` function calls `shk_service_hourly_payout` (pg_cron also does this every hour) and sends queued lines. It is simulated while `MPESA_PAYOUT_MODE=simulate` or while the B2C secrets are missing: lines are marked sent with a `SIM-...` reference and no money moves. Set `PAYOUT_SECRET` and point a scheduler at `https://<project>.supabase.co/functions/v1/hourly-payout?k=<PAYOUT_SECRET>`. Once you add `MPESA_B2C_INITIATOR`, `MPESA_B2C_CREDENTIAL`, `MPESA_B2C_SHORTCODE` and `MPESA_B2C_COMMAND_ID` and set `MPESA_PAYOUT_MODE=live` (or delete it), it sends queued lines with an M-Pesa number through Safaricom B2C. The B2C result comes back at `mpesa-b2c-callback?k=<MPESA_CALLBACK_SECRET>` (set that as the B2C Result URL in Daraja; `MPESA_B2C_SHORTCODE` must be your B2C shortcode). **Autonomous night**: `night-autopilot?k=<AUTOPILOT_SECRET>` can trigger `shk_service_night_tick` from any scheduler; pg_cron already runs it every minute.

### Test money (rehearsal, no real cash)

Two switches, both in Supabase secrets: `MPESA_TEST_MODE=true` and `MPESA_TEST_SECRET=<long random string>`.

With both set, `stk-push` accepts `{ "test": true }` plus the header `x-test-key: <MPESA_TEST_SECRET>` and calls `shk_service_test_payment`, which writes a **held** payment through the same table, the same receipt-unique rule and the same ledger code as real money. It never contacts Safaricom and never prompts a phone.

- Test rows are tagged `is_test` and are excluded from gross, earnings, balances, payouts, `shk_night_summary` and `shk_service_close_night`.
- They appear only in the dashboard's **Test run** panel, where you can *Recognise* one (it shows the split without moving a balance) and *Clear test data* when finished.
- While `MPESA_TEST_MODE=true`, ordinary (non-test) requests are refused with `409 test_mode_on`, so nothing can be half-real. Set it back to `false` before the doors open.
- The rehearsal flow: dashboard → Test run → paste the test key → *Record a held test payment* → see **held** → *Recognise* → see the split → *Clear test data*. Nothing in *Money tonight* ever moves because of it.

Never fake a paid path: real money is only ever credited by a callback with a receipt.

### Real checkout and rehearsal option

With `MPESA_SIMULATED = false` in `index.html`, every **Boost**, tip, shout, gift and merch button opens the real checkout. M-Pesa asks for the patron's number, calls `stk-push`, shows **Prompt sent to your phone** and waits for the patron to enter their M-Pesa PIN. PayPal and bank transfer call `checkout-create`. All three show a real receipt only when the provider or callback confirms the payment.

- For a rehearsal only, set `MPESA_SIMULATED = true` in `index.html`. The sheet is then headed **SIMULATION · no money moves**, the receipt reads **Demo complete — nothing charged**, with a `SIM…` reference, and a demo boost adds votes on that phone only (`tt_simv` in local storage, cleared after 12 hours).
- `payments_mode = 'sim'` is the server-side test mode; `payments_mode = 'off'` no longer blocks M-Pesa, PayPal or bank transfer while `MPESA_SIMULATED` is `false`.
- A real STK prompt still requires the edge functions and the Daraja secrets, and a registered till or fallback till secrets.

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
| Supabase secrets | `MPESA_TYPE`, `MPESA_TILL` | `till` for Buy Goods, otherwise Paybill. Fallback only; the till registered in the dashboard (`shk_mpesa_config`) wins |
| Supabase secrets | `PAYSTACK_SECRET_KEY` | Card and bank payments (Paystack). Optional |
| Supabase secrets | `FLUTTERWAVE_SECRET_KEY` | Card, bank, Apple Pay and Google Pay (Flutterwave). Optional |
| Supabase secrets | `PAYPAL_CLIENT_ID`, `PAYPAL_CLIENT_SECRET`, `PAYPAL_ENV` | PayPal checkout (`live` or `sandbox`) and `KES_PER_USD` (default 130). Optional |
| Supabase secrets | `BANK_NAME`, `BANK_ACCOUNT_NAME`, `BANK_ACCOUNT_NUMBER`, `BANK_BRANCH` | Manual bank transfer details shown when no card processor is set. Optional |
| Supabase secrets | `PAYOUT_SECRET` | Secret for the hourly-payout job (`?k=`) |
| Supabase secrets | `AUTOPILOT_SECRET` | Secret for the night-autopilot job (`?k=`) |
| Supabase secrets | `MPESA_PAYOUT_MODE` | `simulate` marks payout lines sent with a `SIM-` code and moves no money. `live` (or empty) sends real B2C when the B2C secrets exist |
| Supabase secrets | `MPESA_B2C_INITIATOR`, `MPESA_B2C_CREDENTIAL`, `MPESA_B2C_SHORTCODE`, `MPESA_B2C_COMMAND_ID` | Safaricom B2C payout credentials; without them payouts are simulated (or wait for the dashboard button) |
| Supabase secrets | `MPESA_CALLBACK_SECRET` | Secret in the callback URL |
| Supabase secrets | `MPESA_PHONE_PEPPER` | Salt for the one-way phone hash used by the prompt limit. Any long random string; changing it only resets today's counters |
| Supabase secrets | `MPESA_TEST_MODE`, `MPESA_TEST_SECRET` | Rehearsal money. `true` refuses real prompts; the secret is the key the dashboard pastes to record test payments. Turn the mode off before opening |
| Supabase secrets | `APP_ORIGINS` | Comma-separated browser origins allowed to call the functions (your live domain, and the preview origin while testing) |
| Supabase secrets | `QUERY_SECRET` | Secret for the stk-query recovery job |
| Supabase secrets | `EXPIRE_SECRET` | Secret for the expire-pending job |
| Supabase (automatic) | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ANON_KEY` | Provided to edge functions by Supabase |

## Going live today (the only four things left)

1. **Run the SQL:** paste the whole of `sql/SUPABASE_SETUP_ALL.sql` in the Supabase SQL editor, or run the files in this order: `sql/shikishaa_network.sql`, `sql/2026-12-07_pay_and_merch.sql`, `sql/2026-12-08_money_ledger.sql`, `sql/2026-12-08b_test_experiences.sql`, `sql/2026-12-14_event_grants.sql`, `sql/2026-12-15_experience_api.sql`, `sql/2026-12-16_autonomy.sql`, `sql/2026-12-16_lock_ai_rpc.sql`, `sql/2026-12-17_live_room.sql`, `sql/2026-12-22_stage_roster.sql`, `sql/2026-12-24_checkout_payouts_autopilot.sql`, `sql/2026-12-24_splits_and_stk.sql`, `sql/2026-12-24_roster_cleanup.sql`, `sql/2026-12-24_street_colaa.sql`, `sql/2026-12-29_launch_ready.sql`, `sql/2026-12-29_roadmap.sql`, `sql/2026-12-30_mc_dj_votes.sql`, `sql/2026-12-30_ai_signals_feedback.sql`, `sql/2026-12-31_staff_lock.sql`, `sql/2026-12-31_patron_connect.sql`, `sql/2026-12-31_seats_bookings_bar.sql`. Each ends with probes; all of them should answer without an error. See `LAUNCH.md` for the 5 January launch checklist, all Supabase codes, test plan, backup plan and costs. The autopilot file adds the till registration, hourly payouts, stakeholders, the autonomous night, provider checkout functions and the pg_cron jobs. The splits file sets the 40/30/30 boost split and the 90/10 tip split. The roadmap file adds follows and event reminders. The AI signals file adds more AI advice signals and feedback. The staff lock file adds the `shk_staff` table and server-side guards for staff tools. The patron connect file adds music wishes, optional face photos and patron invites (`shk_patron_invites`) to the club radar. Add each staff account with `insert into public.shk_staff (user_id, email, role) select id, email, 'owner' from auth.users where lower(email) = lower('you@example.com');`. Roles: `owner`, `director`, `admin`, `venue`, `dj`, `staff`.
2. **Put your Daraja keys into Supabase secrets** (`MPESA_KEY`, `MPESA_SECRET`, `MPESA_PASSKEY`) with `MPESA_ENV=production`, and set `MPESA_CALLBACK_SECRET`, `QUERY_SECRET`, `PAYOUT_SECRET` and `AUTOPILOT_SECRET` to long random strings. Deploy the functions above. Then sign in on `/venue-dashboard`, open **M-Pesa · Buy Goods till**, enter your till number and tap **Register till & go live**. (You can also set `MPESA_SHORTCODE`, `MPESA_TYPE=till` and `MPESA_TILL` in secrets as a fallback.) Add the stakeholder names and M-Pesa numbers in **Stakeholders**, and switch on **Fully autonomous night** when you are ready.
3. **Set the callback URL in Daraja** to `https://<project>.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>` — the same secret as the Supabase one, or callbacks are refused.
4. **Schedule `stk-query` every 2 minutes** and `expire-pending` every 5 minutes (Supabase Cron or a free uptime pinger). Then sign in on `/venue-dashboard` and run the rehearsal in **Test run**: a test payment appears as **held**, *Recognise* it and the split shows, then *Clear test data*. Only after that make one real KSh 10 payment to yourself and confirm it appears under **Money tonight** as held.

M-Pesa STK is switched on in the app by `MPESA_SIMULATED = false`. It still needs the deployed edge functions and the Daraja secrets. Register the till in the dashboard (or set the fallback secrets) so Safaricom can send prompts to patrons. Nothing in this repo can move money on its own.

## Experiences: culture as a product

`/experience` is a console for venues, promoters and brands. The API is a set of `shk_*` RPCs in `sql/2026-12-08b_test_experiences.sql`.

| Piece | Table / function | What it does |
|---|---|---|
| Culture themes | `shk_experience_themes`, `shk_experience_themes_list()` | Seven themed rooms (Trap House, Gengetone, Drill, Afro House, Bongo, R&B, Diaspora) with audience, energy and palette |
| Experience | `shk_experiences`, `shk_experience_create()`, `shk_experience_status()`, `shk_experiences_list()`, `shk_experiences_live()` | A business creates a night with a theme, venue, sponsor, budget, window and a public join code |
| Campaign | `shk_campaigns`, `shk_campaign_create()` | Objective, KPI, target and budget attached to one experience, so a result is measured not guessed |
| Participation | `shk_experience_joins`, `shk_experience_join(code, device, channel)` | A guest joins from a QR, a link or in the app; one row per device per experience |
| Signals | `shk_experience_signals`, `shk_experience_signal(code, device, signal, value)` | Known actions only: request, vote, boost, score, gift, share, freestyle, golden, merch, tip. Capped per device |
| Intelligence | `shk_experience_stats(id)`, `shk_experience_network()` | People, actions, energy index, participation rate, peak hour, hour histogram, campaigns; the network view aggregates every room anonymously |

Privacy is built into the shape: intelligence is aggregate, no device id or name is returned, and a business never sees gross money. Only the venue director reads the night's takings.

## Tonight's show

All of it is one public RPC, `shk_tonight_state()`, polled by the phone app (`/`) and the club wall (`/wall`).

- **Score the set** — the crowd scores each artist 1–5 (`shk_set_score`, `shk_set_leaderboard`). The leaderboard feeds the wall and the award.
- **Golden request** — `shk_golden_open(title, artist, minutes)` puts the highest-pushed track on a countdown, on the wall and in every phone. Boosts are payments of kind `golden`: KSh 50 = one push, split 40/30/30. The DJ keeps the final say.
- **Freestyle by crowd prompt** — `shk_freestyle_open(array['word1','word2','word3'], minutes)` puts three words on the wall; `shk_freestyle_vote(artist, device)` picks the best round; `shk_freestyle_close()` announces the winner.
- **Artist awards** — `shk_stage_award(artist, 'traphouse_slot')` announces the crowd champion on the wall: a Trap House slot and a path to signing.

Only the DJ or director account can open or close a round; the crowd only votes, scores and pushes.

## Credentials: exactly what is needed

Nothing here is stored in the repo. Everything goes into **Supabase → Project Settings → Edge Functions → Secrets** (or `supabase secrets set`).

**Supabase** — the anon key is already in the pages (it is public by design). Nothing else is needed in the browser. The functions get `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` and `SUPABASE_ANON_KEY` automatically. The only optional thing worth having is the project's **service-role key** if you want to run SQL from a terminal or let a deploy script apply the two migrations; the SQL editor does not need it.

**Daraja (M-Pesa)** — from the Safaricom developer portal, on the app tied to your Paybill:

| Secret | Where it comes from |
|---|---|
| `MPESA_KEY`, `MPESA_SECRET` | Consumer key and consumer secret of your Daraja app (production) |
| `MPESA_SHORTCODE` | Your Paybill (or till) number |
| `MPESA_PASSKEY` | Lipa na M-Pesa Online passkey for that shortcode |
| `MPESA_TYPE`, `MPESA_TILL` | `paybill`, or `till` plus the till number for Buy Goods |
| `MPESA_ENV` | `production` |
| `MPESA_CALLBACK_SECRET` | A long random string you invent |
| `QUERY_SECRET`, `EXPIRE_SECRET`, `MPESA_PHONE_PEPPER` | Long random strings you invent |
| `MPESA_TEST_MODE`, `MPESA_TEST_SECRET` | `true` plus a random string while rehearsing, then `false` |

**Pointing Daraja at the callback:** in the Daraja portal, open your app → *Lipa na M-Pesa Online* (STK) → Callback URL, and paste:

```
https://<your-project>.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>
```

Deploy that function with `--no-verify-jwt` (Safaricom has no Supabase login) and use the same secret on both sides — the function answers `403` to anything without it. The callback URL is sent with every prompt, so changing it takes effect on the next payment; no app release is needed.

## Tech

Plain HTML/CSS/JavaScript (no build step), Supabase (Postgres + RPC + Auth) over REST, Deezer search API for the catalogue, Safaricom Daraja via Supabase edge functions for M-Pesa, Cloudflare static hosting.
