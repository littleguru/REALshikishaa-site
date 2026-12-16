-- ============================================================================
-- Shikishaa: apply all missing database functions + autonomy
-- Project: eygqsukulturxmbjhaxq
--
-- HOW TO USE
--   1. Open the Supabase dashboard for this project.
--   2. Open SQL Editor and create a new query.
--   3. Paste this WHOLE file into the editor.
--   4. Click Run.
--
-- What this file contains, in the required order:
--   1. 2026-12-07_pay_and_merch.sql
--   2. 2026-12-08_money_ledger.sql
--   3. 2026-12-08b_test_experiences.sql
--   4. 2026-12-15_experience_api.sql
--   5. 2026-12-16_autonomy.sql
--
-- It is additive: tables use "if not exists", functions use
-- "create or replace", and no table or data is dropped (one function is
-- replaced after an explicit drop of its old signature so its defaults update).
-- It includes the tables, permissions and seed rows those functions need.
-- No secrets are in this file.
-- ============================================================================

-- ============================================================================
-- PART 1 of 5
-- Source: sql/2026-12-07_pay_and_merch.sql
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
-- PART 2 of 5
-- Source: sql/2026-12-08_money_ledger.sql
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
-- PART 3 of 5
-- Source: sql/2026-12-08b_test_experiences.sql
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
-- PART 4 of 5
-- Source: sql/2026-12-15_experience_api.sql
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
-- 6. One launch experience and the real Coca-Cola prize offer.
--    No example offer. The Coca-Cola prize is a phone simulation: vibe to a
--    catchy song and drink a Coca-Cola. Nothing is charged.
-- ---------------------------------------------------------------------------
insert into public.shk_experiences
  (venue_id, business, title, theme, brief, audience, sponsor, status, join_code, kind, is_sample, ends_at)
select 'trap-house', 'The Trap House', 'Trap House Launch Night', 'traphouse',
       'The room picks the set. Vote for the next track and join the night from anywhere.',
       '18–30 · Nairobi and abroad', 'Coca-Cola', 'live', 'LAUNCH', 'promoter', false,
       now() + interval '30 days'
where not exists (select 1 from public.shk_experiences where join_code = 'LAUNCH');
update public.shk_experiences set sponsor = 'Coca-Cola', is_sample = false, ends_at = now() + interval '30 days'
 where join_code = 'LAUNCH';

insert into public.shk_sponsors (slug, name, color, about, status)
values ('coca-cola', 'Coca-Cola', '#f40009',
        'Official launch sponsor. The prize is the Coca-Cola vibe simulation on the patron phone.', 'active')
on conflict (slug) do update
  set name = excluded.name, color = excluded.color, about = excluded.about, status = 'active';

update public.shk_sponsored_experiences set status = 'closed'
 where sponsor_id in (select id from public.shk_sponsors where slug = 'coca-cola-example');

insert into public.shk_sponsored_experiences
  (experience_id, sponsor_id, title, action, prize, terms, status, is_sample, ends_at)
select e.id, s.id,
       'Vote the next track — win the Coca-Cola vibe', 'vote',
       'Coca-Cola experience: vibe to a catchy song and drink a cold Coca-Cola.',
       'Vote for a track to earn one entry. One entry per track. The winner opens the Coca-Cola vibe simulation on their phone.',
       'live', false, now() + interval '60 days'
from public.shk_experiences e, public.shk_sponsors s
where e.join_code = 'LAUNCH' and s.slug = 'coca-cola'
  and not exists (
    select 1 from public.shk_sponsored_experiences x
     where x.experience_id = e.id and x.sponsor_id = s.id and x.action = 'vote');

-- ---------------------------------------------------------------------------
-- 7. Probes (safe to run again)
-- ---------------------------------------------------------------------------
select public.shk_experience_themes_list() as themes;
select public.shk_experiences_live() as live;
select public.shk_sponsored_list('') as sponsored;
select public.shk_digital_room_state() as digital_room;


-- ============================================================================
-- PART 5 of 5
-- Source: sql/2026-12-16_autonomy.sql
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
        'title', 'Win the Coca-Cola vibe',
        'body', 'Vote for a track to earn a draw entry. The winner opens the Coca-Cola vibe simulation: a catchy song, a cold drink and good energy.'),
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
        'title', 'Coca-Cola prize is live',
        'body', entries || ' draw entr' || case when entries = 1 then 'y' else 'ies' end || ' in the last 24 hours. The winner gets the Coca-Cola vibe simulation on their phone.'),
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


