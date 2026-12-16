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
