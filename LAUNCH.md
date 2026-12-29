# Shikishaa launch guide · The Trap House, Tuesday 5 January

Last updated: 29 December 2026. Event: **Tuesday 5 January 2027, 6PM till late, The Trap House, Nairobi. DJ Vicky · DJ Tendo · DJ Shiv.**

The guest app is back to the full earlier version (tabs: Songs, Pulse, Chat, Shop, Create, Me; Events button in the header; staff test tools stay). The only new content in the app is the Trap House event with the new DJs in the Events list.

## 1. What is in the app now

- **Full guest app** — all six tabs and the earlier screens are back. The 3-tab Request/Vote/Share screen is gone.
- **Events** — the header button **📅 Events** opens the events list. The event **"The Trap House · 5 January"**, Tue 5 Jan, 6PM till late, The Trap House, Nairobi, with **DJ Vicky · DJ Tendo · DJ Shiv** is added by the SQL below. The placeholder show list also shows this event.
- **Experience page** — `/experience.html` lists the same 5 Jan show with the three DJs.
- **Kept from the earlier work** (does not change the app look): real checkout and splits, Serato/Rekordbox crate sync, install button, Street Colaa prize fix, M-Pesa edge functions.
- **Staff test tools are still there** — Room simulation, Clear test data, Load demo data and the dashboard **Test run** panel were not removed. Keep them for staff use only; do not show them to guests.
- **Not in the app now** — the Share card, Report/block buttons, guest rate limit check and app/QR growth panels are not on the screens. The SQL still creates the tables for them, so you can switch them on later.
- `privacy.html` and `terms.html` still exist in the repo but are no longer linked from the app.

## 2. Step by step: make the app live and ready

Do these in order. Steps 1–6 are one-time setup. Step 7 is the rehearsal.

| # | Step | Where | Time |
|---|---|---|---|
| 1 | Run the SQL files | Supabase SQL editor | 15 min |
| 2 | Set the edge function secrets | Supabase Edge Functions → Secrets | 10 min |
| 3 | Register the M-Pesa till | `/venue-dashboard` | 5 min |
| 4 | Set the Daraja callback URL | Safaricom Daraja portal | 5 min |
| 5 | Schedule two timed jobs | Supabase Cron | 10 min |
| 6 | Deploy the site and check it | Cloudflare (auto from GitHub push) | 5 min |
| 7 | Make ONE real KSh 10 payment | Live site, your phone | 10 min |
| 8 | Rehearse: phones, network, laptop, TV | Venue, Monday 4 Jan | 1–2 hours |
| 9 | Print the backup request sheet | Venue desk | 10 min |

### Step 1 — Run the SQL

Open Supabase → project `eygqsukulturxmbjhaxq` → SQL Editor → New query. Paste and run each file in this order. Each file is safe to run again.

1. `sql/2026-12-24_roster_cleanup.sql` — removes the old stage roster.
2. `sql/2026-12-24_street_colaa.sql` — Street Colaa prize and winner gate.
3. `sql/2026-12-29_launch_ready.sql` — sets the room DJ to DJ Vicky, adds the **5 January** event with DJ Vicky · DJ Tendo · DJ Shiv, and sets prizes "by The Trap House".

After the run, check the last probes:

- `dj_name` = `DJ Vicky`, venue = `The Trap House`.
- The event `The Trap House · 5 January` has `starts_at` = 5 Jan 2027, 18:00 (+03).
- The site `/` → **📅 Events** shows the 5 Jan event with the three DJs.
- The stage list shows only MWAOO AHUH, Baldcult and Mlami Official.

If you already ran `2026-12-29_launch_ready.sql` before 29 Dec, run it again. The new copy does not revoke the staff test tools.

### Step 2 — Set the edge function secrets

Supabase → Edge Functions → Secrets. Add:

- `MPESA_ENV=production`
- `MPESA_KEY` — Daraja consumer key
- `MPESA_SECRET` — Daraja consumer secret
- `MPESA_PASSKEY` — Lipa na M-Pesa Online passkey
- `MPESA_CALLBACK_SECRET` — a long random string
- `MPESA_PHONE_PEPPER` — another long random string
- `MPESA_TEST_MODE=false`
- `QUERY_SECRET`, `EXPIRE_SECRET`, `PAYOUT_SECRET`, `AUTOPILOT_SECRET` — long random strings
- `APP_ORIGINS=https://realshikishaa-site.trapshikishaa.workers.dev`

