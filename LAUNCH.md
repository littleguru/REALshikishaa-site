# Shikishaa launch guide · Shikishaa Launch, Tuesday 5 January

Last updated: 30 December 2026. Event: **Shikishaa Launch · Tuesday 5 January 2027, 6PM till late, Nairobi. DJs: DJ Vicky · DJ Tendo · DJ Shiv.**

You are the developer. Every file, SQL script and command is in this repo and in this guide. No outside developer is needed.

## 1. What is in the app now

- **Full guest app** — six tabs: Songs, Pulse, Chat, Shop, Create, Me. Events button in the header. Staff test tools stay in the console.
- **Events tab** — shows **“Shikishaa Launch”**, Tue 5 Jan, 6PM till late, Nairobi, **DJs: DJ Vicky · DJ Tendo · DJ Shiv**, free at the door. “The Trap House” is not in the event name. The SQL adds the same event from the database.
- **Artist profiles and voting** — artists are not in the event line-up. MWAOO AHUH, Baldcult and Mlami Official stay in the app on their profiles. Guests pick an artist in **Pulse → Nani Anapanda Stage?**, open the profile, and vote free once per phone. Every KSh 50 boost adds a vote. Votes lift artists to bigger stages.
- **Thumbs-down, MC vote, DJ scoring** — the react bar in Pulse has a **👎 Thumbs down** button. Pulse → **MC of the Night** lets fans vote with money: KSh 50 = 1 vote for **Go home** or **Stay in the club**. Pulse → **Score the DJs** and Tonight → **Score the set** let fans score DJ Vicky, DJ Tendo and DJ Shiv with money: KSh 50 = +1 score. Paid money only counts. Both new money kinds pay 40% venue, 30% DJ, 30% Shikishaa.
- **Share card** — in **Me → Share**: share room link, copy link, get the app, install and QR count line, links to **Privacy notice** and **Terms of use**, and **Report or block**. The privacy notice and terms are linked in **Me → Consent & privacy** too.
- **Test data removed** — no sample show, no sample night, no “Demo money only” wallet, no “Load demo data” button. The SQL clears simulated phones, test payments and sample experiences from the database.
- **Kept from earlier work** — real M-Pesa checkout and splits, Serato/Rekordbox crate sync, install button, Street Colaa prize.
- **New from the roadmap** — follow DJs and artists (Events and Pulse, list in Me), event reminders (one hour before, on the phone), shared event links (`/?event=<id>`), install and QR scan counts, per-event copy link and a **Download night report** CSV button in the venue dashboard.

## 2. All the codes to put into Supabase

Open Supabase → project `eygqsukulturxmbjhaxq`.

### 2.1 SQL — one file with everything

Open **SQL Editor → New query**. Paste the whole of `sql/SUPABASE_SETUP_ALL.sql` and press **Run**. It has all 17 migration files in order, ending with `2026-12-29_roadmap.sql` and `2026-12-30_mc_dj_votes.sql`. Each section is marked `-- FILE: sql/...`.

If the editor rejects the size, run these files one by one in this order (all are in `sql/`):

1. `shikishaa_network.sql`
2. `2026-12-07_pay_and_merch.sql`
3. `2026-12-08_money_ledger.sql`
4. `2026-12-08b_test_experiences.sql`
5. `2026-12-14_event_grants.sql`
6. `2026-12-15_experience_api.sql`
7. `2026-12-16_autonomy.sql`
8. `2026-12-16_lock_ai_rpc.sql`
9. `2026-12-17_live_room.sql`
10. `2026-12-22_stage_roster.sql`
11. `2026-12-24_checkout_payouts_autopilot.sql`
12. `2026-12-24_splits_and_stk.sql`
13. `2026-12-24_roster_cleanup.sql`
14. `2026-12-24_street_colaa.sql`
15. `2026-12-29_launch_ready.sql`
16. `2026-12-29_roadmap.sql`
17. `2026-12-30_mc_dj_votes.sql`

If you ran the SQL before 30 Dec, run `2026-12-30_mc_dj_votes.sql` again. It is safe to repeat. It adds the thumbs-down react, the MC vote table, the DJ score table and the two new money kinds (`mcvote`, `djvote`).

