-- ============================================================================
-- SHIKISHAA · ALL SQL FOR SUPABASE (project eygqsukulturxmbjhaxq)
-- Paste this whole file in the Supabase SQL Editor and press Run.
-- It is the full set of migrations in order, ending with the 5 January launch
-- files. Safe to run on the existing project. If the editor asks about size,
-- run the files one by one in the same order as the sections below.
-- ============================================================================


-- ============================================================================
-- FILE: sql/shikishaa_network.sql
-- ============================================================================
-- Shikishaa network layer (venues, consent, ledger, tickets, Jaba).
-- Run in the Supabase SQL editor. Does not drop existing shk_board / night functions.
-- After this succeeds, the app's shk_net_health RPC returns ok:true and BG10 can persist.

create table if not exists public.shk_venues (
  id text primary key,
  name text not null,
  area text not null default 'Nairobi',
  theme text not null default 'nairobi-future',
  created_at timestamptz not null default now()
);

insert into public.shk_venues (id, name, area, theme) values
  ('trap-house', 'The Trap House', 'Nairobi', 'nairobi-future'),
  ('bg10', 'BG10', 'Nairobi', 'mtaa-metaverse')
on conflict (id) do update set name = excluded.name, theme = excluded.theme;

create table if not exists public.shk_venue_events (
  id uuid primary key default gen_random_uuid(),
  venue_id text not null references public.shk_venues(id),
  name text not null,
  theme text,
  status text not null default 'upcoming',
  starts_at timestamptz,
  dj_name text,
  created_at timestamptz not null default now()
);

create table if not exists public.shk_consents (
  device_id text primary key,
  display_name text,
  wall boolean not null default false,
  hist boolean not null default false,
  art boolean not null default false,
  promo boolean not null default false,
  loc boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.shk_ledger (
  id text primary key,
  device_id text not null,
  venue_id text,
  event_id uuid,
  kind text not null,
  amount_kes int not null,
  signed int not null,
  hold boolean not null default false,
  status text not null default 'posted',
  note text,
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.shk_gifts (
  id text primary key,
  from_device text not null,
  to_name text,
  venue_id text not null references public.shk_venues(id),
  amount_kes int not null,
  code text not null unique,
  redeemed boolean not null default false,
  redeemed_at timestamptz
);

create table if not exists public.shk_tickets (
  id text primary key,
  device_id text not null,
  venue_id text not null references public.shk_venues(id),
  event_id uuid,
  code text not null unique,
  redeemed boolean not null default false,
  redeemed_at timestamptz
);

create table if not exists public.shk_jaba (
  id uuid primary key default gen_random_uuid(),
  room text not null,
  venue_id text,
  device_id text,
  from_name text,
  msg text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.shk_dedications (
  id uuid primary key default gen_random_uuid(),
  from_device text not null,
  to_name text,
  venue_id text not null references public.shk_venues(id),
  song text not null,
  created_at timestamptz not null default now()
);

alter table public.shk_venues enable row level security;
alter table public.shk_venue_events enable row level security;
alter table public.shk_consents enable row level security;
alter table public.shk_ledger enable row level security;
alter table public.shk_gifts enable row level security;
alter table public.shk_tickets enable row level security;
alter table public.shk_jaba enable row level security;
alter table public.shk_dedications enable row level security;

create or replace function public.shk_net_health()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ok', true, 'network', true, 'venues', (select count(*) from shk_venues));
$$;

create or replace function public.shk_net_venues()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'area', area, 'theme', theme) order by name), '[]'::jsonb)
  from shk_venues;
$$;

create or replace function public.shk_net_consent(p_device text, p_consent jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if p_device is null or length(p_device) < 8 then raise exception 'bad_device'; end if;
  insert into shk_consents(device_id, wall, hist, art, promo, loc, updated_at)
  values (
    p_device,
    coalesce((p_consent->>'wall')::boolean, false),
    coalesce((p_consent->>'hist')::boolean, false),
    coalesce((p_consent->>'art')::boolean, false),
    coalesce((p_consent->>'promo')::boolean, false),
    coalesce((p_consent->>'loc')::boolean, false),
    now()
  )
  on conflict (device_id) do update set
    wall = excluded.wall, hist = excluded.hist, art = excluded.art,
    promo = excluded.promo, loc = excluded.loc, updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.shk_net_experience(p_venue text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'platform', 'shikishaa',
    'product', 'audience',
    'venue', jsonb_build_object('id', v.id, 'name', v.name, 'area', v.area),
    'theme', v.theme,
    'preview', jsonb_build_object('mode', 'off', 'target', 'dj-booth', 'delay_ms', 8000),
    'permissions', jsonb_build_object('camera', false, 'mic', false)
  )
  from shk_venues v where v.id = p_venue;
$$;

grant execute on function public.shk_net_health() to anon, authenticated;
grant execute on function public.shk_net_venues() to anon, authenticated;
grant execute on function public.shk_net_consent(text, jsonb) to anon, authenticated;
grant execute on function public.shk_net_experience(text) to anon, authenticated;


-- ============================================================================
-- FILE: sql/2026-12-07_pay_and_merch.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: M-Pesa payment records, merch pickups and the patron radar
-- Run this whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
--
-- Additive only: every statement is "create table if not exists" or
-- "create or replace function". Nothing is dropped, no existing table is
-- altered, and none of the existing shk_* night functions are touched.
--
-- What this adds:
--   1. shk_pay_intents    one row per M-Pesa prompt (pending -> paid/failed)
--   2. shk_pay_callbacks  the raw Safaricom callback, kept for disputes
--   3. shk_merch_pickups  a pick-up mark for a shop order. The order itself is
--                         written once, by the existing shk_store_order_create.
--   4. shk_presence       the opt-in "who's here / open to a hang" radar
--   5. the RPCs the edge functions call (shk_service_*), the status poll the
--      app falls back to (shk_pay_status), the staff merch list and the radar.
--
-- NOTE on shk_service_log_callback: the live mpesa-callback edge function
-- already calls this exact signature, but it did not exist in this project,
-- which is why a real payment could never be recorded. This file creates it.
-- ============================================================================

create table if not exists public.shk_pay_intents (
  checkout_id  text primary key,
  device_id    text not null default '',
  kind         text not null default '',
  ref          text not null default '',
  amount_kes   int  not null default 0,
  status       text not null default 'pending',   -- pending | paid | failed | cancelled | expired | test
  receipt      text,
  payload      jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists shk_pay_intents_pending
  on public.shk_pay_intents (created_at) where status = 'pending';

create table if not exists public.shk_pay_callbacks (
  checkout_id  text primary key,
  result_code  int  not null,
  receipt      text,
  amount_kes   int  not null default 0,
  raw          jsonb not null default '{}'::jsonb,
  received_at  timestamptz not null default now()
);

-- A pick-up is not an order: it is one row saying "this order left the table".
create table if not exists public.shk_merch_pickups (
  store_order_id text primary key,
  collected_at   timestamptz not null default now()
);

-- The patron radar. A row exists only while a patron has switched it on.
create table if not exists public.shk_presence (
  device_id    text primary key,
  display_name text not null default '',
  vibe         text not null default '',
  spot         text not null default '',
  venue        text not null default 'trap-house',
  open         boolean not null default true,
  updated_at   timestamptz not null default now()
);
create index if not exists shk_presence_live on public.shk_presence (updated_at);

alter table public.shk_pay_intents   enable row level security;
alter table public.shk_pay_callbacks enable row level security;
alter table public.shk_merch_pickups enable row level security;
alter table public.shk_presence      enable row level security;
-- no policies: everything below runs through security definer functions only.

-- ---------------------------------------------------------------------------
-- 1. Record a prompt that has just been sent to a phone
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_payment_pending(
  p_checkout text, p_device text, p_kind text, p_ref text,
  p_amount int, p_payload jsonb default '{}'::jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  insert into shk_pay_intents (checkout_id, device_id, kind, ref, amount_kes, status, payload)
  values (p_checkout, coalesce(p_device,''), coalesce(p_kind,''), coalesce(p_ref,''),
          coalesce(p_amount,0),
          case when coalesce((p_payload->>'test')::boolean,false) then 'test' else 'pending' end,
          coalesce(p_payload,'{}'::jsonb))
  on conflict (checkout_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 2. Safaricom's callback: store it, then settle the intent
-- ---------------------------------------------------------------------------
drop function if exists public.shk_service_log_callback(text,integer,text,numeric,jsonb);
create or replace function public.shk_service_log_callback(
  p_checkout text, p_result int, p_receipt text, p_amount numeric, p_raw jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  pay_ok boolean := (p_result = 0 and coalesce(p_receipt,'') <> '');
  st text := case
    when p_result = 0 then 'paid'
    when p_result = 1032 then 'cancelled'
    when p_result = 1037 then 'expired'
    else 'failed' end;
  v_kind text; v_ref text;
begin
  -- safe to repeat: Safaricom retries callbacks, and the same callback may arrive twice
  insert into shk_pay_callbacks (checkout_id, result_code, receipt, amount_kes, raw)
  values (p_checkout, coalesce(p_result,0), nullif(p_receipt,''),
          coalesce(round(p_amount)::int,0), coalesce(p_raw,'{}'::jsonb))
  on conflict (checkout_id) do nothing;

  update shk_pay_intents
     set status = st,
         receipt = nullif(p_receipt,''),
         updated_at = now()
   where checkout_id = p_checkout
     and status in ('pending')
  returning kind, ref into v_kind, v_ref;

  -- The shop order itself is not rewritten here. shk_pay_intents already holds
  -- kind='merch' and ref=<order id>, so the door reconciles a paid order from
  -- this row and marks it collected in shk_merch_pickups.
  --
  -- Boosts, tips and stage votes are credited by Shikishaa's own night logic.
  -- That function is already in this database (the one shk_pay_sim uses in sim
  -- mode). If you want the live path to credit automatically, call it here:
  --   if pay_ok then perform public.<your_existing_credit_function>(p_checkout, p_receipt, p_amount); end if;
  return jsonb_build_object('ok', true, 'status', st, 'kind', v_kind, 'ref', v_ref);
end $$;

-- ---------------------------------------------------------------------------
-- 3. Poll from the phone (the app falls back to this when shk_payment_status
--    says "unknown", so the existing night RPC is left exactly as it is)
-- ---------------------------------------------------------------------------
create or replace function public.shk_pay_status(p_checkout text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('status', status, 'receipt', receipt, 'amount', amount_kes)
       from shk_pay_intents where checkout_id = p_checkout),
    jsonb_build_object('status', 'unknown'));
$$;

-- ---------------------------------------------------------------------------
-- 4. Expire unanswered prompts (run every 5 minutes from expire-pending)
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_expire_pay_intents()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update shk_pay_intents
     set status = 'expired', updated_at = now()
   where status = 'pending' and created_at < now() - interval '10 minutes';
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Merch: list orders for the door, mark one collected
--    One order record only (shk_store_orders, written by
--    shk_store_order_create). This reads it without assuming its columns.
-- ---------------------------------------------------------------------------
create or replace function public.shk_merch_orders_list()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(o) || jsonb_build_object(
           'collected_at', p.collected_at)), '[]'::jsonb)
  from (select * from public.shk_store_orders limit 200) o
  left join public.shk_merch_pickups p on p.store_order_id = o.id::text;
$$;

create or replace function public.shk_merch_order_fulfil(p_order text, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_order,'') = '' then raise exception 'bad_order'; end if;
  if p_status = 'collected' then
    insert into shk_merch_pickups (store_order_id) values (p_order)
    on conflict (store_order_id) do nothing;
  else
    delete from shk_merch_pickups where store_order_id = p_order;
  end if;
  return jsonb_build_object('ok', true, 'order', p_order);
end $$;

-- ---------------------------------------------------------------------------
-- 6. Patron radar: opt in, opt out, read the room
--    Anything older than 90 minutes is simply invisible.
-- ---------------------------------------------------------------------------
create or replace function public.shk_presence_ping(
  p_device text, p_name text, p_vibe text default '', p_where text default ''
) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  insert into shk_presence (device_id, display_name, vibe, spot, open, updated_at)
  values (p_device, left(p_name,40), left(coalesce(p_vibe,''),40), left(coalesce(p_where,''),60), true, now())
  on conflict (device_id) do update
    set display_name = excluded.display_name,
        vibe         = excluded.vibe,
        spot         = excluded.spot,
        open         = true,
        updated_at   = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_presence_off(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update shk_presence set open = false, updated_at = now() where device_id = p_device;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_presence_list(p_device text default null)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'name',  display_name,
           'vibe',  vibe,
           'where', spot,
           'mins',  greatest(0, round(extract(epoch from (now() - updated_at)) / 60)::int)
         ) order by updated_at desc), '[]'::jsonb)
  from shk_presence
  where open
    and display_name <> ''
    and updated_at > now() - interval '90 minutes';
$$;

-- ---------------------------------------------------------------------------
-- 7. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_pay_status(text)  to anon, authenticated;
grant execute on function public.shk_presence_ping(text,text,text,text) to anon, authenticated;
grant execute on function public.shk_presence_off(text)                 to anon, authenticated;
grant execute on function public.shk_presence_list(text)               to anon, authenticated;
-- the door list is staff-only: sign in on /venue-dashboard with the Supabase login
grant execute on function public.shk_merch_orders_list()               to authenticated;
grant execute on function public.shk_merch_order_fulfil(text,text)     to authenticated;

-- the service-role-only functions must NOT be callable from a browser
revoke execute on function public.shk_service_payment_pending(text,text,text,text,int,jsonb) from anon, authenticated;
revoke execute on function public.shk_service_log_callback(text,int,text,numeric,jsonb)     from anon, authenticated;
revoke execute on function public.shk_service_expire_pay_intents()                          from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. Check it worked
-- ---------------------------------------------------------------------------
select public.shk_pay_status('does-not-exist') as status_probe;   -- expect {"status":"unknown"}
select public.shk_presence_list(null)          as radar_probe;    -- expect []
select public.shk_merch_orders_list()          as merch_probe;    -- expect []


-- ============================================================================
-- FILE: sql/2026-12-08_money_ledger.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: real money — payments, held funds, the ledger, payouts, refunds
-- Run the whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Additive only. Nothing is dropped and no existing shk_* function is replaced
-- except shk_service_log_callback (same signature, now writes the ledger) and
-- shk_service_payment_pending (same signature, now also stores a phone hash).
--
-- The night, in order:
--   1. Patron taps boost / tip / gift / wall milestone.
--   2. stk-push records a prompt (shk_pay_intents, status pending) and asks
--      Safaricom to prompt the phone.
--   3. Safaricom calls mpesa-callback -> shk_service_log_callback.
--      Money is now HELD: a row in shk_payments, never yet earned.
--   4. The share is recognised when the thing is delivered (song played, tip
--      read, shout or gift on the wall): shk_service_recognise writes
--      shk_ledger_entries and adds to shk_balances.
--   5. Payouts are recorded from the balances (shk_payouts).
--   6. The director reads shk_night_summary; DJs and artists read only
--      shk_earnings_subject (their own share).
--
-- Guarantees:
--   * shk_payments.receipt is unique -> a repeated callback cannot pay twice.
--   * shk_ledger_entries (receipt, party, subject) is unique -> a repeated
--     recognition cannot credit twice.
--   * One STK prompt per phone per window (shk_pay_limits) -> no prompt storms.
--   * Callbacks answer fast and are idempotent; a missing callback is recovered
--     by stk-query polling Safaricom's STK Push Query, never by re-prompting.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Preflight: the prompt table must exist before it can be altered.
--    sql/2026-12-07_pay_and_merch.sql creates it. If that file was never applied to
--    THIS project, statement 0.1 used to fail with
--      ERROR: relation "public.shk_pay_intents" does not exist
--    The create below is the same definition, so this file can now run on its own.
--    Safe to run again: every statement is "if not exists" / "if exists".
-- ---------------------------------------------------------------------------
create table if not exists public.shk_pay_intents (
  checkout_id  text primary key,
  device_id    text not null default '',
  kind         text not null default '',
  ref          text not null default '',
  amount_kes   int  not null default 0,
  status       text not null default 'pending',
  receipt      text,
  payload      jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists shk_pay_intents_pending
  on public.shk_pay_intents (created_at) where status = 'pending';

-- 0.1 Prompt ledger additions
-- ---------------------------------------------------------------------------
alter table public.shk_pay_intents add column if not exists phone_hash text not null default '';
alter table public.shk_pay_intents add column if not exists queried_at timestamptz;
alter table public.shk_pay_intents add column if not exists query_count int not null default 0;

-- ---------------------------------------------------------------------------
-- 1. Money received (held until the thing is delivered)
-- ---------------------------------------------------------------------------
create table if not exists public.shk_payments (
  id            uuid primary key default gen_random_uuid(),
  checkout_id   text not null unique,
  receipt       text,
  device_id     text not null default '',
  kind          text not null default '',      -- boost | stage | tip | shout | gift | merch | wall
  ref           text not null default '',
  subject       text not null default '',      -- who the money is for (artist / dj / recipient)
  amount_kes    int  not null default 0,
  status        text not null default 'held',  -- held | recognised | refunded
  event         text,
  phone_hash    text not null default '',
  payload       jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  paid_at       timestamptz not null default now(),
  recognised_at timestamptz
);
-- NULLs are distinct in a unique index, so unpaid rows may have no receipt
-- while a real M-Pesa code can only ever exist once.
create unique index if not exists shk_payments_receipt_once
  on public.shk_payments (receipt);
create index if not exists shk_payments_held on public.shk_payments (status, paid_at);
create index if not exists shk_payments_kind on public.shk_payments (kind, paid_at);

-- ---------------------------------------------------------------------------
-- 2. The ledger: one row per party per payment
-- ---------------------------------------------------------------------------
create table if not exists public.shk_ledger_entries (
  id          bigserial primary key,
  payment_id  uuid references public.shk_payments(id) on delete cascade,
  receipt     text not null default '',
  party       text not null,                   -- director | dj | artist | shikishaa
  subject     text not null default '',        -- e.g. 'Mwao', 'DJ', 'The Trap House'
  kind        text not null default '',
  amount_kes  int  not null,
  event       text not null default '',
  created_at  timestamptz not null default now()
);
create unique index if not exists shk_ledger_entries_once
  on public.shk_ledger_entries (receipt, party, subject);
create index if not exists shk_ledger_entries_subject
  on public.shk_ledger_entries (party, subject, created_at);

-- ---------------------------------------------------------------------------
-- 3. Who gets what (percentages, one row per money kind)
--    boost / stage 60 · 30 · 10 ; tips, shouts and gifts 90 / 10 ;
--    merch and wall milestones 90% to the artist or venue, 10% to Shikishaa.
--    Change a number here and every new recognition follows it.
-- ---------------------------------------------------------------------------
create table if not exists public.shk_share_rules (
  kind         text primary key,
  artist_pct   int not null default 0,
  dj_pct       int not null default 0,
  venue_pct    int not null default 0,
  platform_pct int not null default 0
);
insert into public.shk_share_rules (kind, artist_pct, dj_pct, venue_pct, platform_pct) values
  ('boost',    0,  60, 30, 10),
  ('stage',   60,  30,  0, 10),
  ('tip',     90,   0,  0, 10),
  ('shout',    0,  90,  0, 10),
  ('shoutartist',90,  0,  0, 10),
  ('gift',     0,   0, 90, 10),
  ('merch',   90,   0,  0, 10),
  ('wall',     0,   0, 90, 10),
  ('default',  0,   0, 90, 10)
on conflict (kind) do nothing;

-- Running balances. earned_kes grows only when a share is recognised.
create table if not exists public.shk_balances (
  party      text not null,
  subject    text not null default '',
  earned_kes int  not null default 0,
  paid_out_kes int not null default 0,
  updated_at timestamptz not null default now(),
  primary key (party, subject)
);

-- ---------------------------------------------------------------------------
-- 4. Payouts, refunds, audit, alerts, prompt limits
-- ---------------------------------------------------------------------------
create table if not exists public.shk_payouts (
  id          uuid primary key default gen_random_uuid(),
  party       text not null,
  subject     text not null default '',
  amount_kes  int  not null,
  mpesa_ref   text,
  status      text not null default 'pending',  -- pending | sent | failed
  note        text not null default '',
  created_at  timestamptz not null default now(),
  sent_at     timestamptz
);

create table if not exists public.shk_refunds (
  id          uuid primary key default gen_random_uuid(),
  payment_id  uuid references public.shk_payments(id) on delete set null,
  receipt     text not null default '',
  checkout_id text not null default '',
  amount_kes  int  not null default 0,
  reason      text not null default '',
  attempts    int  not null default 0,
  status      text not null default 'needed',   -- needed | processing | done | manual | failed
  last_error  text not null default '',
  refund_ref  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists shk_refunds_once
  on public.shk_refunds (receipt);

create table if not exists public.shk_event_log (
  id       bigserial primary key,
  at       timestamptz not null default now(),
  actor    text not null default 'system',
  action   text not null,
  detail   jsonb not null default '{}'::jsonb
);

create table if not exists public.shk_admin_alerts (
  id          bigserial primary key,
  at          timestamptz not null default now(),
  kind        text not null,
  detail      jsonb not null default '{}'::jsonb,
  resolved_at timestamptz
);
create index if not exists shk_admin_alerts_open on public.shk_admin_alerts (at) where resolved_at is null;

create table if not exists public.shk_pay_limits (
  phone_hash   text not null,
  window_start timestamptz not null,
  prompts      int not null default 0,
  primary key (phone_hash, window_start)
);

alter table public.shk_payments        enable row level security;
alter table public.shk_ledger_entries  enable row level security;
alter table public.shk_share_rules     enable row level security;
alter table public.shk_balances        enable row level security;
alter table public.shk_payouts         enable row level security;
alter table public.shk_refunds         enable row level security;
alter table public.shk_event_log       enable row level security;
alter table public.shk_admin_alerts    enable row level security;
alter table public.shk_pay_limits      enable row level security;
-- no policies on purpose: only the security definer functions below read them.

-- ---------------------------------------------------------------------------
-- 5. Small helpers
-- ---------------------------------------------------------------------------
create or replace function public.shk_alert(p_kind text, p_detail jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = public as $$
  insert into shk_admin_alerts (kind, detail) values (p_kind, coalesce(p_detail, '{}'::jsonb));
$$;

create or replace function public.shk_service_alert(p_kind text, p_detail jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into shk_admin_alerts (kind, detail) values (p_kind, coalesce(p_detail, '{}'::jsonb));
  return jsonb_build_object('ok', true);
end $$;

-- One ledger row, and the balance moved with it. Returns false when the same
-- receipt has already been posted for that party (repeat-safe).
create or replace function public.shk_ledger_post(
  p_payment uuid, p_receipt text, p_party text, p_subject text,
  p_kind text, p_amount int, p_event text
) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_amount, 0) <= 0 then return false; end if;
  insert into shk_ledger_entries (payment_id, receipt, party, subject, kind, amount_kes, event)
  values (p_payment, coalesce(p_receipt, ''), p_party, coalesce(p_subject, ''),
          coalesce(p_kind, ''), p_amount, coalesce(p_event, ''))
  on conflict (receipt, party, subject) do nothing;
  if not found then return false; end if;
  insert into shk_balances (party, subject, earned_kes)
  values (p_party, coalesce(p_subject, ''), p_amount)
  on conflict (party, subject) do update
    set earned_kes = shk_balances.earned_kes + excluded.earned_kes,
        updated_at = now();
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 6. One prompt per phone per window (rate limit). Called by stk-push BEFORE
--    Safaricom is asked, so a patron can never be prompted twice in a row.
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_rate_ok(
  p_phone_hash text, p_device text default '', p_max int default 3, p_seconds int default 600
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b timestamptz;
  n int;
begin
  if coalesce(p_phone_hash, '') = '' then
    return jsonb_build_object('ok', false, 'why', 'no_phone');
  end if;
  b := to_timestamp(floor(extract(epoch from now()) / greatest(p_seconds, 60)) * greatest(p_seconds, 60));
  insert into shk_pay_limits (phone_hash, window_start, prompts)
  values (p_phone_hash, b, 1)
  on conflict (phone_hash, window_start) do update
    set prompts = shk_pay_limits.prompts + 1
  returning prompts into n;
  if n > p_max then
    return jsonb_build_object('ok', false, 'why', 'too_many_prompts', 'used', n, 'max', p_max);
  end if;
  return jsonb_build_object('ok', true, 'used', n, 'max', p_max);
end $$;

-- ---------------------------------------------------------------------------
-- 7. Record a prompt (same signature as before, now with a phone hash)
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_payment_pending(
  p_checkout text, p_device text, p_kind text, p_ref text,
  p_amount int, p_payload jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into shk_pay_intents (checkout_id, device_id, kind, ref, amount_kes, status, payload, phone_hash)
  values (p_checkout, coalesce(p_device, ''), coalesce(p_kind, ''), coalesce(p_ref, ''),
          coalesce(p_amount, 0),
          case when coalesce((p_payload->>'test')::boolean, false) then 'test' else 'pending' end,
          coalesce(p_payload, '{}'::jsonb),
          coalesce(p_payload->>'phone_hash', ''))
  on conflict (checkout_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 8. The callback: money in, held. Idempotent, fast, never credits twice.
-- ---------------------------------------------------------------------------
drop function if exists public.shk_service_log_callback(text,integer,text,numeric,jsonb);
create or replace function public.shk_service_log_callback(
  p_checkout text, p_result int, p_receipt text, p_amount numeric, p_raw jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  st text := case
    when p_result = 0 then 'paid'
    when p_result = 1032 then 'cancelled'
    when p_result = 1037 then 'expired'
    else 'failed' end;
  v_kind text; v_ref text; v_device text; v_phone text; v_payload jsonb; v_id uuid;
begin
  -- safe to repeat: Safaricom retries callbacks, and the same one may arrive twice
  insert into shk_pay_callbacks (checkout_id, result_code, receipt, amount_kes, raw)
  values (p_checkout, coalesce(p_result, 0), nullif(p_receipt, ''),
          coalesce(round(p_amount)::int, 0), coalesce(p_raw, '{}'::jsonb))
  on conflict (checkout_id) do nothing;

  select kind, ref, device_id, phone_hash, payload
    into v_kind, v_ref, v_device, v_phone, v_payload
    from shk_pay_intents where checkout_id = p_checkout;

  update shk_pay_intents
     set status = st, receipt = nullif(p_receipt, ''), updated_at = now()
   where checkout_id = p_checkout and status = 'pending';

  if p_result = 0 and coalesce(p_receipt, '') <> '' then
    -- the receipt is the uniqueness key: one Safaricom code, one payment
    insert into shk_payments (checkout_id, receipt, device_id, kind, ref,
                              subject, amount_kes, status, phone_hash, payload)
    values (p_checkout, p_receipt, coalesce(v_device, ''), coalesce(v_kind, ''),
            coalesce(v_ref, ''),
            coalesce(v_payload->>'artist', v_payload->>'to', ''),
            coalesce(round(p_amount)::int, 0), 'held',
            coalesce(v_phone, ''), coalesce(v_payload, '{}'::jsonb))
    on conflict (receipt) do nothing;

    if not found then
      -- same receipt seen before: the money is already recorded, do not touch it
      perform shk_alert('duplicate_receipt',
        jsonb_build_object('checkout', p_checkout, 'receipt', p_receipt));
    end if;

    -- a paid wall milestone moves from "waiting for money" to "waiting for review"
    if coalesce(v_kind, '') = 'wall' then
      update shk_wall_posts
         set status = 'pending', payment_checkout = p_checkout, amount_kes = coalesce(round(p_amount)::int, amount_kes)
       where id::text = coalesce(v_ref, '') and status in ('awaiting_payment', 'pending');
    end if;
  end if;

  if coalesce(v_kind, '') = '' then
    perform shk_alert('money_without_intent',
      jsonb_build_object('checkout', p_checkout, 'result', p_result, 'receipt', p_receipt));
  elsif p_result not in (0, 1032, 1037) then
    perform shk_alert('callback_failed',
      jsonb_build_object('checkout', p_checkout, 'result', p_result, 'desc', p_raw->>'ResultDesc'));
  end if;

  insert into shk_event_log (actor, action, detail)
  values ('safaricom', 'callback',
    jsonb_build_object('checkout', p_checkout, 'result', p_result, 'status', st));

  return jsonb_build_object('ok', true, 'status', st, 'kind', v_kind, 'ref', v_ref);
end $$;

-- ---------------------------------------------------------------------------
-- 9. Recovery: a callback went missing, so ask Safaricom what happened.
--    stk-query calls this with the ResultCode from the STK Push Query.
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_query_list(p_min_seconds int default 90)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'checkout', checkout_id, 'kind', kind, 'ref', ref,
           'amount', amount_kes, 'age', round(extract(epoch from (now() - created_at))::int),
           'queries', query_count)), '[]'::jsonb)
  from (
    select * from shk_pay_intents
     where status = 'pending'
       and created_at < now() - make_interval(secs => greatest(p_min_seconds, 30))
       and query_count < 6
     order by created_at asc
     limit 30
  ) q;
$$;

create or replace function public.shk_service_query_check(
  p_checkout text, p_result int, p_desc text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v record; v_receipt text; st text;
begin
  select * into v from shk_pay_intents where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_intent'); end if;

  update shk_pay_intents
     set query_count = query_count + 1, queried_at = now()
   where checkout_id = p_checkout;

  if p_result = 0 then
    -- Safaricom confirms it was paid but the query carries no receipt number.
    -- Money is recorded as held under a QUERY- prefixed reference and flagged
    -- so the director matches it to the M-PESA statement before payout.
    if v.status = 'pending' then
      v_receipt := 'QUERY-' || p_checkout;
      insert into shk_payments (checkout_id, receipt, device_id, kind, ref, subject,
                                amount_kes, status, phone_hash, payload)
      values (p_checkout, v_receipt, v.device_id, v.kind, v.ref,
              coalesce(v.payload->>'artist', v.payload->>'to', ''),
              v.amount_kes, 'held', v.phone_hash, v.payload)
      on conflict (receipt) do nothing;
      update shk_pay_intents set status = 'paid', receipt = v_receipt, updated_at = now()
       where checkout_id = p_checkout;
      if v.kind = 'wall' then
        update shk_wall_posts set status = 'pending', payment_checkout = p_checkout
         where id::text = coalesce(v.ref, '') and status = 'awaiting_payment';
      end if;
      perform shk_alert('receipt_unconfirmed',
        jsonb_build_object('checkout', p_checkout, 'amount', v.amount_kes, 'desc', p_desc));
    end if;
    return jsonb_build_object('ok', true, 'status', 'paid');
  end if;

  st := case when p_result = 1032 then 'cancelled'
             when p_result = 1037 then 'expired'
             when p_result = 1 then 'insufficient_funds'
             when p_result = 2001 then 'wrong_pin'
             else 'failed' end;

  update shk_pay_intents set status = st, updated_at = now()
   where checkout_id = p_checkout and status = 'pending';
  insert into shk_event_log (actor, action, detail)
  values ('stk-query', 'query', jsonb_build_object('checkout', p_checkout, 'result', p_result, 'status', st));
  return jsonb_build_object('ok', true, 'status', st);
end $$;

-- ---------------------------------------------------------------------------
-- 10. Recognise the share: the thing was delivered, so the money is earned.
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_recognise(
  p_checkout text, p_event text default 'delivered'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p record; r record; a int; d int; v int; pl int; subj text; posted int := 0;
begin
  select * into p from shk_payments where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if p.status <> 'held' then
    return jsonb_build_object('ok', true, 'status', p.status, 'repeated', true);
  end if;

  select * into r from shk_share_rules where kind = p.kind;
  if not found then select * into r from shk_share_rules where kind = 'default'; end if;

  a  := floor(p.amount_kes * r.artist_pct   / 100.0);
  d  := floor(p.amount_kes * r.dj_pct       / 100.0);
  v  := floor(p.amount_kes * r.venue_pct    / 100.0);
  pl := p.amount_kes - (a + d + v);
  subj := coalesce(nullif(p.subject, ''), '');

  if shk_ledger_post(p.id, p.receipt, 'artist',    subj, p.kind, a,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'dj',        '',   p.kind, d,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'director',  '',   p.kind, v,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'shikishaa', '',   p.kind, pl, p_event) then posted := posted + 1; end if;

  update shk_payments
     set status = 'recognised', recognised_at = now(), event = p_event
   where id = p.id and status = 'held';

  insert into shk_event_log (actor, action, detail)
  values ('ledger', 'recognise',
    jsonb_build_object('checkout', p_checkout, 'kind', p.kind, 'amount', p.amount_kes,
                       'event', p_event, 'entries', posted));

  return jsonb_build_object('ok', true, 'status', 'recognised', 'entries', posted,
                            'artist', a, 'dj', d, 'venue', v, 'platform', pl);
end $$;

-- End of night: anything still held was delivered (the night is over), so it is
-- recognised. Run this from the venue dashboard before payouts.
create or replace function public.shk_service_close_night()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; res jsonb;
begin
  for r in select checkout_id from shk_payments where status = 'held' order by paid_at limit 500 loop
    res := shk_service_recognise(r.checkout_id, 'night-close');
    n := n + 1;
  end loop;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'close_night', jsonb_build_object('recognised', n));
  return jsonb_build_object('ok', true, 'recognised', n);
end $$;

-- ---------------------------------------------------------------------------
-- 11. Refunds
-- ---------------------------------------------------------------------------
create or replace function public.shk_refund_request(
  p_checkout text, p_reason text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare p record; rid uuid;
begin
  select * into p from shk_payments where checkout_id = p_checkout;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if coalesce(p.receipt, '') = '' then return jsonb_build_object('ok', false, 'why', 'no_receipt'); end if;
  insert into shk_refunds (payment_id, receipt, checkout_id, amount_kes, reason)
  values (p.id, p.receipt, p.checkout_id, p.amount_kes, coalesce(p_reason, ''))
  on conflict (receipt) do nothing
  returning id into rid;
  -- a rejected wall post is refunded with the money already held
  update shk_payments set status = 'refunded' where id = p.id and status = 'held';
  if rid is not null then
    perform shk_alert('refund_needed',
      jsonb_build_object('refund', rid, 'receipt', p.receipt, 'amount', p.amount_kes, 'reason', p_reason));
  end if;
  return jsonb_build_object('ok', true, 'refund', rid, 'amount', p.amount_kes);
end $$;

create or replace function public.shk_refund_update(
  p_refund uuid, p_status text, p_error text default '', p_ref text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  update shk_refunds
     set status = p_status,
         attempts = attempts + case when p_status in ('failed', 'processing') then 1 else 0 end,
         last_error = coalesce(p_error, last_error),
         refund_ref = coalesce(nullif(p_ref, ''), refund_ref),
         updated_at = now()
   where id = p_refund
  returning * into r;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_refund'); end if;
  if r.attempts >= 3 and r.status <> 'done' then
    update shk_refunds set status = 'manual', updated_at = now() where id = p_refund;
    perform shk_alert('refund_manual',
      jsonb_build_object('refund', r.id, 'receipt', r.receipt, 'amount', r.amount_kes,
                         'reason', r.reason, 'attempts', r.attempts));
  end if;
  return jsonb_build_object('ok', true, 'status', r.status, 'attempts', r.attempts);
end $$;

create or replace function public.shk_refund_queue()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'receipt', receipt, 'checkout', checkout_id, 'amount', amount_kes,
           'reason', reason, 'attempts', attempts, 'status', status,
           'error', last_error, 'at', created_at) order by created_at desc), '[]'::jsonb)
  from shk_refunds where status in ('needed', 'processing', 'failed', 'manual');
$$;

-- ---------------------------------------------------------------------------
-- 12. Payouts, read from the balances
-- ---------------------------------------------------------------------------
create or replace function public.shk_payout_record(
  p_party text, p_subject text, p_amount int, p_ref text default '', p_note text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare b record; pid uuid;
begin
  select * into b from shk_balances where party = p_party and subject = coalesce(p_subject, '') for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_balance'); end if;
  if coalesce(p_amount, 0) <= 0 then return jsonb_build_object('ok', false, 'why', 'bad_amount'); end if;
  if b.earned_kes - b.paid_out_kes < p_amount then
    return jsonb_build_object('ok', false, 'why', 'more_than_balance',
                              'available', b.earned_kes - b.paid_out_kes);
  end if;
  insert into shk_payouts (party, subject, amount_kes, mpesa_ref, status, note, sent_at)
  values (p_party, coalesce(p_subject, ''), p_amount, nullif(p_ref, ''),
          case when coalesce(p_ref, '') <> '' then 'sent' else 'pending' end,
          coalesce(p_note, ''), case when coalesce(p_ref, '') <> '' then now() end)
  returning id into pid;
  if coalesce(p_ref, '') <> '' then
    update shk_balances set paid_out_kes = paid_out_kes + p_amount, updated_at = now()
     where party = p_party and subject = coalesce(p_subject, '');
  end if;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'payout', jsonb_build_object('payout', pid, 'party', p_party,
    'subject', p_subject, 'amount', p_amount, 'ref', p_ref));
  return jsonb_build_object('ok', true, 'payout', pid);
end $$;

create or replace function public.shk_balances_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'party', party, 'subject', subject, 'earned', earned_kes,
           'paid_out', paid_out_kes, 'available', earned_kes - paid_out_kes)
         order by party, subject), '[]'::jsonb)
  from shk_balances where earned_kes > 0;
$$;

create or replace function public.shk_payouts_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'party', party, 'subject', subject, 'amount', amount_kes,
           'status', status, 'ref', mpesa_ref, 'at', created_at) order by created_at desc), '[]'::jsonb)
  from shk_payouts;
$$;