Never put these keys in a file or in chat.

### Step 3 — Register the M-Pesa till

1. Open `https://realshikishaa-site.trapshikishaa.workers.dev/venue-dashboard`.
2. Sign in with the venue manager account.
3. Open **M-Pesa · Buy Goods till**.
4. Enter your till number and tap **Register till & go live**.
5. Add stakeholder names and M-Pesa numbers in **Stakeholders** if you want automatic payouts.

### Step 4 — Set the callback URL in Daraja

In the Safaricom Daraja portal, open your app → Lipa na M-Pesa Online → Callback URL:

```
https://eygqsukulturxmbjhaxq.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>
```

Use the exact same value as the `MPESA_CALLBACK_SECRET` secret. Callbacks with a wrong secret are refused.

### Step 5 — Schedule the timed jobs

Supabase → Cron (or any free uptime pinger):

- `stk-query` every 2 minutes — checks pending M-Pesa payments.
- `expire-pending` every 5 minutes — closes payments that were never paid.

### Step 6 — Deploy and check the site

The static site has no build step. A push to `real` `master` updates Cloudflare Workers in about 30 seconds. Check:

1. `https://realshikishaa-site.trapshikishaa.workers.dev/?venue=trap-house` loads with no page errors on a phone.
2. **📅 Events** shows "The Trap House · 5 January", Tue 5 Jan, 6PM till late, DJ Vicky · DJ Tendo · DJ Shiv.
3. The **Install** button shows.
4. The wall `/wall.html` shows the right sponsor line and QR.
5. Print the poster and the QR. Use `/wall.html` to show the poster on the TV.

### Step 7 — Make one real KSh 10 payment

1. On a phone, open the live site and send a KSh 10 boost (or tip) to yourself.
2. Enter your M-Pesa PIN when the prompt comes.
3. Check the app shows a receipt code and the dashboard shows the payment as **held** with the M-Pesa code.
4. Refund the test payment in the dashboard.

If the app says "M-Pesa is not switched on yet", a secret or the till is missing. If no prompt comes, check the callback URL and the Daraja passkey.

## 3. Rehearsal plan (Monday 4 January)

### Phones and network

- Bring 5–8 phones: at least 2 iPhones, 2 Android and 1 old low-end Android.
- Use venue Wi-Fi on 3 phones and mobile data on 3 phones (different networks if possible).
- Load the live site on each phone. Check the room counter shows the same number on all phones.
- Request one song per phone. Check the DJ queue shows every request, ordered by votes.
- On one phone, switch to airplane mode, request a song and vote, then switch back. The app saves the action and sends it when the signal returns. Check the DJ queue gets it once, not twice.
- Turn Wi-Fi off and on again on another phone. The app must reconnect within a few seconds and show **LIVE** again.
- Walk to the back of the room and outside. The app should show "Weak signal. Retrying…" and then recover.

### Votes and requests

- Vote twice on the same song. The second tap must say the free vote is used.
- Request the same song twice quickly. Check the queue does not break.
- Vote for an artist twice. The second free vote must be refused (server limit: 8 votes per 15 minutes per phone).

### DJ laptop and TV

- Open the DJ console on the real laptop in Chrome. Sign in with the DJ account.
- Open `/wall.html` with the staff link on the TV (press F11 for full screen). Set browser zoom to 100%.
- Set the TV and laptop to "do not sleep" and keep the laptop plugged in.
- Request → vote → boost (KSh 10 test) → check the song rises in the queue → **Play** → check "Now playing" shows on the wall.
- Send a shout-out. It must wait for **Approve** before it can show on the wall.
- Approve a clean shout-out: it shows on the wall. Dismiss a rude one: it does not show.
- Let the wall run through its rotation (panels, QR, poster). Check nothing is cut off.

### Payments