Also deploy `checkout-create` again (PayPal, card and bank use its kind list):

```bash
supabase functions deploy checkout-create --no-verify-jwt
```

Check the probes at the end of `2026-12-29_launch_ready.sql`:

- `dj_name` = `DJ Vicky`, venue = `The Trap House`.
- Event `SHIKISHAA LAUNCH` has `starts_at` = 5 Jan 2027, 18:00 (+03), venue `Nairobi`, no old Trap House launch row as `upcoming` or `live`.
- Growth, blocks and rate-limit probes answer with no error.
- Roadmap probes: `shk_follow_list('probe-device-1234')` and `shk_reminder_list('probe-device-1234')` return `[]`.
- The stage roster has only MWAOO AHUH, Baldcult and Mlami Official.
- `simulated_phones_left` = 0.
- `shk_mc_poll()` returns `home` and `stay` counts; `shk_dj_scores()` lists DJ Vicky, DJ Tendo and DJ Shiv.

### 2.2 Edge Function secrets

Supabase → **Edge Functions → Secrets**. Add each name below. Values stay only in Supabase, never in a file or in chat.

| Secret name | Value |
|---|---|
| `MPESA_ENV` | `production` (use `sandbox` only for Daraja sandbox tests) |
| `MPESA_KEY` | Daraja consumer key |
| `MPESA_SECRET` | Daraja consumer secret |
| `MPESA_PASSKEY` | Lipa na M-Pesa Online passkey |
| `MPESA_CALLBACK_SECRET` | long random string (32+ characters) |
| `MPESA_PHONE_PEPPER` | another long random string |
| `MPESA_TEST_MODE` | `false` |
| `QUERY_SECRET` | long random string |
| `EXPIRE_SECRET` | long random string |
| `PAYOUT_SECRET` | long random string |
| `AUTOPILOT_SECRET` | long random string |
| `APP_ORIGINS` | `https://realshikishaa-site.trapshikishaa.workers.dev` |
| `MPESA_SHORTCODE` | till number (optional fallback if you do not register the till in the dashboard) |
| `MPESA_TYPE` | `CustomerBuyGoodsOnline` for a Buy Goods till (optional fallback) |
| `MPESA_TILL` | till number (optional fallback) |
| `PAYPAL_CLIENT_ID`, `PAYPAL_CLIENT_SECRET`, `PAYPAL_ENV`, `KES_PER_USD` | optional, only if you switch on PayPal (`PAYPAL_ENV=live`) |
| `PAYSTACK_SECRET_KEY`, `FLUTTERWAVE_SECRET_KEY` | optional, only if you switch on card or bank checkout |
| `BANK_*` | optional, only for bank transfer details |
| `MPESA_B2C_*` | optional, only for automatic M-Pesa payouts |

Make a random string on your own computer with `openssl rand -hex 32`. Use a different string for every secret.

### 2.3 Edge Functions to deploy

Deploy these functions from the Supabase dashboard or CLI if a change is not live yet:

`checkout-create`, `checkout-status`, `stk-push`, `mpesa-callback`, `stk-query`, `expire-pending`, `mpesa-b2c-callback`, `hourly-payout`, `night-autopilot`, `health`.

### 2.4 Daraja callback URL

Safaricom Daraja portal → your app → Lipa na M-Pesa Online → Callback URL:

```
https://eygqsukulturxmbjhaxq.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>
```

Use the exact same value as the `MPESA_CALLBACK_SECRET` secret.

### 2.5 Two timed jobs (Supabase Cron)

Supabase → **Database → Cron** (or SQL editor). Replace `YOUR_QUERY_SECRET` and `YOUR_EXPIRE_SECRET` with the values you saved in Supabase secrets:

```sql
select cron.schedule(
  'shk_stk_query',
  '*/2 * * * *',
  $$select net.http_post(
      url := 'https://eygqsukulturxmbjhaxq.supabase.co/functions/v1/stk-query?k=YOUR_QUERY_SECRET',
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := '{}'::jsonb)$$
);

select cron.schedule(
  'shk_expire_pending',
  '*/5 * * * *',
  $$select net.http_post(
      url := 'https://eygqsukulturxmbjhaxq.supabase.co/functions/v1/expire-pending?k=YOUR_EXPIRE_SECRET',
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := '{}'::jsonb)$$
);
```

Check the jobs exist:

```sql
select jobname, schedule from cron.job order by jobname;
```

### 2.6 Register the M-Pesa till

1. Open `https://realshikishaa-site.trapshikishaa.workers.dev/venue-dashboard`.
2. Sign in with the venue manager account.
3. Open **M-Pesa · Buy Goods till**.
4. Enter your till number and tap **Register till & go live**.
5. Add stakeholder names and M-Pesa numbers in **Stakeholders** if you want payouts recorded there.

## 3. Step by step: make the app live and ready

| # | Step | Where | Time |
|---|---|---|---|
| 1 | Run `sql/SUPABASE_SETUP_ALL.sql` | Supabase SQL editor | 15 min |
| 2 | Set the Edge Function secrets (2.2) and deploy functions (2.3) | Supabase | 15 min |
| 3 | Register the M-Pesa till (2.6) | `/venue-dashboard` | 5 min |
| 4 | Set the Daraja callback URL (2.4) | Daraja portal | 5 min |
| 5 | Schedule the two timed jobs (2.5) | Supabase Cron | 10 min |
| 6 | Check the live site | Cloudflare Workers (auto from GitHub push) | 5 min |
| 7 | Make ONE real KSh 10 payment | Live site, your phone | 10 min |
| 8 | Rehearse: phones, network, laptop, TV | Venue, Monday 4 Jan | 1–2 hours |
| 9 | Print the backup request sheet | Venue desk | 10 min |

### Check the live site (step 6)

The static site has no build step. A push to `real` `master` updates Cloudflare Workers in about 30–60 seconds. Then check:

1. `https://realshikishaa-site.trapshikishaa.workers.dev/?venue=trap-house` loads with no page errors on a phone.
2. **📅 Events** shows **Shikishaa Launch**, Tue 5 Jan, 6PM till late, Nairobi, DJs: DJ Vicky · DJ Tendo · DJ Shiv. No artists in the event line-up. No “The Trap House” in the event name.
3. **Me → Share** card shows Share room link, Copy link, Get the app, Privacy notice and Terms of use. `/privacy.html` and `/terms.html` open.
4. Pulse tab shows the three artist cards with Vote, Boost and Profile buttons. Tap Vote to lift an artist to bigger stages. Tap Profile to open the artist page, then tap Vote there too. Follow buttons show on the cards. **Me → Following** lists them after tapping.
5. Pulse shows the **MC of the Night** card (Go home / Keep MC) and **Score the DJs** card. The react bar has a **👎** button. They show zero votes until the first paid vote.
6. **Remind me** on the event saves a reminder in **Me → Reminders**.
6. The **Install** button shows.
7. The wall `/wall.html` shows the right sponsor line and QR.
8. Print the poster and the QR. Use `/wall.html` to show the poster on the TV.

### Make one real KSh 10 payment (step 7)

1. On a phone, open the live site and send a KSh 10 boost (or tip) to yourself.
2. Enter your M-Pesa PIN when the prompt comes.
3. Check the app shows a receipt code and the dashboard shows the payment as **held** with the M-Pesa code.
4. Refund the test payment in the dashboard.

If the app says “M-Pesa is not switched on yet”, a secret or the till is missing. If no prompt comes, check the callback URL and the Daraja passkey.

## 4. Rehearsal plan (Monday 4 January)

### Phones and network

- Bring 5–8 phones: at least 2 iPhones, 2 Android and 1 old low-end Android.
- Use venue Wi-Fi on 3 phones and mobile data on 3 phones (different networks if possible).
- Load the live site on each phone. Check the room counter shows the same number on all phones.
- Request one song per phone. Check the DJ queue shows every request, ordered by votes.
- On one phone, switch to airplane mode, request a song and vote, then switch back. The app saves the action and sends it when the signal returns. Check the DJ queue gets it once, not twice.
- Turn Wi-Fi off and on again on another phone. The app must reconnect within a few seconds and show **LIVE** again.
- Walk to the back of the room and outside. The app should show “Weak signal. Retrying…” and then recover.