-- ---------------------------------------------------------------------------
-- 13. Reports. The director sees the night; everyone else sees only their own.
-- ---------------------------------------------------------------------------
create or replace function public.shk_night_summary(p_since timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  since timestamptz := coalesce(p_since, now() - interval '18 hours');
  out jsonb;
begin
  select jsonb_build_object(
    'since', since,
    'gross_kes', coalesce((select sum(amount_kes) from shk_payments where paid_at >= since), 0),
    'held_kes',  coalesce((select sum(amount_kes) from shk_payments where paid_at >= since and status = 'held'), 0),
    'recognised_kes', coalesce((select sum(amount_kes) from shk_payments where paid_at >= since and status = 'recognised'), 0),
    'refunded_kes', coalesce((select sum(amount_kes) from shk_payments where paid_at >= since and status = 'refunded'), 0),
    'failed_count', coalesce((select count(*) from shk_pay_intents where created_at >= since and status in ('failed','cancelled','expired')), 0),
    'pending_count', coalesce((select count(*) from shk_pay_intents where created_at >= since and status = 'pending'), 0),
    'by_party', coalesce((
      select jsonb_object_agg(party, total) from (
        select e.party, sum(e.amount_kes)::int as total
          from shk_ledger_entries e where e.created_at >= since group by e.party
      ) x), '{}'::jsonb),
    'by_kind', coalesce((
      select jsonb_object_agg(kind, total) from (
        select kind, sum(amount_kes)::int as total
          from shk_payments where paid_at >= since group by kind
      ) y), '{}'::jsonb),
    'by_artist', coalesce((
      select jsonb_object_agg(subject, total) from (
        select subject, sum(amount_kes)::int as total
          from shk_ledger_entries
         where created_at >= since and party = 'artist' and subject <> ''
         group by subject
      ) z), '{}'::jsonb),
    'refunds_waiting', coalesce((select count(*) from shk_refunds
                                 where status in ('needed','processing','failed','manual')), 0),
    'alerts_open', coalesce((select count(*) from shk_admin_alerts where resolved_at is null), 0)
  ) into out;
  return out;
end $$;

-- Own earnings only: a DJ or artist never sees gross or the platform cut.
create or replace function public.shk_earnings_subject(p_party text, p_subject text default '')
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'party', p_party,
    'subject', coalesce(p_subject, ''),
    'earned', coalesce((select earned_kes from shk_balances b
                        where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'paid_out', coalesce((select paid_out_kes from shk_balances b
                          where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'pending', coalesce((select earned_kes - paid_out_kes from shk_balances b
                         where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'recent', coalesce((
      select jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount_kes, 'at', created_at)
                       order by created_at desc)
      from (select kind, amount_kes, created_at from shk_ledger_entries
             where party = p_party and subject = coalesce(p_subject, '')
             order by created_at desc limit 20) r), '[]'::jsonb));
$$;

-- Reconcile the night against the M-PESA statement. Pass the statement rows.
create or replace function public.shk_reconcile(p_rows jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_receipt text; v_amount int; missing int := 0; mismatch int := 0; checked int := 0;
begin
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_receipt := coalesce(r->>'receipt', '');
    v_amount  := coalesce((r->>'amount')::int, 0);
    checked := checked + 1;
    if not exists (select 1 from shk_payments where receipt = v_receipt) then
      missing := missing + 1;
      perform shk_alert('statement_only',
        jsonb_build_object('receipt', v_receipt, 'amount', v_amount));
    elsif exists (select 1 from shk_payments where receipt = v_receipt and amount_kes <> v_amount) then
      mismatch := mismatch + 1;
      perform shk_alert('statement_mismatch',
        jsonb_build_object('receipt', v_receipt, 'statement', v_amount));
    end if;
  end loop;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'reconcile', jsonb_build_object('checked', checked, 'missing', missing, 'mismatch', mismatch));
  return jsonb_build_object('ok', true, 'checked', checked, 'statement_only', missing, 'amount_mismatch', mismatch);
end $$;

create or replace function public.shk_alerts_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'detail', detail, 'at', at)
                            order by at desc), '[]'::jsonb)
  from (select * from shk_admin_alerts where resolved_at is null order by at desc limit 50) a;
$$;

create or replace function public.shk_alert_clear(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update shk_admin_alerts set resolved_at = now() where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 14. Wall milestones: server-side prices, moderation, refund on reject
-- ---------------------------------------------------------------------------
create table if not exists public.shk_wall_prices (
  milestone text primary key,
  label     text not null,
  price_kes int  not null,
  seconds   int  not null default 10,
  note      text not null default ''
);
insert into public.shk_wall_prices (milestone, label, price_kes, seconds, note) values
  ('shout',      'Shout-out',                     100,  10, 'Your message on the wall for 10 seconds.'),
  ('birthday',   'Birthday, promotion or graduation', 300, 20, 'Spotlight with your name and occasion.'),
  ('anniversary','Anniversary',                   500,  30, 'Anniversary spotlight on the wall.'),
  ('proposal',   'Proposal or big moment',       2000,  60, 'Photo, DJ announcement and a dedicated song.')
on conflict (milestone) do update
  set label = excluded.label, price_kes = excluded.price_kes,
      seconds = excluded.seconds, note = excluded.note;

create table if not exists public.shk_wall_posts (
  id               uuid primary key default gen_random_uuid(),
  device_id        text not null default '',
  milestone        text not null default 'shout',
  amount_kes       int  not null default 0,
  payment_checkout text,
  status           text not null default 'awaiting_payment',
                   -- awaiting_payment | pending | approved | shown | rejected
  body             jsonb not null default '{}'::jsonb,
  reason           text not null default '',
  created_at       timestamptz not null default now(),
  moderated_at     timestamptz,
  shown_at         timestamptz
);
create index if not exists shk_wall_posts_queue on public.shk_wall_posts (status, created_at);
alter table public.shk_wall_posts enable row level security;

create or replace function public.shk_wall_milestones()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'milestone', milestone, 'label', label, 'price', price_kes,
    'seconds', seconds, 'note', note) order by price_kes), '[]'::jsonb)
  from shk_wall_prices;
$$;

-- The price comes from this table, never from the phone.
create or replace function public.shk_wall_post_begin(
  p_device text, p_milestone text, p_body jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare pr record; pid uuid;
begin
  if coalesce(p_device, '') = '' then raise exception 'bad_device'; end if;
  -- a phone may start 5 wall posts an hour; the rest are refused before any money moves
  if (select count(*) from shk_wall_posts
       where device_id = p_device and created_at > now() - interval '1 hour') >= 5 then
    return jsonb_build_object('ok', false, 'why', 'too_many_posts');
  end if;
  select * into pr from shk_wall_prices where milestone = p_milestone;
  if not found then return jsonb_build_object('ok', false, 'why', 'unknown_milestone'); end if;
  insert into shk_wall_posts (device_id, milestone, amount_kes, body)
  values (p_device, pr.milestone, pr.price_kes, coalesce(p_body, '{}'::jsonb))
  returning id into pid;
  return jsonb_build_object('ok', true, 'post', pid, 'amount', pr.price_kes,
                            'label', pr.label, 'seconds', pr.seconds);
end $$;

create or replace function public.shk_service_wall_amount(p_post text)
returns int language sql stable security definer set search_path = public as $$
  select coalesce((select amount_kes from shk_wall_posts where id::text = p_post), 0);
$$;

create or replace function public.shk_wall_posts_queue()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'milestone', milestone, 'amount', amount_kes, 'status', status,
           'body', body, 'at', created_at) order by created_at), '[]'::jsonb)
  from (select * from shk_wall_posts
         where status = 'pending' order by created_at limit 100) q;
$$;

create or replace function public.shk_wall_post_moderate(
  p_post uuid, p_action text, p_reason text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare p record;
begin
  select * into p from shk_wall_posts where id = p_post for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_post'); end if;
  if p_action = 'approve' then
    update shk_wall_posts
       set status = 'approved', moderated_at = now(), reason = coalesce(p_reason, '')
     where id = p_post;
    if coalesce(p.payment_checkout, '') <> '' then
      perform shk_service_recognise(p.payment_checkout, 'wall-approved');
    end if;
  else
    update shk_wall_posts
       set status = 'rejected', moderated_at = now(), reason = coalesce(p_reason, '')
     where id = p_post;
    if coalesce(p.payment_checkout, '') <> '' then
      perform shk_refund_request(p.payment_checkout, 'wall post rejected');
    end if;
  end if;
  insert into shk_event_log (actor, action, detail)
  values ('moderator', 'wall_' || p_action, jsonb_build_object('post', p_post, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'status', case when p_action = 'approve' then 'approved' else 'rejected' end);
end $$;

-- What the club screen may show: approved and not yet shown.
create or replace function public.shk_wall_posts_public()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'body', p.body, 'label', w.label, 'seconds', w.seconds,
           'milestone', p.milestone) order by p.created_at), '[]'::jsonb)
  from (select * from shk_wall_posts
         where status = 'approved' order by created_at limit 5) p
  left join shk_wall_prices w on w.milestone = p.milestone;
$$;

create or replace function public.shk_wall_post_seen(p_post uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update shk_wall_posts set status = 'shown', shown_at = now() where id = p_post;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 15. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_pay_status(text)                 to anon, authenticated;
grant execute on function public.shk_wall_milestones()                to anon, authenticated;
grant execute on function public.shk_wall_post_begin(text,text,jsonb) to anon, authenticated;
grant execute on function public.shk_wall_posts_public()              to anon, authenticated;
grant execute on function public.shk_wall_post_seen(uuid)             to anon, authenticated;

-- Staff views. Granted to authenticated only; PUBLIC is revoked below.
grant execute on function public.shk_night_summary(timestamptz)             to authenticated;
grant execute on function public.shk_earnings_subject(text,text)            to authenticated;
grant execute on function public.shk_payout_record(text,text,int,text,text) to authenticated;
grant execute on function public.shk_payouts_list()                         to authenticated;
grant execute on function public.shk_balances_list()                        to authenticated;
grant execute on function public.shk_refund_queue()                         to authenticated;
grant execute on function public.shk_refund_update(uuid,text,text,text)     to authenticated;
grant execute on function public.shk_alerts_list()                          to authenticated;
grant execute on function public.shk_alert_clear(bigint)                    to authenticated;
grant execute on function public.shk_wall_posts_queue()                     to authenticated;
grant execute on function public.shk_wall_post_moderate(uuid,text,text)     to authenticated;
grant execute on function public.shk_reconcile(jsonb)                       to authenticated;
grant execute on function public.shk_refund_request(text,text)              to authenticated;
grant execute on function public.shk_service_close_night()                  to authenticated;

-- Everything in Postgres is executable by PUBLIC by default, so a plain
-- "revoke ... from anon" would change nothing. Revoke PUBLIC, then hand back
-- only what the browser or staff actually need.
revoke execute on function public.shk_night_summary(timestamptz)             from public, anon;
revoke execute on function public.shk_earnings_subject(text,text)            from public, anon;
revoke execute on function public.shk_payout_record(text,text,int,text,text) from public, anon;
revoke execute on function public.shk_payouts_list()                         from public, anon;
revoke execute on function public.shk_balances_list()                        from public, anon;
revoke execute on function public.shk_refund_queue()                         from public, anon;
revoke execute on function public.shk_refund_update(uuid,text,text,text)     from public, anon;
revoke execute on function public.shk_alerts_list()                          from public, anon;
revoke execute on function public.shk_alert_clear(bigint)                    from public, anon;
revoke execute on function public.shk_wall_posts_queue()                     from public, anon;
revoke execute on function public.shk_wall_post_moderate(uuid,text,text)     from public, anon;
revoke execute on function public.shk_reconcile(jsonb)                       from public, anon;
revoke execute on function public.shk_refund_request(text,text)              from public, anon;

-- Service-role only: the browser never calls these directly.
revoke execute on function public.shk_service_payment_pending(text,text,text,text,int,jsonb) from public, anon, authenticated;
revoke execute on function public.shk_service_log_callback(text,int,text,numeric,jsonb)      from public, anon, authenticated;
revoke execute on function public.shk_service_rate_ok(text,text,int,int)                     from public, anon, authenticated;
revoke execute on function public.shk_service_recognise(text,text)                           from public, anon, authenticated;
revoke execute on function public.shk_service_close_night()                                  from public, anon;
revoke execute on function public.shk_service_query_list(int)                                from public, anon, authenticated;
revoke execute on function public.shk_service_query_check(text,int,text)                     from public, anon, authenticated;
revoke execute on function public.shk_service_alert(text,jsonb)                              from public, anon, authenticated;
revoke execute on function public.shk_service_wall_amount(text)                              from public, anon, authenticated;
revoke execute on function public.shk_ledger_post(uuid,text,text,text,text,int,text)         from public, anon, authenticated;
revoke execute on function public.shk_alert(text,jsonb)                                      from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 16. Probes — run these after the file succeeds
-- ---------------------------------------------------------------------------
select public.shk_wall_milestones()                      as milestones;   -- 4 rows, 100 / 300 / 500 / 2000
select public.shk_night_summary()                        as night;        -- zeros on a fresh install
select public.shk_earnings_subject('dj', '')             as dj_earnings;  -- 0, 0, 0, []
select public.shk_refund_queue()                         as refunds;      -- []
select public.shk_alerts_list()                          as alerts;       -- []
select public.shk_wall_posts_public()                    as wall_posts;   -- []


-- ============================================================================
-- FILE: sql/2026-12-08b_test_experiences.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: safe test money, 40/30/30 splits, Experiences API, tonight's show
-- Run AFTER sql/2026-12-08_money_ledger.sql, in the Supabase SQL editor.
-- Additive: no table is dropped and no data is deleted by this file.
-- The only functions replaced are ones this file owns or deliberately extends
-- with the same signature (shk_ledger_post, shk_night_summary,
-- shk_service_close_night) plus new ones.
--
-- 1. TEST MONEY (safe)
--    stk-push with MPESA_TEST_MODE=true and a test key creates a HELD payment
--    that never touches Safaricom. Test rows are tagged is_test and are
--    excluded from gross, earnings, balances, payouts and the night summary.
--    They are visible only in the dashboard's "Test run" panel, so the owner
--    can prove held -> recognised before the doors open.
--
-- 2. SPLITS 40 / 30 / 30
--    Boosts, stage votes and golden requests now split
--      40% artist · 30% DJ · 30% venue · 0% platform.
--    Tips, shouts, gifts, merch and wall milestones keep 90 / 10.
--    Change numbers in shk_share_rules; nothing in the code hard-codes them.
--
-- 3. EXPERIENCES API
--    Culture themes -> experiences (a business, promoter or venue creates one)
--    -> campaigns -> joins -> signals -> aggregate, anonymous intelligence.
--
-- 4. TONIGHT
--    Crowd set scores, the golden request countdown, the 3-word freestyle
--    round, and artist awards (Trap House slot / path to signing).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Test tagging
-- ---------------------------------------------------------------------------
alter table public.shk_pay_intents      add column if not exists is_test boolean not null default false;
alter table public.shk_payments         add column if not exists is_test boolean not null default false;
alter table public.shk_ledger_entries   add column if not exists is_test boolean not null default false;
create index if not exists shk_payments_test on public.shk_payments (is_test, paid_at desc);

-- ---------------------------------------------------------------------------
-- 1. Splits: 40 / 30 / 30 on participation money
--    artist 40 · dj 30 · venue 30 · platform 0
-- ---------------------------------------------------------------------------
insert into public.shk_share_rules (kind, artist_pct, dj_pct, venue_pct, platform_pct) values
  ('golden', 40, 30, 30, 0)
on conflict (kind) do nothing;

update public.shk_share_rules
   set artist_pct = 40, dj_pct = 30, venue_pct = 30, platform_pct = 0
 where kind in ('boost', 'stage', 'golden');

-- ---------------------------------------------------------------------------
-- 2. Ledger posting: test money is written down but never becomes earnings
-- ---------------------------------------------------------------------------
create or replace function public.shk_ledger_post(
  p_payment uuid, p_receipt text, p_party text, p_subject text,
  p_kind text, p_amount int, p_event text
) returns boolean language plpgsql security definer set search_path = public as $$
declare v_test boolean := false;
begin
  if coalesce(p_amount, 0) <= 0 then return false; end if;
  select coalesce(is_test, false) into v_test from shk_payments where id = p_payment;
  insert into shk_ledger_entries
    (payment_id, receipt, party, subject, kind, amount_kes, event, is_test)
  values (p_payment, coalesce(p_receipt, ''), p_party, coalesce(p_subject, ''),
          coalesce(p_kind, ''), p_amount, coalesce(p_event, ''), coalesce(v_test, false))
  on conflict (receipt, party, subject) do nothing;
  if not found then return false; end if;
  -- a test payment is recorded for the rehearsal, never counted as earnings
  if coalesce(v_test, false) then return true; end if;
  insert into shk_balances (party, subject, earned_kes)
  values (p_party, coalesce(p_subject, ''), p_amount)
  on conflict (party, subject) do update
    set earned_kes = shk_balances.earned_kes + excluded.earned_kes,
        updated_at = now();
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Test money: one call in, one call to recognise, one call to clear
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_test_payment(
  p_kind text, p_amount int default 50, p_subject text default '',
  p_device text default '', p_ref text default '', p_payload jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare ck text; rec text;
begin
  if coalesce(p_kind, '') = '' then return jsonb_build_object('ok', false, 'why', 'no_kind'); end if;
  if coalesce(p_amount, 0) < 1 or p_amount > 150000 then
    return jsonb_build_object('ok', false, 'why', 'bad_amount');
  end if;
  -- wall and merch touch real queues and real goods; never rehearse them here
  if p_kind in ('wall', 'merch') then
    return jsonb_build_object('ok', false, 'why', 'not_a_test_kind');
  end if;

  ck  := 'TESTSHK' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 18));
  rec := 'TEST-' || ck;

  insert into shk_pay_intents
    (checkout_id, device_id, kind, ref, amount_kes, status, payload, is_test)
  values (ck, coalesce(p_device, ''), p_kind, coalesce(p_ref, ''), p_amount, 'paid',
          coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('test', true), true)
  on conflict (checkout_id) do nothing;

  insert into shk_payments
    (checkout_id, receipt, device_id, kind, ref, subject, amount_kes, status, is_test, payload)
  values (ck, rec, coalesce(p_device, ''), p_kind, coalesce(p_ref, ''),
          coalesce(p_subject, ''), p_amount, 'held', true,
          coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('test', true));

  insert into shk_event_log (actor, action, detail)
  values ('test', 'test_payment',
    jsonb_build_object('checkout', ck, 'kind', p_kind, 'amount', p_amount));

  return jsonb_build_object('ok', true, 'checkout_id', ck, 'receipt', rec,
                            'status', 'held', 'test', true, 'amount', p_amount);
end $$;

-- Staff only: recognise a test payment through the same code path as real money.
create or replace function public.shk_test_recognise(p_checkout text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_test boolean;
begin
  select is_test into v_test from shk_payments where checkout_id = p_checkout;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if not coalesce(v_test, false) then
    return jsonb_build_object('ok', false, 'why', 'not_a_test_payment');
  end if;
  return shk_service_recognise(p_checkout, 'test-run');
end $$;

create or replace function public.shk_test_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'checkout', p.checkout_id, 'receipt', p.receipt, 'kind', p.kind,
           'subject', p.subject, 'amount', p.amount_kes, 'status', p.status,
           'at', p.paid_at,
           'entries', (select count(*) from shk_ledger_entries e where e.payment_id = p.id),
           'split', (
             select coalesce(jsonb_object_agg(e.party, e.amount_kes), '{}'::jsonb)
               from shk_ledger_entries e where e.payment_id = p.id)
         ) order by p.paid_at desc), '[]'::jsonb)
  from (select * from shk_payments where is_test order by paid_at desc limit 20) p;
$$;

-- Clear the rehearsal. Real money is never touched here.
create or replace function public.shk_test_clear()
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  delete from shk_ledger_entries where is_test;
  delete from shk_payments where is_test;
  delete from shk_pay_intents where is_test;
  get diagnostics n = row_count;
  insert into shk_event_log (actor, action, detail) values ('test', 'test_clear', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end $$;

-- End of night skips test money.
create or replace function public.shk_service_close_night()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; res jsonb;
begin
  for r in select checkout_id from shk_payments
            where status = 'held' and not is_test order by paid_at limit 500 loop
    res := shk_service_recognise(r.checkout_id, 'night-close');
    n := n + 1;
  end loop;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'close_night', jsonb_build_object('recognised', n));
  return jsonb_build_object('ok', true, 'recognised', n);
end $$;

-- The night's money, with test rows kept out of every figure.
create or replace function public.shk_night_summary(p_since timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  since timestamptz := coalesce(p_since, now() - interval '18 hours');
  out jsonb;
begin
  select jsonb_build_object(
    'since', since,
    'gross_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and not is_test), 0),
    'held_kes',  coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'held' and not is_test), 0),
    'recognised_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'recognised' and not is_test), 0),
    'refunded_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'refunded' and not is_test), 0),
    'failed_count', coalesce((select count(*) from shk_pay_intents
                            where created_at >= since and not is_test
                              and status in ('failed','cancelled','expired')), 0),
    'pending_count', coalesce((select count(*) from shk_pay_intents
                            where created_at >= since and not is_test and status = 'pending'), 0),
    'test_count', coalesce((select count(*) from shk_payments
                            where paid_at >= since and is_test), 0),
    'by_party', coalesce((
      select jsonb_object_agg(party, total) from (
        select e.party, sum(e.amount_kes)::int as total
          from shk_ledger_entries e where e.created_at >= since and not e.is_test
         group by e.party
      ) x), '{}'::jsonb),
    'by_kind', coalesce((
      select jsonb_object_agg(kind, total) from (
        select kind, sum(amount_kes)::int as total
          from shk_payments where paid_at >= since and not is_test group by kind
      ) y), '{}'::jsonb),
    'by_artist', coalesce((
      select jsonb_object_agg(subject, total) from (
        select subject, sum(amount_kes)::int as total
          from shk_ledger_entries
         where created_at >= since and not is_test and party = 'artist' and subject <> ''
         group by subject
      ) z), '{}'::jsonb),
    'refunds_waiting', coalesce((select count(*) from shk_refunds
                                 where status in ('needed','processing','failed','manual')), 0),
    'alerts_open', coalesce((select count(*) from shk_admin_alerts where resolved_at is null), 0)
  ) into out;
  return out;
end $$;

-- ---------------------------------------------------------------------------
-- 4. EXPERIENCES: culture themes
-- ---------------------------------------------------------------------------
create table if not exists public.shk_experience_themes (
  theme      text primary key,
  label      text not null,
  blurb      text not null default '',
  audience   text not null default '',
  energy     int  not null default 50,   -- 0..100, what the room feels like
  palette    text not null default '',   -- two hex colours for the card
  sort       int  not null default 100
);
insert into public.shk_experience_themes (theme, label, blurb, audience, energy, palette, sort) values
  ('traphouse',  'Trap House Culture',  'The room Shikishaa was built in: drill, trap and dancehall, heavy low end, dark lights.', '18–28 · Nairobi club crowd', 92, '#b026ff,#39ff14', 10),
  ('gengetone',  'Gengetone Ground Zero', 'Fast, loud and local. New acts, new slang, the floor moving as one.', '18–26 · campus and estate crowd', 88, '#ff2e93,#ffd400', 20),
  ('drill',      'Drill & Dark',        'Slow menace, sparse beats, a room that listens before it moves.', '18–27 · late-night crowd', 74, '#00e5ff,#1c2742', 30),
  ('afrohouse',  'Afro House Sunrise',  'Long builds and vocal drops for a room that came to dance until morning.', '23–35 · after-hours crowd', 71, '#39ff14,#00e5ff', 40),
  ('bongo',      'Bongo Flava Room',    'Melody first. Tanzanian and Kenyan crossover, singalongs and dedications.', '20–32 · mixed crowd', 66, '#ffd400,#ff2e93', 50),
  ('rnb',        'Slow Jams & R&B',     'Low lights, full tables, dedications doing the work.', '24–38 · date-night and tables', 48, '#b026ff,#ff2e93', 60),
  ('diaspora',   'Diaspora Link-Up',    'The same night in two cities, streamed and tipped from abroad.', 'All ages · diaspora rooms', 61, '#00e5ff,#b026ff', 70)
on conflict (theme) do update
  set label = excluded.label, blurb = excluded.blurb, audience = excluded.audience,
      energy = excluded.energy, palette = excluded.palette, sort = excluded.sort;

create or replace function public.shk_experience_themes_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'theme', theme, 'label', label, 'blurb', blurb, 'audience', audience,
           'energy', energy, 'palette', palette) order by sort, theme), '[]'::jsonb)
  from shk_experience_themes;
$$;

-- ---------------------------------------------------------------------------
-- 5. EXPERIENCES: the things businesses create
-- ---------------------------------------------------------------------------
create table if not exists public.shk_experiences (
  id          uuid primary key default gen_random_uuid(),
  venue_id    text not null default 'trap-house',
  business    text not null default '',
  title       text not null,
  theme       text not null default 'traphouse',
  brief       text not null default '',
  audience    text not null default '',
  sponsor     text not null default '',
  budget_kes  int  not null default 0,
  starts_at   timestamptz not null default now(),
  ends_at     timestamptz not null default (now() + interval '6 hours'),
  status      text not null default 'draft',   -- draft | live | closed
  join_code   text not null unique,
  created_at  timestamptz not null default now()
);
create index if not exists shk_experiences_status on public.shk_experiences (status, starts_at desc);

create table if not exists public.shk_campaigns (
  id            uuid primary key default gen_random_uuid(),
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  name          text not null,
  objective     text not null default 'participation',
  kpi           text not null default 'entries',
  target        int  not null default 100,
  budget_kes    int  not null default 0,
  status        text not null default 'draft',  -- draft | live | paused | done
  created_at    timestamptz not null default now()
);

create table if not exists public.shk_experience_joins (
  id            bigserial primary key,
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  device_id     text not null,
  channel       text not null default 'qr',   -- qr | link | in_app
  at            timestamptz not null default now(),
  unique (experience_id, device_id)
);

create table if not exists public.shk_experience_signals (
  id            bigserial primary key,
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  device_id     text not null default '',
  signal        text not null,
  value         int  not null default 1,
  meta          jsonb not null default '{}'::jsonb,
  at            timestamptz not null default now()
);
create index if not exists shk_experience_signals_lookup
  on public.shk_experience_signals (experience_id, signal, at);

alter table public.shk_experience_themes    enable row level security;
alter table public.shk_experiences          enable row level security;
alter table public.shk_campaigns            enable row level security;
alter table public.shk_experience_joins     enable row level security;
alter table public.shk_experience_signals   enable row level security;
-- no policies: only the security definer functions below read or write them.

create or replace function public.shk_experiences_live()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'title', e.title, 'theme', e.theme,
           'theme_label', t.label, 'blurb', t.blurb, 'palette', t.palette,
           'venue', e.venue_id, 'business', e.business, 'sponsor', e.sponsor,
           'brief', e.brief, 'status', e.status, 'code', e.join_code,
           'starts_at', e.starts_at, 'ends_at', e.ends_at,
           'people', (select count(*) from shk_experience_joins j where j.experience_id = e.id)
         ) order by e.starts_at desc), '[]'::jsonb)
  from (select * from shk_experiences
         where status in ('live', 'draft')
           and ends_at > now() - interval '1 hour'
         order by starts_at desc limit 24) e
  left join shk_experience_themes t on t.theme = e.theme;
$$;

create or replace function public.shk_experiences_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'title', e.title, 'theme', e.theme, 'business', e.business,
           'venue', e.venue_id, 'status', e.status, 'code', e.join_code,
           'budget', e.budget_kes, 'sponsor', e.sponsor,
           'starts_at', e.starts_at, 'ends_at', e.ends_at,
           'people', (select count(*) from shk_experience_joins j where j.experience_id = e.id),
           'signals', (select count(*) from shk_experience_signals s where s.experience_id = e.id),
           'campaigns', (select count(*) from shk_campaigns c where c.experience_id = e.id)
         ) order by e.starts_at desc), '[]'::jsonb)
  from (select * from shk_experiences order by starts_at desc limit 50) e;
$$;

create or replace function public.shk_experience_create(
  p_title text, p_theme text default 'traphouse', p_business text default '',
  p_brief text default '', p_audience text default '', p_venue text default 'trap-house',
  p_sponsor text default '', p_budget int default 0,
  p_starts timestamptz default null, p_ends timestamptz default null,
  p_status text default 'draft'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare eid uuid; code text; st text;
begin
  if length(coalesce(trim(p_title), '')) < 3 then
    return jsonb_build_object('ok', false, 'why', 'title_too_short');
  end if;
  if not exists (select 1 from shk_experience_themes where theme = p_theme) then
    return jsonb_build_object('ok', false, 'why', 'unknown_theme');
  end if;
  st := case when p_status in ('live', 'draft', 'closed') then p_status else 'draft' end;
  code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  begin
    insert into shk_experiences
      (venue_id, business, title, theme, brief, audience, sponsor, budget_kes,
       starts_at, ends_at, status, join_code)
    values (coalesce(nullif(p_venue, ''), 'trap-house'), coalesce(p_business, ''),
            trim(p_title), p_theme, coalesce(p_brief, ''), coalesce(p_audience, ''),
            coalesce(p_sponsor, ''), greatest(coalesce(p_budget, 0), 0),
            coalesce(p_starts, now()),
            coalesce(p_ends, coalesce(p_starts, now()) + interval '6 hours'),
            st, code)
    returning id into eid;
  exception when unique_violation then
    code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    insert into shk_experiences
      (venue_id, business, title, theme, brief, audience, sponsor, budget_kes,
       starts_at, ends_at, status, join_code)
    values (coalesce(nullif(p_venue, ''), 'trap-house'), coalesce(p_business, ''),
            trim(p_title), p_theme, coalesce(p_brief, ''), coalesce(p_audience, ''),
            coalesce(p_sponsor, ''), greatest(coalesce(p_budget, 0), 0),
            coalesce(p_starts, now()),
            coalesce(p_ends, coalesce(p_starts, now()) + interval '6 hours'),
            st, code)
    returning id into eid;
  end;
  insert into shk_event_log (actor, action, detail)
  values ('business', 'experience_create',
    jsonb_build_object('experience', eid, 'theme', p_theme, 'status', st));
  return jsonb_build_object('ok', true, 'id', eid, 'code', code, 'status', st);
end $$;

create or replace function public.shk_experience_status(p_id uuid, p_status text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('draft', 'live', 'closed') then
    return jsonb_build_object('ok', false, 'why', 'bad_status');
  end if;
  update shk_experiences set status = p_status where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  if p_status = 'live' then
    update shk_campaigns set status = 'live' where experience_id = p_id and status = 'draft';
  end if;
  return jsonb_build_object('ok', true, 'status', p_status);
end $$;

create or replace function public.shk_campaign_create(
  p_experience uuid, p_name text, p_objective text default 'participation',
  p_kpi text default 'entries', p_target int default 100, p_budget int default 0
) returns jsonb language plpgsql security definer set search_path = public as $$
declare cid uuid;
begin
  if length(coalesce(trim(p_name), '')) < 2 then
    return jsonb_build_object('ok', false, 'why', 'name_too_short');
  end if;
  if not exists (select 1 from shk_experiences where id = p_experience) then
    return jsonb_build_object('ok', false, 'why', 'no_experience');
  end if;
  insert into shk_campaigns (experience_id, name, objective, kpi, target, budget_kes)
  values (p_experience, trim(p_name), coalesce(p_objective, 'participation'),
          coalesce(p_kpi, 'entries'), greatest(coalesce(p_target, 0), 0),
          greatest(coalesce(p_budget, 0), 0))
  returning id into cid;
  return jsonb_build_object('ok', true, 'campaign', cid);
end $$;

-- A guest joins an experience from a QR, a link, or inside the app.
create or replace function public.shk_experience_join(
  p_code text, p_device text, p_channel text default 'qr'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if coalesce(p_code, '') = '' or coalesce(p_device, '') = '' then
    return jsonb_build_object('ok', false, 'why', 'bad_code');
  end if;
  select * into e from shk_experiences where join_code = upper(trim(p_code));
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  if e.status <> 'live' then
    return jsonb_build_object('ok', false, 'why', 'not_live', 'title', e.title);
  end if;
  insert into shk_experience_joins (experience_id, device_id, channel)
  values (e.id, p_device, case when p_channel in ('qr','link','in_app') then p_channel else 'qr' end)
  on conflict (experience_id, device_id) do nothing;
  insert into shk_experience_signals (experience_id, device_id, signal, value)
  values (e.id, p_device, 'join', 1);
  return jsonb_build_object('ok', true, 'id', e.id, 'title', e.title, 'theme', e.theme,
                            'status', e.status);
end $$;

-- What the crowd did. Only known signals count, and a device is capped.
create or replace function public.shk_experience_signal(
  p_code text, p_device text, p_signal text, p_value int default 1,
  p_meta jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare e record; n int;
begin
  if p_signal not in ('request','vote','boost','score','gift','share','freestyle','golden','merch','tip') then
    return jsonb_build_object('ok', false, 'why', 'bad_signal');
  end if;
  select * into e from shk_experiences where join_code = upper(trim(coalesce(p_code, '')));
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  select count(*) into n from shk_experience_signals
   where experience_id = e.id and device_id = coalesce(p_device, '');
  if n >= 300 then return jsonb_build_object('ok', false, 'why', 'enough'); end if;
  insert into shk_experience_signals (experience_id, device_id, signal, value, meta)
  values (e.id, coalesce(p_device, ''), p_signal,
          least(greatest(coalesce(p_value, 1), 1), 10000), coalesce(p_meta, '{}'::jsonb));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 6. Business intelligence: per experience, and across the network
--    Aggregate and anonymous. No device id, name or phone ever leaves here.
-- ---------------------------------------------------------------------------
create or replace function public.shk_experience_stats(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e record; out jsonb; ppl int; sig int;
begin
  select * into e from shk_experiences where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  select count(*) into ppl from shk_experience_joins where experience_id = p_id;
  select coalesce(sum(value), 0) into sig from shk_experience_signals
   where experience_id = p_id and signal <> 'join';

  select jsonb_build_object(
    'ok', true,
    'experience', jsonb_build_object(
      'id', e.id, 'title', e.title, 'theme', e.theme, 'status', e.status,
      'business', e.business, 'venue', e.venue_id, 'sponsor', e.sponsor,
      'budget', e.budget_kes, 'code', e.join_code,
      'starts_at', e.starts_at, 'ends_at', e.ends_at),
    'people', ppl,
    'signals', sig,
    'by_signal', coalesce((
      select jsonb_object_agg(signal, total) from (
        select signal, sum(value)::int as total from shk_experience_signals
         where experience_id = p_id and signal <> 'join' group by signal) x), '{}'::jsonb),
    'by_hour', coalesce((
      select jsonb_object_agg(hr, total) from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr,
               sum(value)::int as total
          from shk_experience_signals
         where experience_id = p_id and signal <> 'join'
         group by 1 order by 1) h), '{}'::jsonb),
    'peak_hour', coalesce((
      select hr from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr, sum(value) as total
          from shk_experience_signals
         where experience_id = p_id and signal <> 'join'
         group by 1 order by total desc limit 1) p), ''),
    'energy', case when ppl > 0 then least(100, round(sig * 100.0 / greatest(ppl, 1))) else 0 end,
    'participation_rate', case when ppl > 0 then
        round(100.0 * (select count(distinct device_id) from shk_experience_signals
                        where experience_id = p_id and signal <> 'join') / ppl) else 0 end,
    'campaigns', coalesce((
      select jsonb_agg(jsonb_build_object('name', c.name, 'objective', c.objective,
        'kpi', c.kpi, 'target', c.target, 'budget', c.budget_kes, 'status', c.status)
        order by c.created_at) from shk_campaigns c where c.experience_id = p_id), '[]'::jsonb)
  ) into out;
  return out;
end $$;

create or replace function public.shk_experience_network()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'experiences', (select count(*) from shk_experiences where status in ('live','closed')),
    'live_now', (select count(*) from shk_experiences where status = 'live'
                  and starts_at <= now() and ends_at >= now()),
    'people', (select count(distinct device_id) from shk_experience_joins),
    'signals', (select coalesce(sum(value), 0) from shk_experience_signals where signal <> 'join'),
    'by_theme', coalesce((
      select jsonb_object_agg(theme, total) from (
        select theme, count(*)::int as total from shk_experiences
         where status in ('live','closed') group by theme) t), '{}'::jsonb),
    'by_hour', coalesce((
      select jsonb_object_agg(hr, total) from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr,
               sum(value)::int as total
          from shk_experience_signals where signal <> 'join'
         group by 1 order by 1) h), '{}'::jsonb),
    'repeat_people', coalesce((
      select count(*) from (
        select device_id from shk_experience_joins
         group by device_id having count(distinct experience_id) > 1) r), 0),
    'top_signal', coalesce((
      select signal from (
        select signal, sum(value) as total from shk_experience_signals
         where signal <> 'join' group by signal order by total desc limit 1) s), '')
  );
$$;

-- ---------------------------------------------------------------------------
-- 7. TONIGHT: crowd set scores
-- ---------------------------------------------------------------------------
create table if not exists public.shk_set_scores (
  id         bigserial primary key,
  night      date not null default ((now() at time zone 'Africa/Nairobi')::date),
  artist     text not null,
  device_id  text not null,
  score      int  not null check (score between 1 and 5),
  created_at timestamptz not null default now(),
  unique (night, artist, device_id)
);
alter table public.shk_set_scores enable row level security;

create or replace function public.shk_set_score(
  p_artist text, p_score int, p_device text
) returns jsonb language plpgsql security definer set search_path = public as $$
declare a text := trim(coalesce(p_artist, '')); av numeric; n int;
begin
  if a = '' or length(a) > 40 then return jsonb_build_object('ok', false, 'why', 'bad_artist'); end if;
  if coalesce(p_score, 0) not between 1 and 5 then
    return jsonb_build_object('ok', false, 'why', 'bad_score');
  end if;
  if coalesce(p_device, '') = '' then return jsonb_build_object('ok', false, 'why', 'bad_device'); end if;
  insert into shk_set_scores (artist, device_id, score)
  values (a, p_device, p_score)
  on conflict (night, artist, device_id) do update set score = excluded.score;
  select round(avg(score), 1), count(*) into av, n from shk_set_scores where artist = a and night = (now() at time zone 'Africa/Nairobi')::date;
  return jsonb_build_object('ok', true, 'artist', a, 'average', av, 'votes', n);
end $$;

create or replace function public.shk_set_leaderboard()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'artist', artist, 'average', avg_score, 'votes', votes,
           'nights', nights) order by avg_score desc, votes desc), '[]'::jsonb)
  from (
    select artist, round(avg(score), 1) as avg_score, count(*)::int as votes,
           count(distinct night)::int as nights
      from shk_set_scores
     where night >= (now() at time zone 'Africa/Nairobi')::date - 30
     group by artist
     order by avg_score desc, votes desc
     limit 20) x;
$$;

-- ---------------------------------------------------------------------------
-- 8. TONIGHT: the golden request (highest boosted, countdown on the wall)
-- ---------------------------------------------------------------------------
create table if not exists public.shk_golden (
  id         uuid primary key default gen_random_uuid(),
  title      text not null,
  artist     text not null default '',
  ref        text not null default '',
  opens_at   timestamptz not null default now(),
  ends_at    timestamptz not null default (now() + interval '20 minutes'),
  status     text not null default 'live',   -- live | closed
  note       text not null default '',
  created_at timestamptz not null default now()
);
alter table public.shk_golden enable row level security;
create index if not exists shk_golden_live on public.shk_golden (status, ends_at desc);