- KSh 10 boost: prompt arrives, enter PIN, receipt code shows in the app, payment is **held** in the dashboard.
- Cancel a prompt: the app shows "Try again" and nothing is charged.
- Close the app before paying, then reopen: there must be no false receipt.
- Refund the test payment in the dashboard.

### Backup if the app fails

- Keep a paper request list at the DJ desk (sheet below).
- If the app goes down: the DJ plays from the paper list, and guests write requests at the desk.
- Keep the DJ console queue open on the laptop. If the internet drops, keep the last loaded queue and take new requests on paper.
- Do not take paid boosts on paper. If someone paid and the app then failed, write down the phone number and M-Pesa code and sort it out after the night.

### Printable backup request sheet

```
SHIKISHAA BACKUP REQUEST SHEET · THE TRAP HOUSE · 5 JAN
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
Song .................................................  By ....................
```

## 4. Launch day (Tuesday 5 January)

| Time | Task |
|---|---|
| 4:00 PM | Power on laptop and TV. Open the DJ console and the wall. Check the internet. |
| 4:30 PM | Check the live site on one phone. **📅 Events** must show tonight's show. Check the room says **LIVE**. |
| 5:00 PM | DJ sound check. Print the backup sheet. Put the QR on the wall and at the door. |
| 5:30 PM | One staff member sends a test request and votes. Check it shows on the DJ laptop. |
| 6:00 PM | Open the room. Greet the first guests and help them scan the QR. |
| During the night | Watch the dashboard for payments. Approve shout-outs on the DJ laptop. Keep the paper list ready. |
| After the night | End the event in the dashboard. Check the money totals. Refund any failed payments. |

## 5. Money needed to launch with confidence

Figures are approximate. Check current prices before paying. KSh shown at about KSh 130 = US$1.

| Item | Cost | Needed for 5 Jan? |
|---|---|---|
| Supabase Pro | US$25/month (~KSh 3,250) | Recommended. The free tier works but pauses after a week of no use and has no daily backups |
| Cloudflare Workers (static site) | Free | Yes, free |
| Domain (optional) | .com ~US$10–15/year (~KSh 1,300–2,000) or .co.ke ~KSh 1,000–1,500/year | No, the workers.dev link works. A domain looks better on the poster |
| Safaricom Daraja / till | Free to register. Buy Goods till charges a small fee per transaction (check your tariff) | Yes |
| M-Pesa B2C payouts (optional) | About KSh 25 per payout line (check Safaricom tariff) | Only for automatic payouts. Otherwise pay by hand from the dashboard |
| PayPal | Free account; about 3.4% + fixed fee per sale | No |
| Paystack / Flutterwave (cards, bank) | No monthly fee; about 2.9–3.8% per transaction | No |
| Google Play developer account | US$25 one-time (~KSh 3,250) | No, not for 5 Jan |
| Test data and a spare SIM | ~KSh 500–1,000 | Yes |
| **Cash to run the launch** | **about KSh 4,000–5,000** with Supabase Pro and test data, or **about KSh 1,000** on free tiers | |

**If you pay a developer for the bigger roadmap** (accounts for every role, full refunds, self-service venues, artist following, reminders and rewards): 4–6 weeks of work for one developer. A realistic Kenyan range is KSh 150,000–450,000. Get a written scope and a fixed price per phase. Do not hold the 5 Jan launch for it.

## 6. Android (Google Play)

- Google Play needs a US$25 one-time developer account and a native wrapper (Trusted Web Activity) around the live site. Build it with PWABuilder or Bubblewrap.
- New personal developer accounts must run a closed test with **12 testers for 14 days** before production. A 5 Jan Play release is not possible. Start the test after launch.
- Needed before submission: privacy policy URL (`/privacy.html`), terms URL (`/terms.html`), data safety form, app icon and screenshots, and a signing key. Keep the keystore safe.

## 7. Still open after launch (roadmap)

- One profile across venues with roles (guest, DJ, artist, venue manager).
- Receipts, refunds, payout splits and reconciliation: finish the self-service flows.
- Venue self-service setup, event calendar, per-event QR codes and nightly reports.
- DJ and artist profiles, portfolios, availability and following.
- Opt-in event reminders and return-visit rewards.
- Android release.
