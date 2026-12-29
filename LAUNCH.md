# Shikishaa launch plan · The Trap House, Tuesday 5 January

Last updated: 29 December 2026. Event: **Tuesday 5 January 2027, 6PM till late, The Trap House, Nairobi. DJ Vicky · DJ Tendo · DJ Shiv.**

## 1. Do these in order

| # | Step | Where | Status |
|---|---|---|---|
| 1 | Run `sql/2026-12-24_roster_cleanup.sql` | Supabase SQL editor | You run it |
| 2 | Run `sql/2026-12-24_street_colaa.sql` | Supabase SQL editor | You run it |
| 3 | Run `sql/2026-12-29_launch_ready.sql` (real DJ + event, remove test data, growth counters, rate limit, reports, blocks) | Supabase SQL editor | You run it |
| 4 | Set the M-Pesa secrets and register the till | Supabase secrets + `/venue-dashboard` | You do it |
| 5 | Schedule `stk-query` every 2 min and `expire-pending` every 5 min | Supabase Cron | You do it |
| 6 | Make ONE real KSh 10 payment from the app, then refund it | Live site | You test it |
| 7 | Print the backup request sheet (below) | Venue desk | You do it |
| 8 | Test on the laptop, the TV and at least 5 phones (Wi-Fi and mobile data) | Venue | You test it |

The static app is deployed by pushing to `real` `master` (Cloudflare Workers builds it). No build step.

## 2. What changed in the app (29 Dec)

- **Guest screen** is now three tabs: **Request**, **Vote**, **Share**. Chat, Shop, Create, the wallet, tickets, rooms, radar, cross-venue, golden/freestyle and the "gift a shot" demo are hidden. Share holds share link, copy link, install app, app numbers, privacy/terms and Report or block.
- **Trap House show**: hero line "Tue 5 Jan · 6PM till late · DJ Vicky · DJ Tendo · DJ Shiv". The DJ name in the database is updated to DJ Vicky by the new SQL; the event is added for 5 Jan, 6PM.
- **Demo / test controls removed from the live UI**: Room simulation, Clear test data, Load demo data and the dashboard "Test run" panel are gone. The SQL revokes the simulator and test-payment RPCs, stops the simulator cron and deletes simulated phones and test payments.
- **Age check**: the gift button asks you to confirm both people are 18+ before the checkout opens.
- **Privacy & terms**: new `/privacy.html` and `/terms.html`. Consent for name/photo on the venue screen is a separate tick box and is linked to the notice.
- **Report or block**: guests can send a report to the venue team and block a name on their phone. Reports show in the venue dashboard.
- **Rate limit**: song requests are limited to 8 per phone per 10 minutes; votes 60 per 10 minutes; reports 5 per hour. Artist votes already have a server limit of 8 per 15 minutes.
- **App and QR counting**: the wall QR and door QR tag their scans (`src=wall`, `src=door`). The app counts phones that installed it, phones that scanned a QR, and phones that scanned first and then installed. The dashboard has an **App & QR growth** panel; the guest Share tab shows the public counts.
- **Prizes by The Trap House**: sponsor, titles and terms are set to Street Colaa by The Trap House.

## 3. M-Pesa: make it real

1. Supabase → Edge Functions → Secrets: `MPESA_ENV=production`, `MPESA_KEY`, `MPESA_SECRET`, `MPESA_PASSKEY`, `MPESA_CALLBACK_SECRET`, `MPESA_PHONE_PEPPER`, `MPESA_TEST_MODE=false`.
2. `/venue-dashboard` → sign in → **M-Pesa · Buy Goods till** → enter your till number → **Register till & go live**.
3. Daraja → your app → Lipa na M-Pesa Online → Callback URL:
   `https://eygqsukulturxmbjhaxq.supabase.co/functions/v1/mpesa-callback?k=<MPESA_CALLBACK_SECRET>`
4. Test with KSh 10. The payment must show as **held** in the dashboard, with the M-Pesa code. If the app says "M-Pesa is not switched on yet", one of the secrets or the till is missing.
5. Until this works, do not open paid buttons to the public. The pay sheet shows a method as REAL only when the server confirms it.

## 4. Test plan (do this on Monday, 4 January)

**Phones and network**
- Bring 5–8 phones: at least 2 iPhones, 2 Android, 1 old/low-end Android.
- On 3 phones use venue Wi-Fi; on 3 use mobile data (different networks if possible).
- Load `https://realshikishaa-site.trapshikishaa.workers.dev/?venue=trap-house&qr=1&src=test` on each phone. Check the room counter on every phone shows the same number.
- Request a song on each phone. Check the DJ queue shows all requests and the order is by votes.
- Switch one phone to airplane mode, request and vote, then switch back. The action is saved on the phone and sent automatically; check the DJ queue receives it and no action is doubled.
- Turn Wi-Fi off and on again on another phone. Check the app reconnects within 5 seconds and shows "LIVE" again.
- Walk to the back of the room / outside and repeat. The app must show "Weak signal. Retrying…" and recover.