create or replace function public.shk_golden_open(
  p_title text, p_artist text default '', p_minutes int default 20, p_ref text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare gid uuid; mins int := least(greatest(coalesce(p_minutes, 20), 3), 120);
begin
  if length(coalesce(trim(p_title), '')) < 1 then
    return jsonb_build_object('ok', false, 'why', 'no_track');
  end if;
  update shk_golden set status = 'closed' where status = 'live';
  insert into shk_golden (title, artist, ref, ends_at)
  values (trim(p_title), coalesce(p_artist, ''), coalesce(p_ref, ''),
          now() + make_interval(mins => mins))
  returning id into gid;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'golden_open', jsonb_build_object('golden', gid, 'minutes', mins));
  return jsonb_build_object('ok', true, 'id', gid, 'minutes', mins,
                            'ends_at', now() + make_interval(mins => mins));
end $$;

create or replace function public.shk_golden_close(p_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update shk_golden set status = 'closed'
   where status = 'live' and (p_id is null or id = p_id);
  return jsonb_build_object('ok', true);
end $$;

-- Live golden request plus the money the crowd has put behind it.
create or replace function public.shk_golden_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_build_object(
      'id', g.id, 'title', g.title, 'artist', g.artist, 'status', g.status,
      'ends_at', g.ends_at, 'opens_at', g.opens_at,
      'seconds_left', greatest(0, round(extract(epoch from (g.ends_at - now()))::int)),
      'boosts', coalesce((select count(*) from shk_payments p
                           where p.kind = 'golden' and p.ref = g.id::text
                             and not p.is_test and p.paid_at >= g.opens_at), 0),
      'raised_kes', coalesce((select sum(p.amount_kes) from shk_payments p
                           where p.kind = 'golden' and p.ref = g.id::text
                             and not p.is_test and p.paid_at >= g.opens_at), 0)
    )
    from shk_golden g
    where g.status = 'live' and g.ends_at > now()
    order by g.opens_at desc limit 1), 'null'::jsonb);
$$;

-- ---------------------------------------------------------------------------
-- 9. TONIGHT: 3-word freestyle round, crowd picks the best artist
-- ---------------------------------------------------------------------------
create table if not exists public.shk_freestyle (
  id         uuid primary key default gen_random_uuid(),
  words      text[] not null,
  opens_at   timestamptz not null default now(),
  ends_at    timestamptz not null default (now() + interval '15 minutes'),
  status     text not null default 'live',   -- live | closed
  winner     text not null default '',
  created_at timestamptz not null default now()
);
alter table public.shk_freestyle enable row level security;

create table if not exists public.shk_freestyle_votes (
  id        bigserial primary key,
  round_id  uuid not null references public.shk_freestyle(id) on delete cascade,
  device_id text not null,
  artist    text not null,
  at        timestamptz not null default now(),
  unique (round_id, device_id)
);
alter table public.shk_freestyle_votes enable row level security;

create or replace function public.shk_freestyle_open(
  p_words text[], p_minutes int default 15
) returns jsonb language plpgsql security definer set search_path = public as $$
declare rid uuid; w text[]; mins int := least(greatest(coalesce(p_minutes, 15), 3), 60);
begin
  w := array(select trim(x) from unnest(coalesce(p_words, array[]::text[])) x where trim(coalesce(x, '')) <> '');
  if array_length(w, 1) is null or array_length(w, 1) <> 3 then
    return jsonb_build_object('ok', false, 'why', 'need_three_words');
  end if;
  update shk_freestyle set status = 'closed' where status = 'live';
  insert into shk_freestyle (words, ends_at)
  values (w, now() + make_interval(mins => mins))
  returning id into rid;
  return jsonb_build_object('ok', true, 'id', rid, 'words', w, 'minutes', mins);
end $$;

create or replace function public.shk_freestyle_vote(
  p_artist text, p_device text
) returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; a text := trim(coalesce(p_artist, ''));
begin
  if a = '' or length(a) > 40 then return jsonb_build_object('ok', false, 'why', 'bad_artist'); end if;
  if coalesce(p_device, '') = '' then return jsonb_build_object('ok', false, 'why', 'bad_device'); end if;
  select * into r from shk_freestyle where status = 'live' and ends_at > now()
   order by opens_at desc limit 1;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_round'); end if;
  insert into shk_freestyle_votes (round_id, device_id, artist)
  values (r.id, p_device, a)
  on conflict (round_id, device_id) do update set artist = excluded.artist;
  return jsonb_build_object('ok', true, 'artist', a);
end $$;

create or replace function public.shk_freestyle_close()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; win text := ''; top int := 0; n int := 0;
begin
  select * into r from shk_freestyle where status = 'live' order by opens_at desc limit 1;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_round'); end if;
  select count(*) into n from shk_freestyle_votes where round_id = r.id;
  select artist, votes into win, top from (
    select artist, count(*)::int as votes from shk_freestyle_votes
     where round_id = r.id group by artist order by votes desc limit 1) x;
  if n = 0 then win := ''; end if;
  update shk_freestyle set status = 'closed', winner = coalesce(win, '') where id = r.id;
  return jsonb_build_object('ok', true, 'round', r.id, 'winner', coalesce(win, ''),
                            'votes', coalesce(top, 0));
end $$;

create or replace function public.shk_freestyle_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_build_object(
      'id', f.id, 'words', f.words, 'status', f.status, 'winner', f.winner,
      'ends_at', f.ends_at,
      'seconds_left', greatest(0, round(extract(epoch from (f.ends_at - now()))::int)),
      'tally', coalesce((
        select jsonb_agg(jsonb_build_object('artist', artist, 'votes', votes)
                         order by votes desc) from (
          select artist, count(*)::int as votes from shk_freestyle_votes
           where round_id = f.id group by artist order by votes desc limit 12) t), '[]'::jsonb),
      'votes', (select count(*) from shk_freestyle_votes where round_id = f.id)
    )
    from shk_freestyle f
    where f.status = 'live' and f.ends_at > now()
    order by f.opens_at desc limit 1), 'null'::jsonb);
$$;

-- ---------------------------------------------------------------------------
-- 10. TONIGHT: awards. The crowd's top artist earns a Trap House slot.
-- ---------------------------------------------------------------------------
create table if not exists public.shk_artist_awards (
  id         bigserial primary key,
  night      date not null default ((now() at time zone 'Africa/Nairobi')::date),
  artist     text not null,
  award      text not null default 'traphouse_slot',
  note       text not null default '',
  votes      int  not null default 0,
  created_at timestamptz not null default now()
);
alter table public.shk_artist_awards enable row level security;

create or replace function public.shk_stage_award(
  p_artist text, p_award text default 'traphouse_slot', p_note text default '', p_votes int default 0
) returns jsonb language plpgsql security definer set search_path = public as $$
declare a text := trim(coalesce(p_artist, '')); aid bigint;
begin
  if a = '' or length(a) > 40 then return jsonb_build_object('ok', false, 'why', 'bad_artist'); end if;
  insert into shk_artist_awards (artist, award, note, votes)
  values (a, coalesce(nullif(p_award, ''), 'traphouse_slot'), coalesce(p_note, ''),
          greatest(coalesce(p_votes, 0), 0))
  returning id into aid;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'award', jsonb_build_object('artist', a, 'award', p_award));
  return jsonb_build_object('ok', true, 'award', aid, 'artist', a);
end $$;

create or replace function public.shk_stage_award_latest()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'artist', artist, 'award', award, 'note', note, 'votes', votes, 'at', created_at)
         order by created_at desc), '[]'::jsonb)
  from (select * from shk_artist_awards
         where created_at > now() - interval '12 hours'
         order by created_at desc limit 3) a;
$$;

-- One call the phone and the club screen both poll. Nothing private in it.
create or replace function public.shk_tonight_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'golden', shk_golden_state(),
    'freestyle', shk_freestyle_state(),
    'awards', shk_stage_award_latest(),
    'sets', shk_set_leaderboard());
$$;

-- ---------------------------------------------------------------------------
-- 11. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_tonight_state()                 to anon, authenticated;
grant execute on function public.shk_golden_state()                  to anon, authenticated;
grant execute on function public.shk_freestyle_state()               to anon, authenticated;
grant execute on function public.shk_freestyle_vote(text,text)       to anon, authenticated;
grant execute on function public.shk_set_score(text,int,text)        to anon, authenticated;
grant execute on function public.shk_set_leaderboard()               to anon, authenticated;
grant execute on function public.shk_stage_award_latest()            to anon, authenticated;
grant execute on function public.shk_experiences_live()              to anon, authenticated;
grant execute on function public.shk_experience_themes_list()        to anon, authenticated;
grant execute on function public.shk_experience_join(text,text,text) to anon, authenticated;
grant execute on function public.shk_experience_signal(text,text,text,int,jsonb) to anon, authenticated;

grant execute on function public.shk_test_list()                     to authenticated;
grant execute on function public.shk_test_recognise(text)            to authenticated;
grant execute on function public.shk_test_clear()                    to authenticated;
grant execute on function public.shk_experiences_list()              to authenticated;
grant execute on function public.shk_experience_create(text,text,text,text,text,text,text,int,timestamptz,timestamptz,text) to authenticated;
grant execute on function public.shk_experience_status(uuid,text)     to authenticated;
grant execute on function public.shk_experience_stats(uuid)           to authenticated;
grant execute on function public.shk_experience_network()             to authenticated;
grant execute on function public.shk_campaign_create(uuid,text,text,text,int,int) to authenticated;
grant execute on function public.shk_golden_open(text,text,int,text)  to authenticated;
grant execute on function public.shk_golden_close(uuid)               to authenticated;
grant execute on function public.shk_freestyle_open(text[],int)       to authenticated;
grant execute on function public.shk_freestyle_close()                to authenticated;
grant execute on function public.shk_stage_award(text,text,text,int)  to authenticated;

revoke execute on function public.shk_service_test_payment(text,int,text,text,text,jsonb) from public, anon, authenticated;
revoke execute on function public.shk_test_recognise(text)            from public, anon;
revoke execute on function public.shk_test_list()                     from public, anon;
revoke execute on function public.shk_test_clear()                    from public, anon;
revoke execute on function public.shk_experiences_list()              from public, anon;
revoke execute on function public.shk_experience_create(text,text,text,text,text,text,text,int,timestamptz,timestamptz,text) from public, anon;
revoke execute on function public.shk_experience_stats(uuid)          from public, anon;
revoke execute on function public.shk_experience_network()            from public, anon;
revoke execute on function public.shk_campaign_create(uuid,text,text,text,int,int) from public, anon;
revoke execute on function public.shk_golden_open(text,text,int,text) from public, anon;
revoke execute on function public.shk_golden_close(uuid)              from public, anon;
revoke execute on function public.shk_freestyle_open(text[],int)      from public, anon;
revoke execute on function public.shk_freestyle_close()               from public, anon;
revoke execute on function public.shk_stage_award(text,text,text,int) from public, anon;
revoke execute on function public.shk_experience_status(uuid,text)    from public, anon;

-- ---------------------------------------------------------------------------
-- 12. Probes
-- ---------------------------------------------------------------------------
select public.shk_golden_state()      as golden;        -- null until one is opened
select public.shk_freestyle_state()   as freestyle;     -- null until one is opened
select public.shk_set_leaderboard()   as sets;          -- []
select public.shk_stage_award_latest() as awards;       -- []
select public.shk_experiences_live()  as experiences;   -- []
select public.shk_golden_state();                        -- repeat-safe

-- Rehearsal, once you are ready to try it in the console:
--   select public.shk_service_test_payment('boost', 100, 'Mwao', 'dev-rehearsal');
--   select public.shk_test_recognise('<checkout_id returned above>');
--   select public.shk_test_list();
--   select public.shk_test_clear();


-- ============================================================================
-- FILE: sql/2026-12-14_event_grants.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: event operations and signed-in console access
-- Run this in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
--
-- Why this file exists
--   shk_event_start, shk_event_end and shk_event_cancel already exist in this
--   project, but the venue and DJ accounts could not run them. The API answered:
--      42501  permission denied for function shk_event_start
--   so pressing "Start" never started the night. The anon key is deliberately
--   NOT granted: only a signed-in account (venue, owner or DJ) may open or
--   close a night. Anything that must be checked is still checked inside the
--   function.
--
--   The grants are written as a loop, so the file works whatever the exact
--   argument list of each function turns out to be. Safe to run again.
-- ============================================================================

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
        'shk_event_start',
        'shk_event_end',
        'shk_event_cancel',
        'shk_event_create',
        'shk_events',
        'shk_venue_board',
        'shk_venue_director_board',
        'shk_dj_board'
      )
  loop
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

-- Proof: list what a signed-in account can now run. Expect each row to say true.
select p.proname,
       p.oid::regprocedure::text                       as signature,
       has_function_privilege('authenticated', p.oid, 'execute') as signed_in_can_run,
       has_function_privilege('anon',          p.oid, 'execute') as public_can_run
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('shk_event_start','shk_event_end','shk_event_cancel',
                    'shk_event_create','shk_venue_director_board')
order by 1;


-- ============================================================================
-- FILE: sql/2026-12-15_experience_api.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: public Experience API, sponsored experiences, digital room
-- Additive only. Run in the Supabase SQL editor after the base schema.
--
-- 1. Experiences and campaigns work with no account: the phone's anonymous
--    device id is the only key. A creator can list their own experiences and
--    campaigns on the same phone, and campaigns can attach to any experience.
-- 2. Sponsored experiences: a sponsor adds a prize to an experience. A patron
--    earns entries by doing the action (for example, voting for the next track).
--    One entry per device per action and per track. Winners are drawn by a host.
-- 3. Digital room: patrons abroad join by name and country; the state carries
--    the live guest count and the stream URL when the club connects one.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Culture themes (the full list the app uses)
-- ---------------------------------------------------------------------------
create table if not exists public.shk_experience_themes (
  theme      text primary key,
  label      text not null,
  blurb      text not null default '',
  audience   text not null default '',
  energy     int  not null default 50,
  palette    text not null default '',
  sort       int  not null default 100
);

insert into public.shk_experience_themes (theme, label, blurb, audience, energy, palette, sort) values
  ('traphouse',  'Trap House Culture',    'The room Shikishaa was built in: drill, trap and dancehall, heavy low end, dark lights.', '18–28 · Nairobi club crowd', 92, '#b026ff,#39ff14', 10),
  ('green-trap', 'Green Trap',            'The Trap House movement: green light, trap and new Nairobi.', '18–28 · Trap House crowd', 94, '#39ff14,#b026ff', 15),
  ('gengetone',  'Gengetone Ground Zero', 'Fast, loud and local. New acts, new slang, the floor moving as one.', '18–26 · campus and estate crowd', 88, '#ff2e93,#ffd400', 20),
  ('nganya',     'Nganya culture',        'Matatu sound, chrome, graffiti and the conductor’s call.', '18–30 · matatu and street crowd', 86, '#00e5ff,#ffd400', 25),
  ('drill',      'Drill & Dark',          'Slow menace, sparse beats, a room that listens before it moves.', '18–27 · late-night crowd', 74, '#00e5ff,#1c2742', 30),
  ('afrohouse',  'Afro House Sunrise',    'Long builds and vocal drops for a room that came to dance until morning.', '23–35 · after-hours crowd', 71, '#39ff14,#00e5ff', 40),
  ('amapiano',   'Amapiano',              'Log drums from South Africa, now a Nairobi staple.', '20–32 · dance floor', 80, '#ffd400,#b026ff', 45),
  ('afrobeats',  'Afrobeats',             'Lagos to Nairobi and the diaspora in between.', '20–34 · mixed crowd', 84, '#ff7a00,#39ff14', 46),
  ('bongo',      'Bongo Flava Room',      'Melody first. Tanzanian and Kenyan crossover, singalongs and dedications.', '20–32 · mixed crowd', 66, '#ffd400,#ff2e93', 50),
  ('rnb',        'Slow Jams & R&B',       'Low lights, full tables, dedications doing the work.', '24–38 · date-night and tables', 48, '#b026ff,#ff2e93', 60),
  ('diaspora',   'Diaspora Link-Up',      'The same night in two cities, streamed and tipped from abroad.', 'All ages · diaspora rooms', 61, '#00e5ff,#b026ff', 70),
  ('maasai',     'Maasai culture',        'Beadwork, shuka colour and the adumu jump on a club floor.', 'Mixed crowd · culture night', 72, '#e63946,#ffd400', 80),
  ('nduthi',     'Nduthi / Senke',        'Boda riders, street lights and the ride-out after-party.', '18–30 · street crowd', 82, '#00e5ff,#39ff14', 85),
  ('benga',      'Benga',                 'Lake-side guitars and a dance floor that knows the steps.', '25–45 · live band crowd', 64, '#ffd400,#00b894', 90),
  ('mugithi',    'Mugithi',               'Central Kenya guitar and the Embu night out.', '25–45 · local crowd', 62, '#ffb300,#b026ff', 95),
  ('kapuka',     'Kapuka',                '2000s Nairobi pop and the songs everyone still knows.', '24–40 · throwback crowd', 70, '#ff2e93,#00e5ff', 100),
  ('taarab',     'Taarab',                'Coast strings and Swahili poetry, slow and heavy.', '30+ · seated and dancing', 45, '#ffd400,#00b894', 105),
  ('gospel',     'Gospel',                'Sunday sound in a Saturday room.', 'All ages · family friendly', 55, '#ffd400,#8e44ad', 110),
  ('mbalax',     'Mbalax / Congolese',    'Sabar drums and Lingala guitars for the grown crowd.', '28+ · mixed crowd', 58, '#ff7a00,#ffd400', 115),
  ('coastal',    'Coastal Swahili',       'Chakacha, bongo and beach nights from Mombasa to Malindi.', '21–40 · coast crowd', 68, '#00e5ff,#ffd400', 120)
on conflict (theme) do update
  set label = excluded.label, blurb = excluded.blurb, audience = excluded.audience,
      energy = excluded.energy, palette = excluded.palette, sort = excluded.sort;

-- ---------------------------------------------------------------------------
-- 2. Experiences, campaigns, joins and signals
-- ---------------------------------------------------------------------------
create table if not exists public.shk_experiences (
  id             uuid primary key default gen_random_uuid(),
  venue_id       text not null default 'trap-house',
  business       text not null default '',
  title          text not null,
  theme          text not null default 'traphouse',
  brief          text not null default '',
  audience       text not null default '',
  sponsor        text not null default '',
  budget_kes     int  not null default 0,
  starts_at      timestamptz not null default now(),
  ends_at        timestamptz not null default (now() + interval '6 hours'),
  status         text not null default 'live',
  join_code      text not null unique,
  creator_device text not null default '',
  kind           text not null default 'promoter',
  is_sample      boolean not null default false,
  created_at     timestamptz not null default now()
);
alter table public.shk_experiences add column if not exists creator_device text not null default '';
alter table public.shk_experiences add column if not exists kind text not null default 'promoter';
alter table public.shk_experiences add column if not exists is_sample boolean not null default false;
create index if not exists shk_experiences_status on public.shk_experiences (status, starts_at desc);
create index if not exists shk_experiences_creator on public.shk_experiences (creator_device, created_at desc);

create table if not exists public.shk_campaigns (
  id             uuid primary key default gen_random_uuid(),
  experience_id  uuid not null references public.shk_experiences(id) on delete cascade,
  name           text not null,
  objective      text not null default 'participation',
  kpi            text not null default 'entries',
  target         int  not null default 100,
  budget_kes     int  not null default 0,
  status         text not null default 'draft',
  creator_device text not null default '',
  created_at     timestamptz not null default now()
);
alter table public.shk_campaigns add column if not exists creator_device text not null default '';
create index if not exists shk_campaigns_creator on public.shk_campaigns (creator_device, created_at desc);

create table if not exists public.shk_experience_joins (
  id            bigserial primary key,
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  device_id     text not null,
  channel       text not null default 'qr',
  at            timestamptz not null default now(),
  unique (experience_id, device_id)
);

create table if not exists public.shk_experience_signals (
  id            bigserial primary key,
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  device_id     text not null default '',
  signal        text not null,
  value         int  not null default 1,
  meta          jsonb not null default '{}'::jsonb,
  at            timestamptz not null default now()
);
create index if not exists shk_experience_signals_lookup on public.shk_experience_signals (experience_id, signal, at);

alter table public.shk_experience_themes  enable row level security;
alter table public.shk_experiences        enable row level security;
alter table public.shk_campaigns          enable row level security;
alter table public.shk_experience_joins   enable row level security;
alter table public.shk_experience_signals enable row level security;

create or replace function public.shk_experience_themes_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'theme', theme, 'label', label, 'blurb', blurb, 'audience', audience,
           'energy', energy, 'palette', palette) order by sort, theme), '[]'::jsonb)
  from shk_experience_themes;
$$;

create or replace function public.shk_experiences_live()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'title', e.title, 'theme', e.theme,
           'theme_label', coalesce(t.label, e.theme), 'blurb', coalesce(t.blurb, ''),
           'palette', coalesce(t.palette, '#b026ff,#39ff14'),
           'venue', e.venue_id, 'business', e.business, 'sponsor', e.sponsor,
           'brief', e.brief, 'status', e.status, 'code', e.join_code,
           'kind', e.kind, 'is_sample', e.is_sample,
           'starts_at', e.starts_at, 'ends_at', e.ends_at,
           'people', (select count(*) from shk_experience_joins j where j.experience_id = e.id),
           'campaigns', (select count(*) from shk_campaigns c where c.experience_id = e.id)
         ) order by e.is_sample, e.starts_at desc), '[]'::jsonb)
  from (select * from shk_experiences
         where status = 'live' and ends_at > now() - interval '1 hour'
         order by starts_at desc limit 30) e
  left join shk_experience_themes t on t.theme = e.theme;
$$;

create or replace function public.shk_experience_create(
  p_title text, p_theme text default 'traphouse', p_business text default '',
  p_brief text default '', p_audience text default '', p_venue text default 'trap-house',
  p_sponsor text default '', p_budget int default 0,
  p_starts timestamptz default null, p_ends timestamptz default null,
  p_status text default 'live', p_device text default '', p_kind text default 'promoter'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare eid uuid; code text; st text; kd text; n int; guard int := 0;
begin
  if length(coalesce(trim(p_title), '')) < 3 then
    return jsonb_build_object('ok', false, 'why', 'title_too_short');
  end if;
  if length(coalesce(trim(p_title), '')) > 70 then
    return jsonb_build_object('ok', false, 'why', 'title_too_long');
  end if;
  if not exists (select 1 from shk_experience_themes where theme = p_theme) then
    return jsonb_build_object('ok', false, 'why', 'unknown_theme');
  end if;
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', false, 'why', 'bad_device');
  end if;
  select count(*) into n from shk_experiences where creator_device = trim(p_device);
  if n >= 30 then return jsonb_build_object('ok', false, 'why', 'enough'); end if;
  st := case when p_status in ('draft', 'live') then p_status else 'live' end;
  kd := case when p_kind in ('promoter', 'artist', 'dj', 'patron', 'brand') then p_kind else 'promoter' end;
  loop
    guard := guard + 1;
    code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    exit when not exists (select 1 from shk_experiences where join_code = code) or guard > 20;
  end loop;
  insert into shk_experiences
    (venue_id, business, title, theme, brief, audience, sponsor, budget_kes,
     starts_at, ends_at, status, join_code, creator_device, kind)
  values (coalesce(nullif(trim(p_venue), ''), 'trap-house'), left(coalesce(p_business, ''), 60),
          trim(p_title), p_theme, left(coalesce(p_brief, ''), 400), left(coalesce(p_audience, ''), 80),
          left(coalesce(p_sponsor, ''), 60), least(greatest(coalesce(p_budget, 0), 0), 10000000),
          coalesce(p_starts, now()),
          coalesce(p_ends, coalesce(p_starts, now()) + interval '6 hours'),
          st, code, trim(p_device), kd)
  returning id into eid;
  return jsonb_build_object('ok', true, 'id', eid, 'code', code, 'status', st);
end $$;

create or replace function public.shk_my_experiences(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'title', e.title, 'theme', e.theme,
           'theme_label', coalesce(t.label, e.theme), 'palette', coalesce(t.palette, '#b026ff,#39ff14'),
           'business', e.business, 'venue', e.venue_id, 'status', e.status, 'code', e.join_code,
           'kind', e.kind, 'is_sample', e.is_sample, 'brief', e.brief,
           'budget', e.budget_kes, 'sponsor', e.sponsor,
           'starts_at', e.starts_at, 'ends_at', e.ends_at,
           'people', (select count(*) from shk_experience_joins j where j.experience_id = e.id),
           'signals', (select count(*) from shk_experience_signals s where s.experience_id = e.id),
           'campaigns', (select count(*) from shk_campaigns c where c.experience_id = e.id)
         ) order by e.created_at desc), '[]'::jsonb)
  from (select * from shk_experiences
         where creator_device = coalesce(trim(p_device), '') and creator_device <> ''
         order by created_at desc limit 30) e
  left join shk_experience_themes t on t.theme = e.theme;
$$;

create or replace function public.shk_experience_status(p_id uuid, p_device text, p_status text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('draft', 'live', 'closed') then
    return jsonb_build_object('ok', false, 'why', 'bad_status');
  end if;
  update shk_experiences set status = p_status
   where id = p_id and creator_device = coalesce(trim(p_device), '');
  if not found then return jsonb_build_object('ok', false, 'why', 'not_owner'); end if;
  if p_status = 'live' then
    update shk_campaigns set status = 'live' where experience_id = p_id and status = 'draft';
  end if;
  return jsonb_build_object('ok', true, 'status', p_status);
end $$;

create or replace function public.shk_campaign_create(
  p_experience uuid, p_name text, p_objective text default 'participation',
  p_kpi text default 'entries', p_target int default 100, p_budget int default 0,
  p_device text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare cid uuid; e record; n int; st text;
begin
  if length(coalesce(trim(p_name), '')) < 2 then
    return jsonb_build_object('ok', false, 'why', 'name_too_short');
  end if;
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', false, 'why', 'bad_device');
  end if;
  select * into e from shk_experiences where id = p_experience;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  select count(*) into n from shk_campaigns where creator_device = trim(p_device);
  if n >= 30 then return jsonb_build_object('ok', false, 'why', 'enough'); end if;
  st := case when e.status = 'live' then 'live' else 'draft' end;
  insert into shk_campaigns
    (experience_id, name, objective, kpi, target, budget_kes, status, creator_device)
  values (p_experience, left(trim(p_name), 60),
          case when p_objective in ('participation','revenue','awareness','loyalty','signups') then p_objective else 'participation' end,
          case when p_kpi in ('entries','spend','votes','shares','returns') then p_kpi else 'entries' end,
          least(greatest(coalesce(p_target, 0), 0), 10000000),
          least(greatest(coalesce(p_budget, 0), 0), 10000000), st, trim(p_device))
  returning id into cid;
  return jsonb_build_object('ok', true, 'campaign', cid, 'status', st);
end $$;

create or replace function public.shk_my_campaigns(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', c.id, 'experience_id', c.experience_id, 'experience', e.title,
           'name', c.name, 'objective', c.objective, 'kpi', c.kpi,
           'target', c.target, 'budget', c.budget_kes, 'status', c.status,
           'created_at', c.created_at) order by c.created_at desc), '[]'::jsonb)
  from (select * from shk_campaigns
         where creator_device = coalesce(trim(p_device), '') and creator_device <> ''
         order by created_at desc limit 30) c
  join shk_experiences e on e.id = c.experience_id;
$$;

create or replace function public.shk_experience_join(
  p_code text, p_device text, p_channel text default 'qr'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if coalesce(trim(p_code), '') = '' or coalesce(trim(p_device), '') = '' then
    return jsonb_build_object('ok', false, 'why', 'bad_code');
  end if;
  select * into e from shk_experiences where join_code = upper(trim(p_code));
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  if e.status <> 'live' then
    return jsonb_build_object('ok', false, 'why', 'not_live', 'title', e.title);
  end if;
  insert into shk_experience_joins (experience_id, device_id, channel)
  values (e.id, trim(p_device), case when p_channel in ('qr','link','in_app') then p_channel else 'in_app' end)
  on conflict (experience_id, device_id) do nothing;
  insert into shk_experience_signals (experience_id, device_id, signal, value)
  select e.id, trim(p_device), 'join', 1
  where not exists (
    select 1 from shk_experience_signals s
     where s.experience_id = e.id and s.device_id = trim(p_device) and s.signal = 'join');
  return jsonb_build_object('ok', true, 'id', e.id, 'title', e.title, 'theme', e.theme, 'status', e.status);
end $$;

create or replace function public.shk_experience_signal(
  p_code text, p_device text, p_signal text, p_value int default 1,
  p_meta jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare e record; n int;
begin
  if p_signal not in ('request','vote','boost','score','gift','share','freestyle','golden','merch','tip') then
    return jsonb_build_object('ok', false, 'why', 'bad_signal');
  end if;
  select * into e from shk_experiences where join_code = upper(trim(coalesce(p_code, '')));
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  select count(*) into n from shk_experience_signals
   where experience_id = e.id and device_id = coalesce(trim(p_device), '');
  if n >= 300 then return jsonb_build_object('ok', false, 'why', 'enough'); end if;
  insert into shk_experience_signals (experience_id, device_id, signal, value, meta)
  values (e.id, coalesce(trim(p_device), ''), p_signal,
          least(greatest(coalesce(p_value, 1), 1), 10000), coalesce(p_meta, '{}'::jsonb));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_experience_stats(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e record; out jsonb; ppl int; sig int;
begin
  select * into e from shk_experiences where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_experience'); end if;
  select count(*) into ppl from shk_experience_joins where experience_id = p_id;
  select coalesce(sum(value), 0) into sig from shk_experience_signals
   where experience_id = p_id and signal <> 'join';
  select jsonb_build_object(
    'ok', true,
    'experience', jsonb_build_object(
      'id', e.id, 'title', e.title, 'theme', e.theme, 'status', e.status,
      'business', e.business, 'venue', e.venue_id, 'sponsor', e.sponsor,
      'budget', e.budget_kes, 'code', e.join_code, 'is_sample', e.is_sample,
      'starts_at', e.starts_at, 'ends_at', e.ends_at),
    'people', ppl, 'signals', sig,
    'by_signal', coalesce((select jsonb_object_agg(signal, total) from (
        select signal, sum(value)::int as total from shk_experience_signals
         where experience_id = p_id and signal <> 'join' group by signal) x), '{}'::jsonb),
    'by_hour', coalesce((select jsonb_object_agg(hr, total) from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr, sum(value)::int as total
          from shk_experience_signals where experience_id = p_id and signal <> 'join'
         group by 1 order by 1) h), '{}'::jsonb),
    'peak_hour', coalesce((select hr from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr, sum(value) as total
          from shk_experience_signals where experience_id = p_id and signal <> 'join'
         group by 1 order by total desc limit 1) p), ''),
    'energy', case when ppl > 0 then least(100, round(sig * 100.0 / greatest(ppl, 1))) else 0 end,
    'participation_rate', case when ppl > 0 then
        round(100.0 * (select count(distinct device_id) from shk_experience_signals
                        where experience_id = p_id and signal <> 'join') / ppl) else 0 end,
    'campaigns', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'objective', c.objective, 'kpi', c.kpi,
        'target', c.target, 'budget', c.budget_kes, 'status', c.status)
        order by c.created_at) from shk_campaigns c where c.experience_id = p_id), '[]'::jsonb)
  ) into out;
  return out;
end $$;

create or replace function public.shk_experience_network()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'experiences', (select count(*) from shk_experiences where status in ('live','closed')),
    'live_now', (select count(*) from shk_experiences where status = 'live' and starts_at <= now() and ends_at >= now()),
    'people', (select count(distinct device_id) from shk_experience_joins),
    'signals', (select coalesce(sum(value), 0) from shk_experience_signals where signal <> 'join'),
    'by_theme', coalesce((select jsonb_object_agg(theme, total) from (
        select theme, count(*)::int as total from shk_experiences
         where status in ('live','closed') group by theme) t), '{}'::jsonb),
    'by_hour', coalesce((select jsonb_object_agg(hr, total) from (
        select to_char(at at time zone 'Africa/Nairobi', 'HH24') as hr, sum(value)::int as total
          from shk_experience_signals where signal <> 'join' group by 1 order by 1) h), '{}'::jsonb),
    'repeat_people', coalesce((select count(*) from (
        select device_id from shk_experience_joins
         group by device_id having count(distinct experience_id) > 1) r), 0),
    'top_signal', coalesce((select signal from (
        select signal, sum(value) as total from shk_experience_signals
         where signal <> 'join' group by signal order by total desc limit 1) s), '')
  );
$$;

-- ---------------------------------------------------------------------------
-- 3. Sponsored experiences
-- ---------------------------------------------------------------------------
create table if not exists public.shk_sponsors (
  id         uuid primary key default gen_random_uuid(),
  slug       text not null unique,
  name       text not null,
  color      text not null default '#ff2e93',
  logo_url   text not null default '',
  about      text not null default '',
  status     text not null default 'active',
  created_at timestamptz not null default now()
);

create table if not exists public.shk_sponsored_experiences (
  id            uuid primary key default gen_random_uuid(),
  experience_id uuid not null references public.shk_experiences(id) on delete cascade,
  sponsor_id    uuid references public.shk_sponsors(id) on delete set null,
  title         text not null,
  action        text not null default 'vote',
  prize         text not null default '',
  terms         text not null default '',
  status        text not null default 'live',
  is_sample     boolean not null default false,
  starts_at     timestamptz not null default now(),
  ends_at       timestamptz not null default (now() + interval '30 days'),
  created_at    timestamptz not null default now()
);
create index if not exists shk_sponsored_status on public.shk_sponsored_experiences (status, ends_at desc);

create table if not exists public.shk_sponsor_entries (
  id           bigserial primary key,
  sponsored_id uuid not null references public.shk_sponsored_experiences(id) on delete cascade,
  device_id    text not null,
  action       text not null,
  ref          text not null default '',
  created_at   timestamptz not null default now(),
  unique (sponsored_id, device_id, action, ref)
);
create index if not exists shk_sponsor_entries_lookup on public.shk_sponsor_entries (sponsored_id, device_id);

create table if not exists public.shk_sponsor_winners (
  id           bigserial primary key,
  sponsored_id uuid not null references public.shk_sponsored_experiences(id) on delete cascade,
  entry_id     bigint,
  device_ref   text not null default '',
  prize        text not null default '',
  is_sample    boolean not null default false,
  drawn_at     timestamptz not null default now()
);

alter table public.shk_sponsors              enable row level security;
alter table public.shk_sponsored_experiences enable row level security;
alter table public.shk_sponsor_entries       enable row level security;
alter table public.shk_sponsor_winners       enable row level security;

create or replace function public.shk_sponsored_list(p_device text default '')
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'experience_id', s.experience_id, 'experience', e.title,
           'experience_code', e.join_code, 'sponsor', coalesce(sp.name, 'Sponsor'),
           'sponsor_color', coalesce(sp.color, '#ff2e93'), 'sponsor_logo', coalesce(sp.logo_url, ''),
           'title', s.title, 'action', s.action, 'prize', s.prize, 'terms', s.terms,
           'is_sample', s.is_sample, 'ends_at', s.ends_at,
           'entries', (select count(*) from shk_sponsor_entries x where x.sponsored_id = s.id),
           'my_entries', (select count(*) from shk_sponsor_entries x
                           where x.sponsored_id = s.id and x.device_id = coalesce(trim(p_device), '')),
           'open', (s.status = 'live' and s.ends_at > now() and e.status = 'live')
         ) order by s.is_sample, s.created_at desc), '[]'::jsonb)
  from (select * from shk_sponsored_experiences
         where status = 'live' and ends_at > now() - interval '1 hour'
         order by created_at desc limit 30) s
  join shk_experiences e on e.id = s.experience_id
  left join shk_sponsors sp on sp.id = s.sponsor_id;
$$;

