# Shikishaa

**The crowd picks the music. The club gets paid for it.**

Shikishaa is a mobile web app for clubs and events in Kenya. Party-goers scan a QR code on the club screens and, from their own phones, request songs, vote on what plays next, vote for which artist hits the stage, send shout-outs, celebrate birthdays and milestones, and tip the DJ, all paid through M-Pesa. The DJ gets a private booth screen with a live, crowd-ranked queue, and a big-screen "wall" shows the best of it to the whole room.

Live: shikishaa.trapshikishaa.workers.dev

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
| `SUPABASE_URL` | Project root only, e.g. `https://YOURREF.supabase.co` — **do not** append `/rest/v1` |
| `SUPABASE_ANON_KEY` | Publishable/anon key. Public by design; RPCs and RLS protect data |
| `WHO` | DJ and artist names for shout-outs and stage votes |

RPC calls go to `SUPABASE_URL + /rest/v1/rpc/shk_*`. Auth is `SUPABASE_URL + /auth/v1`. A doubled `/rest/v1/rest/v1` path returns PostgREST `PGRST125`.

Run `sql/shikishaa_network.sql` in the Supabase SQL editor to enable multi-venue persistence (`shk_net_health`). Until then, The Trap House uses the live `shk_board` night and BG10 runs as an independent local room.

In `wall.html`: `URL_TXT`, `SPONSOR` (change per night).

## Money flow

- Track boosts and stage votes: **60% club, 30% DJ/artists, 10% Shikishaa**
- Tips, shout-outs and gifts: **90% to the recipient, 10% Shikishaa**

The DJ screen shows only the DJ's and artists' net earnings. Gross takings and Shikishaa's share are intentionally not displayed there.

## Tech

Plain HTML/CSS/JavaScript (no build step), Firebase Realtime Database (REST), Deezer search API, Netlify hosting and functions, Safaricom Daraja for M-Pesa.