### Votes and requests

- Vote twice on the same song. The second tap must say the free vote is used.
- Request the same song twice quickly. Check the queue does not break.
- Vote for an artist twice. The second free vote must be refused (server limit: 8 votes per 15 minutes per phone).
- Tap **Follow** on an artist and a DJ. Check they show in **Me → Following**. Tap again to unfollow.
- Tap **Remind me** on the event. Check it shows in **Me → Reminders**. Tap again to switch it off.

### DJ laptop and TV

- Open the DJ console on the real laptop in Chrome. Sign in with the DJ account.
- Open `/wall.html` with the staff link on the TV (press F11 for full screen). Set browser zoom to 100%.
- Set the TV and laptop to “do not sleep” and keep the laptop plugged in.
- Request → vote → boost (KSh 10 test) → check the song rises in the queue → **Play** → check “Now playing” shows on the wall.
- Send a shout-out. It must wait for **Approve** before it can show on the wall.
- Approve a clean shout-out: it shows on the wall. Dismiss a rude one: it does not show.
- Let the wall run through its rotation (panels, QR, poster). Check nothing is cut off.

### Payments

- KSh 10 boost: prompt arrives, enter PIN, receipt code shows in the app, payment is **held** in the dashboard.
- Cancel a prompt: the app shows “Try again” and nothing is charged.
- Close the app before paying, then reopen: there must be no false receipt.
- Refund the test payment in the dashboard.

### Dashboard checks (as venue manager)

- **Copy link** on the event copies `https://…/?event=<id>`. Open it on a phone: the Events sheet opens on Shikishaa Launch.
- **Download night report** downloads a CSV with the night numbers.
- **Refunds**, **Balances & payouts** and **Money tonight** show the test payment and the refund.

### Backup if the app fails

- Keep a paper request list at the DJ desk (sheet below).
- If the app goes down: the DJ plays from the paper list, and guests write requests at the desk.
- Keep the DJ console queue open on the laptop. If the internet drops, keep the last loaded queue and take new requests on paper.
- Do not take paid boosts on paper. If someone paid and the app then failed, write down the phone number and M-Pesa code and sort it out after the night.

### Printable backup request sheet

```
SHIKISHAA LAUNCH BACKUP REQUEST SHEET · 5 JAN
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
```

## 5. Launch day (Tuesday 5 January)

| Time | Task |
|---|---|
| 4:00 PM | Power on laptop and TV. Open the DJ console and the wall. Check the internet. |
| 4:30 PM | Check the live site on one phone. **📅 Events** must show Shikishaa Launch tonight. Check the room says **LIVE**. |
| 5:00 PM | DJ sound check. Print the backup sheet. Put the QR on the wall and at the door. |
| 5:30 PM | One staff member sends a test request and votes. Check it shows on the DJ laptop. |
| 6:00 PM | Open the room. Greet the first guests and help them scan the QR. |
| During the night | Watch the dashboard for payments. Approve shout-outs on the DJ laptop. Keep the paper list ready. |
| After the night | End the event in the dashboard. Download the night report. Check the money totals. Refund any failed payments. |

## 6. Money needed to launch with confidence

Figures are approximate. Check current prices before paying. KSh shown at about KSh 130 = US$1.