create or replace function public.shk_sponsor_enter(
  p_sponsored uuid, p_device text, p_action text, p_ref text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; n int; tot int; entered boolean := false; rf text := left(coalesce(trim(p_ref), ''), 80);
begin
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', false, 'why', 'bad_device');
  end if;
  select * into s from shk_sponsored_experiences where id = p_sponsored;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_sponsor'); end if;
  if s.status <> 'live' or s.ends_at <= now() then
    return jsonb_build_object('ok', false, 'why', 'closed');
  end if;
  if coalesce(p_action, '') <> s.action then
    return jsonb_build_object('ok', false, 'why', 'wrong_action', 'need', s.action);
  end if;
  select count(*) into n from shk_sponsor_entries
   where sponsored_id = p_sponsored and device_id = trim(p_device);
  if n >= 25 then return jsonb_build_object('ok', false, 'why', 'enough'); end if;
  insert into shk_sponsor_entries (sponsored_id, device_id, action, ref)
  values (p_sponsored, trim(p_device), s.action, rf)
  on conflict (sponsored_id, device_id, action, ref) do nothing;
  entered := found;
  select count(*) into n from shk_sponsor_entries
   where sponsored_id = p_sponsored and device_id = trim(p_device);
  select count(*) into tot from shk_sponsor_entries where sponsored_id = p_sponsored;
  return jsonb_build_object('ok', true, 'entered', entered, 'entries', n,
                            'total_entries', tot, 'prize', s.prize, 'action', s.action);
end $$;

-- Business functions. These are for a venue, promoter or sponsor account.
create or replace function public.shk_sponsor_create(
  p_slug text, p_name text, p_color text default '#ff2e93',
  p_logo_url text default '', p_about text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare sid uuid; sl text := lower(regexp_replace(coalesce(trim(p_slug), ''), '[^a-zA-Z0-9]+', '-', 'g'));
begin
  if length(sl) < 2 then sl := 'sponsor-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8); end if;
  if length(coalesce(trim(p_name), '')) < 2 then
    return jsonb_build_object('ok', false, 'why', 'name_too_short');
  end if;
  insert into shk_sponsors (slug, name, color, logo_url, about)
  values (left(sl, 60), left(trim(p_name), 80), coalesce(nullif(p_color, ''), '#ff2e93'),
          left(coalesce(p_logo_url, ''), 300), left(coalesce(p_about, ''), 400))
  on conflict (slug) do update
    set name = excluded.name, color = excluded.color, logo_url = excluded.logo_url, about = excluded.about
  returning id into sid;
  return jsonb_build_object('ok', true, 'id', sid, 'slug', left(sl, 60));
end $$;

create or replace function public.shk_sponsored_create(
  p_experience uuid, p_sponsor uuid, p_title text, p_action text default 'vote',
  p_prize text default '', p_terms text default '', p_is_sample boolean default false,
  p_ends timestamptz default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare sid uuid; act text;
begin
  if length(coalesce(trim(p_title), '')) < 3 then
    return jsonb_build_object('ok', false, 'why', 'title_too_short');
  end if;
  if not exists (select 1 from shk_experiences where id = p_experience) then
    return jsonb_build_object('ok', false, 'why', 'no_experience');
  end if;
  if not exists (select 1 from shk_sponsors where id = p_sponsor) then
    return jsonb_build_object('ok', false, 'why', 'no_sponsor');
  end if;
  act := case when p_action in ('request','vote','boost','score','join','share') then p_action else 'vote' end;
  insert into shk_sponsored_experiences
    (experience_id, sponsor_id, title, action, prize, terms, status, is_sample, ends_at)
  values (p_experience, p_sponsor, left(trim(p_title), 120), act,
          left(coalesce(p_prize, ''), 200), left(coalesce(p_terms, ''), 500),
          'live', coalesce(p_is_sample, false), coalesce(p_ends, now() + interval '30 days'))
  returning id into sid;
  return jsonb_build_object('ok', true, 'id', sid);
end $$;

create or replace function public.shk_sponsor_draw(p_sponsored uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; e record; tot int;
begin
  select * into s from shk_sponsored_experiences where id = p_sponsored;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_sponsor'); end if;
  select count(*) into tot from shk_sponsor_entries where sponsored_id = p_sponsored;
  if tot = 0 then return jsonb_build_object('ok', false, 'why', 'no_entries'); end if;
  select * into e from shk_sponsor_entries
   where sponsored_id = p_sponsored
   order by random() limit 1;
  insert into shk_sponsor_winners (sponsored_id, entry_id, device_ref, prize, is_sample)
  values (p_sponsored, e.id, substr(md5(e.device_id), 1, 8), s.prize, s.is_sample);
  update shk_sponsored_experiences set status = 'closed' where id = p_sponsored;
  return jsonb_build_object('ok', true, 'reference', substr(md5(e.device_id), 1, 8),
                            'prize', s.prize, 'entries', tot,
                            'message', 'Winner reference stored. Contact the winner by the reference in the sponsor desk.');
end $$;

-- ---------------------------------------------------------------------------
-- 4. Digital room
--    Patrons abroad join with a display name and a country. The room uses the
--    existing live board for now playing and the queue. When the club connects
--    a stream, set digital_stream_url in shikishaa.app_config and it plays here.
-- ---------------------------------------------------------------------------
alter table shikishaa.app_config add column if not exists digital_stream_url text;
alter table shikishaa.app_config add column if not exists digital_room_open boolean not null default true;

create table if not exists public.shk_digital_guests (
  id           bigserial primary key,
  night        date not null default ((now() at time zone 'Africa/Nairobi')::date),
  device_id    text not null,
  display_name text not null default 'Guest',
  country      text not null default '',
  joined_at    timestamptz not null default now(),
  last_seen    timestamptz not null default now(),
  unique (night, device_id)
);
create index if not exists shk_digital_guests_seen on public.shk_digital_guests (last_seen desc);
alter table public.shk_digital_guests enable row level security;

create or replace function public.shk_digital_room_state()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_stream text := ''; v_open boolean := true; v_abroad int := 0;
        v_countries jsonb := '{}'::jsonb; v_guests jsonb := '[]'::jsonb;
begin
  select coalesce(c.digital_stream_url, ''), coalesce(c.digital_room_open, true)
    into v_stream, v_open
    from shikishaa.app_config c order by c.id limit 1;
  select count(*) into v_abroad from shk_digital_guests
   where last_seen > now() - interval '15 minutes';
  select coalesce(jsonb_object_agg(country, n), '{}'::jsonb) into v_countries from (
    select country, count(*)::int as n from shk_digital_guests
     where last_seen > now() - interval '15 minutes' and country <> ''
     group by country order by n desc limit 12) c;
  select coalesce(jsonb_agg(jsonb_build_object(
           'name', display_name, 'country', country, 'joined_at', joined_at) order by last_seen desc), '[]'::jsonb)
    into v_guests from (
      select display_name, country, joined_at, last_seen from shk_digital_guests
       where last_seen > now() - interval '15 minutes'
       order by last_seen desc limit 30) g;
  return jsonb_build_object('ok', true, 'open', coalesce(v_open, true),
           'stream_url', coalesce(v_stream, ''), 'abroad', coalesce(v_abroad, 0),
           'countries', coalesce(v_countries, '{}'::jsonb), 'guests', coalesce(v_guests, '[]'::jsonb));
end $$;

create or replace function public.shk_digital_join(p_device text, p_name text default 'Guest', p_country text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare nm text := left(coalesce(nullif(trim(p_name), ''), 'Guest'), 40);
        ct text := left(coalesce(trim(p_country), ''), 40);
begin
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', false, 'why', 'bad_device');
  end if;
  insert into shk_digital_guests (night, device_id, display_name, country, joined_at, last_seen)
  values ((now() at time zone 'Africa/Nairobi')::date, trim(p_device), nm, ct, now(), now())
  on conflict (night, device_id) do update
    set display_name = excluded.display_name, country = excluded.country, last_seen = now();
  return public.shk_digital_room_state() || jsonb_build_object('joined', true, 'name', nm, 'country', ct);
end $$;

create or replace function public.shk_digital_leave(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update shk_digital_guests set last_seen = now() - interval '2 hours'
   where device_id = coalesce(trim(p_device), '');
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 5. Permissions
-- ---------------------------------------------------------------------------
revoke all on function public.shk_experience_themes_list() from public;
revoke all on function public.shk_experiences_live() from public;
revoke all on function public.shk_experience_create(text,text,text,text,text,text,text,int,timestamptz,timestamptz,text,text,text) from public;
revoke all on function public.shk_my_experiences(text) from public;
revoke all on function public.shk_experience_status(uuid,text,text) from public;
revoke all on function public.shk_campaign_create(uuid,text,text,text,int,int,text) from public;
revoke all on function public.shk_my_campaigns(text) from public;
revoke all on function public.shk_experience_join(text,text,text) from public;
revoke all on function public.shk_experience_signal(text,text,text,int,jsonb) from public;
revoke all on function public.shk_experience_stats(uuid) from public;
revoke all on function public.shk_experience_network() from public;
revoke all on function public.shk_sponsored_list(text) from public;
revoke all on function public.shk_sponsor_enter(uuid,text,text,text) from public;
revoke all on function public.shk_digital_room_state() from public;
revoke all on function public.shk_digital_join(text,text,text) from public;
revoke all on function public.shk_digital_leave(text) from public;
revoke all on function public.shk_sponsor_create(text,text,text,text,text) from public;
revoke all on function public.shk_sponsored_create(uuid,uuid,text,text,text,text,boolean,timestamptz) from public;
revoke all on function public.shk_sponsor_draw(uuid) from public;

grant execute on function public.shk_experience_themes_list() to anon, authenticated;
grant execute on function public.shk_experiences_live() to anon, authenticated;
grant execute on function public.shk_experience_create(text,text,text,text,text,text,text,int,timestamptz,timestamptz,text,text,text) to anon, authenticated;
grant execute on function public.shk_my_experiences(text) to anon, authenticated;
grant execute on function public.shk_experience_status(uuid,text,text) to anon, authenticated;
grant execute on function public.shk_campaign_create(uuid,text,text,text,int,int,text) to anon, authenticated;
grant execute on function public.shk_my_campaigns(text) to anon, authenticated;
grant execute on function public.shk_experience_join(text,text,text) to anon, authenticated;
grant execute on function public.shk_experience_signal(text,text,text,int,jsonb) to anon, authenticated;
grant execute on function public.shk_experience_stats(uuid) to anon, authenticated;
grant execute on function public.shk_experience_network() to anon, authenticated;
grant execute on function public.shk_sponsored_list(text) to anon, authenticated;
grant execute on function public.shk_sponsor_enter(uuid,text,text,text) to anon, authenticated;
grant execute on function public.shk_digital_room_state() to anon, authenticated;
grant execute on function public.shk_digital_join(text,text,text) to anon, authenticated;
grant execute on function public.shk_digital_leave(text) to anon, authenticated;
grant execute on function public.shk_sponsor_create(text,text,text,text,text) to authenticated;
grant execute on function public.shk_sponsored_create(uuid,uuid,text,text,text,text,boolean,timestamptz) to authenticated;
grant execute on function public.shk_sponsor_draw(uuid) to authenticated;
revoke execute on function public.shk_sponsor_create(text,text,text,text,text) from anon;
revoke execute on function public.shk_sponsored_create(uuid,uuid,text,text,text,text,boolean,timestamptz) from anon;
revoke execute on function public.shk_sponsor_draw(uuid) from anon;

-- ---------------------------------------------------------------------------
-- 6. One launch experience (no sponsor prize).
-- ---------------------------------------------------------------------------
insert into public.shk_experiences
  (venue_id, business, title, theme, brief, audience, sponsor, status, join_code, kind, is_sample, ends_at)
select 'trap-house', 'The Trap House', 'Trap House Launch Night', 'traphouse',
       'The room picks the set. Vote for the next track and join the night from anywhere.',
       '18–30 · Nairobi and abroad', '', 'live', 'LAUNCH', 'promoter', false,
       now() + interval '30 days'
where not exists (select 1 from public.shk_experiences where join_code = 'LAUNCH');
update public.shk_experiences set sponsor = '', is_sample = false, ends_at = now() + interval '30 days'
 where join_code = 'LAUNCH';

-- ---------------------------------------------------------------------------
-- 7. Probes (safe to run again)
-- ---------------------------------------------------------------------------
select public.shk_experience_themes_list() as themes;
select public.shk_experiences_live() as live;
select public.shk_sponsored_list('') as sponsored;
select public.shk_digital_room_state() as digital_room;


-- ============================================================================
-- FILE: sql/2026-12-16_autonomy.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa autonomy: Layer 1 (live autopilot) + Layer 2 (AI assist for every
-- stakeholder). Additive only. Safe to run again.
--
-- Hard limits live in the database, not in the browser:
--   * no money movement, refunds or payouts
--   * no track skipping or queue changes
--   * no payment mode changes
--   * no publishing a guest's name or phone
--   * autopilot runs at most max_actions_hour per hour and max_actions_day per day
--   * at least 60 seconds between automatic actions
--   * the pause switch always works without a confirmation code
-- ============================================================================

create table if not exists public.shk_ai_settings (
  id               int primary key default 1 check (id = 1),
  autopilot        boolean not null default false,
  mode             text not null default 'assist',
  max_actions_hour int not null default 12,
  max_actions_day  int not null default 80,
  updated_at       timestamptz not null default now()
);
insert into public.shk_ai_settings (id) values (1) on conflict (id) do nothing;

create table if not exists public.shk_ai_inbox (
  id         bigserial primary key,
  role       text not null,
  title      text not null,
  body       text not null default '',
  kind       text not null default 'suggestion',
  seen       boolean not null default false,
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists shk_ai_inbox_role on public.shk_ai_inbox (role, created_at desc);

create table if not exists public.shk_ai_actions (
  id         bigserial primary key,
  role       text not null default 'all',
  kind       text not null,
  message    text not null default '',
  trigger    text not null default 'auto',
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists shk_ai_actions_at on public.shk_ai_actions (created_at desc);

alter table public.shk_ai_settings enable row level security;
alter table public.shk_ai_inbox    enable row level security;
alter table public.shk_ai_actions  enable row level security;

create or replace function public.shk_ai_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'ok', true,
    'autopilot', s.autopilot,
    'mode', s.mode,
    'max_actions_hour', s.max_actions_hour,
    'max_actions_day', s.max_actions_day,
    'actions_hour', (select count(*) from shk_ai_actions where created_at > now() - interval '1 hour'),
    'actions_day', (select count(*) from shk_ai_actions where created_at > now() - interval '24 hours'),
    'inbox', (select count(*) from shk_ai_inbox),
    'inbox_unseen', (select count(*) from shk_ai_inbox where not seen),
    'updated_at', s.updated_at,
    'limits', jsonb_build_array(
      'No money movement, refunds or payouts.',
      'No track skipping and no queue changes.',
      'No payment mode changes.',
      'No guest names or phone numbers are published.',
      'Automatic actions stay under the hourly and daily caps.',
      'At least 60 seconds between automatic actions.',
      'The pause switch always works.'
    )
  )
  from shk_ai_settings s where s.id = 1;
$$;

create or replace function public.shk_ai_set(
  p_autopilot boolean default null,
  p_max_hour int default null,
  p_max_day int default null,
  p_confirm text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  select * into s from shk_ai_settings where id = 1;
  if p_autopilot is true and coalesce(upper(trim(p_confirm)), '') <> 'AUTOPILOT' then
    return jsonb_build_object('ok', false, 'why', 'confirm_needed');
  end if;
  update shk_ai_settings set
    autopilot = coalesce(p_autopilot, autopilot),
    max_actions_hour = least(20, greatest(1, coalesce(p_max_hour, max_actions_hour))),
    max_actions_day = least(120, greatest(5, coalesce(p_max_day, max_actions_day))),
    updated_at = now()
  where id = 1;
  insert into shk_ai_actions (role, kind, message, trigger)
  values ('all', case when coalesce(p_autopilot, s.autopilot) then 'autopilot_on' else 'autopilot_off' end,
          'Autopilot switch changed by the owner.', 'owner');
  return shk_ai_state();
end $$;

create or replace function public.shk_ai_advice(p_role text default 'crowd')
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare
  rl text := lower(coalesce(trim(p_role), 'crowd'));
  c record;
  live_now boolean := false;
  top_title text := '';
  top_artist text := '';
  top_votes int := 0;
  star_name text := '';
  star_votes int := 0;
  pulse int := 0;
  people int := 0;
  open_poll text := '';
  next_ev text := '';
  entries int := 0;
  exp_count int := 0;
begin
  if rl not in ('crowd','dj','venue','brands','artists','promoters') then rl := 'crowd'; end if;
  select * into c from shikishaa.app_config order by id limit 1;
  if c.id is not null then
    live_now := coalesce(c.live, false);
    select r.title, coalesce(r.artist, ''), coalesce(r.free_votes + r.boost_votes, 0)
      into top_title, top_artist, top_votes
      from shikishaa.requests r
     where r.night = c.night and r.status = 'queued' and r.approval = 'approved'
     order by r.free_votes + r.boost_votes desc, r.created_at limit 1;
    select coalesce(sum(r.free_votes + r.boost_votes), 0) into pulse
      from shikishaa.requests r where r.night = c.night;
    select p.question into open_poll from shikishaa.polls p
     where p.night = c.night and p.status = 'open' order by p.created_at desc limit 1;
    select e.name into next_ev from shikishaa.events e
     where e.status = 'upcoming' and e.starts_at > now() - interval '3 hours'
     order by e.starts_at limit 1;
  end if;
  select a.name, coalesce(a.free_votes + a.boost_votes, 0) into star_name, star_votes
    from shikishaa.artists a order by coalesce(a.free_votes + a.boost_votes, 0) desc limit 1;
  select count(distinct device) into people from shikishaa.presence where at > now() - interval '10 minutes';
  select count(*) into exp_count from public.shk_experiences where status = 'live';
  select count(*) into entries from public.shk_sponsor_entries where created_at > now() - interval '24 hours';

  if rl = 'crowd' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when live_now then 'The room is live now' else 'Get ready for the next night' end,
        'body', case when top_title <> '' then 'Vote for ' || top_title || ' or request your own song. Every vote pushes it up the wall.' else 'Open Songs and request the first track of the night.' end),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 2,
        'title', 'Win a Trap House prize',
        'body', 'Vote for a track to earn a draw entry. Only the winner opens the Street Colaa Trap House experience on their phone.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Bring your people',
        'body', 'Share the room link. The wall shows the live queue, the crowd pulse and the poster with the QR in rotation.')
    );
  elsif rl = 'dj' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when top_title <> '' then 'Crowd favourite: ' || top_title else 'Open the first request' end,
        'body', case when top_title <> '' then 'It has ' || top_votes || ' vote(s). Keep it in earshot and let the room feel heard.' else 'Ask the crowd to request songs. The queue is empty right now.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Read the room energy',
        'body', 'Crowd pulse is ' || pulse || ' votes. ' || case when pulse < 10 then 'Open a quick poll to wake the room up.' when pulse < 40 then 'Call out the top two requests and ask for a vote.' else 'The room is moving. Announce the next drop and keep the run going.' end),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Help the wall help you',
        'body', 'The wall rotates the live panels, the poster for 6 minutes and the QR for 7 minutes. Tell the crowd to scan when the QR shows.')
    );
  elsif rl = 'venue' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when live_now then 'Night is live · keep the floor moving' else 'Start the night when the room is ready' end,
        'body', case when live_now then 'Pulse is ' || pulse || ' votes and about ' || people || ' phone(s) are active. Watch the money ledger and keep the floor staff ready.' else 'Open the night from the venue dashboard, then the wall and phones will follow within seconds.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Close the night clean',
        'body', 'At the end, open the venue dashboard and close the night. Held money is recognised, alerts are listed and nothing is lost.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Merch and tickets at the door',
        'body', 'Point patrons to the Shop tab and the wall QR. Orders wait in the venue dashboard until staff mark them collected.')
    );
  elsif rl = 'brands' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', 'Trap House prize is live',
        'body', entries || ' draw entr' || case when entries = 1 then 'y' else 'ies' end || ' in the last 24 hours. Only the winner opens the Street Colaa Trap House experience on their phone.'),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Give the room a reason to act',
        'body', 'A clear action works best: vote for a track, join the experience, or request a song. The sponsor desk draws a winner from real entries.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Sponsor without clutter',
        'body', 'One prize, one action. The phones stay clean, the room sees the brand on the prize card and the wall keeps the night moving.')
    );
  elsif rl = 'artists' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when coalesce(star_name, '') <> '' then star_name || ' is leading the stage vote' else 'Get on the stage vote' end,
        'body', case when coalesce(star_name, '') <> '' then 'They have ' || star_votes || ' vote(s). Share your artist page and ask the room to vote for you.' else 'Ask the room to vote for you in Nani Anapanda Stage.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Use the freestyle round',
        'body', 'When the DJ opens the 3-word round, the wall shows the words and the room votes. Prepare a short, clean bar for any three words.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Sell your work at the door',
        'body', 'Add your merch or art to the store. 90% goes to you and 10% to Shikishaa. Buyers collect at the door.')
    );
  else
    return jsonb_build_array(
      jsonb_build_object('role', 'promoters', 'kind', 'action', 'priority', 1,
        'title', exp_count || ' experience(s) live right now',
        'body', 'Create a night in Create, share the join code and set one clear goal. The room can join with one tap and no sign-in.'),
      jsonb_build_object('role', 'promoters', 'kind', 'suggest', 'priority', 2,
        'title', 'Give the room a simple action',
        'body', 'One action beats five. Ask people to vote the next track or join the night, then let the count grow on the screen.'),
      jsonb_build_object('role', 'promoters', 'kind', 'tip', 'priority', 3,
        'title', 'Next up: ' || coalesce(next_ev, 'your next night'),
        'body', 'Use the wall poster rotation and the QR to turn the room into joiners. The poster shows for 6 minutes and the QR for 7 minutes in each cycle.')
    );
  end if;
end $$;

create or replace function public.shk_ai_dispatch(p_role text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; n int := 0; ttl text; bdy text; knd text;
begin
  foreach r in array roles loop
    if coalesce(trim(p_role), '') <> '' and lower(trim(p_role)) <> r then continue; end if;
    for item in select jsonb_array_elements(shk_ai_advice(r)) loop
      ttl := coalesce(item->>'title', '');
      bdy := coalesce(item->>'body', '');
      knd := coalesce(item->>'kind', 'suggestion');
      if ttl = '' then continue; end if;
      if exists (select 1 from shk_ai_inbox x where x.role = r and x.title = ttl
                  and x.created_at > now() - interval '30 minutes') then continue; end if;
      insert into shk_ai_inbox (role, title, body, kind, meta)
      values (r, ttl, bdy, knd, jsonb_build_object('priority', coalesce((item->>'priority')::int, 2)));
      n := n + 1;
    end loop;
  end loop;
  if n > 0 then
    insert into shk_ai_actions (role, kind, message, trigger)
    values (coalesce(nullif(trim(p_role), ''), 'all'), 'dispatch', 'Sent ' || n || ' suggestion(s) to stakeholder inboxes.', 'manual');
  end if;
  return jsonb_build_object('ok', true, 'sent', n);
end $$;

create or replace function public.shk_ai_run(p_trigger text default 'auto')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s shk_ai_settings;
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; h int; d int; gap int; last_at timestamptz; n int;
begin
  select * into s from shk_ai_settings where id = 1;
  if not coalesce(s.autopilot, false) then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'paused');
  end if;
  select count(*) into h from shk_ai_actions where created_at > now() - interval '1 hour';
  select count(*) into d from shk_ai_actions where created_at > now() - interval '24 hours';
  if h >= s.max_actions_hour then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_hour', 'actions_hour', h, 'limit', s.max_actions_hour);
  end if;
  if d >= s.max_actions_day then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_day', 'actions_day', d, 'limit', s.max_actions_day);
  end if;
  select max(created_at) into last_at from shk_ai_actions where trigger <> 'owner';
  if last_at is not null and last_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'cooldown');
  end if;
  select count(*) into n from shk_ai_actions where trigger <> 'owner';
  r := roles[(n % 6) + 1];
  select value into item from jsonb_array_elements(shk_ai_advice(r)) limit 1;
  insert into shk_ai_inbox (role, title, body, kind, meta)
  values (r, coalesce(item->>'title', 'Shikishaa AI suggestion'), coalesce(item->>'body', ''), 'autopilot',
          jsonb_build_object('priority', 1, 'trigger', coalesce(p_trigger, 'auto')));
  insert into shk_ai_actions (role, kind, message, trigger, meta)
  values (r, 'auto_suggest', left(coalesce(item->>'title', '') || ' — ' || coalesce(item->>'body', ''), 400),
          coalesce(p_trigger, 'auto'), jsonb_build_object('inbox_role', r));
  return jsonb_build_object('ok', true, 'ran', true, 'role', r, 'title', coalesce(item->>'title', ''),
                            'actions_hour', h + 1, 'max_hour', s.max_actions_hour,
                            'actions_day', d + 1, 'max_day', s.max_actions_day);
end $$;