**Votes and spam**
- Tap Vote on the same track twice: the second tap must say the free vote is used.
- Send 9 requests quickly from one phone: the 9th must be refused ("Too many requests…").
- Vote for the same artist twice: the second tap must be refused.

**DJ laptop and TV**
- Open the DJ console on the actual laptop in Chrome, sign in with the DJ account, connect the TV/laptop to the venue display and open `/wall.html?screen=1#k=<staff link>`.
- Request → vote → boost (KSh 10 test) → check it rises in the queue → **Play** → check "Now playing" shows on the wall.
- Send a shout-out: it must wait for **Approve**; nothing appears on the wall before approval.
- Approve a clean shout-out: it appears on the wall. Dismiss a rude one: it does not appear.
- Let the wall rotate through 10 min panels → 20 min QR → 6 min poster. Check the TV does not sleep (turn off sleep/screensaver) and the laptop stays plugged in and set to "do not sleep".
- Check the TV remote/browser zoom is 100% and the wall fits edge to edge (press F11 for full screen).

**Payments**
- KSh 10 boost: prompt arrives on the phone, enter PIN, receipt code shows in the app, payment is **held** in the dashboard.
- Cancel a prompt: app shows "Try again", nothing is charged.
- Close the app before paying: reopen and check no false receipt.
- Refund test payment in the dashboard.

**Backup if the app fails**
- The DJ laptop keeps a paper request list (below).
- If the app goes down: DJ plays from the paper list; guests write requests at the desk; no free request needs the app.
- The DJ console queue stays visible on the laptop screen. If the internet drops, keep the laptop on the last loaded queue and take new requests on paper.
- Do not take paid boosts on paper. If money was paid and the app fails, note the phone number and M-Pesa code and resolve after the night.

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

## 5. Money needed to launch with confidence

Figures are approximate; check current prices before paying. KSh shown at about KSh 130 = US$1.

| Item | Cost | Needed for 5 Jan? |
|---|---|---|
| Supabase Pro | US$25/month (~KSh 3,250) | Recommended. Free tier works for testing but pauses after a week of no use and has no daily backups |
| Cloudflare Workers (static site) | Free | Yes, free |
| Domain (optional) | .com ~US$10–15/year (~KSh 1,300–2,000) or .co.ke ~KSh 1,000–1,500/year | No, the workers.dev and freebuff.site links work; a custom domain looks better on the poster |
| Safaricom Daraja / till | Free to register. Buy Goods till charges a small fee per transaction (check your tariff) | Yes |
| M-Pesa B2C payouts (optional) | About KSh 25 per payout line (check Safaricom tariff) | Only if you want automatic hourly payouts; otherwise pay from the dashboard by hand |
| PayPal | Free account; about 3.4% + fixed fee per sale (higher for cross-border) | No |
| Paystack / Flutterwave (cards, bank) | No monthly fee; about 2.9–3.8% per transaction | No |
| Google Play developer account | US$25 one-time (~KSh 3,250) | No, not for 5 Jan |
| Test data and a spare SIM | ~KSh 500–1,000 | Yes |
| **Cash to run the launch** | **about KSh 4,000–5,000** (Supabase Pro + test data), or **about KSh 1,000** if you stay on free tiers | |

**If you pay someone to finish the bigger roadmap** (accounts for every role, full payments and refunds, self-service venues, artist following, reminders and rewards): this is 4–6 weeks of work for one developer. A realistic Kenyan market range is KSh 150,000–450,000 depending on scope and whether design, Android and testing are included. Get a written scope and a fixed price per phase. Do not block the 5 Jan launch on it.

## 6. Android (Google Play)

- Google Play needs a US$25 one-time developer account and a native wrapper (Trusted Web Activity) around the live site. Build it with PWABuilder or Bubblewrap.
- New personal developer accounts must run a closed test with **12 testers for 14 days** before production. That makes a 5 Jan Play release impossible. Start the test after launch.
- Needed before submission: privacy policy URL (`/privacy.html`), terms URL, data safety form, app icon and screenshots, signing key (keep the keystore safe), and the install/QR counting already added.

## 7. Still open after launch (roadmap)

- One profile across venues with roles (guest, DJ, artist, venue manager).
- Receipts, refunds, payout splits and reconciliation are partly in place (dashboard); finish the self-service flows.
- Venue self-service setup, event calendar, per-event QR codes and nightly reports.
- DJ and artist profiles, portfolios, availability and following.
- Opt-in event reminders and return-visit rewards.
- Android release.
