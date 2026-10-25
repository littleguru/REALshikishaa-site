# Shikishaa

**The crowd picks the music. The club gets paid for it.**

Shikishaa is a mobile web app for clubs and events in Kenya. Party-goers scan a QR code on the club screens and, from their own phones, request songs, vote on what plays next, vote for which artist hits the stage, send shout-outs, celebrate birthdays and milestones, and tip the DJ, all paid through M-Pesa. The DJ gets a private booth screen with a live, crowd-ranked queue, and a big-screen "wall" shows the best of it to the whole room.

Live: https://shikishaa.netlify.app

## What it does

**For party-goers (no install, no sign-up)**
- Search any song (Deezer catalogue plus the DJ's own crate) and request it
- One free vote per track, or boost with M-Pesa (every KES 50 counts as a vote)
- Vote for which artist goes on stage next
- Celebrations: put a birthday, anniversary or graduation on the screen; friends send gifts
- Shout-outs to the DJ or any artist, with an optional tip to get noticed first
- Tip the DJ directly
- Installable as a home-screen app (PWA), works on weak signal and syncs when back online

**For the DJ (PIN-protected booth screen)**
- Live queue ranked by crowd votes, with BPM, boosts and Played / Skip
- Upload a crate (CSV from Serato, rekordbox or Traktor) so requests match what the DJ actually owns
- **📺 Wall** on any track, shout-out or celebration puts it on the club screens instantly
- **Cast to club screen** opens the wall for the venue display; **Clear DJ pick** removes it
- Tonight's earnings: DJ and artist take-home, tips, per-artist totals, plus requests, votes, boosts and played/skipped counts
- Profanity filter on everything that can reach the wall

**For the club screens (`/wall.html`)**
Full-screen rotation of: DJ's pick, artist vote leaderboard, crowd-voted queue, approved shout-outs, celebrations, sponsor slide and the QR call-to-action. Only items the DJ approves appear.

## Project layout

| File | Purpose |
|---|---|
| `index.html` | The whole app: patron screens, DJ booth, payments sheet, animations |
| `wall.html` | The club-screen display |
| `SHIKISHAAqrcode.png` | QR code shown on the wall |
| `manifest.webmanifest`, `sw.js`, icons | PWA install and offline support |
| `netlify/functions/` | Daraja (M-Pesa STK push) functions |

## Configuration (top of the `<script>` in `index.html`)

| Constant | What it does |
|---|---|
| `DB_URL` | Firebase Realtime Database URL. Empty = local demo mode |
| `DJ_PIN` | PIN for the DJ screen. **Change before every real night** |
| `PAY_URL` | `''` = simulated M-Pesa (safe for demos). `'/.netlify/functions'` = real Daraja payments |
| `WHO` | DJ and artist names for shout-outs and stage votes |

In `wall.html`: `URL_TXT`, `QR_IMG`, `SPONSOR` (change per night), `ART` (must match `WHO` in `index.html`).

## Money flow

- Track boosts and stage votes: **60% club, 30% DJ/artists, 10% Shikishaa**
- Tips, shout-outs and gifts: **90% to the recipient, 10% Shikishaa**

The DJ screen shows only the DJ's and artists' net earnings. Gross takings and Shikishaa's share are intentionally not displayed there.

## Deploying

Netlify is connected to this GitHub repo. Commit to `main` and Netlify publishes automatically (about a minute). Check progress under Netlify → Deploys. To roll back, open a previous deploy and click **Publish deploy**.

```
git add .
git commit -m "describe the change"
git push origin main
```

If the PWA looks stale after a deploy, bump the cache name in `sw.js` and hard-refresh.

## Running a night

1. Before doors: change `DJ_PIN`, set the sponsor on `wall.html`, deploy.
2. Open `https://shikishaa.netlify.app/wall.html` on the venue display and double-click for full screen (or use **Cast to club screen** from the DJ page).
3. DJ logs in with the PIN, uploads the crate, and taps **Reset demo** if any test data is left.
4. During the night: approve shout-outs and celebrations with 📺, pin a track with 📺 Wall, mark tracks Played.
5. After close: read tonight's earnings off the DJ screen.

## Status and roadmap

- Working: requests, voting, stage votes, celebrations, shout-outs, tips, DJ queue, wall, PWA, simulated M-Pesa
- Written, not yet live: Daraja STK push and status functions (needs Safaricom production credentials and a shortcode)
- Next: Daraja go-live, one-night club pilot, nightly settlement report for the club, per-venue branding, login for the DJ beyond a PIN

## Known limitations (be honest about these)

- `DJ_PIN` lives in client code, so it deters casual access but is not real security. Move DJ authentication server-side before handling real money at scale.
- The Firebase database rules must be tightened before production so patrons can only write their own votes and requests.
- Payments are simulated until `PAY_URL` is switched on.

## Tech

Plain HTML/CSS/JavaScript (no build step), Firebase Realtime Database (REST), Deezer search API, Netlify hosting and functions, Safaricom Daraja for M-Pesa.