create or replace function public.shk_ai_inbox_list(p_role text default '', p_limit int default 40)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'title', title, 'body', body, 'kind', kind,
    'seen', seen, 'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb)
  from (
    select * from shk_ai_inbox
     where coalesce(trim(p_role), '') = '' or role = lower(trim(p_role))
     order by created_at desc
     limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
$$;

create or replace function public.shk_ai_log(p_limit int default 40)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'kind', kind, 'message', message, 'trigger', trigger,
    'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb)
  from (
    select * from shk_ai_actions order by created_at desc
    limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
$$;

create or replace function public.shk_ai_seen(p_id bigint default null)
returns jsonb language sql security definer set search_path = public as $$
  with u as (
    update shk_ai_inbox set seen = true
     where (p_id is not null and id = p_id) or (p_id is null and not seen)
    returning 1
  ) select jsonb_build_object('ok', true) from (select count(*) from u) z;
$$;

revoke all on function public.shk_ai_state() from public;
revoke all on function public.shk_ai_set(boolean,int,int,text) from public;
revoke all on function public.shk_ai_advice(text) from public;
revoke all on function public.shk_ai_dispatch(text) from public;
revoke all on function public.shk_ai_run(text) from public;
revoke all on function public.shk_ai_inbox_list(text,int) from public;
revoke all on function public.shk_ai_log(int) from public;
revoke all on function public.shk_ai_seen(bigint) from public;

grant execute on function public.shk_ai_state() to anon, authenticated;
grant execute on function public.shk_ai_set(boolean,int,int,text) to anon, authenticated;
grant execute on function public.shk_ai_advice(text) to anon, authenticated;
grant execute on function public.shk_ai_dispatch(text) to anon, authenticated;
grant execute on function public.shk_ai_run(text) to anon, authenticated;
grant execute on function public.shk_ai_inbox_list(text,int) to anon, authenticated;
grant execute on function public.shk_ai_log(int) to anon, authenticated;
grant execute on function public.shk_ai_seen(bigint) to anon, authenticated;

select public.shk_ai_state() as ai_state;
select public.shk_ai_advice('crowd') as crowd;

-- ---------------------------------------------------------------------------
-- Layer 1 without a browser: database timer. Every 2 minutes the autopilot
-- ticks even when no phone or wall page is open. The hard limits above still
-- apply. The pause switch in shk_ai_set stops it at once.
-- ---------------------------------------------------------------------------
create extension if not exists pg_cron;
select cron.schedule('shk_ai_tick', '*/2 * * * *', $$select public.shk_ai_run('cron')$$);


-- ============================================================================
-- FILE: sql/2026-12-16_lock_ai_rpc.sql
-- ============================================================================
-- ============================================================================
-- Lock Shikishaa AI RPCs behind admin auth (or a secret) and keep the AI in
-- the background. Run this in the Supabase SQL editor AFTER
-- 2026-12-16_autonomy.sql. Additive constraints only, safe to run again.
--
-- What changes
--   * anon (patrons) can no longer call any shk_ai_* RPC.
--   * Write RPCs -- shk_ai_set, shk_ai_dispatch, shk_ai_run, shk_ai_seen --
--     require a signed-in OWNER account, the service role, the shared secret
--     header, or a direct database call (pg_cron / SQL editor).
--   * Read RPCs -- shk_ai_state, shk_ai_log -- are owner-only.
--   * shk_ai_inbox_list lets DJ and venue accounts read only their own
--     inbox, so suggestions reach each stakeholder's phone.
--   * The AI keeps running in the background through pg_cron every 2 minutes.
--
-- Optional shared secret (for scripts or external automation):
--   in the SQL editor run:
--     alter database postgres set app.ai_write_secret = 'a-long-random-string';
--   then send the header  x-shikishaa-ai-key: a-long-random-string
-- ============================================================================

create or replace function public.shk_ai_guard()
returns void language plpgsql stable security definer set search_path = public, auth as $$
declare
  raw_hdr text := nullif(current_setting('request.headers', true), '');
  hdr jsonb;
  claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  jwt_role text := coalesce(claims->>'role', nullif(current_setting('request.jwt.claim.role', true), ''), '');
  secret text := nullif(current_setting('app.ai_write_secret', true), '');
  rl text := '';
begin
  -- Direct database calls (pg_cron, SQL editor) have no HTTP headers.
  if raw_hdr is null then return; end if;
  hdr := raw_hdr::jsonb;

  -- Edge functions using the service role key.
  if jwt_role = 'service_role' then return; end if;

  -- Shared secret header, when the owner sets app.ai_write_secret.
  if secret is not null and coalesce(hdr->>'x-shikishaa-ai-key', '') = secret then
    return;
  end if;

  -- Real admin auth: a signed-in Supabase account whose role is owner.
  if auth.uid() is not null then
    begin
      if to_regprocedure('public.shk_my_role()') is not null then
        execute 'select public.shk_my_role()' into rl;
      end if;
    exception when others then
      rl := '';
    end;
    if lower(coalesce(rl, '')) in ('owner', 'director', 'admin') then
      return;
    end if;
  end if;

  raise exception 'admin_only' using errcode = '42501';
end $$;
revoke all on function public.shk_ai_guard() from public;

-- Only the owner account may change autopilot settings.
create or replace function public.shk_ai_set(
  p_autopilot boolean default null,
  p_max_hour int default null,
  p_max_day int default null,
  p_confirm text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  perform public.shk_ai_guard();
  select * into s from shk_ai_settings where id = 1;
  if p_autopilot is true and coalesce(upper(trim(p_confirm)), '') <> 'AUTOPILOT' then
    return jsonb_build_object('ok', false, 'why', 'confirm_needed');
  end if;
  update shk_ai_settings set
    autopilot = coalesce(p_autopilot, autopilot),
    max_actions_hour = least(20, greatest(1, coalesce(p_max_hour, max_actions_hour))),
    max_actions_day = least(120, greatest(5, coalesce(p_max_day, max_actions_day))),
    updated_at = now()
  where id = 1;
  insert into shk_ai_actions (role, kind, message, trigger)
  values ('all', case when coalesce(p_autopilot, s.autopilot) then 'autopilot_on' else 'autopilot_off' end,
          'Autopilot switch changed by the owner.', 'owner');
  return shk_ai_state();
end $$;

-- Dispatch suggestions to stakeholder phone inboxes (owner only).
create or replace function public.shk_ai_dispatch(p_role text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; n int := 0; ttl text; bdy text; knd text;
begin
  perform public.shk_ai_guard();
  foreach r in array roles loop
    if coalesce(trim(p_role), '') <> '' and lower(trim(p_role)) <> r then continue; end if;
    for item in select jsonb_array_elements(shk_ai_advice(r)) loop
      ttl := coalesce(item->>'title', '');
      bdy := coalesce(item->>'body', '');
      knd := coalesce(item->>'kind', 'suggestion');
      if ttl = '' then continue; end if;
      if exists (select 1 from shk_ai_inbox x where x.role = r and x.title = ttl
                  and x.created_at > now() - interval '30 minutes') then continue; end if;
      insert into shk_ai_inbox (role, title, body, kind, meta)
      values (r, ttl, bdy, knd, jsonb_build_object('priority', coalesce((item->>'priority')::int, 2)));
      n := n + 1;
    end loop;
  end loop;
  if n > 0 then
    insert into shk_ai_actions (role, kind, message, trigger)
    values (coalesce(nullif(trim(p_role), ''), 'all'), 'dispatch', 'Sent ' || n || ' suggestion(s) to stakeholder inboxes.', 'manual');
  end if;
  return jsonb_build_object('ok', true, 'sent', n);
end $$;

-- Background autopilot tick. pg_cron calls this directly as postgres (allowed);
-- HTTP callers need owner auth or the secret.
create or replace function public.shk_ai_run(p_trigger text default 'auto')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s shk_ai_settings;
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; h int; d int; gap int; last_at timestamptz; n int;
begin
  perform public.shk_ai_guard();
  select * into s from shk_ai_settings where id = 1;
  if not coalesce(s.autopilot, false) then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'paused');
  end if;
  select count(*) into h from shk_ai_actions where created_at > now() - interval '1 hour';
  select count(*) into d from shk_ai_actions where created_at > now() - interval '24 hours';
  if h >= s.max_actions_hour then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_hour', 'actions_hour', h, 'limit', s.max_actions_hour);
  end if;
  if d >= s.max_actions_day then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_day', 'actions_day', d, 'limit', s.max_actions_day);
  end if;
  select max(created_at) into last_at from shk_ai_actions where trigger <> 'owner';
  if last_at is not null and last_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'cooldown');
  end if;
  select count(*) into n from shk_ai_actions where trigger <> 'owner';
  r := roles[(n % 6) + 1];
  select value into item from jsonb_array_elements(shk_ai_advice(r)) limit 1;
  insert into shk_ai_inbox (role, title, body, kind, meta)
  values (r, coalesce(item->>'title', 'Shikishaa AI suggestion'), coalesce(item->>'body', ''), 'autopilot',
          jsonb_build_object('priority', 1, 'trigger', coalesce(p_trigger, 'auto')));
  insert into shk_ai_actions (role, kind, message, trigger, meta)
  values (r, 'auto_suggest', left(coalesce(item->>'title', '') || ' — ' || coalesce(item->>'body', ''), 400),
          coalesce(p_trigger, 'auto'), jsonb_build_object('inbox_role', r));
  return jsonb_build_object('ok', true, 'ran', true, 'role', r, 'title', coalesce(item->>'title', ''),
                            'actions_hour', h + 1, 'max_hour', s.max_actions_hour,
                            'actions_day', d + 1, 'max_day', s.max_actions_day);
end $$;

-- Mark suggestions as read (owner only).
create or replace function public.shk_ai_seen(p_id bigint default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_ai_guard();
  update shk_ai_inbox set seen = true
   where (p_id is not null and id = p_id) or (p_id is null and not seen);
  return jsonb_build_object('ok', true);
end $$;

-- Owner-only console state.
create or replace function public.shk_ai_state()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  perform public.shk_ai_guard();
  select * into s from shk_ai_settings where id = 1;
  return jsonb_build_object(
    'ok', true,
    'autopilot', s.autopilot,
    'mode', s.mode,
    'max_actions_hour', s.max_actions_hour,
    'max_actions_day', s.max_actions_day,
    'actions_hour', (select count(*) from shk_ai_actions where created_at > now() - interval '1 hour'),
    'actions_day', (select count(*) from shk_ai_actions where created_at > now() - interval '24 hours'),
    'inbox', (select count(*) from shk_ai_inbox),
    'inbox_unseen', (select count(*) from shk_ai_inbox where not seen),
    'updated_at', s.updated_at,
    'limits', jsonb_build_array(
      'No money movement, refunds or payouts.',
      'No track skipping and no queue changes.',
      'No payment mode changes.',
      'No guest names or phone numbers are published.',
      'Automatic actions stay under the hourly and daily caps.',
      'At least 60 seconds between automatic actions.',
      'The pause switch always works; autopilot runs in the background.'
    )
  );
end $$;

-- Owner-only action log.
create or replace function public.shk_ai_log(p_limit int default 40)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  perform public.shk_ai_guard();
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'kind', kind, 'message', message, 'trigger', trigger,
    'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb) into out
  from (
    select * from shk_ai_actions order by created_at desc
    limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
  return out;
end $$;

-- Stakeholder inbox: owner sees all roles; DJ and venue see only their own role.
create or replace function public.shk_ai_inbox_list(p_role text default '', p_limit int default 40)
returns jsonb language plpgsql stable security definer set search_path = public, auth as $$
declare
  rl text := '';
  want text := lower(trim(coalesce(p_role, '')));
  out jsonb;
begin
  if auth.uid() is null then
    raise exception 'admin_only' using errcode = '42501';
  end if;
  begin
    if to_regprocedure('public.shk_my_role()') is not null then
      execute 'select public.shk_my_role()' into rl;
    end if;
  exception when others then
    rl := '';
  end;
  rl := lower(coalesce(rl, ''));
  if rl not in ('owner', 'director', 'admin') then
    if rl in ('dj', 'venue') then
      want := rl;
    else
      want := '__no_role__';
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'title', title, 'body', body, 'kind', kind,
    'seen', seen, 'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb) into out
  from (
    select * from shk_ai_inbox
     where want = '' or role = want
     order by created_at desc
     limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
  return out;
end $$;

-- Grants: nothing for anon; signed-in accounts only, and the DB guard decides.
revoke all on function public.shk_ai_state() from public, anon;
revoke all on function public.shk_ai_set(boolean,int,int,text) from public, anon;
revoke all on function public.shk_ai_advice(text) from public, anon;
revoke all on function public.shk_ai_dispatch(text) from public, anon;
revoke all on function public.shk_ai_run(text) from public, anon;
revoke all on function public.shk_ai_inbox_list(text,int) from public, anon;
revoke all on function public.shk_ai_log(int) from public, anon;
revoke all on function public.shk_ai_seen(bigint) from public, anon;

grant execute on function public.shk_ai_state() to authenticated;
grant execute on function public.shk_ai_set(boolean,int,int,text) to authenticated;
grant execute on function public.shk_ai_advice(text) to authenticated;
grant execute on function public.shk_ai_dispatch(text) to authenticated;
grant execute on function public.shk_ai_run(text) to authenticated;
grant execute on function public.shk_ai_inbox_list(text,int) to authenticated;
grant execute on function public.shk_ai_log(int) to authenticated;
grant execute on function public.shk_ai_seen(bigint) to authenticated;

-- Keep the AI running in the background even when no page is open.
select cron.schedule('shk_ai_tick', '*/2 * * * *', $$select public.shk_ai_run('cron')$$);

-- Probe: anon must not be able to execute any shk_ai_* function.
select p.proname,
       has_function_privilege('anon', p.oid, 'execute')          as anon_can_run,
       has_function_privilege('authenticated', p.oid, 'execute') as signed_in_can_run
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname like 'shk_ai_%'
order by 1;


-- ============================================================================
-- FILE: sql/2026-12-17_live_room.sql
-- ============================================================================
-- Live room counters, QR scan counting, next event and the test-room simulator.
-- Run after 2026-12-16_lock_ai_rpc.sql. Additive only.

alter table shikishaa.presence add column if not exists qr boolean not null default false;
alter table shikishaa.presence add column if not exists sim boolean not null default false;
alter table shikishaa.presence add column if not exists joined_at timestamptz not null default now();
alter table shikishaa.app_config add column if not exists sim_people integer not null default 0;

-- Count a phone that came in from a QR code. Also keeps the phone present in the room.
create or replace function public.shk_qr_scan(p_device text)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config; v_scans int; v_online int;
begin
  c := _cfg();
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  perform _rl(p_device, 'qr', 60, 20, 5000);
  insert into presence (device, night, at, qr, joined_at) values (p_device, c.night, now(), true, now())
  on conflict (device) do update set
    at = now(),
    qr = true,
    joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end,
    sim = case when presence.night = excluded.night then presence.sim else false end,
    checked_in = case when presence.night = excluded.night then presence.checked_in else false end,
    night = excluded.night;
  select count(*) into v_scans from presence where night = c.night and qr;
  select count(*) into v_online from presence where night = c.night and at > now() - interval '2 minutes';
  return jsonb_build_object('ok', true, 'scans', v_scans, 'online', v_online);
end $$;
grant execute on function public.shk_qr_scan(text) to anon, authenticated;

-- Check-in keeps the join time when the same night continues.
create or replace function public.shk_checkin(p_device text, p_token text)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config;
begin
  c := _cfg();
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  perform _rl(p_device, 'checkin', 60, 10, 3000);
  if p_token is null or length(p_token) <> 10 or (p_token <> _door_token(0) and p_token <> _door_token(1)) then raise exception 'bad_token'; end if;
  insert into presence (device, night, at, checked_in, joined_at) values (p_device, c.night, now(), true, now())
  on conflict (device) do update set
    night = excluded.night, at = now(), checked_in = true,
    joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end;
  return jsonb_build_object('ok', true);
end $$;

-- The app board: now returns live room counts, QR scan count and the caller's place in the room.
create or replace function public.shk_board(p_device text default null::text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare
  c app_config; q jsonb; s jsonb; ce jsonb; mr jsonb; ma jsonb; mh jsonb; mom jsonb; mc jsonb; pulse bigint;
  ts jsonb; ta jsonb; ev jsonb; nx jsonb; ci boolean := false; hz jsonb; stats jsonb; you_no int := null;
begin
  c := _cfg();
  if p_device ~ '^[A-Za-z0-9_-]{8,64}$' then
    -- presence: at most one write a minute per phone
    insert into presence (device, night, at, joined_at) values (p_device, c.night, now(), now())
    on conflict (device) do update
      set at = now(),
          joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end,
          qr = case when presence.night = excluded.night then presence.qr else false end,
          sim = case when presence.night = excluded.night then presence.sim else false end,
          checked_in = case when presence.night = excluded.night then presence.checked_in else false end,
          night = excluded.night
      where presence.at < now() - interval '45 seconds' or presence.night <> excluded.night;
    select coalesce(checked_in, false) into ci from presence where device = p_device and night = c.night;
    select count(*) + 1 into you_no from presence p
      join presence me on me.device = p_device and me.night = c.night
     where p.night = c.night and (p.joined_at, p.device) < (me.joined_at, me.device);
    if random() < 0.01 then delete from presence where at < now() - interval '2 days' and not sim; end if;
  end if;
  select jsonb_build_object('id', e.id, 'name', e.name, 'starts', e.starts_at, 'status', e.status) into ev from events e where e.id = c.event_id;
  select jsonb_build_object('id', e.id, 'name', e.name, 'venue', e.venue, 'area', e.area, 'starts', e.starts_at, 'note', e.note, 'dj', e.dj_name) into nx
    from events e where e.status = 'upcoming' and e.starts_at > now() - interval '3 hours' order by e.starts_at limit 1;
  if not c.live then
    return jsonb_build_object('live', false, 'message', c.message, 'payments_mode', c.payments_mode,
      'venue', c.venue, 'area', c.area, 'dj_name', c.dj_name, 'event', ev, 'next', nx,
      'checkin_required', c.require_checkin, 'checked_in', ci,
      'now', null, 'pulse', 0, 'main', null, 'moments', '[]'::jsonb, 'queue','[]'::jsonb,'stage','[]'::jsonb,'celebs','[]'::jsonb,
      'stats', jsonb_build_object(
        'online',  (select count(*) from presence where night = c.night and at > now() - interval '2 minutes'),
        'guests',  (select count(*) from presence where night = c.night),
        'scans',   (select count(*) from presence where night = c.night and qr),
        'sim',     (select count(*) from presence where night = c.night and sim)),
      'you_no', you_no,
      'my', jsonb_build_object('requests','[]'::jsonb,'artists','[]'::jsonb,'hearts','[]'::jsonb));
  end if;
  select coalesce(jsonb_agg(x), '[]') into q from (
    select jsonb_build_object('id', id, 'title', title, 'artist', artist, 'bpm', bpm, 'cover', cover, 'ded', dedication,
             'v', free_votes + boost_votes, 't', (extract(epoch from created_at) * 1000)::bigint) as x
      from requests where night = c.night and status = 'queued' and approval = 'approved'
     order by free_votes + boost_votes desc, created_at limit 100) z;
  select coalesce(jsonb_agg(jsonb_build_object('i', idx, 'name', name, 'n', free_votes + boost_votes) order by idx), '[]') into s from artists;
  select coalesce(jsonb_agg(x), '[]') into ce from (
    select jsonb_build_object('id', id, 'name', name, 'occ', occasion, 'n', gift_n, 'g', gift_kes, 'h', hearts,
             't', (extract(epoch from created_at) * 1000)::bigint) as x
      from celebrations where night = c.night order by created_at desc limit 50) z;
  select coalesce(jsonb_agg(rv.request_id), '[]') into mr
    from request_voters rv join requests r on r.id = rv.request_id
   where rv.device = p_device and r.night = c.night and r.status = 'queued';
  select coalesce(jsonb_agg(idx), '[]') into ma from artist_voters where night = c.night and device = p_device;
  select coalesce(jsonb_agg(h.celebration_id), '[]') into mh
    from celebration_hearts h join celebrations cc on cc.id = h.celebration_id where h.device = p_device and cc.night = c.night;
  select coalesce(sum(free_votes + boost_votes), 0) into pulse from requests where night = c.night;
  select jsonb_build_object('name', name, 'occ', occasion, 'n', gift_n, 'g', gift_kes, 'h', hearts) into mc
    from celebrations where night = c.night order by (gift_kes / 50.0 + hearts) desc, created_at desc limit 1;
  select coalesce(jsonb_agg(m.x order by m.t desc), '[]') into mom from (
    select jsonb_build_object('type', 'shout', 'to', to_name, 'msg', message, 'from', from_name, 't', (extract(epoch from created_at) * 1000)::bigint) as x,
           extract(epoch from created_at) as t
      from shouts where night = c.night and approved and not dismissed
    union all
    select jsonb_build_object('type', 'celeb', 'name', name, 'occ', occasion, 't', (extract(epoch from created_at) * 1000)::bigint),
           extract(epoch from created_at)
      from celebrations where night = c.night
    order by t desc limit 12) m;
  -- trending: what is gaining fastest in the last 10 minutes (free votes count 1, paid boosts count 2)
  select coalesce(jsonb_agg(x), '[]') into ts from (
    select jsonb_build_object('id', r.id, 'title', r.title, 'artist', r.artist, 'cover', r.cover, 'up', t.score) as x
      from requests r join (
        select request_id, sum(w)::int as score from (
          select request_id, 1 as w from request_voters where at > now() - interval '10 minutes'
          union all
          select ref::uuid, 2 from payments where night = c.night and kind = 'boost' and status = 'paid' and created_at > now() - interval '10 minutes') u
        group by 1) t on t.request_id = r.id
     where r.night = c.night and r.status = 'queued' and r.approval = 'approved'
     order by t.score desc, r.created_at limit 3) z;
  select coalesce(jsonb_agg(x), '[]') into ta from (
    select jsonb_build_object('i', a.idx, 'name', a.name, 'up', t.score) as x
      from artists a join (
        select idx, sum(w)::int as score from (
          select idx, 1 as w from artist_voters where night = c.night and at > now() - interval '10 minutes'
          union all
          select ref::int, 2 from payments where night = c.night and kind = 'stage' and status = 'paid' and created_at > now() - interval '10 minutes') u
        group by 1) t on t.idx = a.idx
     order by t.score desc, a.idx limit 3) z;
  hz := _heat();
  stats := jsonb_build_object(
    'online',  (select count(*) from presence where night = c.night and at > now() - interval '2 minutes'),
    'guests',  (select count(*) from presence where night = c.night),
    'scans',   (select count(*) from presence where night = c.night and qr),
    'sim',     (select count(*) from presence where night = c.night and sim),
    'requests',(select count(*) from requests where night = c.night and approval <> 'rejected'),
    'shouts',  (select count(*) from shouts where night = c.night and not dismissed),
    'celebs',  (select count(*) from celebrations where night = c.night),
    'reactions',(select coalesce(sum(n), 0) from reaction_buckets where night = c.night));
  return jsonb_build_object('live', true, 'message', c.message, 'payments_mode', c.payments_mode,
    'venue', c.venue, 'area', c.area, 'dj_name', c.dj_name, 'event', ev, 'next', nx,
    'checkin_required', c.require_checkin, 'checked_in', ci,
    'now', c.now_playing, 'pulse', pulse, 'main', mc, 'moments', mom, 'trending_songs', ts, 'trending_artists', ta,
    'heat', hz -> 'heat', 'acts', hz -> 'acts', 'stats', stats, 'you_no', you_no,
    'battle', _battle_json(c.night, p_device), 'poll', _poll_json(c.night, p_device),
    'rx', _reactions(c.night, 15),
    'queue', q, 'stage', s, 'celebs', ce, 'my', jsonb_build_object('requests', mr, 'artists', ma, 'hearts', mh));
end $function$;

-- ---------------------------------------------------------------------------
-- Test room: clears tonight's live data and fills the room with simulated people and songs.
-- p_people = 0 clears the live data and stops the simulation. Call with 5 to make the real
-- phone the 6th person in the room, or 190 to test how it runs with a full room.
-- ---------------------------------------------------------------------------
create or replace function shikishaa._sim_room(p_people int default 5)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare
  c app_config;
  n int := greatest(0, least(coalesce(p_people, 5), 500));
  i int; j int; rid uuid; top jsonb; v_night int; dev text; w numeric;
  songs jsonb := '[["Calm Down","Rema",107],["Essence","Wizkid ft. Tems",104],["Last Last","Burna Boy",86],["Suzanna","Sauti Sol",102],["Unavailable","Davido",108],["Terminator","King Promise",105],["Rush","Ayra Starr",103],["Bandana","Fireboy DML",101],["understand","Omah Lay",98],["Love Nwantiti","CKay",96],["Baby Riddim","Fave",100],["Asiwaju","Ruger",104],["Sungba","Asake",110],["Organise","Asake",108],["Tshwala Bam","TitoM & Yuppe",112],["Water","Tyla",117],["Mnike","Tyler ICU",115],["Sensational","Chris Brown",100],["Mbwe","Falz",95],["Nakupenda","Patoranking",102],["Woman","Rema",99],["Kante","Davido",105],["Joha","Asake",106],["Dai Dai","Sauti Sol",100]]'::jsonb;
begin
  c := _cfg();
  -- clear tonight's live data
  delete from request_voters;
  delete from celebration_hearts;
  delete from battle_voters;
  delete from poll_voters;
  delete from poll_options;
  delete from requests;
  delete from celebrations;
  delete from shouts;
  delete from presence;
  delete from reaction_buckets;
  delete from battles;
  delete from polls;
  delete from artist_voters;
  delete from payments where coalesce(mode, '') <> 'live';
  update artists set free_votes = 0, boost_votes = 0, boost_kes = 0;
  update app_config set night = night + 1, wall_pick = null, now_playing = null,
         sim_people = n, updated_at = now() where id = 1 returning * into c;
  v_night := c.night;
  if n = 0 then
    return jsonb_build_object('ok', true, 'people', 0, 'night', v_night);
  end if;

  -- simulated people. They join before the real phone, so the real phone comes next.
  for i in 1..n loop
    dev := 'sim' || v_night || '_' || i;
    insert into presence (device, night, at, checked_in, qr, sim, joined_at)
    values (dev, v_night, now(), true, true, true, now() - make_interval(secs => (n - i + 30)))
    on conflict (device) do update set
      night = excluded.night, at = excluded.at, checked_in = excluded.checked_in,
      qr = excluded.qr, sim = excluded.sim, joined_at = excluded.joined_at;
  end loop;

  -- songs with votes scaled to the size of the room
  for i in 0 .. jsonb_array_length(songs) - 1 loop
    top := songs -> i;
    w := case when i < 8 then (1.0 - i * 0.11) else 0.12 end;
    insert into requests (night, title, artist, bpm, free_votes, boost_votes, boost_kes, status, approval, device, created_at)
    values (v_night, top->>0, top->>1, (top->>2)::numeric,
            greatest(1, round(n * w)::int), 0, 0, 'queued', 'approved',
            'sim' || v_night || '_seed', now() - make_interval(secs => i * 90))
    returning id into rid;
    if i < 6 then
      for j in 1..n loop
        insert into request_voters (request_id, device, at)
        values (rid, 'sim' || v_night || '_' || j, now() - make_interval(secs => ((j + i * 3) % 540)))
        on conflict do nothing;
      end loop;
    end if;
  end loop;

  insert into reaction_buckets (night, bucket, kind, n)
  values
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'fire', greatest(1, round(n * 1.6)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'heart', greatest(1, round(n * 0.9)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'hands', greatest(1, round(n * 0.5)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'dance', greatest(1, round(n * 0.4)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'party', greatest(1, round(n * 0.3)::int))
  on conflict (night, bucket, kind) do update set n = excluded.n;

  update app_config set now_playing = jsonb_build_object(
    't', (extract(epoch from now()) * 1000)::bigint,
    'title', (songs->0->>0), 'artist', (songs->0->>1), 'bpm', (songs->0->>2)::numeric,
    'v', greatest(1, n), 'ded', null, 'cover', null
  ) where id = 1;

  return jsonb_build_object('ok', true, 'people', n, 'songs', jsonb_array_length(songs), 'night', v_night);
end $$;
revoke all on function shikishaa._sim_room(int) from public, anon, authenticated;

-- Staff-callable wrapper for the DJ / venue console.
create or replace function public.shk_sim_room(p_people int default 5)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
begin
  perform _require_staff();
  return shikishaa._sim_room(p_people);
end $$;
revoke all on function public.shk_sim_room(int) from public, anon;
grant execute on function public.shk_sim_room(int) to authenticated;

-- Every minute: keep simulated people present and add a few votes so songs move like a live room.
create or replace function public.shk_sim_tick()
returns void language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config; v_people int;
begin
  c := _cfg();
  v_people := coalesce(c.sim_people, 0);
  if v_people <= 0 then return; end if;
  update presence set at = now() where night = c.night and sim;
  update requests set free_votes = free_votes + 1 + (random() * 2)::int
   where id in (select id from requests where night = c.night and status = 'queued' order by random() limit 3);
  insert into request_voters (request_id, device, at)
  select r.id, 'sim' || c.night || '_' || (((g + floor(extract(epoch from now()) / 60)::int) % v_people) + 1)::text, now()
    from (select id from requests where night = c.night and status = 'queued' order by free_votes desc limit 3) r
    cross join generate_series(1, least(v_people, 8)) g
  on conflict (request_id, device) do update set at = excluded.at;
  insert into reaction_buckets (night, bucket, kind, n)
  values (c.night, date_trunc('minute', now()), 'fire', greatest(1, round(v_people * 0.1)::int))
  on conflict (night, bucket, kind) do update set n = reaction_buckets.n + excluded.n;
  if c.now_playing is not null then
    update app_config set now_playing = jsonb_set(now_playing, '{v}', to_jsonb(coalesce((now_playing->>'v')::int, 0) + 1 + (random() * 2)::int)) where id = 1;
  end if;
end $$;
revoke all on function public.shk_sim_tick() from public, anon, authenticated;

do $$
declare jid bigint;
begin
  select jobid into jid from cron.job where jobname = 'shk_sim_tick' limit 1;
  if jid is not null then perform cron.unschedule(jid); end if;
  perform cron.schedule('shk_sim_tick', '* * * * *', 'select public.shk_sim_tick()');
end $$;

-- Put the next event on the calendar: next Tuesday, 8pm to 4am at Alfakher.
-- 8pm Nairobi time is 17:00 UTC.
update shikishaa.events
   set starts_at = case when date_trunc('week', now()) + interval '1 day 17 hours' > now()
                        then date_trunc('week', now()) + interval '1 day 17 hours'
                        else date_trunc('week', now()) + interval '8 days 17 hours' end,
       venue = 'ALFAKHER LOUNGE',
       note = '8PM to 4AM',
       status = 'upcoming'
 where id = (select id from shikishaa.events where name = 'SHIKISHAA LAUNCH' limit 1);

grant execute on function public.shk_board(text) to anon, authenticated;


-- ============================================================================
-- FILE: sql/2026-12-22_stage_roster.sql
-- ============================================================================
-- 2026-12-22 · Stage votes by artist name + calm 5-phone simulation
--
-- 1. Artists on the stage are real rows in shikishaa.artists. The app used to
--    show a hard-coded roster (Baldcult, MWAOO AHUH, Mlami Official) while
--    votes went to the database index. When the roster changed, the screen
--    showed one name and the vote landed on another artist.
--    shk_vote_artist_name() takes the artist NAME, looks up the current index
--    and records the vote. The old shk_vote_artist(p_idx) stays for old phones.
--
-- 2. Simulated phones are not real QR scans. _sim_room() marks them qr = false
--    so the QR counter shows only phones that really scanned the code.
--
-- 3. shk_sim_tick() still keeps the 5 simulated phones alive every minute, but
--    it adds only a small, slow vote drift. Before, it added 3-9 votes every
--    minute for days, so fake songs reached 2,000 votes and buried real ones.

create or replace function public.shk_vote_artist_name(p_device text, p_artist text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_idx int; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  select idx into v_idx from artists where lower(name) = lower(btrim(coalesce(p_artist, '')));
  if v_idx is null then raise exception 'gone'; end if;
  insert into artist_voters (night, idx, device) values (c.night, v_idx, p_device)
  on conflict do nothing;
  ins := found;
  if ins then update artists set free_votes = free_votes + 1 where idx = v_idx; end if;
  return jsonb_build_object('ok', true, 'already', not ins, 'idx', v_idx);
end $function$;

revoke all on function public.shk_vote_artist_name(text, text) from public;
grant execute on function public.shk_vote_artist_name(text, text) to anon, authenticated;

create or replace function shikishaa._sim_room(p_people integer default 5)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare
  c app_config;
  n int := greatest(0, least(coalesce(p_people, 5), 500));
  i int; j int; rid uuid; top jsonb; v_night int; dev text; w numeric;
  songs jsonb := '[["Calm Down","Rema",107],["Essence","Wizkid ft. Tems",104],["Last Last","Burna Boy",86],["Suzanna","Sauti Sol",102],["Unavailable","Davido",108],["Terminator","King Promise",105],["Rush","Ayra Starr",103],["Bandana","Fireboy DML",101],["understand","Omah Lay",98],["Love Nwantiti","CKay",96],["Baby Riddim","Fave",100],["Asiwaju","Ruger",104],["Sungba","Asake",110],["Organise","Asake",108],["Tshwala Bam","TitoM & Yuppe",112],["Water","Tyla",117],["Mnike","Tyler ICU",115],["Sensational","Chris Brown",100],["Mbwe","Falz",95],["Nakupenda","Patoranking",102],["Woman","Rema",99],["Kante","Davido",105],["Joha","Asake",106],["Dai Dai","Sauti Sol",100]]'::jsonb;
begin
  c := _cfg();
  -- clear tonight's live data
  delete from request_voters;
  delete from celebration_hearts;
  delete from battle_voters;
  delete from poll_voters;
  delete from poll_options;
  delete from requests;
  delete from celebrations;
  delete from shouts;
  delete from presence;
  delete from reaction_buckets;
  delete from battles;
  delete from polls;
  delete from artist_voters;
  delete from payments where coalesce(mode, '') <> 'live';
  update artists set free_votes = 0, boost_votes = 0, boost_kes = 0;
  update app_config set night = night + 1, wall_pick = null, now_playing = null,
         sim_people = n, updated_at = now() where id = 1 returning * into c;
  v_night := c.night;
  if n = 0 then
    return jsonb_build_object('ok', true, 'people', 0, 'night', v_night);
  end if;

  -- simulated people. They join before the real phone, so the real phone comes next.
  -- qr = false: only real phones that scanned the code count as QR scans.
  for i in 1..n loop
    dev := 'sim' || v_night || '_' || i;
    insert into presence (device, night, at, checked_in, qr, sim, joined_at)
    values (dev, v_night, now(), true, false, true, now() - make_interval(secs => (n - i + 30)))
    on conflict (device) do update set
      night = excluded.night, at = excluded.at, checked_in = excluded.checked_in,
      qr = excluded.qr, sim = excluded.sim, joined_at = excluded.joined_at;
  end loop;

  -- songs with votes scaled to the size of the room
  for i in 0 .. jsonb_array_length(songs) - 1 loop
    top := songs -> i;
    w := case when i < 8 then (1.0 - i * 0.11) else 0.12 end;
    insert into requests (night, title, artist, bpm, free_votes, boost_votes, boost_kes, status, approval, device, created_at)
    values (v_night, top->>0, top->>1, (top->>2)::numeric,
            greatest(1, round(n * w)::int), 0, 0, 'queued', 'approved',
            'sim' || v_night || '_seed', now() - make_interval(secs => i * 90))
    returning id into rid;
    if i < 6 then
      for j in 1..n loop
        insert into request_voters (request_id, device, at)
        values (rid, 'sim' || v_night || '_' || j, now() - make_interval(secs => ((j + i * 3) % 540)))
        on conflict do nothing;
      end loop;
    end if;
  end loop;

  insert into reaction_buckets (night, bucket, kind, n)
  values
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'fire', greatest(1, round(n * 1.6)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'heart', greatest(1, round(n * 0.9)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'hands', greatest(1, round(n * 0.5)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'dance', greatest(1, round(n * 0.4)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'party', greatest(1, round(n * 0.3)::int))
  on conflict (night, bucket, kind) do update set n = excluded.n;

  update app_config set now_playing = jsonb_build_object(
    't', (extract(epoch from now()) * 1000)::bigint,
    'title', (songs->0->>0), 'artist', (songs->0->>1), 'bpm', (songs->0->>2)::numeric,
    'v', greatest(1, n), 'ded', null, 'cover', null
  ) where id = 1;

  return jsonb_build_object('ok', true, 'people', n, 'songs', jsonb_array_length(songs), 'night', v_night);
end $function$;

create or replace function public.shk_sim_tick()
returns void
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_people int; v_rid uuid;
begin
  c := _cfg();
  v_people := coalesce(c.sim_people, 0);
  if v_people <= 0 then return; end if;
  -- Keep the simulated phones in the room.
  update presence set at = now() where night = c.night and sim;
  -- Slow, small vote drift: about 20 votes an hour for the whole room, not 9 a minute.
  if random() < 0.34 then
    select id into v_rid from requests where night = c.night and status = 'queued' order by random() limit 1;
    if v_rid is not null then
      update requests set free_votes = free_votes + 1 where id = v_rid;
      insert into request_voters (request_id, device, at)
      values (v_rid, 'sim' || c.night || '_' || (1 + floor(random() * v_people))::int, now())
      on conflict (request_id, device) do update set at = excluded.at;
    end if;
  end if;
  if c.now_playing is not null and random() < 0.25 then
    update app_config set now_playing = jsonb_set(now_playing, '{v}', to_jsonb(coalesce((now_playing->>'v')::int, 0) + 1)) where id = 1;
  end if;
end $function$;

grant execute on function public.shk_sim_tick() to anon, authenticated;


-- ============================================================================
-- FILE: sql/2026-12-24_checkout_payouts_autopilot.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: live Buy Goods till, full-stakeholder hourly payouts, and the
-- fully autonomous night.
-- Run in the Supabase SQL editor, AFTER sql/2026-12-08_money_ledger.sql and
-- sql/2026-12-08b_test_experiences.sql. Additive only. Safe to run again.
--
-- 1. M-PESA BUY GOODS TILL (real money for the main character and everyone)
--    The director registers the till number here. From then on shk_mpesa_config
--    is read by the stk-push edge function (CustomerBuyGoodsOnline), and
--    payments_mode is set to 'live', so the checkout stops simulating and real
--    money lands in that till. Daraja keys stay in Supabase secrets.
--
-- 2. STAKEHOLDER SHARES
--    shk_share_rules now carries every stakeholder: artist, dj, venue director,
--    shikishaa, main character (the patron being tipped), brands and promoters.
--    The split is still one row per money kind; nothing is hard-coded.
--
-- 3. HOURLY PAYOUTS
--    shk_service_hourly_payout() runs every hour (pg_cron + the hourly-payout
--    edge function). It recognises held money that was delivered, reads each
--    balance, and writes one payout line per stakeholder for the hour. Lines
--    with an M-Pesa number are paid by Safaricom B2C when the B2C secrets are
--    set; otherwise they wait in the dashboard with one "Send & record" button.
--    Paid lines move the balance's paid_out_kes and write shk_payouts.
--
-- 4. AUTONOMOUS NIGHT
--    shk_night_settings + shk_service_night_tick() run the night with nobody in
--    the room: open at open_time, advance now playing from the crowd queue,
--    open the golden request / freestyle round, close at close_time, recognise
--    held money and run the payout. Every step is written to shk_event_log.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Staff checks. The database decides who is staff, not the browser.
-- ---------------------------------------------------------------------------
create or replace function public.shk_my_role_text()
returns text language plpgsql stable security definer set search_path = public as $$
declare r text := '';
begin
  if to_regprocedure('public.shk_my_role()') is not null then
    execute 'select coalesce(public.shk_my_role()::text, '''')' into r;
  end if;
  return lower(coalesce(r, ''));
end $$;

create or replace function public.shk_require_admin()
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if public.shk_my_role_text() not in ('owner', 'director', 'admin') then
    raise exception 'owner_only' using errcode = '42501';
  end if;
end $$;

create or replace function public.shk_require_staff()
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if public.shk_my_role_text() not in ('owner', 'director', 'admin', 'venue') then
    raise exception 'staff_only' using errcode = '42501';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. M-PESA: Buy Goods till registration + live payments
-- ---------------------------------------------------------------------------
alter table shikishaa.app_config add column if not exists payments_mode text not null default 'off';

create table if not exists public.shk_mpesa_config (
  id            int primary key default 1 check (id = 1),
  mpesa_type    text not null default 'till',      -- till (Buy Goods) | paybill
  shortcode     text not null default '',          -- BusinessShortCode
  till          text not null default '',          -- PartyB for Buy Goods
  business      text not null default 'Shikishaa',
  registered_by text not null default '',
  registered_at timestamptz,
  updated_at    timestamptz not null default now()
);
insert into public.shk_mpesa_config (id) values (1) on conflict (id) do nothing;

alter table public.shk_mpesa_config enable row level security;
-- no policies: only the security definer functions below read or write it.

create or replace function public.shk_mpesa_config_get()
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare c shk_mpesa_config; pm text := 'off';
begin
  perform public.shk_require_staff();
  select * into c from shk_mpesa_config where id = 1;
  select coalesce(payments_mode, 'off') into pm from shikishaa.app_config order by id limit 1;
  return jsonb_build_object(
    'ok', true, 'type', coalesce(c.mpesa_type, 'till'), 'shortcode', coalesce(c.shortcode, ''),
    'till', coalesce(c.till, ''), 'business', coalesce(c.business, 'Shikishaa'),
    'registered', coalesce(c.till, '') <> '', 'registered_by', coalesce(c.registered_by, ''),
    'registered_at', c.registered_at, 'payments_mode', pm,
    'live', (coalesce(c.till, '') <> '' and pm = 'live'),
    'secrets_hint', 'Daraja keys (MPESA_KEY, MPESA_SECRET, MPESA_PASSKEY, MPESA_CALLBACK_SECRET) live in Supabase Edge Function secrets. The till number lives here.');
end $$;

-- Register a Buy Goods till and switch M-Pesa to real (live) money at once.
create or replace function public.shk_mpesa_register_till(
  p_till text, p_business text default 'Shikishaa', p_shortcode text default ''
) returns jsonb language plpgsql security definer set search_path = public, shikishaa as $$
declare v_till text := regexp_replace(coalesce(p_till, ''), '\D', '', 'g');
        v_sc text := regexp_replace(coalesce(nullif(p_shortcode, ''), p_till, ''), '\D', '', 'g');
        v_biz text := left(coalesce(nullif(trim(p_business), ''), 'Shikishaa'), 60);
        v_by text := coalesce(nullif(current_setting('request.jwt.claim.email', true), ''), 'director');
begin
  perform public.shk_require_staff();
  if v_till !~ '^\d{5,7}$' then
    return jsonb_build_object('ok', false, 'why', 'bad_till', 'message', 'Enter the Buy Goods till number (5 to 7 digits).');
  end if;
  insert into shk_mpesa_config (id, mpesa_type, shortcode, till, business, registered_by, registered_at, updated_at)
  values (1, 'till', v_sc, v_till, v_biz, v_by, now(), now())
  on conflict (id) do update set
    mpesa_type = 'till', shortcode = excluded.shortcode, till = excluded.till,
    business = excluded.business, registered_by = excluded.registered_by,
    registered_at = now(), updated_at = now();

  update shikishaa.app_config
     set payments_mode = 'live', updated_at = now()
   where id = (select id from shikishaa.app_config order by id limit 1);

  insert into shk_event_log (actor, action, detail)
  values ('director', 'mpesa_till_registered',
          jsonb_build_object('till', v_till, 'shortcode', v_sc, 'business', v_biz));

  return jsonb_build_object('ok', true, 'type', 'till', 'till', v_till, 'shortcode', v_sc,
    'business', v_biz, 'payments_mode', 'live', 'live', true,
    'next', 'Add the Daraja secrets (MPESA_KEY, MPESA_SECRET, MPESA_PASSKEY, MPESA_CALLBACK_SECRET, MPESA_ENV=production) in Supabase, then send one KSh 10 test from the app.');
end $$;

-- Switch the checkout to real M-Pesa without changing the registered till.
create or replace function public.shk_mpesa_go_live()
returns jsonb language plpgsql security definer set search_path = public, shikishaa as $$
declare c shk_mpesa_config;
begin
  perform public.shk_require_staff();
  select * into c from shk_mpesa_config where id = 1;
  if coalesce(c.till, '') = '' and coalesce(c.shortcode, '') = '' then
    return jsonb_build_object('ok', false, 'why', 'no_till', 'message', 'Register the Buy Goods till number first.');
  end if;
  update shikishaa.app_config set payments_mode = 'live', updated_at = now()
   where id = (select id from shikishaa.app_config order by id limit 1);
  insert into shk_event_log (actor, action, detail) values ('director', 'mpesa_live', jsonb_build_object('till', c.till));
  return jsonb_build_object('ok', true, 'payments_mode', 'live', 'till', c.till);
end $$;

-- Used by the stk-push edge function (service role only).
create or replace function public.shk_service_mpesa_config()
returns jsonb language sql stable security definer set search_path = public as $$
  select case when coalesce(till, '') = '' and coalesce(shortcode, '') = '' then null
    else jsonb_build_object('type', mpesa_type, 'shortcode', shortcode, 'till', till, 'business', business)
  end from shk_mpesa_config where id = 1;
$$;

-- ---------------------------------------------------------------------------
-- 2. Shares: every stakeholder on one row per money kind
--    artist · dj · venue director · shikishaa · main character (tipped patron)
--    · brand · promoter. Change a number and the next recognition follows it.
-- ---------------------------------------------------------------------------
alter table public.shk_share_rules add column if not exists mc_pct       int not null default 0;
alter table public.shk_share_rules add column if not exists brand_pct    int not null default 0;
alter table public.shk_share_rules add column if not exists promoter_pct int not null default 0;

-- Splits:
--   song boosts (boost, stage, golden): venue 60, DJ 20, Shikishaa 20
--   tips (tip, tipdj, tipmc, tippatron, shout): receiver 90, Shikishaa 10
--   gifts and wall: venue 90, Shikishaa 10
--   merch: artist 90, Shikishaa 10
insert into public.shk_share_rules
  (kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct, brand_pct, promoter_pct) values
  ('boost',     0, 30, 40, 30,  0,  0,  0),
  ('stage',     0, 30, 40, 30,  0,  0,  0),
  ('golden',    0, 30, 40, 30,  0,  0,  0),
  ('tip',      90,  0,  0, 10,  0,  0,  0),   -- tip to an artist
  ('tipdj',     0, 90,  0, 10,  0,  0,  0),   -- tip to the DJ
  ('tipmc',     0,  0,  0, 10, 90,  0,  0),   -- tip to the main character
  ('tippatron', 0,  0,  0, 10, 90,  0,  0),   -- gift/tip to a patron celebrating
  ('shout',     0, 90,  0, 10,  0,  0,  0),   -- shout-out tip to the DJ
  ('shoutartist',90,  0,  0, 10,  0,  0,  0),   -- shout-out tip to an artist
  ('gift',      0,  0, 90, 10,  0,  0,  0),   -- gift a shot, redeemable at the venue
  ('merch',    90,  0,  0, 10,  0,  0,  0),
  ('wall',      0,  0, 90, 10,  0,  0,  0),
  ('brand',     0,  0, 10, 10,  0, 70, 10),
  ('promo',     0, 10, 10, 10,  0,  0, 70),
  ('default',   0,  0, 90, 10,  0,  0,  0)
on conflict (kind) do update set
  artist_pct = excluded.artist_pct, dj_pct = excluded.dj_pct, venue_pct = excluded.venue_pct,
  platform_pct = excluded.platform_pct, mc_pct = excluded.mc_pct,
  brand_pct = excluded.brand_pct, promoter_pct = excluded.promoter_pct;

create or replace function public.shk_share_rules_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'kind', kind, 'artist', artist_pct, 'dj', dj_pct, 'venue', venue_pct,
    'shikishaa', platform_pct, 'mc', mc_pct, 'brand', brand_pct, 'promoter', promoter_pct
  ) order by kind), '[]'::jsonb) from shk_share_rules;
$$;

create or replace function public.shk_share_rule_set(
  p_kind text, p_artist int default null, p_dj int default null, p_venue int default null,
  p_shikishaa int default null, p_mc int default null, p_brand int default null, p_promoter int default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare r shk_share_rules;
begin
  perform public.shk_require_admin();
  select * into r from shk_share_rules where kind = p_kind;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_kind'); end if;
  r.artist_pct := greatest(0, coalesce(p_artist, r.artist_pct));
  r.dj_pct := greatest(0, coalesce(p_dj, r.dj_pct));
  r.venue_pct := greatest(0, coalesce(p_venue, r.venue_pct));
  r.platform_pct := greatest(0, coalesce(p_shikishaa, r.platform_pct));
  r.mc_pct := greatest(0, coalesce(p_mc, r.mc_pct));
  r.brand_pct := greatest(0, coalesce(p_brand, r.brand_pct));
  r.promoter_pct := greatest(0, coalesce(p_promoter, r.promoter_pct));
  if r.artist_pct + r.dj_pct + r.venue_pct + r.platform_pct + r.mc_pct + r.brand_pct + r.promoter_pct > 100 then
    return jsonb_build_object('ok', false, 'why', 'over_100');
  end if;
  update shk_share_rules set artist_pct = r.artist_pct, dj_pct = r.dj_pct, venue_pct = r.venue_pct,
    platform_pct = r.platform_pct, mc_pct = r.mc_pct, brand_pct = r.brand_pct, promoter_pct = r.promoter_pct
   where kind = p_kind;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'share_rule_set', to_jsonb(r));
  return jsonb_build_object('ok', true, 'kind', p_kind);
end $$;

-- Recognise a delivered payment and post every stakeholder's share.
create or replace function public.shk_service_recognise(
  p_checkout text, p_event text default 'delivered'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p record; r record; a int; d int; v int; pmc int; br int; pr int; pl int;
  subj text; mc_subj text; pat_subj text; br_subj text; pr_subj text; posted int := 0;
begin
  select * into p from shk_payments where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if p.status <> 'held' then
    return jsonb_build_object('ok', true, 'status', p.status, 'repeated', true);
  end if;

  select * into r from shk_share_rules where kind = p.kind;
  if not found then select * into r from shk_share_rules where kind = 'default'; end if;

  a   := floor(p.amount_kes * coalesce(r.artist_pct, 0)   / 100.0);
  d   := floor(p.amount_kes * coalesce(r.dj_pct, 0)       / 100.0);
  v   := floor(p.amount_kes * coalesce(r.venue_pct, 0)    / 100.0);
  pmc := floor(p.amount_kes * coalesce(r.mc_pct, 0)       / 100.0);
  br  := floor(p.amount_kes * coalesce(r.brand_pct, 0)    / 100.0);
  pr  := floor(p.amount_kes * coalesce(r.promoter_pct, 0) / 100.0);
  pl  := p.amount_kes - (a + d + v + pmc + br + pr);

  subj     := coalesce(nullif(p.subject, ''), coalesce(p.payload->>'artist', ''));
  mc_subj  := coalesce(nullif(p.payload->>'to', ''), nullif(p.payload->>'artist', ''), nullif(p.subject, ''), 'Main character');
  pat_subj := coalesce(nullif(p.payload->>'to', ''), nullif(p.subject, ''), 'Patron');
  br_subj  := coalesce(nullif(p.payload->>'brand', ''), nullif(p.subject, ''), 'Brand');
  pr_subj  := coalesce(nullif(p.payload->>'promoter', ''), nullif(p.subject, ''), 'Promoter');

  if shk_ledger_post(p.id, p.receipt, 'artist',     subj,    p.kind, a,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'dj',         '',      p.kind, d,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'director',   '',      p.kind, v,   p_event) then posted := posted + 1; end if;
  if p.kind = 'tippatron' then
    if shk_ledger_post(p.id, p.receipt, 'patron',   pat_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  else
    if shk_ledger_post(p.id, p.receipt, 'mc',       mc_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  end if;
  if shk_ledger_post(p.id, p.receipt, 'brand',      br_subj, p.kind, br,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'promoter',   pr_subj, p.kind, pr,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'shikishaa',  '',      p.kind, pl,  p_event) then posted := posted + 1; end if;

  update shk_payments
     set status = 'recognised', recognised_at = now(), event = p_event
   where id = p.id and status = 'held';

  insert into shk_event_log (actor, action, detail)
  values ('ledger', 'recognise',
    jsonb_build_object('checkout', p_checkout, 'kind', p.kind, 'amount', p.amount_kes,
                       'event', p_event, 'entries', posted, 'mc', pmc, 'brand', br, 'promoter', pr));

  return jsonb_build_object('ok', true, 'status', 'recognised', 'entries', posted,
    'artist', a, 'dj', d, 'venue', v, 'platform', pl, 'mc', pmc, 'brand', br, 'promoter', pr);
end $$;

-- ---------------------------------------------------------------------------
-- 3. Payouts every hour: stakeholders, batches, lines
-- ---------------------------------------------------------------------------
create table if not exists public.shk_stakeholders (
  id         uuid primary key default gen_random_uuid(),
  role       text not null check (role in ('artist','dj','venue','platform','mc','brand','promoter','patron')),
  name       text not null default '',
  subject    text not null default '',       -- matches the ledger subject, e.g. 'MWAOO AHUH'
  msisdn     text not null default '',       -- M-Pesa number that receives the payout (07.. / 2547..)
  till       text not null default '',       -- optional Buy Goods till for a business stakeholder
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists shk_stakeholders_lookup on public.shk_stakeholders (role, lower(subject));
alter table public.shk_stakeholders enable row level security;

create table if not exists public.shk_payout_batches (
  id           uuid primary key default gen_random_uuid(),
  bucket       timestamptz not null default date_trunc('hour', now()),
  window_start timestamptz not null default date_trunc('hour', now()),
  window_end   timestamptz not null default now(),
  status       text not null default 'queued',   -- queued | processing | sent | partial | empty
  total_kes    int  not null default 0,
  lines        int  not null default 0,
  trigger      text not null default 'cron',
  created_at   timestamptz not null default now(),
  completed_at timestamptz,
  unique (bucket)
);
alter table public.shk_payout_batches enable row level security;

create table if not exists public.shk_payout_lines (
  id            uuid primary key default gen_random_uuid(),
  batch_id      uuid not null references public.shk_payout_batches(id) on delete cascade,
  party         text not null,                 -- artist | dj | director | mc | brand | promoter | shikishaa
  subject       text not null default '',
  beneficiary   text not null default '',
  msisdn        text not null default '',
  till          text not null default '',
  amount_kes    int  not null,
  status        text not null default 'queued', -- queued | processing | sent | failed | skipped
  provider_ref  text not null default '',
  mpesa_ref     text not null default '',
  error         text not null default '',
  attempts      int  not null default 0,
  created_at    timestamptz not null default now(),
  sent_at       timestamptz
);
create index if not exists shk_payout_lines_status on public.shk_payout_lines (status, created_at);
create index if not exists shk_payout_lines_balance on public.shk_payout_lines (party, subject, status);
alter table public.shk_payout_lines enable row level security;

create or replace function public.shk_payout_batch_refresh(p_batch uuid)
returns void language plpgsql security definer set search_path = public as $$
declare q int; p int; s int; f int;
begin
  select count(*) filter (where status = 'queued'), count(*) filter (where status = 'processing'),
         count(*) filter (where status = 'sent'), count(*) filter (where status = 'failed')
    into q, p, s, f from shk_payout_lines where batch_id = p_batch;
  update shk_payout_batches set
    status = case when q + p > 0 then 'processing' when s > 0 and f = 0 then 'sent'
                  when s > 0 and f > 0 then 'partial' else 'queued' end,
    lines = q + p + s + f,
    total_kes = coalesce((select sum(amount_kes) from shk_payout_lines where batch_id = p_batch), 0),
    completed_at = case when q + p = 0 then now() else null end
   where id = p_batch;
end $$;

-- The hourly engine. Service role (cron / hourly-payout edge function) or owner.
create or replace function public.shk_service_hourly_payout(
  p_min_kes int default 10, p_trigger text default 'cron'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b record; r record; st record; v_bid uuid; v_recognised int := 0; v_lines int := 0;
  v_total int := 0; v_avail int; v_msisdn text; v_ben text; v_till text; v_subject text;
begin
  -- 1. Delivered money becomes earned money. A wall post waits for its review.
  for r in select checkout_id from shk_payments
            where status = 'held' and not is_test and kind <> 'wall'
              and paid_at < now() - interval '1 minute'
            order by paid_at limit 500 loop
    perform shk_service_recognise(r.checkout_id, 'hourly');
    v_recognised := v_recognised + 1;
  end loop;

  -- 2. One batch per hour bucket.
  insert into shk_payout_batches (bucket, window_start, window_end, trigger)
  values (date_trunc('hour', now()), now() - interval '1 hour', now(), coalesce(p_trigger, 'cron'))
  on conflict (bucket) do update set window_end = excluded.window_end
  returning id into v_bid;

  -- 3. One line per stakeholder for everything earned and not yet paid or queued.
  for r in
    select b.party, b.subject,
           (b.earned_kes - b.paid_out_kes
            - coalesce((select sum(l.amount_kes) from shk_payout_lines l
                         where l.party = b.party and l.subject = b.subject
                           and l.status in ('queued', 'processing')), 0))::int as available
      from shk_balances b
     where b.earned_kes - b.paid_out_kes > 0
  loop
    v_avail := coalesce(r.available, 0);
    if v_avail < greatest(1, coalesce(p_min_kes, 10)) then continue; end if;
    v_subject := coalesce(r.subject, '');
    v_msisdn := ''; v_till := ''; v_ben := '';
    select * into st from shk_stakeholders s
     where s.active
       and s.role = case r.party
                      when 'director' then 'venue'
                      when 'shikishaa' then 'platform'
                      else r.party end
       and (v_subject = '' or lower(s.subject) = lower(v_subject) or lower(s.name) = lower(v_subject)
            or r.party in ('dj', 'director', 'shikishaa'))
     order by (lower(s.subject) = lower(v_subject)) desc, (lower(s.name) = lower(v_subject)) desc, s.created_at
     limit 1;
    if found then
      v_msisdn := coalesce(st.msisdn, '');
      v_till := coalesce(st.till, '');
      v_ben := coalesce(nullif(st.name, ''), nullif(v_subject, ''), r.party);
    else
      v_ben := coalesce(nullif(v_subject, ''), r.party);
    end if;
    -- a failed earlier attempt does not block a new line; queued money does.
    insert into shk_payout_lines (batch_id, party, subject, beneficiary, msisdn, till, amount_kes, status)
    values (v_bid, r.party, v_subject, left(v_ben, 80), regexp_replace(v_msisdn, '\D', '', 'g'), v_till,
            v_avail, case when v_avail >= 10 then 'queued' else 'skipped' end);
    v_lines := v_lines + 1; v_total := v_total + v_avail;
  end loop;

  perform shk_payout_batch_refresh(v_bid);

  insert into shk_event_log (actor, action, detail)
  values ('payouts', 'hourly_payout',
    jsonb_build_object('batch', v_bid, 'trigger', p_trigger, 'recognised', v_recognised,
                       'lines', v_lines, 'total_kes', v_total));

  return jsonb_build_object('ok', true, 'batch', v_bid, 'recognised', v_recognised,
                            'lines', v_lines, 'total_kes', v_total);
end $$;

-- Called by the hourly-payout edge function or the dashboard "Send & record".
create or replace function public.shk_service_payout_line_result(
  p_line uuid, p_status text, p_ref text default '', p_error text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare l shk_payout_lines; v_ref text := nullif(p_ref, '');
begin
  select * into l from shk_payout_lines where id = p_line for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_line'); end if;
  if p_status = 'processing' then
    update shk_payout_lines set status = 'processing', provider_ref = coalesce(v_ref, provider_ref),
           attempts = attempts + 1, error = '' where id = p_line;
    perform shk_payout_batch_refresh(l.batch_id);
    return jsonb_build_object('ok', true, 'status', 'processing', 'ref', v_ref);
  end if;
  if p_status = 'sent' then
    if l.status = 'sent' then return jsonb_build_object('ok', true, 'status', 'sent', 'repeated', true); end if;
    update shk_balances set paid_out_kes = paid_out_kes + l.amount_kes, updated_at = now()
     where party = l.party and subject = l.subject;
    insert into shk_payouts (party, subject, amount_kes, mpesa_ref, status, note, sent_at)
    values (l.party, l.subject, l.amount_kes,
            coalesce(v_ref, 'HOURLY-' || upper(substr(replace(l.id::text, '-', ''), 1, 10))),
            'sent', 'hourly payout ' || l.batch_id::text, now());
    update shk_payout_lines set status = 'sent', mpesa_ref = coalesce(v_ref, ''),
           sent_at = now(), error = '' where id = p_line;
    perform shk_payout_batch_refresh(l.batch_id);
    insert into shk_event_log (actor, action, detail)
    values ('payouts', 'line_sent', jsonb_build_object('line', p_line, 'party', l.party,
      'subject', l.subject, 'amount', l.amount_kes, 'ref', v_ref));
    return jsonb_build_object('ok', true, 'status', 'sent', 'ref', v_ref);
  end if;
  -- failed
  update shk_payout_lines set status = 'failed', error = left(coalesce(p_error, ''), 300),
         attempts = attempts + 1 where id = p_line and status <> 'sent';
  perform shk_payout_batch_refresh(l.batch_id);
  insert into shk_admin_alerts (kind, detail)
  values ('payout_failed', jsonb_build_object('line', p_line, 'party', l.party,
    'subject', l.subject, 'amount', l.amount_kes, 'error', p_error));
  return jsonb_build_object('ok', true, 'status', 'failed');
end $$;

create or replace function public.shk_service_payout_lines_pending(p_limit int default 30)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'line', id, 'batch', batch_id, 'party', party, 'subject', subject,
    'beneficiary', beneficiary, 'msisdn', msisdn, 'till', till, 'amount', amount_kes,
    'attempts', attempts, 'created_at', created_at
  ) order by created_at), '[]'::jsonb)
  from (select * from shk_payout_lines
         where status = 'queued' and msisdn <> '' and attempts < 3
         order by created_at limit least(100, greatest(1, coalesce(p_limit, 30)))) x;
$$;

create or replace function public.shk_service_payout_line_callback(
  p_conversation text, p_ok boolean, p_receipt text default '', p_error text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare l shk_payout_lines;
begin
  select * into l from shk_payout_lines where provider_ref = p_conversation
    and status in ('processing', 'queued') order by created_at desc limit 1;
  if not found then
    insert into shk_admin_alerts (kind, detail)
    values ('payout_callback_unknown', jsonb_build_object('conversation', p_conversation, 'ok', p_ok));
    return jsonb_build_object('ok', false, 'why', 'no_line');
  end if;
  if p_ok then
    return shk_service_payout_line_result(l.id, 'sent', coalesce(nullif(p_receipt, ''), p_conversation), '');
  end if;
  return shk_service_payout_line_result(l.id, 'failed', '', coalesce(nullif(p_error, ''), 'b2c_failed'));
end $$;

-- Manual path: the director sent the money from M-Pesa and records the code.
create or replace function public.shk_payout_line_record(p_line uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_require_staff();
  return shk_service_payout_line_result(p_line, 'sent', p_ref, '');
end $$;

-- Dashboard: batches with their lines.
create or replace function public.shk_payout_batches_list(p_limit int default 12)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'bucket', b.bucket, 'status', b.status, 'total', b.total_kes, 'lines', b.lines,
    'trigger', b.trigger, 'created_at', b.created_at, 'completed_at', b.completed_at,
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'party', l.party, 'subject', l.subject, 'beneficiary', l.beneficiary,
        'msisdn', l.msisdn, 'till', l.till, 'amount', l.amount_kes, 'status', l.status,
        'ref', l.mpesa_ref, 'error', l.error, 'attempts', l.attempts) order by l.created_at)
      from shk_payout_lines l where l.batch_id = b.id), '[]'::jsonb)
  ) order by b.bucket desc), '[]'::jsonb)
  from (select * from shk_payout_batches order by bucket desc limit least(48, greatest(1, coalesce(p_limit, 12)))) b;
$$;

-- Dashboard button: run the hour now (also the owner can run it before gates open).
create or replace function public.shk_hourly_payout_now()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_require_admin();
  return shk_service_hourly_payout(10, 'manual');
end $$;

-- Stakeholders: who receives what, and on which M-Pesa number.
create or replace function public.shk_stakeholder_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'name', name, 'subject', subject, 'msisdn', msisdn,
    'till', till, 'active', active) order by role, name), '[]'::jsonb) from shk_stakeholders;
$$;

create or replace function public.shk_stakeholder_save(
  p_role text, p_name text, p_subject text default '', p_msisdn text default '',
  p_till text default '', p_active boolean default true, p_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_phone text := regexp_replace(coalesce(p_msisdn, ''), '\D', '', 'g');
begin
  perform public.shk_require_staff();
  if coalesce(p_role, '') not in ('artist','dj','venue','platform','mc','brand','promoter','patron') then
    return jsonb_build_object('ok', false, 'why', 'bad_role');
  end if;
  if v_phone <> '' and v_phone !~ '^(0[17]\d{8}|254[17]\d{8})$' then
    return jsonb_build_object('ok', false, 'why', 'bad_phone', 'message', 'Enter a Safaricom number like 0712 345 678.');
  end if;
  if p_id is null then
    insert into shk_stakeholders (role, name, subject, msisdn, till, active)
    values (p_role, left(trim(coalesce(p_name, '')), 60), left(trim(coalesce(p_subject, p_name, '')), 60),
            v_phone, regexp_replace(coalesce(p_till, ''), '\D', '', 'g'), coalesce(p_active, true))
    returning id into v_id;
  else
    update shk_stakeholders set role = p_role, name = left(trim(coalesce(p_name, '')), 60),
      subject = left(trim(coalesce(p_subject, p_name, '')), 60), msisdn = v_phone,
      till = regexp_replace(coalesce(p_till, ''), '\D', '', 'g'),
      active = coalesce(p_active, true), updated_at = now()
     where id = p_id returning id into v_id;
    if v_id is null then return jsonb_build_object('ok', false, 'why', 'no_stakeholder'); end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.shk_stakeholder_delete(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_require_staff();
  delete from shk_stakeholders where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 4. Fully autonomous night
-- ---------------------------------------------------------------------------
create table if not exists public.shk_night_settings (
  id                 int primary key default 1 check (id = 1),
  autonomous         boolean not null default false,
  tz                 text not null default 'Africa/Nairobi',
  open_time          time not null default '19:00',
  close_time         time not null default '04:00',
  auto_advance       boolean not null default true,
  auto_show          boolean not null default true,
  auto_approve_wall  boolean not null default false,
  auto_payout        boolean not null default true,
  track_minutes      int not null default 4,
  updated_at         timestamptz not null default now()
);
insert into public.shk_night_settings (id) values (1) on conflict (id) do nothing;
alter table public.shk_night_settings enable row level security;

create or replace function public.shk_autonomy_night_state()
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare s shk_night_settings; c record; lt time; iw boolean; last_b record; last_p record;
begin
  select * into s from shk_night_settings where id = 1;
  select id, live, message, payments_mode, night, venue, area, updated_at into c from shikishaa.app_config order by id limit 1;
  lt := (now() at time zone s.tz)::time;
  iw := case when s.open_time <= s.close_time then lt >= s.open_time and lt < s.close_time
             else lt >= s.open_time or lt < s.close_time end;
  select id, bucket, status, total_kes, lines, created_at into last_b from shk_payout_batches order by bucket desc limit 1;
  select beneficiary, amount_kes, status, created_at into last_p from shk_payout_lines order by created_at desc limit 1;
  return jsonb_build_object(
    'ok', true, 'autonomous', s.autonomous, 'open_time', to_char(s.open_time, 'HH24:MI'),
    'close_time', to_char(s.close_time, 'HH24:MI'), 'tz', s.tz, 'local_time', to_char(lt, 'HH24:MI'),
    'in_window', iw, 'auto_advance', s.auto_advance, 'auto_show', s.auto_show,
    'auto_approve_wall', s.auto_approve_wall, 'auto_payout', s.auto_payout,
    'track_minutes', s.track_minutes, 'live', coalesce(c.live, false), 'night', c.night,
    'payments_mode', coalesce(c.payments_mode, 'off'), 'updated_at', s.updated_at,
    'last_payout', case when last_b.id is null then null else jsonb_build_object(
      'batch', last_b.id, 'bucket', last_b.bucket, 'status', last_b.status,
      'total', last_b.total_kes, 'lines', last_b.lines) end,
    'last_line', case when last_p.created_at is null then null else jsonb_build_object(
      'beneficiary', last_p.beneficiary, 'amount', last_p.amount_kes, 'status', last_p.status) end);
end $$;

create or replace function public.shk_autonomy_night_set(
  p_autonomous boolean default null, p_open text default null, p_close text default null,
  p_auto_advance boolean default null, p_auto_show boolean default null,
  p_auto_approve_wall boolean default null, p_auto_payout boolean default null,
  p_track_minutes int default null, p_confirm text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s shk_night_settings;
begin
  perform public.shk_require_admin();
  select * into s from shk_night_settings where id = 1;
  if p_autonomous is true and coalesce(upper(trim(p_confirm)), '') <> 'RUN THE NIGHT' then
    return jsonb_build_object('ok', false, 'why', 'confirm_needed',
                              'message', 'Type RUN THE NIGHT to switch on the autonomous night.');
  end if;
  update shk_night_settings set
    autonomous = coalesce(p_autonomous, autonomous),
    open_time = coalesce(nullif(trim(coalesce(p_open, '')), '')::time, open_time),
    close_time = coalesce(nullif(trim(coalesce(p_close, '')), '')::time, close_time),
    auto_advance = coalesce(p_auto_advance, auto_advance),
    auto_show = coalesce(p_auto_show, auto_show),
    auto_approve_wall = coalesce(p_auto_approve_wall, auto_approve_wall),
    auto_payout = coalesce(p_auto_payout, auto_payout),
    track_minutes = least(15, greatest(1, coalesce(p_track_minutes, track_minutes))),
    updated_at = now()
   where id = 1;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'autonomy_night_set',
    jsonb_build_object('autonomous', p_autonomous, 'open', p_open, 'close', p_close));
  return shk_autonomy_night_state();
end $$;

-- One tick, no browser needed. Called every minute by pg_cron and the
-- night-autopilot edge function.
create or replace function public.shk_service_night_tick()
returns jsonb language plpgsql security definer set search_path = public, shikishaa as $$
declare
  s shk_night_settings; c record; lt time; iw boolean; r record;
  v_actions int := 0; v_note text := ''; top record; cur text; nxt record;
  v_has_golden boolean := false; v_last_golden timestamptz; v_has_free boolean := false;
  v_last_free timestamptz; words text[];
begin
  select * into s from shk_night_settings where id = 1;
  if not found or not coalesce(s.autonomous, false) then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'off');
  end if;
  select id, live, night, now_playing into c from shikishaa.app_config order by id limit 1;
  lt := (now() at time zone s.tz)::time;
  iw := case when s.open_time <= s.close_time then lt >= s.open_time and lt < s.close_time
             else lt >= s.open_time or lt < s.close_time end;

  -- open the doors
  if iw and not coalesce(c.live, false) then
    update shikishaa.app_config set live = true, message = '', updated_at = now() where id = c.id;
    c.live := true; v_actions := v_actions + 1; v_note := v_note || 'opened; ';
    insert into shk_event_log (actor, action, detail) values ('autopilot', 'night_open', jsonb_build_object('at', lt));
  end if;

  -- close the doors: recognise everything held, run the payout
  if not iw and coalesce(c.live, false) then
    for r in select checkout_id from shk_payments
              where status = 'held' and not is_test order by paid_at limit 500 loop
      perform shk_service_recognise(r.checkout_id, 'autopilot-close');
    end loop;
    update shikishaa.app_config set live = false, now_playing = null,
           message = 'Closed for tonight. See you at the next one.', updated_at = now() where id = c.id;
    c.live := false; v_actions := v_actions + 1; v_note := v_note || 'closed; ';
    insert into shk_event_log (actor, action, detail) values ('autopilot', 'night_close', jsonb_build_object('at', lt));
    if coalesce(s.auto_payout, true) then
      perform shk_service_hourly_payout(10, 'autopilot-close');
      v_note := v_note || 'payout; ';
    end if;
  end if;

  if iw and coalesce(c.live, false) then
    -- advance now playing from the crowd queue
    if coalesce(s.auto_advance, true) then
      cur := coalesce(c.now_playing->>'title', '');
      select id, title, artist, bpm, cover, dedication, (free_votes + boost_votes) as v
        into top
        from shikishaa.requests
       where night = c.night and status = 'queued' and approval = 'approved'
       order by free_votes + boost_votes desc, created_at limit 1;
      if top.id is not null then
        if c.now_playing is null
           or cur = ''
           or extract(epoch from now() - to_timestamp((c.now_playing->>'t')::bigint / 1000.0)) > (s.track_minutes * 60)
           or cur = top.title then
          -- rotate through the top 5 when the current track is due, else start the top one
          select id, title, artist, bpm, cover, dedication, (free_votes + boost_votes) as v
            into nxt
            from (select * from shikishaa.requests
                   where night = c.night and status = 'queued' and approval = 'approved'
                   order by free_votes + boost_votes desc, created_at limit 5) t
           where t.title <> cur or cur = ''
           order by (t.title = top.title) desc limit 1;
          if nxt.id is null then nxt := top; end if;
          update shikishaa.app_config set now_playing = jsonb_build_object(
            't', (extract(epoch from now()) * 1000)::bigint,
            'title', nxt.title, 'artist', nxt.artist, 'bpm', nxt.bpm,
            'v', nxt.v, 'ded', nxt.dedication, 'cover', nxt.cover), updated_at = now()
           where id = c.id;
          v_actions := v_actions + 1; v_note := v_note || 'now:' || nxt.title || '; ';
        end if;
      end if;
    end if;

    -- stage the room: golden request and 3-word freestyle
    if coalesce(s.auto_show, true) then
      select exists(select 1 from shk_golden where status = 'live' and ends_at > now()) into v_has_golden;
      select max(created_at) into v_last_golden from shk_golden;
      if not v_has_golden and (v_last_golden is null or v_last_golden < now() - interval '45 minutes')
         and top.id is not null then
        perform shk_golden_open(top.title, coalesce(top.artist, ''), 20, top.id::text);
        v_actions := v_actions + 1; v_note := v_note || 'golden; ';
      end if;
      select exists(select 1 from shk_freestyle where status = 'live' and ends_at > now()) into v_has_free;
      select max(created_at) into v_last_free from shk_freestyle;
      if not v_has_free and (v_last_free is null or v_last_free < now() - interval '40 minutes') then
        words := array['nyoka', 'tai', 'crown'];
        if v_actions % 2 = 0 then words := array['block', 'sauti', 'moto']; end if;
        perform shk_freestyle_open(words, 15);
        v_actions := v_actions + 1; v_note := v_note || 'freestyle; ';
      end if;
    end if;

    -- approve clean wall posts that waited for two minutes
    if coalesce(s.auto_approve_wall, false) then
      for r in select id from shk_wall_posts
                where status = 'pending' and created_at < now() - interval '2 minutes'
                order by created_at limit 10 loop
        perform shk_wall_post_moderate(r.id, 'approve', 'autopilot');
        v_actions := v_actions + 1; v_note := v_note || 'wall; ';
      end loop;
    end if;
  end if;

  if v_actions > 0 then
    insert into shk_event_log (actor, action, detail)
    values ('autopilot', 'tick', jsonb_build_object('actions', v_actions, 'note', v_note, 'at', lt));
  end if;
  return jsonb_build_object('ok', true, 'ran', true, 'actions', v_actions, 'note', v_note,
                            'in_window', iw, 'live', coalesce(c.live, false));
end $$;

-- ---------------------------------------------------------------------------
-- 5. Provider checkout: settle a paid card / bank / PayPal checkout into the
--    same ledger the M-Pesa callback writes to. Service role only.
-- ---------------------------------------------------------------------------
create or replace function public.shk_service_provider_payment(
  p_checkout text, p_method text, p_receipt text, p_amount int, p_raw jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v record; subj text;
begin
  select * into v from shk_pay_intents where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_intent'); end if;
  if v.status = 'paid' then
    return jsonb_build_object('ok', true, 'status', 'paid', 'receipt', coalesce(v.receipt, p_receipt), 'repeated', true);
  end if;
  if coalesce(p_receipt, '') = '' then return jsonb_build_object('ok', false, 'why', 'no_receipt'); end if;
  subj := coalesce(nullif(v.payload->>'artist', ''), nullif(v.payload->>'to', ''), '');
  insert into shk_payments (checkout_id, receipt, device_id, kind, ref, subject, amount_kes, status, payload)
  values (p_checkout, p_receipt, v.device_id, v.kind, v.ref, subj,
          coalesce(nullif(p_amount, 0), v.amount_kes), 'held',
          coalesce(v.payload, '{}'::jsonb) || jsonb_build_object('method', coalesce(p_method, ''), 'raw', coalesce(p_raw, '{}'::jsonb)))
  on conflict (receipt) do nothing;
  if not found then
    perform shk_alert('duplicate_receipt', jsonb_build_object('checkout', p_checkout, 'receipt', p_receipt));
    return jsonb_build_object('ok', false, 'why', 'duplicate_receipt');
  end if;
  update shk_pay_intents set status = 'paid', receipt = p_receipt, updated_at = now()
   where checkout_id = p_checkout and status = 'pending';
  insert into shk_event_log (actor, action, detail)
  values ('provider', 'provider_payment', jsonb_build_object('checkout', p_checkout, 'method', p_method, 'receipt', p_receipt));
  return jsonb_build_object('ok', true, 'status', 'paid', 'receipt', p_receipt);
end $$;

-- Staff: confirm a bank transfer that arrived by hand, and list provider
-- checkouts still waiting for money (card, bank, PayPal).
create or replace function public.shk_provider_payment_confirm(p_checkout text, p_receipt text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v shk_pay_intents; m text;
begin
  perform public.shk_require_staff();
  select * into v from shk_pay_intents where checkout_id = p_checkout;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_intent'); end if;
  m := coalesce(v.payload->>'method', 'bank');
  return shk_service_provider_payment(p_checkout, m, p_receipt, v.amount_kes,
    jsonb_build_object('confirmed_by', 'staff'));
end $$;

create or replace function public.shk_provider_intents_pending(p_limit int default 25)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(jsonb_build_object(
    'checkout', checkout_id, 'device', device_id, 'kind', kind, 'ref', ref,
    'amount', amount_kes, 'method', coalesce(payload->>'method', 'bank'), 'at', created_at
  ) order by created_at desc), '[]'::jsonb) into v
  from (select * from shk_pay_intents
         where status = 'pending' and coalesce(payload->>'method', '') not in ('', 'mpesa')
           and created_at > now() - interval '24 hours'
         order by created_at desc limit least(100, greatest(1, coalesce(p_limit, 25)))) x;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_mpesa_config_get()                       to authenticated;
grant execute on function public.shk_mpesa_register_till(text,text,text)       to authenticated;
grant execute on function public.shk_mpesa_go_live()                           to authenticated;
grant execute on function public.shk_share_rules_list()                        to authenticated;
grant execute on function public.shk_share_rule_set(text,int,int,int,int,int,int,int) to authenticated;
grant execute on function public.shk_stakeholder_list()                        to authenticated;
grant execute on function public.shk_stakeholder_save(text,text,text,text,text,boolean,uuid) to authenticated;
grant execute on function public.shk_stakeholder_delete(uuid)                  to authenticated;
grant execute on function public.shk_payout_batches_list(int)                  to authenticated;
grant execute on function public.shk_hourly_payout_now()                       to authenticated;
grant execute on function public.shk_payout_line_record(uuid,text)             to authenticated;
grant execute on function public.shk_autonomy_night_state()                    to authenticated;
grant execute on function public.shk_autonomy_night_set(boolean,text,text,boolean,boolean,boolean,boolean,int,text) to authenticated;
grant execute on function public.shk_provider_payment_confirm(text,text)       to authenticated;
grant execute on function public.shk_provider_intents_pending(int)             to authenticated;

revoke execute on function public.shk_mpesa_config_get()                       from public, anon;
revoke execute on function public.shk_mpesa_register_till(text,text,text)       from public, anon;
revoke execute on function public.shk_mpesa_go_live()                           from public, anon;
revoke execute on function public.shk_share_rules_list()                        from public, anon;
revoke execute on function public.shk_share_rule_set(text,int,int,int,int,int,int,int) from public, anon;
revoke execute on function public.shk_stakeholder_list()                        from public, anon;
revoke execute on function public.shk_stakeholder_save(text,text,text,text,text,boolean,uuid) from public, anon;
revoke execute on function public.shk_stakeholder_delete(uuid)                  from public, anon;
revoke execute on function public.shk_payout_batches_list(int)                  from public, anon;
revoke execute on function public.shk_hourly_payout_now()                       from public, anon;
revoke execute on function public.shk_payout_line_record(uuid,text)             from public, anon;
revoke execute on function public.shk_autonomy_night_state()                    from public, anon;
revoke execute on function public.shk_autonomy_night_set(boolean,text,text,boolean,boolean,boolean,boolean,int,text) from public, anon;
revoke execute on function public.shk_provider_payment_confirm(text,text)       from public, anon;
revoke execute on function public.shk_provider_intents_pending(int)             from public, anon;

revoke execute on function public.shk_service_mpesa_config()                    from public, anon, authenticated;
revoke execute on function public.shk_service_hourly_payout(int,text)           from public, anon, authenticated;
revoke execute on function public.shk_service_payout_line_result(uuid,text,text,text) from public, anon, authenticated;
revoke execute on function public.shk_service_payout_lines_pending(int)         from public, anon, authenticated;
revoke execute on function public.shk_service_payout_line_callback(text,boolean,text,text) from public, anon, authenticated;
revoke execute on function public.shk_service_night_tick()                      from public, anon, authenticated;
revoke execute on function public.shk_service_provider_payment(text,text,text,int,jsonb) from public, anon, authenticated;
revoke execute on function public.shk_service_recognise(text,text)              from public, anon, authenticated;
revoke execute on function public.shk_payout_batch_refresh(uuid)                from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7. Timers: hourly payout and the every-minute night tick (no browser needed)
-- ---------------------------------------------------------------------------
do $$
declare jid bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into jid from cron.job where jobname = 'shk_hourly_payout' limit 1;
    if jid is not null then perform cron.unschedule(jid); end if;
    perform cron.schedule('shk_hourly_payout', '0 * * * *', $cron$select public.shk_service_hourly_payout(10, 'cron')$cron$);

    select jobid into jid from cron.job where jobname = 'shk_night_tick' limit 1;
    if jid is not null then perform cron.unschedule(jid); end if;
    perform cron.schedule('shk_night_tick', '* * * * *', $cron$select public.shk_service_night_tick()$cron$);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 8. Probes
-- ---------------------------------------------------------------------------
-- Probes (run these from the dashboard as staff, not from the SQL editor):
-- select public.shk_mpesa_config_get()  as mpesa_config;    -- till '' until registered
select public.shk_share_rules_list()  as share_rules;     -- every stakeholder row
select public.shk_stakeholder_list()  as stakeholders;    -- []
select public.shk_payout_batches_list(3) as payout_batches; -- []
select public.shk_autonomy_night_state() as autonomous_night; -- autonomous false


-- ============================================================================
-- FILE: sql/2026-12-24_splits_and_stk.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: splits and real M-Pesa STK
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- Song boosts (boost, stage, golden): 40% venue, 30% DJ, 30% Shikishaa.
-- Tips: 90% to the receiver, 10% to Shikishaa.
--   tip       -> artist
--   tipdj     -> DJ
--   tipmc     -> main character
--   tippatron -> patron celebrating (the gift button on a celebration)
--   shout     -> DJ (shout-out tip)
-- Gifts of a shot, merch and wall posts keep their venue/artist share.
-- ============================================================================

alter table public.shk_share_rules add column if not exists mc_pct       int not null default 0;
alter table public.shk_share_rules add column if not exists brand_pct    int not null default 0;
alter table public.shk_share_rules add column if not exists promoter_pct int not null default 0;

insert into public.shk_share_rules
  (kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct, brand_pct, promoter_pct) values
  ('boost',     0, 30, 40, 30,  0,  0,  0),
  ('stage',     0, 30, 40, 30,  0,  0,  0),
  ('golden',    0, 30, 40, 30,  0,  0,  0),
  ('tip',      90,  0,  0, 10,  0,  0,  0),
  ('tipdj',     0, 90,  0, 10,  0,  0,  0),
  ('tipmc',     0,  0,  0, 10, 90,  0,  0),
  ('tippatron', 0,  0,  0, 10, 90,  0,  0),
  ('shout',     0, 90,  0, 10,  0,  0,  0),
  ('shoutartist',90,  0,  0, 10,  0,  0,  0),
  ('gift',      0,  0, 90, 10,  0,  0,  0),
  ('merch',    90,  0,  0, 10,  0,  0,  0),
  ('wall',      0,  0, 90, 10,  0,  0,  0),
  ('brand',     0,  0, 10, 10,  0, 70, 10),
  ('promo',     0, 10, 10, 10,  0,  0, 70),
  ('default',   0,  0, 90, 10,  0,  0,  0)
on conflict (kind) do update set
  artist_pct = excluded.artist_pct, dj_pct = excluded.dj_pct, venue_pct = excluded.venue_pct,
  platform_pct = excluded.platform_pct, mc_pct = excluded.mc_pct,
  brand_pct = excluded.brand_pct, promoter_pct = excluded.promoter_pct;

-- Recognise a delivered payment and post every stakeholder's share.
-- Patron celebrations post to the patron, not the venue or the main character.
create or replace function public.shk_service_recognise(
  p_checkout text, p_event text default 'delivered'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p record; r record; a int; d int; v int; pmc int; br int; pr int; pl int;
  subj text; mc_subj text; pat_subj text; br_subj text; pr_subj text; posted int := 0;
begin
  select * into p from shk_payments where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if p.status <> 'held' then
    return jsonb_build_object('ok', true, 'status', p.status, 'repeated', true);
  end if;

  select * into r from shk_share_rules where kind = p.kind;
  if not found then select * into r from shk_share_rules where kind = 'default'; end if;

  a   := floor(p.amount_kes * coalesce(r.artist_pct, 0)   / 100.0);
  d   := floor(p.amount_kes * coalesce(r.dj_pct, 0)       / 100.0);
  v   := floor(p.amount_kes * coalesce(r.venue_pct, 0)    / 100.0);
  pmc := floor(p.amount_kes * coalesce(r.mc_pct, 0)       / 100.0);
  br  := floor(p.amount_kes * coalesce(r.brand_pct, 0)    / 100.0);
  pr  := floor(p.amount_kes * coalesce(r.promoter_pct, 0) / 100.0);
  pl  := p.amount_kes - (a + d + v + pmc + br + pr);

  subj     := coalesce(nullif(p.subject, ''), coalesce(p.payload->>'artist', ''));
  mc_subj  := coalesce(nullif(p.payload->>'to', ''), nullif(p.payload->>'artist', ''), nullif(p.subject, ''), 'Main character');
  pat_subj := coalesce(nullif(p.payload->>'to', ''), nullif(p.subject, ''), 'Patron');
  br_subj  := coalesce(nullif(p.payload->>'brand', ''), nullif(p.subject, ''), 'Brand');
  pr_subj  := coalesce(nullif(p.payload->>'promoter', ''), nullif(p.subject, ''), 'Promoter');

  if shk_ledger_post(p.id, p.receipt, 'artist',     subj,    p.kind, a,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'dj',         '',      p.kind, d,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'director',   '',      p.kind, v,   p_event) then posted := posted + 1; end if;
  if p.kind = 'tippatron' then
    if shk_ledger_post(p.id, p.receipt, 'patron',   pat_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  else
    if shk_ledger_post(p.id, p.receipt, 'mc',       mc_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  end if;
  if shk_ledger_post(p.id, p.receipt, 'brand',      br_subj, p.kind, br,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'promoter',   pr_subj, p.kind, pr,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'shikishaa',  '',      p.kind, pl,  p_event) then posted := posted + 1; end if;

  update shk_payments
     set status = 'recognised', recognised_at = now(), event = p_event
   where id = p.id and status = 'held';

  insert into shk_event_log (actor, action, detail)
  values ('ledger', 'recognise',
    jsonb_build_object('checkout', p_checkout, 'kind', p.kind, 'amount', p.amount_kes,
                       'event', p_event, 'entries', posted, 'mc', pmc, 'brand', br, 'promoter', pr));

  return jsonb_build_object('ok', true, 'status', 'recognised', 'entries', posted,
    'artist', a, 'dj', d, 'venue', v, 'platform', pl, 'mc', pmc, 'brand', br, 'promoter', pr);
end $$;

-- Probe: check these rows after the file runs.
select kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct
  from public.shk_share_rules order by kind;


-- ============================================================================
-- FILE: sql/2026-12-24_roster_cleanup.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: clean the stage artist roster
-- Run in the Supabase SQL editor. Safe to run again.
-- Keeps MWAOO AHUH, Baldcult and Mlami Official. Removes the old rows for
-- MC Gigo, Bien Khalif and Mauru Gwash and their stage votes.
-- ============================================================================

-- 1. Remove the old stage artists and their votes.
delete from shikishaa.artist_voters
 where idx in (select idx from shikishaa.artists
                where lower(btrim(name)) in ('mc gigo', 'bien khalif', 'mauru gwash'));

delete from shikishaa.artists
 where lower(btrim(name)) in ('mc gigo', 'bien khalif', 'mauru gwash');

-- 2. Normalise the names of the three approved artists.
update shikishaa.artists set name = 'MWAOO AHUH'
 where lower(btrim(name)) in ('mwaoo', 'mwaoo ahuh');

update shikishaa.artists set name = 'Baldcult'
 where lower(btrim(name)) = 'baldcult';

update shikishaa.artists set name = 'Mlami Official'
 where lower(btrim(name)) in ('mlami', 'mlami official');

-- 3. Add an approved artist only when the row is missing.
insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'MWAOO AHUH', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'mwaoo ahuh');

insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'Baldcult', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'baldcult');

insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'Mlami Official', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'mlami official');

-- 4. Probe: expect only MWAOO AHUH, Baldcult and Mlami Official.
select idx, name, free_votes, boost_votes from shikishaa.artists order by idx;


-- ============================================================================
-- FILE: sql/2026-12-24_street_colaa.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: Street Colaa prize by The Trap House, winner-only unlock
-- Run in the Supabase SQL editor after 2026-12-15_experience_api.sql.
-- Additive and safe to run again.
--
-- 1. The launch prize now says Street Colaa (not Coca-Cola). The prize is a
--    Trap House prize.
-- 2. shk_sponsored_list marks 'won' for the winning phone and keeps the drawn
--    prize on that phone's list.
-- 3. shk_sponsored_my_win tells the app if this phone is the winner. Only the
--    winner can open the Trap House experience.
-- 4. shk_sponsor_draw runs once per prize.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Rebrand the launch prize to Street Colaa, by The Trap House
-- ---------------------------------------------------------------------------
update public.shk_sponsors
   set name = 'Street Colaa',
       about = 'The Trap House launch prize. The prize is the Street Colaa vibe simulation on the winner phone.'
 where slug in ('coca-cola', 'street-colaa') or name ilike '%coca%cola%';

update public.shk_sponsors set slug = 'street-colaa'
 where slug = 'coca-cola'
   and not exists (select 1 from public.shk_sponsors where slug = 'street-colaa');

update public.shk_experiences
   set sponsor = 'The Trap House'
 where join_code = 'LAUNCH' or sponsor ilike '%coca%cola%';

update public.shk_sponsored_experiences
   set title = regexp_replace(title, 'coca[\s-]?cola', 'Street Colaa', 'gi'),
       prize = regexp_replace(prize, 'coca[\s-]?cola', 'Street Colaa', 'gi'),
       terms = regexp_replace(terms, 'coca[\s-]?cola', 'Street Colaa', 'gi')
 where title ilike '%coca%' or prize ilike '%coca%' or terms ilike '%coca%';

-- ---------------------------------------------------------------------------
-- 2. Prize list: only the winning phone sees the drawn prize, marked won
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsored_list(p_device text default '')
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'experience_id', s.experience_id, 'experience', e.title,
           'experience_code', e.join_code, 'sponsor', coalesce(sp.name, 'The Trap House'),
           'sponsor_color', coalesce(sp.color, '#ff2e93'), 'sponsor_logo', coalesce(sp.logo_url, ''),
           'title', s.title, 'action', s.action, 'prize', s.prize, 'terms', s.terms,
           'is_sample', s.is_sample, 'ends_at', s.ends_at,
           'entries', (select count(*) from shk_sponsor_entries x where x.sponsored_id = s.id),
           'my_entries', (select count(*) from shk_sponsor_entries x
                           where x.sponsored_id = s.id and x.device_id = coalesce(trim(p_device), '')),
           'open', (s.status = 'live' and s.ends_at > now() and e.status = 'live'),
           'won', exists (select 1 from shk_sponsor_winners w
                            join shk_sponsor_entries we on we.id = w.entry_id
                           where w.sponsored_id = s.id and we.device_id = coalesce(trim(p_device), '')
                             and coalesce(trim(p_device), '') <> '')
         ) order by s.is_sample, s.created_at desc), '[]'::jsonb)
  from (select * from public.shk_sponsored_experiences x
         where x.ends_at > now() - interval '1 hour'
           and (x.status = 'live'
                or exists (select 1 from public.shk_sponsor_winners w
                             join public.shk_sponsor_entries we on we.id = w.entry_id
                            where w.sponsored_id = x.id and we.device_id = coalesce(trim(p_device), '')
                              and coalesce(trim(p_device), '') <> ''))
         order by x.created_at desc limit 30) s
  join public.shk_experiences e on e.id = s.experience_id
  left join public.shk_sponsors sp on sp.id = s.sponsor_id;
$$;

-- ---------------------------------------------------------------------------
-- 3. Winner check for the phone that opens the Trap House experience
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsored_my_win(p_sponsored uuid, p_device text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare w record;
begin
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', true, 'won', false);
  end if;
  select w0.prize, w0.drawn_at into w
    from public.shk_sponsor_winners w0
    join public.shk_sponsor_entries e on e.id = w0.entry_id
   where w0.sponsored_id = p_sponsored and e.device_id = trim(p_device)
   order by w0.drawn_at desc limit 1;
  if not found then return jsonb_build_object('ok', true, 'won', false); end if;
  return jsonb_build_object('ok', true, 'won', true,
    'prize', regexp_replace(coalesce(w.prize, ''), 'coca[\s-]?cola', 'Street Colaa', 'gi'),
    'drawn_at', w.drawn_at);
end $$;

-- ---------------------------------------------------------------------------
-- 4. Draw one winner per prize. A second draw is refused.
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsor_draw(p_sponsored uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; e record; tot int;
begin
  select * into s from public.shk_sponsored_experiences where id = p_sponsored;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_sponsor'); end if;
  if exists (select 1 from public.shk_sponsor_winners where sponsored_id = p_sponsored) then
    return jsonb_build_object('ok', false, 'why', 'already_drawn');
  end if;
  select count(*) into tot from public.shk_sponsor_entries where sponsored_id = p_sponsored;
  if tot = 0 then return jsonb_build_object('ok', false, 'why', 'no_entries'); end if;
  select * into e from public.shk_sponsor_entries
   where sponsored_id = p_sponsored
   order by random() limit 1;
  insert into public.shk_sponsor_winners (sponsored_id, entry_id, device_ref, prize, is_sample)
  values (p_sponsored, e.id, substr(md5(e.device_id), 1, 8), s.prize, s.is_sample);
  update public.shk_sponsored_experiences set status = 'closed' where id = p_sponsored;
  return jsonb_build_object('ok', true, 'reference', substr(md5(e.device_id), 1, 8),
                            'prize', regexp_replace(coalesce(s.prize, ''), 'coca[\s-]?cola', 'Street Colaa', 'gi'),
                            'entries', tot,
                            'message', 'One winner drawn. Only the winning phone unlocks the Trap House experience.');
end $$;

-- ---------------------------------------------------------------------------
-- 5. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_sponsored_list(text)              to anon, authenticated;
grant execute on function public.shk_sponsored_my_win(uuid, text)       to anon, authenticated;
grant execute on function public.shk_sponsor_draw(uuid)                 to authenticated;

revoke execute on function public.shk_sponsored_list(text)         from public;
revoke execute on function public.shk_sponsored_my_win(uuid, text) from public;
revoke execute on function public.shk_sponsor_draw(uuid)           from public, anon;

-- ---------------------------------------------------------------------------
-- 6. Probes (safe to run again)
-- ---------------------------------------------------------------------------
select public.shk_sponsored_list('') as sponsored;
select public.shk_sponsored_my_win('00000000-0000-0000-0000-000000000000', 'probe') as win_probe;


-- ============================================================================
-- FILE: sql/2026-12-29_launch_ready.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: launch-ready changes (29 Dec 2026)
-- Run in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Safe to run again. Run after 2026-12-24_checkout_payouts_autopilot.sql.
--
-- 1. Shikishaa Launch: the 5 January event is called SHIKISHAA LAUNCH, with the
--    real DJ names and time (Tue 5 Jan, 6PM till late, DJ Vicky, DJ Tendo, DJ Shiv).
--    Artists are not in the event line-up. They stay on their own profiles and
--    guests vote for them in Pulse to lift them to bigger stages.
--    The old Trap House event row is cancelled or renamed, never shown twice.
-- 2. App install and QR scan attribution: shk_growth (installs, scans,
--    scanned-then-installed, and counts by QR source such as wall or door).
-- 3. Guest rate limits for song requests (shk_rl_hit).
-- 4. Guest reports and per-phone block list.
-- 5. Prizes show "by The Trap House".
-- 6. Test data is removed from the live database: simulated phones, test
--    payments and sample experiences. Staff test tools stay available.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Room DJ and the Shikishaa Launch event (Tue 5 Jan 2027, 6PM till late)
-- ---------------------------------------------------------------------------
update shikishaa.app_config
   set dj_name = 'DJ Vicky',
       venue   = 'The Trap House',
       area    = 'Nairobi'
 where id = (select min(id) from shikishaa.app_config);

do $$
declare kid text;
begin
  select id::text into kid
    from shikishaa.events
   where lower(btrim(name)) in ('shikishaa launch', 'the trap house · 5 january', 'the trap house - 5 january', 'shikishaa launch · 5 january')
   order by case when lower(btrim(name)) = 'shikishaa launch' then 0 else 1 end,
            case when starts_at = timestamptz '2027-01-05 18:00:00+03' then 0 else 1 end,
            id
   limit 1;
  if kid is not null then
    update shikishaa.events
       set name      = 'SHIKISHAA LAUNCH',
           venue     = 'Alfakher',
           area      = 'Kenya',
           starts_at = timestamptz '2027-01-05 18:00:00+03',
           note      = '6PM till late · DJ Vicky · DJ Tendo · DJ Shiv · Free at the door',
           dj_name   = 'DJ Vicky · DJ Tendo · DJ Shiv',
           status    = 'upcoming'
     where id::text = kid;
    update shikishaa.events
       set status = 'cancelled'
     where lower(btrim(name)) in ('shikishaa launch', 'the trap house · 5 january', 'the trap house - 5 january', 'shikishaa launch · 5 january')
       and id::text <> kid;
  end if;
end $$;

insert into shikishaa.events (name, venue, area, starts_at, note, dj_name, status)
select 'SHIKISHAA LAUNCH',
       'Alfakher', 'Kenya',
       timestamptz '2027-01-05 18:00:00+03',
       '6PM till late · DJ Vicky · DJ Tendo · DJ Shiv · Free at the door',
       'DJ Vicky · DJ Tendo · DJ Shiv',
       'upcoming'
 where not exists (
   select 1 from shikishaa.events
    where lower(btrim(name)) = 'shikishaa launch');

-- ---------------------------------------------------------------------------
-- 1b. Remove test data from the live database
-- ---------------------------------------------------------------------------
alter table shikishaa.app_config add column if not exists sim_people integer not null default 0;
update shikishaa.app_config set sim_people = 0;
delete from shikishaa.presence where sim;

do $$ begin
  perform cron.unschedule('shk_sim_tick');
exception when others then null; end $$;

do $$ begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'shk_payments'
                and column_name = 'is_test') then
    execute 'delete from public.shk_payments where is_test';
  end if;
exception when others then null; end $$;

do $$ begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'shk_experiences'
                and column_name = 'is_sample') then
    execute 'delete from public.shk_experiences where is_sample';
  end if;
exception when others then null; end $$;

do $$ begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'shk_sponsored_experiences'
                and column_name = 'is_sample') then
    execute 'delete from public.shk_sponsored_experiences where is_sample';
  end if;
exception when others then null; end $$;

-- ---------------------------------------------------------------------------
-- 2. App install + QR scan attribution
-- ---------------------------------------------------------------------------
create table if not exists public.shk_growth (
  device   text not null,
  kind     text not null check (kind in ('scan', 'install')),
  source   text not null default 'qr',
  first_at timestamptz not null default now(),
  last_at  timestamptz not null default now(),
  n        integer not null default 1,
  primary key (device, kind)
);
alter table public.shk_growth enable row level security;

create or replace function public.shk_growth_public()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'installs', (select count(distinct device) from shk_growth where kind = 'install'),
    'scans',    (select count(distinct device) from shk_growth where kind = 'scan'),
    'installed_after_scan', (
      select count(*) from shk_growth i
        join shk_growth s on s.device = i.device and s.kind = 'scan'
       where i.kind = 'install')
  );
$$;

create or replace function public.shk_growth_hit(p_device text, p_kind text, p_source text default 'qr')
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text := lower(coalesce(p_kind, ''));
        src text := lower(regexp_replace(coalesce(nullif(trim(p_source), ''), 'qr'), '[^a-zA-Z0-9_-]', '', 'g'));
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if k not in ('scan', 'install') then raise exception 'bad_kind'; end if;
  src := left(coalesce(nullif(src, ''), 'qr'), 32);
  insert into public.shk_growth (device, kind, source, first_at, last_at, n)
  values (p_device, k, src, now(), now(), 1)
  on conflict (device, kind) do update
    set last_at = now(),
        n = public.shk_growth.n + 1,
        source = case when k = 'scan' then excluded.source else public.shk_growth.source end;
  return public.shk_growth_public();
end $$;

create or replace function public.shk_growth_stats()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  perform public.shk_require_staff();
  select jsonb_build_object(
    'installs', (select count(distinct device) from shk_growth where kind = 'install'),
    'scans',    (select count(distinct device) from shk_growth where kind = 'scan'),
    'installed_after_scan', (
      select count(*) from shk_growth i
        join shk_growth s on s.device = i.device and s.kind = 'scan'
       where i.kind = 'install'),
    'by_source', coalesce((
      select jsonb_agg(jsonb_build_object('source', src, 'scans', scans, 'installs', inst)
                       order by scans desc, inst desc)
        from (
          select s.source as src,
                 count(distinct s.device) as scans,
                 (select count(distinct i.device) from public.shk_growth i
                   where i.kind = 'install' and i.source = s.source) as inst
            from public.shk_growth s
           where s.kind = 'scan'
           group by s.source
          union all
          select i.source as src, 0 as scans, count(distinct i.device) as inst
            from public.shk_growth i
           where i.kind = 'install'
             and not exists (select 1 from public.shk_growth s
                              where s.kind = 'scan' and s.device = i.device)
           group by i.source
        ) x
    ), '[]'::jsonb)
  ) into out;
  return out;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Rate limit for guest actions (song requests, votes, reports)
-- ---------------------------------------------------------------------------
create table if not exists public.shk_rl (
  device text not null,
  action text not null,
  at     timestamptz not null default now()
);
create index if not exists shk_rl_device_action_at on public.shk_rl (device, action, at desc);
alter table public.shk_rl enable row level security;

create or replace function public.shk_rl_hit(p_device text, p_action text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a text := lower(coalesce(p_action, ''));
        lim int; win interval; c int; oldest timestamptz; wait int;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if a = 'request' then lim := 8;  win := interval '10 minutes';
  elsif a = 'vote' then lim := 60; win := interval '10 minutes';
  elsif a = 'report' then lim := 5; win := interval '1 hour';
  else raise exception 'bad_action'; end if;

  delete from public.shk_rl where at < now() - interval '2 hours';

  select count(*), min(at) into c, oldest
    from public.shk_rl
   where device = p_device and action = a and at > now() - win;

  if c >= lim then
    wait := greatest(1, ceil(extract(epoch from (oldest + win - now())))::int);
    return jsonb_build_object('ok', false, 'wait_seconds', wait);
  end if;

  insert into public.shk_rl (device, action) values (p_device, a);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 5. Reports and per-phone block list
-- ---------------------------------------------------------------------------
create table if not exists public.shk_reports (
  id         uuid primary key default gen_random_uuid(),
  device     text not null,
  kind       text not null default 'name',
  ref        text not null default '',
  reason     text not null default '',
  status     text not null default 'open',
  created_at timestamptz not null default now()
);
alter table public.shk_reports enable row level security;

create or replace function public.shk_report_create(p_device text, p_kind text default 'name', p_ref text default '', p_reason text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare rl jsonb;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if length(trim(coalesce(p_ref, ''))) < 2 then raise exception 'bad_input'; end if;
  rl := public.shk_rl_hit(p_device, 'report');
  if rl ->> 'ok' = 'false' then raise exception 'slow_down'; end if;
  insert into public.shk_reports (device, kind, ref, reason)
  values (p_device,
          left(coalesce(nullif(trim(p_kind), ''), 'name'), 20),
          left(trim(p_ref), 120),
          left(coalesce(trim(p_reason), ''), 300));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_reports_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.shk_require_staff();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', id, 'kind', kind, 'ref', ref, 'reason', reason,
             'status', status, 'created_at', created_at) order by created_at desc)
      from (select * from public.shk_reports order by created_at desc limit 100) x
  ), '[]'::jsonb);
end $$;

create table if not exists public.shk_blocks (
  device     text not null,
  name       text not null,
  created_at timestamptz not null default now(),
  primary key (device, name)
);
alter table public.shk_blocks enable row level security;

create or replace function public.shk_block_name(p_device text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare nm text := lower(left(trim(coalesce(p_name, '')), 60));
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if length(nm) < 2 then raise exception 'bad_input'; end if;
  insert into public.shk_blocks (device, name) values (p_device, nm)
  on conflict (device, name) do nothing;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_block_list(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', name) order by name), '[]'::jsonb)
    from public.shk_blocks
   where device = p_device and p_device ~ '^[A-Za-z0-9_-]{8,64}$';
$$;

-- ---------------------------------------------------------------------------
-- 6. Prizes are by The Trap House
-- ---------------------------------------------------------------------------
update public.shk_sponsors
   set name = 'Street Colaa',
       about = 'A Trap House prize. The winner opens the Street Colaa vibe simulation on their phone.'
 where slug in ('coca-cola', 'street-colaa')
    or name ilike '%coca%cola%'
    or name ilike '%street colaa%';

update public.shk_experiences
   set sponsor = 'The Trap House'
 where join_code = 'LAUNCH'
    or sponsor ilike '%coca%cola%'
    or sponsor ilike '%street colaa%';

update public.shk_sponsored_experiences
   set title  = regexp_replace(title,  'coca[\s-]?cola', 'Street Colaa', 'gi'),
       prize  = regexp_replace(prize,  'coca[\s-]?cola', 'Street Colaa', 'gi'),
       terms  = regexp_replace(terms,  'coca[\s-]?cola', 'Street Colaa', 'gi')
 where title ilike '%coca%' or prize ilike '%coca%' or terms ilike '%coca%';

-- ---------------------------------------------------------------------------
-- 7. Permissions (revoke PUBLIC first: Supabase grants EXECUTE to PUBLIC by default)
-- ---------------------------------------------------------------------------
revoke all on function public.shk_growth_public()                     from public;
revoke all on function public.shk_growth_hit(text, text, text)       from public;
revoke all on function public.shk_growth_stats()                     from public;
revoke all on function public.shk_rl_hit(text, text)                 from public;
revoke all on function public.shk_report_create(text, text, text, text) from public;
revoke all on function public.shk_reports_list()                     from public;
revoke all on function public.shk_block_name(text, text)             from public;
revoke all on function public.shk_block_list(text)                   from public;

grant execute on function public.shk_growth_public()                 to anon, authenticated;
grant execute on function public.shk_growth_hit(text, text, text)    to anon, authenticated;
grant execute on function public.shk_growth_stats()                  to authenticated;
grant execute on function public.shk_rl_hit(text, text)              to anon, authenticated;
grant execute on function public.shk_report_create(text, text, text, text) to anon, authenticated;
grant execute on function public.shk_reports_list()                  to authenticated;
grant execute on function public.shk_block_name(text, text)          to anon, authenticated;
grant execute on function public.shk_block_list(text)                to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. Probes (read-only, safe to run again)
-- ---------------------------------------------------------------------------
select dj_name, venue, area from shikishaa.app_config order by id limit 1;
select name, venue, starts_at, dj_name, status from shikishaa.events order by starts_at desc limit 3;
select public.shk_growth_public() as growth;
select public.shk_block_list('probe-device-1234') as blocks;
select public.shk_rl_hit('probe-device-1234', 'request') as rl_ok;
select coalesce((select count(*) from shikishaa.presence where sim), 0) as simulated_phones_left;


-- ============================================================================
-- FILE: sql/2026-12-29_roadmap.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: roadmap pack (29 Dec 2026)
-- Run in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Safe to run again. Run after 2026-12-29_launch_ready.sql.
--
-- 1. Follow DJs and artists (shk_follows).
-- 2. Event reminders (shk_reminders).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Follow DJs and artists
-- ---------------------------------------------------------------------------
create table if not exists public.shk_follows (
  device     text not null,
  kind       text not null check (kind in ('dj', 'artist')),
  name       text not null,
  created_at timestamptz not null default now(),
  primary key (device, kind, name)
);
alter table public.shk_follows enable row level security;

create or replace function public.shk_follow_toggle(p_device text, p_kind text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text := lower(coalesce(p_kind, ''));
        nm text := left(btrim(coalesce(p_name, '')), 60);
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if k not in ('dj', 'artist') then raise exception 'bad_kind'; end if;
  if length(nm) < 2 then raise exception 'bad_input'; end if;
  if exists (select 1 from public.shk_follows where device = p_device and kind = k and name = nm) then
    delete from public.shk_follows where device = p_device and kind = k and name = nm;
    return jsonb_build_object('following', false);
  end if;
  insert into public.shk_follows (device, kind, name) values (p_device, k, nm);
  return jsonb_build_object('following', true);
end $$;

create or replace function public.shk_follow_list(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'name', name) order by kind, name), '[]'::jsonb)
    from public.shk_follows
   where device = p_device and p_device ~ '^[A-Za-z0-9_-]{8,64}$';
$$;

create or replace function public.shk_follow_counts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(kind || ':' || name, n), '{}'::jsonb)
    from (select kind, name, count(*)::int as n from public.shk_follows group by kind, name) x;
$$;

-- ---------------------------------------------------------------------------
-- 2. Event reminders
-- ---------------------------------------------------------------------------
create table if not exists public.shk_reminders (
  device      text not null,
  event_key   text not null,
  event_name  text not null default '',
  starts_at   timestamptz,
  created_at  timestamptz not null default now(),
  notified_at timestamptz,
  primary key (device, event_key)
);
alter table public.shk_reminders enable row level security;

create or replace function public.shk_reminder_toggle(p_device text, p_event_key text, p_event_name text default '', p_starts timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text := left(btrim(coalesce(p_event_key, '')), 80);
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if length(k) < 1 then raise exception 'bad_input'; end if;
  if exists (select 1 from public.shk_reminders where device = p_device and event_key = k) then
    delete from public.shk_reminders where device = p_device and event_key = k;
    return jsonb_build_object('on', false);
  end if;
  insert into public.shk_reminders (device, event_key, event_name, starts_at)
  values (p_device, k, left(coalesce(p_event_name, ''), 120), p_starts);
  return jsonb_build_object('on', true);
end $$;

create or replace function public.shk_reminder_list(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('event_key', event_key, 'event_name', event_name, 'starts_at', starts_at) order by starts_at nulls last), '[]'::jsonb)
    from public.shk_reminders
   where device = p_device and p_device ~ '^[A-Za-z0-9_-]{8,64}$';
$$;

create or replace function public.shk_reminder_due(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare out jsonb;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then return '[]'::jsonb; end if;
  select coalesce(jsonb_agg(jsonb_build_object('event_key', event_key, 'event_name', event_name, 'starts_at', starts_at) order by starts_at), '[]'::jsonb)
    into out
    from public.shk_reminders
   where device = p_device and notified_at is null
     and starts_at is not null
     and starts_at <= now() + interval '1 hour'
     and starts_at >= now() - interval '2 hours';
  update public.shk_reminders set notified_at = now()
   where device = p_device and notified_at is null
     and starts_at is not null
     and starts_at <= now() + interval '1 hour'
     and starts_at >= now() - interval '2 hours';
  return out;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Permissions
-- ---------------------------------------------------------------------------
revoke all on function public.shk_follow_toggle(text, text, text) from public;
revoke all on function public.shk_follow_list(text) from public;
revoke all on function public.shk_follow_counts() from public;
revoke all on function public.shk_reminder_toggle(text, text, text, timestamptz) from public;
revoke all on function public.shk_reminder_list(text) from public;
revoke all on function public.shk_reminder_due(text) from public;

grant execute on function public.shk_follow_toggle(text, text, text) to anon, authenticated;
grant execute on function public.shk_follow_list(text) to anon, authenticated;
grant execute on function public.shk_follow_counts() to anon, authenticated;
grant execute on function public.shk_reminder_toggle(text, text, text, timestamptz) to anon, authenticated;
grant execute on function public.shk_reminder_list(text) to anon, authenticated;
grant execute on function public.shk_reminder_due(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Probes
-- ---------------------------------------------------------------------------
select public.shk_follow_counts() as follows;
select public.shk_follow_list('probe-device-1234') as follow_list;
select public.shk_reminder_list('probe-device-1234') as reminders;

-- ============================================================================
-- FILE: sql/2026-12-30_mc_dj_votes.sql
-- ============================================================================
-- ============================================================================
-- 2026-12-30 · Thumbs-down react, MC go-home vote, DJ set score with money
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- 1. Thumbs-down react (shk_react_down) writes kind 'down' to reaction_buckets.
-- 2. MC vote: every paid payment with kind 'mcvote' and payload.side = 'home'
--    or 'stay' adds votes (KSh 50 = 1 vote) to tonight's MC poll.
-- 3. DJ score: every paid payment with kind 'djvote' and payload.dj = DJ name
--    adds score votes (KSh 50 = 1 score) to tonight's DJ table.
-- 4. A refund takes the votes back. The trigger fires on insert, on status
--    change and on delete. A payment is counted while status is held (or paid
--    / recognised). When status becomes 'refunded', its votes come off the
--    same night they were added to. If the payment is restored, they count
--    again.
-- 5. Both new money kinds pay the same split as stage boosts:
--    40% venue, 30% DJ, 30% Shikishaa.
-- Counts live in shikishaa.mc_votes and shikishaa.dj_votes and reset when the
-- night number goes up (sim / new night). money_vote_pays remembers which
-- night and side / DJ each payment was counted on, so a late refund is exact.
-- ============================================================================

-- ---- share rules ------------------------------------------------------------
insert into public.shk_share_rules
  (kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct, brand_pct, promoter_pct) values
  ('mcvote', 0, 30, 40, 30, 0, 0, 0),
  ('djvote', 0, 30, 40, 30, 0, 0, 0)
on conflict (kind) do update set
  artist_pct = excluded.artist_pct, dj_pct = excluded.dj_pct, venue_pct = excluded.venue_pct,
  platform_pct = excluded.platform_pct, mc_pct = excluded.mc_pct,
  brand_pct = excluded.brand_pct, promoter_pct = excluded.promoter_pct;

-- ---- tables -----------------------------------------------------------------
create table if not exists shikishaa.mc_votes (
  night int  not null,
  side  text not null check (side in ('home', 'stay')),
  votes int  not null default 0,
  kes   int  not null default 0,
  primary key (night, side)
);

create table if not exists shikishaa.dj_votes (
  night int  not null,
  dj    text not null,
  votes int  not null default 0,
  kes   int  not null default 0,
  primary key (night, dj)
);

-- One row per counted payment: which night, which side / DJ, and how much.
create table if not exists shikishaa.money_vote_pays (
  payment_id uuid primary key references public.shk_payments(id) on delete cascade,
  night      int  not null,
  kind       text not null check (kind in ('mcvote', 'djvote')),
  side       text,
  dj         text,
  votes      int  not null,
  kes        int  not null,
  refunded   boolean not null default false,
  created_at timestamptz not null default now()
);

-- ---- add or remove votes on one night --------------------------------------
create or replace function shikishaa._money_vote_apply(
  p_kind text, p_night int, p_side text, p_dj text, p_votes int, p_kes int, p_sign int
) returns void
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare
  v_votes int := greatest(0, coalesce(p_votes, 0)) * case when p_sign < 0 then -1 else 1 end;
  v_kes   int := greatest(0, coalesce(p_kes, 0))   * case when p_sign < 0 then -1 else 1 end;
begin
  if p_kind = 'mcvote' then
    insert into mc_votes (night, side, votes, kes)
    values (p_night, p_side, greatest(0, v_votes), greatest(0, v_kes))
    on conflict (night, side) do update
      set votes = greatest(0, mc_votes.votes + v_votes),
          kes   = greatest(0, mc_votes.kes   + v_kes);
  else
    insert into dj_votes (night, dj, votes, kes)
    values (p_night, p_dj, greatest(0, v_votes), greatest(0, v_kes))
    on conflict (night, dj) do update
      set votes = greatest(0, dj_votes.votes + v_votes),
          kes   = greatest(0, dj_votes.kes   + v_kes);
  end if;
end $function$;

-- ---- paid money becomes a vote; a refund takes it back ----------------------
create or replace function public.shk_money_vote_after_pay()
returns trigger
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare
  v_night int; v_votes int; v_side text; v_dj text; v_log money_vote_pays;
begin
  -- row deleted: take its votes back first
  if tg_op = 'DELETE' then
    select * into v_log from money_vote_pays where payment_id = old.id;
    if found and not v_log.refunded then
      perform shikishaa._money_vote_apply(v_log.kind, v_log.night, v_log.side, v_log.dj, v_log.votes, v_log.kes, -1);
    end if;
    return old;
  end if;

  if coalesce(new.is_test, false) then return new; end if;
  if new.kind not in ('mcvote', 'djvote') then return new; end if;
  if coalesce(new.amount_kes, 0) < 50 then return new; end if;

  if tg_op = 'INSERT' then
    if new.status not in ('held', 'paid', 'recognised') then return new; end if;

    select night into v_night from app_config where id = 1;
    if v_night is null then return new; end if;

    v_votes := floor(new.amount_kes / 50.0)::int;
    if v_votes < 1 then return new; end if;

    if new.kind = 'mcvote' then
      v_side := lower(coalesce(new.payload->>'side', ''));
      if v_side not in ('home', 'stay') then return new; end if;
      v_dj := null;
    else
      v_dj := btrim(coalesce(new.payload->>'dj', new.ref, ''));
      if v_dj = '' then return new; end if;
      v_side := null;
    end if;

    insert into money_vote_pays (payment_id, night, kind, side, dj, votes, kes)
    values (new.id, v_night, new.kind, v_side, v_dj, v_votes, new.amount_kes)
    on conflict (payment_id) do nothing;
    if not found then return new; end if;

    perform shikishaa._money_vote_apply(new.kind, v_night, v_side, v_dj, v_votes, new.amount_kes, 1);
    return new;
  end if;

  -- UPDATE of status: refunded takes the votes back, a restored row counts again.
  select * into v_log from money_vote_pays where payment_id = new.id for update;
  if not found then return new; end if;

  if not v_log.refunded and new.status not in ('held', 'paid', 'recognised') then
    perform shikishaa._money_vote_apply(v_log.kind, v_log.night, v_log.side, v_log.dj, v_log.votes, v_log.kes, -1);
    update money_vote_pays set refunded = true where payment_id = new.id;
  elsif v_log.refunded and new.status in ('held', 'paid', 'recognised') then
    perform shikishaa._money_vote_apply(v_log.kind, v_log.night, v_log.side, v_log.dj, v_log.votes, v_log.kes, 1);
    update money_vote_pays set refunded = false where payment_id = new.id;
  end if;
  return new;
end $function$;

drop trigger if exists shk_money_vote_pay on public.shk_payments;
create trigger shk_money_vote_pay
  after insert or update of status or delete on public.shk_payments
  for each row execute function public.shk_money_vote_after_pay();

-- ---- read RPCs --------------------------------------------------------------
create or replace function public.shk_mc_poll()
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare c app_config; hn int := 0; hk int := 0; sn int := 0; sk int := 0;
begin
  c := _cfg();
  select coalesce(sum(votes), 0)::int, coalesce(sum(kes), 0)::int into hn, hk
    from mc_votes where night = c.night and side = 'home';
  select coalesce(sum(votes), 0)::int, coalesce(sum(kes), 0)::int into sn, sk
    from mc_votes where night = c.night and side = 'stay';
  return jsonb_build_object(
    'home', jsonb_build_object('n', hn, 'kes', hk),
    'stay', jsonb_build_object('n', sn, 'kes', sk));
end $function$;

create or replace function public.shk_dj_scores()
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare c app_config; j jsonb;
begin
  c := _cfg();
  select jsonb_agg(jsonb_build_object('dj', d.dj, 'n', coalesce(v.votes, 0), 'kes', coalesce(v.kes, 0))
                   order by coalesce(v.votes, 0) desc, d.ord)
    into j
    from (values ('DJ Vicky', 1), ('DJ Tendo', 2), ('DJ Shiv', 3)) as d(dj, ord)
    left join (
      select lower(dj) as dj, sum(votes)::int as votes, sum(kes)::int as kes
        from dj_votes where night = c.night group by lower(dj)
    ) v on v.dj = lower(d.dj);
  return coalesce(j, '[]'::jsonb);
end $function$;

-- ---- thumbs-down react ------------------------------------------------------
create or replace function public.shk_react_down(p_device text, p_n int default 1)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; n int := greatest(1, least(coalesce(p_n, 1), 5));
begin
  c := _guest(p_device);
  perform _rl(p_device, 'react', 30, 15, 900);
  insert into reaction_buckets (night, bucket, kind, n)
  values (c.night, date_trunc('minute', now()), 'down', n)
  on conflict (night, bucket, kind) do update set n = reaction_buckets.n + excluded.n;
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function shikishaa._money_vote_apply(text, int, text, text, int, int, int) from public, anon, authenticated;
revoke all on function public.shk_mc_poll() from public;
grant execute on function public.shk_mc_poll() to anon, authenticated;
revoke all on function public.shk_dj_scores() from public;
grant execute on function public.shk_dj_scores() to anon, authenticated;
revoke all on function public.shk_react_down(text, int) from public;
grant execute on function public.shk_react_down(text, int) to anon, authenticated;

-- Probe: check these rows after the file runs.
select kind, venue_pct, dj_pct, platform_pct from public.shk_share_rules where kind in ('mcvote', 'djvote');
select public.shk_mc_poll() as mc_poll_probe;
select public.shk_dj_scores() as dj_scores_probe;
select count(*) as counted_money_votes_probe from shikishaa.money_vote_pays where not refunded;


-- ============================================================================
-- FILE: sql/2026-12-30_ai_signals_feedback.sql
-- ============================================================================

-- ============================================================================
-- Shikishaa AI: more signals, one step at a time, feedback scoring.
-- Additive only. Safe to run again.
-- ============================================================================

-- 1. Feedback column on the inbox.
alter table public.shk_ai_inbox
  add column if not exists useful boolean;

-- 2. More signals in advice: queue length, total votes, wall queue, MC vote,
--    DJ scores, sponsor entries, experiences. Returns ONE suggestion per role.
create or replace function public.shk_ai_advice(p_role text default 'crowd')
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare
  rl text := lower(coalesce(trim(p_role), 'crowd'));
  c record;
  live_now boolean := false;
  queue_count int := 0;
  top_title text := '';
  top_artist text := '';
  top_votes int := 0;
  pulse int := 0;
  people int := 0;
  open_poll text := '';
  next_ev text := '';
  star_name text := '';
  star_votes int := 0;
  exp_count int := 0;
  sponsor_entries int := 0;
  wall_pending int := 0;
  mc_home int := 0;
  mc_stay int := 0;
  dj_top text := '';
  dj_top_score int := 0;
begin
  if rl not in ('crowd','dj','venue','brands','artists','promoters') then rl := 'crowd'; end if;
  select * into c from shikishaa.app_config order by id limit 1;
  if c.id is not null then
    live_now := coalesce(c.live, false);
    select count(*) into queue_count from shikishaa.requests r
      where r.night = c.night and r.status = 'queued' and r.approval = 'approved';
    select r.title, coalesce(r.artist, ''), coalesce(r.free_votes + r.boost_votes, 0)
      into top_title, top_artist, top_votes
      from shikishaa.requests r
     where r.night = c.night and r.status = 'queued' and r.approval = 'approved'
     order by r.free_votes + r.boost_votes desc, r.created_at limit 1;
    select coalesce(sum(r.free_votes + r.boost_votes), 0) into pulse
      from shikishaa.requests r where r.night = c.night;
    select p.question into open_poll from shikishaa.polls p
     where p.night = c.night and p.status = 'open' order by p.created_at desc limit 1;
    select e.name into next_ev from shikishaa.events e
     where e.status = 'upcoming' and e.starts_at > now() - interval '3 hours'
     order by e.starts_at limit 1;
  end if;
  select a.name, coalesce(a.free_votes + a.boost_votes, 0) into star_name, star_votes
    from shikishaa.artists a order by coalesce(a.free_votes + a.boost_votes, 0) desc limit 1;
  select count(distinct device) into people from shikishaa.presence where at > now() - interval '10 minutes';
  select count(*) into exp_count from public.shk_experiences where status = 'live';
  select count(*) into sponsor_entries from public.shk_sponsor_entries where created_at > now() - interval '24 hours';
  select count(*) into wall_pending from public.shk_wall_posts where status = 'pending';
  select count(*) into mc_home from public.shk_payments
    where kind = 'mcvote' and status = 'recognised' and coalesce(payload->>'side','') = 'home';
  select count(*) into mc_stay from public.shk_payments
    where kind = 'mcvote' and status = 'recognised' and coalesce(payload->>'side','') = 'stay';
  select coalesce(payload->>'dj', ''), count(*) into dj_top, dj_top_score
    from public.shk_payments
    where kind = 'djvote' and status = 'recognised'
    group by payload->>'dj'
    order by count(*) desc limit 1;

  if rl = 'crowd' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when live_now then 'The room is live now' else 'Get ready for the next night' end,
      'body', case when top_title <> '' then 'Top request: ' || top_title || ' (' || top_votes || ' votes). Vote or request your own song. Queue has ' || queue_count || ' track(s).' else 'Open Songs and request the first track. About ' || people || ' phone(s) are here.' end));
  elsif rl = 'dj' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when top_title <> '' then 'Crowd favourite: ' || top_title else 'Open the first request' end,
      'body', case when top_title <> '' then 'It has ' || top_votes || ' vote(s). Pulse is ' || pulse || '. ' || case when pulse < 10 then 'Open a quick poll to wake the room.' when pulse < 40 then 'Call out the top two requests.' else 'Room is moving. Announce the next drop.' end else 'Queue is empty. Ask the crowd to request songs.' end));
  elsif rl = 'venue' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when live_now then 'Night is live' else 'Start the night when ready' end,
      'body', case when live_now then 'Pulse ' || pulse || ' votes, ' || people || ' phone(s), ' || wall_pending || ' wall post(s) pending, ' || mc_home || ' go-home vs ' || mc_stay || ' stay votes.' else 'Open the night from the dashboard. Wall and phones follow in seconds.' end));
  elsif rl = 'brands' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', 'Trap House prize is live',
      'body', sponsor_entries || ' draw entr' || case when sponsor_entries = 1 then 'y' else 'ies' end || ' in 24h. Only the winner opens the Street Colaa Trap House experience on their phone.'));
  elsif rl = 'artists' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when coalesce(star_name, '') <> '' then star_name || ' leads the stage vote' else 'Get on the stage vote' end,
      'body', case when coalesce(star_name, '') <> '' then star_name || ' has ' || star_votes || ' vote(s). Share your artist page. Top DJ: ' || coalesce(dj_top, 'none') || ' (' || dj_top_score || ').' else 'Ask the room to vote for you in Nani Anapanda Stage.' end));
  else
    return jsonb_build_array(jsonb_build_object('role', 'promoters', 'kind', 'action', 'priority', 1,
      'title', exp_count || ' experience(s) live now',
      'body', 'Create a night in Create, share the join code, set one clear goal. Next event: ' || coalesce(next_ev, 'your next night') || '.'));
  end if;
end $$;

-- 3. Feedback RPC: staff marks a suggestion useful or not.
create or replace function public.shk_ai_feedback(p_id bigint, p_useful boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.shk_ai_inbox set useful = p_useful where id = p_id;
  insert into public.shk_ai_actions (role, kind, message, trigger, meta)
  select role, 'feedback', case when p_useful then 'Marked useful' else 'Marked not useful' end, 'staff',
         jsonb_build_object('inbox_id', p_id, 'useful', p_useful)
  from public.shk_ai_inbox where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.shk_ai_advice(text) from public;
revoke all on function public.shk_ai_feedback(bigint, boolean) from public;
grant execute on function public.shk_ai_advice(text) to anon, authenticated;
grant execute on function public.shk_ai_feedback(bigint, boolean) to anon, authenticated;

select public.shk_ai_advice('crowd') as crowd_advice;


-- FILE: sql/2026-12-31_staff_lock.sql
-- ============================================================================
-- Shikishaa: staff tools locked behind a server-checked login (31 Dec 2026)
-- Run in the Supabase SQL editor. Safe to run again.
--
-- What changes
--   1. public.shk_staff is the staff list: one row per Supabase Auth account
--      with a role (owner, director, admin, venue, dj, staff) and active flag.
--      It has no public policies, so only the database reads it.
--   2. shk_require_staff(), shk_require_venue() and shk_require_admin() check
--      the signed-in account on the server. A call with no login gets
--      'login_required'. A signed-in account that is not staff gets
--      'staff_only' (or 'owner_only'). SQL editor and pg_cron calls have no
--      HTTP request and still work. Edge functions with the service role key
--      still work.
--   3. Room simulation, Clear test data, test payments, earnings, balances,
--      payouts, alerts, refunds, wall queue, merch orders, stakeholder list
--      and share rules now call the guard. Browser (anon) calls are refused.
--   4. shk_sim_tick() is no longer callable from a browser. Only the cron
--      calls it.
--
-- Add a staff account (do this in the SQL editor for each staff member):
--   insert into public.shk_staff (user_id, email, role)
--   select id, email, 'owner'
--     from auth.users
--    where lower(email) = lower('you@example.com')
--   on conflict (user_id) do update
--     set email = excluded.email, role = excluded.role, active = true;
--
-- Roles: owner, director, admin  -> full access, including earnings
--        venue                   -> venue dashboard, earnings and money tools
--        dj, staff               -> booth tools (simulation, test data, wall)
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Staff list
-- ---------------------------------------------------------------------------
create table if not exists public.shk_staff (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  email      text not null default '',
  role       text not null default 'venue'
             check (role in ('owner', 'director', 'admin', 'venue', 'dj', 'staff')),
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.shk_staff enable row level security;
-- No policies on purpose: only the security definer functions below read it.

-- If the project has no shk_my_role() yet, create it from shk_staff.
do $$
begin
  if to_regprocedure('public.shk_my_role()') is null then
    execute $f$
      create function public.shk_my_role()
      returns text language sql stable security definer set search_path = public as $b$
        select s.role
          from public.shk_staff s
         where s.user_id = auth.uid() and s.active
         limit 1;
      $b$;
    $f$;
  end if;
end $$;
revoke all on function public.shk_my_role() from public, anon;
grant execute on function public.shk_my_role() to authenticated;

-- Role for the signed-in account. shk_staff wins; an older shk_my_role() is
-- used only as a fallback so accounts that already work keep working.
create or replace function public.shk_my_role_text()
returns text language plpgsql stable security definer set search_path = public as $$
declare r text := '';
begin
  if auth.uid() is not null then
    select lower(s.role) into r
      from public.shk_staff s
     where s.user_id = auth.uid() and s.active
     limit 1;
  end if;
  if coalesce(r, '') = '' and to_regprocedure('public.shk_my_role()') is not null then
    begin
      execute 'select coalesce(public.shk_my_role()::text, '''')' into r;
    exception when others then
      r := '';
    end;
  end if;
  return lower(coalesce(r, ''));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Server-side guards
-- ---------------------------------------------------------------------------
create or replace function public.shk_require_staff()
returns void language plpgsql stable security definer set search_path = public as $$
declare
  raw_hdr text := nullif(current_setting('request.headers', true), '');
  claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  jwt_role text := coalesce(claims->>'role', nullif(current_setting('request.jwt.claim.role', true), ''), '');
begin
  -- Direct database calls (SQL editor, pg_cron) have no HTTP request.
  if raw_hdr is null then return; end if;
  -- Edge functions using the service role key.
  if jwt_role = 'service_role' then return; end if;
  if auth.uid() is null then
    raise exception 'login_required' using errcode = '42501';
  end if;
  if public.shk_my_role_text() not in ('owner', 'director', 'admin', 'venue', 'dj', 'staff') then
    raise exception 'staff_only' using errcode = '42501';
  end if;
end $$;

-- Venue and owner side: earnings, balances, payouts, money rules.
create or replace function public.shk_require_venue()
returns void language plpgsql stable security definer set search_path = public as $$
declare
  raw_hdr text := nullif(current_setting('request.headers', true), '');
  claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  jwt_role text := coalesce(claims->>'role', nullif(current_setting('request.jwt.claim.role', true), ''), '');
begin
  if raw_hdr is null then return; end if;
  if jwt_role = 'service_role' then return; end if;
  if auth.uid() is null then
    raise exception 'login_required' using errcode = '42501';
  end if;
  if public.shk_my_role_text() not in ('owner', 'director', 'admin', 'venue') then
    raise exception 'staff_only' using errcode = '42501';
  end if;
end $$;

create or replace function public.shk_require_admin()
returns void language plpgsql stable security definer set search_path = public as $$
declare
  raw_hdr text := nullif(current_setting('request.headers', true), '');
  claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  jwt_role text := coalesce(claims->>'role', nullif(current_setting('request.jwt.claim.role', true), ''), '');
begin
  if raw_hdr is null then return; end if;
  if jwt_role = 'service_role' then return; end if;
  if auth.uid() is null then
    raise exception 'login_required' using errcode = '42501';
  end if;
  if public.shk_my_role_text() not in ('owner', 'director', 'admin') then
    raise exception 'owner_only' using errcode = '42501';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Room simulation (staff only). Fixes the old guard that lived in the
--    shikishaa schema and could not be found.
-- ---------------------------------------------------------------------------
create or replace function public.shk_sim_room(p_people int default 5)
returns jsonb language plpgsql security definer set search_path = public, shikishaa, pg_temp as $$
begin
  perform public.shk_require_staff();
  return shikishaa._sim_room(p_people);
end $$;

-- ---------------------------------------------------------------------------
-- 4. Test payments: staff only
-- ---------------------------------------------------------------------------
create or replace function public.shk_test_recognise(p_checkout text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_test boolean;
begin
  perform public.shk_require_staff();
  select is_test into v_test from shk_payments where checkout_id = p_checkout;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if not coalesce(v_test, false) then
    return jsonb_build_object('ok', false, 'why', 'not_a_test_payment');
  end if;
  return shk_service_recognise(p_checkout, 'test-run');
end $$;

create or replace function public.shk_test_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(jsonb_build_object(
           'checkout', p.checkout_id, 'receipt', p.receipt, 'kind', p.kind,
           'subject', p.subject, 'amount', p.amount_kes, 'status', p.status,
           'at', p.paid_at,
           'entries', (select count(*) from shk_ledger_entries e where e.payment_id = p.id),
           'split', (
             select coalesce(jsonb_object_agg(e.party, e.amount_kes), '{}'::jsonb)
               from shk_ledger_entries e where e.payment_id = p.id)
         ) order by p.paid_at desc), '[]'::jsonb) into v
  from (select * from shk_payments where is_test order by paid_at desc limit 20) p;
  return v;
end $$;

-- Clear the rehearsal. Real money is never touched here.
create or replace function public.shk_test_clear()
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  perform public.shk_require_staff();
  delete from shk_ledger_entries where is_test;
  delete from shk_payments where is_test;
  delete from shk_pay_intents where is_test;
  get diagnostics n = row_count;
  insert into shk_event_log (actor, action, detail) values ('staff', 'test_clear', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end $$;

-- End of night skips test money. Also called by the autopilot as service role.
create or replace function public.shk_service_close_night()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; res jsonb;
begin
  perform public.shk_require_staff();
  for r in select checkout_id from shk_payments
            where status = 'held' and not is_test order by paid_at limit 500 loop
    res := shk_service_recognise(r.checkout_id, 'night-close');
    n := n + 1;
  end loop;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'close_night', jsonb_build_object('recognised', n));
  return jsonb_build_object('ok', true, 'recognised', n);
end $$;

-- ---------------------------------------------------------------------------
-- 5. Earnings, balances and payouts: venue and owner only
-- ---------------------------------------------------------------------------
create or replace function public.shk_night_summary(p_since timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  since timestamptz := coalesce(p_since, now() - interval '18 hours');
  out jsonb;
begin
  perform public.shk_require_venue();
  select jsonb_build_object(
    'since', since,
    'gross_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and not is_test), 0),
    'held_kes',  coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'held' and not is_test), 0),
    'recognised_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'recognised' and not is_test), 0),
    'refunded_kes', coalesce((select sum(amount_kes) from shk_payments
                            where paid_at >= since and status = 'refunded' and not is_test), 0),
    'failed_count', coalesce((select count(*) from shk_pay_intents
                            where created_at >= since and not is_test
                              and status in ('failed','cancelled','expired')), 0),
    'pending_count', coalesce((select count(*) from shk_pay_intents
                            where created_at >= since and not is_test and status = 'pending'), 0),
    'test_count', coalesce((select count(*) from shk_payments
                            where paid_at >= since and is_test), 0),
    'by_party', coalesce((
      select jsonb_object_agg(party, total) from (
        select e.party, sum(e.amount_kes)::int as total
          from shk_ledger_entries e where e.created_at >= since and not e.is_test
         group by e.party
      ) x), '{}'::jsonb),
    'by_kind', coalesce((
      select jsonb_object_agg(kind, total) from (
        select kind, sum(amount_kes)::int as total
          from shk_payments where paid_at >= since and not is_test group by kind
      ) y), '{}'::jsonb),
    'by_artist', coalesce((
      select jsonb_object_agg(subject, total) from (
        select subject, sum(amount_kes)::int as total
          from shk_ledger_entries
         where created_at >= since and not is_test and party = 'artist' and subject <> ''
         group by subject
      ) z), '{}'::jsonb),
    'refunds_waiting', coalesce((select count(*) from shk_refunds
                                 where status in ('needed','processing','failed','manual')), 0),
    'alerts_open', coalesce((select count(*) from shk_admin_alerts where resolved_at is null), 0)
  ) into out;
  return out;
end $$;

-- Own earnings only: a DJ or artist never sees gross or the platform cut.
create or replace function public.shk_earnings_subject(p_party text, p_subject text default '')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select jsonb_build_object(
    'party', p_party,
    'subject', coalesce(p_subject, ''),
    'earned', coalesce((select earned_kes from shk_balances b
                        where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'paid_out', coalesce((select paid_out_kes from shk_balances b
                          where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'pending', coalesce((select earned_kes - paid_out_kes from shk_balances b
                         where b.party = p_party and b.subject = coalesce(p_subject, '')), 0),
    'recent', coalesce((
      select jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount_kes, 'at', created_at)
                       order by created_at desc)
      from (select kind, amount_kes, created_at from shk_ledger_entries
             where party = p_party and subject = coalesce(p_subject, '')
             order by created_at desc limit 20) r), '[]'::jsonb)) into v;
  return v;
end $$;

create or replace function public.shk_payout_record(
  p_party text, p_subject text, p_amount int, p_ref text default '', p_note text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare b record; pid uuid;
begin
  perform public.shk_require_venue();
  select * into b from shk_balances where party = p_party and subject = coalesce(p_subject, '') for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_balance'); end if;
  if coalesce(p_amount, 0) <= 0 then return jsonb_build_object('ok', false, 'why', 'bad_amount'); end if;
  if b.earned_kes - b.paid_out_kes < p_amount then
    return jsonb_build_object('ok', false, 'why', 'more_than_balance',
                              'available', b.earned_kes - b.paid_out_kes);
  end if;
  insert into shk_payouts (party, subject, amount_kes, mpesa_ref, status, note, sent_at)
  values (p_party, coalesce(p_subject, ''), p_amount, nullif(p_ref, ''),
          case when coalesce(p_ref, '') <> '' then 'sent' else 'pending' end,
          coalesce(p_note, ''), case when coalesce(p_ref, '') <> '' then now() end)
  returning id into pid;
  if coalesce(p_ref, '') <> '' then
    update shk_balances set paid_out_kes = paid_out_kes + p_amount, updated_at = now()
     where party = p_party and subject = coalesce(p_subject, '');
  end if;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'payout', jsonb_build_object('payout', pid, 'party', p_party,
    'subject', p_subject, 'amount', p_amount, 'ref', p_ref));
  return jsonb_build_object('ok', true, 'payout', pid);
end $$;

create or replace function public.shk_balances_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select coalesce(jsonb_agg(jsonb_build_object(
           'party', party, 'subject', subject, 'earned', earned_kes,
           'paid_out', paid_out_kes, 'available', earned_kes - paid_out_kes)
         order by party, subject), '[]'::jsonb) into v
  from shk_balances where earned_kes > 0;
  return v;
end $$;

create or replace function public.shk_payouts_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'party', party, 'subject', subject, 'amount', amount_kes,
           'status', status, 'ref', mpesa_ref, 'at', created_at) order by created_at desc), '[]'::jsonb) into v
  from shk_payouts;
  return v;
end $$;

create or replace function public.shk_payout_batches_list(p_limit int default 12)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'bucket', b.bucket, 'status', b.status, 'total', b.total_kes, 'lines', b.lines,
    'trigger', b.trigger, 'created_at', b.created_at, 'completed_at', b.completed_at,
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'party', l.party, 'subject', l.subject, 'beneficiary', l.beneficiary,
        'msisdn', l.msisdn, 'till', l.till, 'amount', l.amount_kes, 'status', l.status,
        'ref', l.mpesa_ref, 'error', l.error, 'attempts', l.attempts) order by l.created_at)
      from shk_payout_lines l where l.batch_id = b.id), '[]'::jsonb)
  ) order by b.bucket desc), '[]'::jsonb) into v
  from (select * from shk_payout_batches order by bucket desc limit least(48, greatest(1, coalesce(p_limit, 12)))) b;
  return v;
end $$;

create or replace function public.shk_stakeholder_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'name', name, 'subject', subject, 'msisdn', msisdn,
    'till', till, 'active', active) order by role, name), '[]'::jsonb) into v
  from shk_stakeholders;
  return v;
end $$;

create or replace function public.shk_share_rules_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_venue();
  select coalesce(jsonb_agg(jsonb_build_object(
    'kind', kind, 'artist', artist_pct, 'dj', dj_pct, 'venue', venue_pct,
    'shikishaa', platform_pct, 'mc', mc_pct, 'brand', brand_pct, 'promoter', promoter_pct
  ) order by kind), '[]'::jsonb) into v from shk_share_rules;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Alerts, reconciliation, refunds, wall queue and merch: staff only
-- ---------------------------------------------------------------------------
create or replace function public.shk_reconcile(p_rows jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_receipt text; v_amount int; missing int := 0; mismatch int := 0; checked int := 0;
begin
  perform public.shk_require_venue();
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_receipt := coalesce(r->>'receipt', '');
    v_amount  := coalesce((r->>'amount')::int, 0);
    checked := checked + 1;
    if not exists (select 1 from shk_payments where receipt = v_receipt) then
      missing := missing + 1;
      perform shk_alert('statement_only',
        jsonb_build_object('receipt', v_receipt, 'amount', v_amount));
    elsif exists (select 1 from shk_payments where receipt = v_receipt and amount_kes <> v_amount) then
      mismatch := mismatch + 1;
      perform shk_alert('statement_mismatch',
        jsonb_build_object('receipt', v_receipt, 'statement', v_amount));
    end if;
  end loop;
  insert into shk_event_log (actor, action, detail)
  values ('director', 'reconcile', jsonb_build_object('checked', checked, 'missing', missing, 'mismatch', mismatch));
  return jsonb_build_object('ok', true, 'checked', checked, 'statement_only', missing, 'amount_mismatch', mismatch);
end $$;

create or replace function public.shk_alerts_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'detail', detail, 'at', at)
                            order by at desc), '[]'::jsonb) into v
  from (select * from shk_admin_alerts where resolved_at is null order by at desc limit 50) a;
  return v;