| Item | Cost | Needed for 5 Jan? |
|---|---|---|
| Supabase Pro | US$25/month (~KSh 3,300) | Recommended. The free tier works but pauses after a week of no use and has no daily backups |
| Cloudflare Workers (static site) | Free | Yes, free |
| Domain (optional) | .com ~US$10–15/year (~KSh 1,300–2,000) or .co.ke ~KSh 1,000–1,500/year | No, the workers.dev link works. A domain looks better on the poster |
| Safaricom Daraja / till | Free to register. Buy Goods till charges a small fee per transaction (check your tariff) | Yes |
| M-Pesa B2C payouts (optional) | About KSh 25 per payout line (check Safaricom tariff) | Only for automatic payouts. Otherwise pay by hand from the dashboard |
| PayPal | Free account; about 3.4% + fixed fee per sale | No |
| Paystack / Flutterwave (cards, bank) | No monthly fee; about 2.9–3.8% per transaction | No |
| **Google Play developer account** | **US$25 one-time (~KSh 3,300)** | **No, not for 5 Jan.** Pay it when you start the Android closed test |
| Test airtime, data and a spare SIM | ~KSh 1,000 | Yes |
| Buffer for small fixes on launch week | ~KSh 1,000–2,000 | Yes |
| **Cash to launch on 5 Jan with confidence** | **about KSh 6,500 (~US$50)** with Supabase Pro, a .co.ke domain, test airtime and a buffer. About **KSh 2,000–3,000 (~US$15–25)** on free tiers | |
| **Total to add Google Play later** | **add US$25 (~KSh 3,300)** one-time, so about **KSh 10,000 (~US$77)** with the domain and Pro | |

No developer fee is needed. You own and run the code.

## 7. Android (Google Play)

- Google Play needs a **US$25 one-time** developer account and a native wrapper (Trusted Web Activity) around the live site. Build it with PWABuilder or Bubblewrap.
- New personal developer accounts must run a closed test with **12 testers for 14 days** before production. A 5 Jan Play release is not possible. Start the test after launch.
- Needed before submission: privacy policy URL (`/privacy.html`), terms URL (`/terms.html`), data safety form, app icon and screenshots, and a signing key. Keep the keystore safe.

## 8. Roadmap

### Built in this update (29 Dec)

- **Follow DJs and artists** — Follow button on the stage artist cards and on Score the set; your follows show in **Me → Following**; counts are kept in `shk_follows`.
- **Event reminders** — **Remind me** on the launch event and on database events; a reminder shows on the phone one hour before the start (browser notification if allowed, in-app message always); stored in `shk_reminders`.
- **Event share links** — **Share** on each event copies or shares `/?event=<id>`; that link opens the Events sheet on that event. The venue dashboard has **Copy link** for each event.
- **Install and QR growth counts** — the app records installs and QR scans and shows the count on the Share card.
- **Nightly report** — **Download night report** in the venue dashboard saves a CSV of the night.
- **Guest safety** — Report and block from the Share card, with a server rate limit on reports.
- **Privacy notice and terms of use** — linked in Me → Share and Me → Consent & privacy.
- **Test data removed** — no sample show, sample night, demo wallet or demo loaders; the SQL clears test rows.

### Built in this update (follow-ups)

- **Cross-venue profile and role** — Me → Profile & role saves your name, role (guest, artist, DJ, venue manager) and venues on this phone.
- **Self-service refund requests** — Me → Refund request sends a payment code to the venue team; they review and refund from the dashboard.
- **Venue setup wizard** — Venue dashboard → Venue setup wizard walks through sign-in, event, till, stakeholders, test payment and close.
- **Event calendar view** — Venue dashboard → Event calendar groups events by day and shows a QR image per event.
- **QR code per event** — generated in the calendar and the events list from the event link.
- **DJ and artist portfolios and availability** — Artist profiles show portfolio and availability; Me → Availability lets DJs and artists post free dates; availability syncs to the artist profile by name.
- **Return-visit rewards** — Me → Return-visit rewards counts visits on this phone and unlocks perks at 1, 3, 5 and 10 visits.
- **Split editor** — Venue dashboard → Split editor lets the venue edit the percentage split for every money kind.
- **Night replay and export** — Venue dashboard → Night replay shows a summary of the night; the existing Download night report exports a CSV.
- **Android release** — Me → Android app explains the PWA install and the Google Play path (US$25 account, 12 testers, 14 days).

### Still open after launch

- Opt-in SMS or WhatsApp reminders (the in-app reminder is live; SMS/WhatsApp needs a provider).
- Android release on Google Play (start the closed test after launch).