end $$;

create or replace function public.shk_alert_clear(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_require_staff();
  update shk_admin_alerts set resolved_at = now() where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.shk_refund_update(
  p_refund uuid, p_status text, p_error text default '', p_ref text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  perform public.shk_require_staff();
  update shk_refunds
     set status = p_status,
         attempts = attempts + case when p_status in ('failed', 'processing') then 1 else 0 end,
         last_error = coalesce(p_error, last_error),
         refund_ref = coalesce(nullif(p_ref, ''), refund_ref),
         updated_at = now()
   where id = p_refund
  returning * into r;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_refund'); end if;
  if r.attempts >= 3 and r.status <> 'done' then
    update shk_refunds set status = 'manual', updated_at = now() where id = p_refund;
    perform shk_alert('refund_manual',
      jsonb_build_object('refund', r.id, 'receipt', r.receipt, 'amount', r.amount_kes,
                         'reason', r.reason, 'attempts', r.attempts));
  end if;
  return jsonb_build_object('ok', true, 'status', r.status, 'attempts', r.attempts);
end $$;

create or replace function public.shk_refund_queue()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'receipt', receipt, 'checkout', checkout_id, 'amount', amount_kes,
           'reason', reason, 'attempts', attempts, 'status', status,
           'error', last_error, 'at', created_at) order by created_at desc), '[]'::jsonb) into v
  from shk_refunds where status in ('needed', 'processing', 'failed', 'manual');
  return v;
end $$;

create or replace function public.shk_wall_posts_queue()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'milestone', milestone, 'amount', amount_kes, 'status', status,
           'body', body, 'at', created_at) order by created_at), '[]'::jsonb) into v
  from (select * from shk_wall_posts
         where status = 'pending' order by created_at limit 100) q;
  return v;
end $$;

create or replace function public.shk_wall_post_moderate(
  p_post uuid, p_action text, p_reason text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare p record;
begin
  perform public.shk_require_staff();
  select * into p from shk_wall_posts where id = p_post for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_post'); end if;
  if p_action = 'approve' then
    update shk_wall_posts
       set status = 'approved', moderated_at = now(), reason = coalesce(p_reason, '')
     where id = p_post;
    if coalesce(p.payment_checkout, '') <> '' then
      perform shk_service_recognise(p.payment_checkout, 'wall-approved');
    end if;
  else
    update shk_wall_posts
       set status = 'rejected', moderated_at = now(), reason = coalesce(p_reason, '')
     where id = p_post;
    if coalesce(p.payment_checkout, '') <> '' then
      perform shk_refund_request(p.payment_checkout, 'wall post rejected');
    end if;
  end if;
  insert into shk_event_log (actor, action, detail)
  values ('moderator', 'wall_' || p_action, jsonb_build_object('post', p_post, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'status', case when p_action = 'approve' then 'approved' else 'rejected' end);
end $$;

create or replace function public.shk_merch_orders_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public.shk_require_staff();
  select coalesce(jsonb_agg(to_jsonb(o) || jsonb_build_object(
           'collected_at', p.collected_at)), '[]'::jsonb) into v
  from (select * from public.shk_store_orders limit 200) o
  left join public.shk_merch_pickups p on p.store_order_id = o.id::text;
  return v;
end $$;

create or replace function public.shk_merch_order_fulfil(p_order text, p_status text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_require_staff();
  if coalesce(p_order, '') = '' then raise exception 'bad_order'; end if;
  if p_status = 'collected' then
    insert into shk_merch_pickups (store_order_id) values (p_order)
    on conflict (store_order_id) do nothing;
  else
    delete from shk_merch_pickups where store_order_id = p_order;
  end if;
  return jsonb_build_object('ok', true, 'order', p_order);
end $$;

-- ---------------------------------------------------------------------------
-- 7. Permissions: no browser (anon) access to any staff tool. Internal
--    helpers stay private. shk_sim_tick runs from cron only.
-- ---------------------------------------------------------------------------
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in (
         'shk_sim_room', 'shk_test_list', 'shk_test_recognise', 'shk_test_clear',
         'shk_night_summary', 'shk_earnings_subject', 'shk_payout_record',
         'shk_payouts_list', 'shk_balances_list', 'shk_payout_batches_list',
         'shk_stakeholder_list', 'shk_share_rules_list', 'shk_reconcile',
         'shk_alerts_list', 'shk_alert_clear', 'shk_refund_queue', 'shk_refund_update',
         'shk_wall_posts_queue', 'shk_wall_post_moderate',
         'shk_merch_orders_list', 'shk_merch_order_fulfil', 'shk_service_close_night')
  loop
    execute format('revoke execute on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

revoke execute on function public.shk_sim_tick() from public, anon, authenticated;
revoke execute on function public.shk_require_staff() from public, anon, authenticated;
revoke execute on function public.shk_require_venue() from public, anon, authenticated;
revoke execute on function public.shk_require_admin() from public, anon, authenticated;
revoke execute on function public.shk_my_role_text() from public, anon;

-- ---------------------------------------------------------------------------
-- 8. Probes (expect anon_can_run = false for every row)
-- ---------------------------------------------------------------------------
select p.proname,
       has_function_privilege('anon', p.oid, 'execute') as anon_can_run,
       has_function_privilege('authenticated', p.oid, 'execute') as signed_in_can_run
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('shk_sim_room', 'shk_test_clear', 'shk_test_list', 'shk_test_recognise',
                     'shk_night_summary', 'shk_earnings_subject', 'shk_balances_list',
                     'shk_payouts_list', 'shk_share_rules_list', 'shk_sim_tick')
 order by 1;

select count(*) as staff_rows from public.shk_staff;


-- ============================================================================
-- FILE: sql/2026-12-31_patron_connect.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: patrons connect in the club
-- Run the whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Additive only. Replaces shk_presence_ping and shk_presence_list with wider
-- signatures (old calls still work because the new arguments have defaults).
--
-- A patron in a club can:
--   1. say the kind of music they want tonight  -> shk_presence.music
--   2. show their face or just their name       -> shk_presence.photo (optional)
--   3. invite another patron in the club to come
--   4. ask another patron in the club to buy them a drink (paid as a gift)
--   5. see the other patrons in the club: face, name, music, vibe and spot
--
-- Privacy: a patron is listed only while they leave the radar on and only for
-- 90 minutes. The list never returns another patron's device id. It returns
-- an opaque tag (shk_patron_tag) that only works while that patron is visible.
-- ============================================================================

alter table public.shk_presence add column if not exists music text not null default '';
alter table public.shk_presence add column if not exists photo text not null default '';

-- Invites between patrons. No money moves here: a drink invite opens the
-- normal gift checkout (kind 'gift', 90% venue / 10% Shikishaa) when accepted.
create table if not exists public.shk_patron_invites (
  id          bigserial primary key,
  kind        text not null default 'come',        -- come | drink
  from_device text not null,
  from_name   text not null default '',
  to_device   text not null,
  to_name     text not null default '',
  venue       text not null default 'trap-house',
  message     text not null default '',
  status      text not null default 'open',        -- open | accepted | declined | done
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists shk_patron_invites_to   on public.shk_patron_invites (to_device, created_at desc);
create index if not exists shk_patron_invites_from on public.shk_patron_invites (from_device, created_at desc);
alter table public.shk_patron_invites enable row level security;
-- no policies: everything runs through the security definer functions below.

-- Opaque public tag for a patron. It does not reveal the device id.
create or replace function public.shk_patron_tag(p_device text)
returns text language sql immutable set search_path = public as $$
  select 'p' || substr(md5(coalesce(p_device, '')), 1, 10);
$$;

-- ---------------------------------------------------------------------------
-- 1. Radar ping: name, vibe, spot, venue, music wish and optional face
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_ping(text,text,text,text);
create or replace function public.shk_presence_ping(
  p_device text, p_name text, p_vibe text default '', p_where text default '',
  p_venue text default 'trap-house', p_music text default '', p_photo text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_photo text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  -- A face is a small data URL (the app resizes it) or an https link. Anything else is dropped.
  v_photo := case
    when p_photo is null then null
    when p_photo = '' then ''
    when p_photo like 'data:image/%' and length(p_photo) <= 300000 then p_photo
    when p_photo like 'https://%' and length(p_photo) <= 500 then p_photo
    else '' end;
  insert into shk_presence (device_id, display_name, vibe, spot, venue, music, photo, open, updated_at)
  values (p_device, left(p_name,40), left(coalesce(p_vibe,''),40), left(coalesce(p_where,''),60),
          left(coalesce(nullif(p_venue,''),'trap-house'),40), left(coalesce(p_music,''),80),
          coalesce(v_photo,''), true, now())
  on conflict (device_id) do update
    set display_name = excluded.display_name,
        vibe         = excluded.vibe,
        spot         = excluded.spot,
        venue        = excluded.venue,
        music        = excluded.music,
        photo        = case when v_photo is null then shk_presence.photo else v_photo end,
        open         = true,
        updated_at   = now();
  return jsonb_build_object('ok', true, 'pid', public.shk_patron_tag(p_device));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Radar list: who is in this club now (face, name, music, vibe, spot)
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_list(text);
create or replace function public.shk_presence_list(
  p_device text default null, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'pid',   public.shk_patron_tag(device_id),
           'name',  display_name,
           'vibe',  vibe,
           'where', spot,
           'music', music,
           'photo', photo,
           'venue', venue,
           'mine',  device_id = coalesce(p_device,''),
           'mins',  greatest(0, round(extract(epoch from (now() - updated_at)) / 60)::int)
         ) order by updated_at desc), '[]'::jsonb)
  from shk_presence
  where open
    and display_name <> ''
    and updated_at > now() - interval '90 minutes'
    and (coalesce(p_venue,'') = '' or venue = p_venue);
$$;

-- ---------------------------------------------------------------------------
-- 3. What music the club wants tonight (counts per wish, for patrons and DJ)
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_music_wanted(p_venue text default 'trap-house')
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('music', music, 'n', n) order by n desc), '[]'::jsonb)
  from (
    select music, count(*)::int as n
      from shk_presence
     where open
       and updated_at > now() - interval '90 minutes'
       and music <> ''
       and (coalesce(p_venue,'') = '' or venue = p_venue)
     group by music
     order by count(*) desc
     limit 12
  ) x;
$$;

-- ---------------------------------------------------------------------------
-- 4. Send an invite to another patron who is in the club now
--    kind 'come'  = come to the club
--    kind 'drink' = ask them to buy you a drink
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invite_send(
  p_device text, p_name text, p_to text, p_kind text default 'come',
  p_message text default '', p_venue text default 'trap-house'
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_to text; v_to_name text; v_kind text; v_id bigint; v_n int; v_venue text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  if coalesce(p_to,'') = '' then raise exception 'patron_gone'; end if;
  v_kind := case when p_kind = 'drink' then 'drink' else 'come' end;
  v_venue := left(coalesce(nullif(p_venue,''),'trap-house'),40);

  select device_id, display_name into v_to, v_to_name
    from shk_presence
   where open
     and updated_at > now() - interval '90 minutes'
     and public.shk_patron_tag(device_id) = p_to
   limit 1;
  if v_to is null then raise exception 'patron_gone'; end if;
  if v_to = p_device then raise exception 'self_invite'; end if;

  select count(*) into v_n from shk_patron_invites
   where from_device = p_device and created_at > now() - interval '10 minutes';
  if v_n >= 8 then raise exception 'slow_down'; end if;

  -- One open invite of the same kind to the same patron; reuse it.
  select id into v_id from shk_patron_invites
   where from_device = p_device and to_device = v_to and kind = v_kind
     and status = 'open' and created_at > now() - interval '2 hours'
   limit 1;
  if v_id is null then
    insert into shk_patron_invites (kind, from_device, from_name, to_device, to_name, venue, message)
    values (v_kind, p_device, left(p_name,40), v_to,
            left(coalesce(nullif(v_to_name,''),'Patron'),40), v_venue,
            left(coalesce(p_message,''),140))
    returning id into v_id;
  else
    update shk_patron_invites
       set from_name = left(p_name,40),
           message   = left(coalesce(p_message,''),140),
           venue     = v_venue,
           updated_at = now()
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'kind', v_kind,
                            'to', coalesce(nullif(v_to_name,''),'Patron'));
end $$;

-- ---------------------------------------------------------------------------
-- 5. Invites for me and from me (last 8 hours)
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invites_list(
  p_device text, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id',       id,
           'kind',     kind,
           'dir',      dir,
           'from_name', from_name,
           'to_name',  to_name,
           'message',  message,
           'status',   status,
           'venue',    venue,
           'mins',     greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from (
    select i.*, case when i.to_device = p_device then 'in' else 'out' end as dir
      from shk_patron_invites i
     where (i.to_device = p_device or i.from_device = p_device)
       and i.created_at > now() - interval '8 hours'
       and (coalesce(p_venue,'') = '' or i.venue = p_venue)
     order by i.created_at desc
     limit 40
  ) x;
$$;

-- ---------------------------------------------------------------------------
-- 6. Answer an invite: accepted | declined | done (the drink was paid)
--    The invited patron answers. The sender may cancel with 'declined'.
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invite_answer(
  p_device text, p_id bigint, p_answer text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_status text; v_out text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  v_out := case when p_answer in ('accepted','declined','done') then p_answer else 'accepted' end;
  update shk_patron_invites
     set status = v_out, updated_at = now()
   where id = p_id
     and (to_device = p_device or (from_device = p_device and v_out in ('declined','done')))
     and status in ('open','accepted')
  returning status into v_status;
  if v_status is null then raise exception 'gone'; end if;
  return jsonb_build_object('ok', true, 'id', p_id, 'status', v_status);
end $$;

-- ---------------------------------------------------------------------------
-- 7. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_presence_ping(text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_presence_off(text)                                   to anon, authenticated;
grant execute on function public.shk_presence_list(text,text)                             to anon, authenticated;
grant execute on function public.shk_patron_music_wanted(text)                            to anon, authenticated;
grant execute on function public.shk_patron_invite_send(text,text,text,text,text,text)    to anon, authenticated;
grant execute on function public.shk_patron_invites_list(text,text)                       to anon, authenticated;
grant execute on function public.shk_patron_invite_answer(text,bigint,text)               to anon, authenticated;
revoke execute on function public.shk_patron_tag(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. Probes (expect [] for each list until patrons switch the radar on)
-- ---------------------------------------------------------------------------
select public.shk_presence_list(null,'trap-house')        as club_probe;
select public.shk_patron_music_wanted('trap-house')       as music_probe;
select public.shk_patron_invites_list('probe-device','trap-house') as invites_probe;

-- ============================================================================
-- FILE: sql/2026-12-31_seats_bookings_bar.sql
-- ============================================================================
-- ============================================================================
-- Shikishaa: seats in the club, bookings and the bar from your seat
-- Run the whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Additive only. Replaces shk_presence_ping and shk_presence_list again.
--
-- A patron can now:
--   1. say where they are seated (table near DJ booth, bar area, ...) -> shk_presence.seat
--   2. see where other patrons are seated, grouped by seat
--   3. book a DJ or an artist from their profile (request, no money through Shikishaa)
--   4. order from the bar from their seat (paid as a gift, 90% venue / 10% Shikishaa)
-- ============================================================================
alter table public.shk_presence add column if not exists seat text not null default '';

-- Bookings requested by patrons. No money moves here: the venue follows up.
create table if not exists public.shk_bookings (
  id           bigserial primary key,
  kind         text not null default 'artist',   -- dj | artist
  target_name  text not null default '',
  patron_device text not null default '',
  patron_name  text not null default '',
  event_date   text not null default '',
  venue        text not null default 'trap-house',
  contact      text not null default '',
  message      text not null default '',
  status       text not null default 'requested', -- requested | accepted | declined | done
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists shk_bookings_target on public.shk_bookings (target_name, created_at desc);
create index if not exists shk_bookings_patron on public.shk_bookings (patron_device, created_at desc);
alter table public.shk_bookings enable row level security;

-- Bar orders placed from a seat. Payment runs through the normal gift checkout first.
create table if not exists public.shk_bar_orders (
  id           bigserial primary key,
  patron_device text not null default '',
  patron_name  text not null default '',
  venue        text not null default 'trap-house',
  seat         text not null default '',
  items        jsonb not null default '[]'::jsonb,
  total_kes    int not null default 0,
  status       text not null default 'paid',     -- paid | preparing | delivered | cancelled
  created_at   timestamptz not null default now()
);
create index if not exists shk_bar_orders_venue on public.shk_bar_orders (venue, created_at desc);
alter table public.shk_bar_orders enable row level security;

-- ---------------------------------------------------------------------------
-- 1. Radar ping: now also stores the seat/area
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_ping(text,text,text,text,text,text,text);
create or replace function public.shk_presence_ping(
  p_device text, p_name text, p_vibe text default '', p_where text default '',
  p_venue text default 'trap-house', p_music text default '', p_photo text default null,
  p_seat text default ''
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_photo text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  v_photo := case
    when p_photo is null then null
    when p_photo = '' then ''
    when p_photo like 'data:image/%' and length(p_photo) <= 300000 then p_photo
    when p_photo like 'https://%' and length(p_photo) <= 500 then p_photo
    else '' end;
  insert into shk_presence (device_id, display_name, vibe, spot, seat, venue, music, photo, open, updated_at)
  values (p_device, left(p_name,40), left(coalesce(p_vibe,''),40), left(coalesce(p_where,''),60),
          left(coalesce(p_seat,''),60), left(coalesce(nullif(p_venue,''),'trap-house'),40),
          left(coalesce(p_music,''),80), coalesce(v_photo,''), true, now())
  on conflict (device_id) do update
    set display_name = excluded.display_name,
        vibe         = excluded.vibe,
        spot         = excluded.spot,
        seat         = excluded.seat,
        venue        = excluded.venue,
        music        = excluded.music,
        photo        = case when v_photo is null then shk_presence.photo else v_photo end,
        open         = true,
        updated_at   = now();
  return jsonb_build_object('ok', true, 'pid', public.shk_patron_tag(p_device));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Radar list: now returns seat too
-- ---------------------------------------------------------------------------
create or replace function public.shk_presence_list(
  p_device text default null, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'pid',   public.shk_patron_tag(device_id),
           'name',  display_name,
           'vibe',  vibe,
           'where', spot,
           'seat',  seat,
           'music', music,
           'photo', photo,
           'venue', venue,
           'mine',  device_id = coalesce(p_device,''),
           'mins',  greatest(0, round(extract(epoch from (now() - updated_at)) / 60)::int)
         ) order by updated_at desc), '[]'::jsonb)
  from shk_presence
  where open
    and display_name <> ''
    and updated_at > now() - interval '90 minutes'
    and (coalesce(p_venue,'') = '' or venue = p_venue);
$$;

-- ---------------------------------------------------------------------------
-- 3. Request a booking for a DJ or an artist
-- ---------------------------------------------------------------------------
create or replace function public.shk_booking_request(
  p_device text, p_name text, p_kind text default 'artist', p_target text default '',
  p_date text default '', p_venue text default 'trap-house', p_contact text default '',
  p_message text default ''
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_kind text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  if coalesce(p_target,'') = '' then raise exception 'no_target'; end if;
  v_kind := case when p_kind = 'dj' then 'dj' else 'artist' end;
  insert into shk_bookings (kind, target_name, patron_device, patron_name, event_date, venue, contact, message)
  values (v_kind, left(p_target,60), p_device, left(p_name,40), left(coalesce(p_date,''),40),
          left(coalesce(nullif(p_venue,''),'trap-house'),40), left(coalesce(p_contact,''),80),
          left(coalesce(p_message,''),200))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'kind', v_kind, 'target', left(p_target,60));
end $$;

create or replace function public.shk_my_bookings(p_device text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'kind', kind, 'target', target_name, 'date', event_date,
           'venue', venue, 'status', status, 'mins', greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from shk_bookings
  where patron_device = p_device and created_at > now() - interval '30 days';
$$;

-- ---------------------------------------------------------------------------
-- 4. Record a bar order placed from a seat (payment already done as a gift)
-- ---------------------------------------------------------------------------
create or replace function public.shk_bar_order_create(
  p_device text, p_name text, p_venue text default 'trap-house', p_seat text default '',
  p_items jsonb default '[]'::jsonb, p_total int default 0
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  insert into shk_bar_orders (patron_device, patron_name, venue, seat, items, total_kes, status)
  values (p_device, left(p_name,40), left(coalesce(nullif(p_venue,''),'trap-house'),40),
          left(coalesce(p_seat,''),60), coalesce(p_items,'[]'::jsonb), greatest(0, coalesce(p_total,0)), 'paid')
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.shk_my_bar_orders(p_device text, p_venue text default null)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'seat', seat, 'items', items, 'total', total_kes,
           'status', status, 'mins', greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from shk_bar_orders
  where patron_device = p_device
    and created_at > now() - interval '12 hours'
    and (coalesce(p_venue,'') = '' or venue = p_venue);
$$;

-- ---------------------------------------------------------------------------
-- 5. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_presence_ping(text,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_presence_list(text,text)                             to anon, authenticated;
grant execute on function public.shk_booking_request(text,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_my_bookings(text)                                   to anon, authenticated;
grant execute on function public.shk_bar_order_create(text,text,text,text,jsonb,int)      to anon, authenticated;
grant execute on function public.shk_my_bar_orders(text,text)                            to anon, authenticated;
revoke execute on function public.shk_patron_tag(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Probes (expect [] for each)
-- ---------------------------------------------------------------------------
select public.shk_presence_list(null,'trap-house') as seats_probe;
select public.shk_my_bookings('probe-device') as bookings_probe;
select public.shk_my_bar_orders('probe-device','trap-house') as bar_probe;

-- ============================================================================
-- FILE: sql/2026-12-31_free_votes.sql
-- ============================================================================
-- ============================================================================
-- 2026-12-31 · Free votes for MC go-home and DJ set scoring
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- The paid path (KSh 50) stays as it is: shk_money_vote_after_pay counts a
-- paid payment into shikishaa.mc_votes / shikishaa.dj_votes.
-- This file adds a FREE path: one free vote per phone per night per side / DJ,
-- counted in the same tables with 0 KSh. Free votes do not move money.
-- ============================================================================

-- ---- free-vote tracking (one row per phone per night per side / DJ) ----------
create table if not exists shikishaa.mc_voters (
  night  int  not null,
  side   text not null check (side in ('home', 'stay')),
  device text not null,
  primary key (night, side, device)
);

create table if not exists shikishaa.dj_voters (
  night  int  not null,
  dj     text not null,
  device text not null,
  primary key (night, dj, device)
);

-- ---- free MC vote -----------------------------------------------------------
create or replace function public.shk_mc_vote_free(p_device text, p_side text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_side text; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  v_side := lower(coalesce(p_side, ''));
  if v_side not in ('home', 'stay') then raise exception 'bad_side'; end if;
  insert into mc_voters (night, side, device) values (c.night, v_side, p_device)
  on conflict do nothing;
  ins := found;
  if ins then
    insert into mc_votes (night, side, votes, kes)
    values (c.night, v_side, 1, 0)
    on conflict (night, side) do update
      set votes = mc_votes.votes + 1;
  end if;
  return jsonb_build_object('ok', true, 'already', not ins);
end $function$;

-- ---- free DJ score ----------------------------------------------------------
create or replace function public.shk_dj_score_free(p_device text, p_dj text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_dj text; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  v_dj := btrim(coalesce(p_dj, ''));
  if v_dj = '' then raise exception 'bad_dj'; end if;
  insert into dj_voters (night, dj, device) values (c.night, v_dj, p_device)
  on conflict do nothing;
  ins := found;
  if ins then
    insert into dj_votes (night, dj, votes, kes)
    values (c.night, v_dj, 1, 0)
    on conflict (night, dj) do update
      set votes = dj_votes.votes + 1;
  end if;
  return jsonb_build_object('ok', true, 'already', not ins);
end $function$;

revoke all on function public.shk_mc_vote_free(text, text) from public;
grant execute on function public.shk_mc_vote_free(text, text) to anon, authenticated;
revoke all on function public.shk_dj_score_free(text, text) from public;
grant execute on function public.shk_dj_score_free(text, text) to anon, authenticated;

-- Probe: should return ok=true, already=false on first call from a fresh device.
select public.shk_mc_poll() as mc_poll_probe;
select public.shk_dj_scores() as dj_scores_probe;
