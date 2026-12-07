-- ============================================================================
-- Shikishaa: M-Pesa payment records + artist merch orders
-- Run this whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
--
-- Additive only: every statement is "create table if not exists" or
-- "create or replace function". Nothing is dropped, no existing table is
-- altered, and none of the existing shk_* night functions are touched.
--
-- What this adds:
--   1. shk_pay_intents   one row per M-Pesa prompt (pending -> paid/failed)
--   2. shk_pay_callbacks the raw Safaricom callback, kept for disputes
--   3. shk_merch_orders  artist merch orders + fulfilment state
--   4. the RPCs the edge functions call (shk_service_*), the status poll the
--      app falls back to (shk_pay_status) and the merch order RPCs.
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

create table if not exists public.shk_merch_orders (
  id             uuid primary key default gen_random_uuid(),
  store_order_id text not null unique,          -- the id shk_store_order_create returned
  product_id     text,
  title          text not null default '',
  seller         text not null default '',
  device_id      text not null default '',
  buyer_name     text not null default '',
  total_kes      int  not null default 0,
  status         text not null default 'reserved', -- reserved | paid | collected | cancelled
  receipt        text,
  created_at     timestamptz not null default now(),
  collected_at   timestamptz
);

alter table public.shk_pay_intents   enable row level security;
alter table public.shk_pay_callbacks enable row level security;
alter table public.shk_merch_orders  enable row level security;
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

  -- merch: the order the customer was buying becomes paid (money really arrived)
  if pay_ok and v_kind = 'merch' and v_ref is not null then
    update shk_merch_orders
       set status = 'paid', receipt = nullif(p_receipt,'')
     where store_order_id = v_ref and status = 'reserved';
  end if;

  -- boosts, tips and stage votes are credited by Shikishaa's own night logic.
  -- That function is already in this database (the one shk_pay_sim uses in sim
  -- mode). If you want the live path to credit automatically, call it here on
  -- the line below, then this payment path is complete end to end:
  --   perform public.<your_existing_credit_function>(p_checkout, p_receipt, p_amount);
  return jsonb_build_object('ok', true, 'status', st);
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
-- 5. Artist merch orders: record, list for fulfilment, mark collected
-- ---------------------------------------------------------------------------
create or replace function public.shk_merch_order_record(
  p_order text, p_product text, p_device text, p_name text,
  p_total int, p_title text, p_seller text
) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  insert into shk_merch_orders (store_order_id, product_id, device_id, buyer_name,
                                total_kes, title, seller)
  values (p_order, p_product, coalesce(p_device,''), coalesce(p_name,'Guest'),
          coalesce(p_total,0), coalesce(p_title,''), coalesce(p_seller,''))
  on conflict (store_order_id) do nothing;
  return jsonb_build_object('ok', true, 'order_id', p_order);
end $$;

create or replace function public.shk_merch_orders_list()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'order', store_order_id, 'title', title, 'seller', seller,
    'buyer', buyer_name, 'total', total_kes, 'status', status,
    'receipt', receipt, 'created_at', created_at) order by created_at desc), '[]'::jsonb)
  from shk_merch_orders
  where created_at > now() - interval '3 days';
$$;

create or replace function public.shk_merch_order_fulfil(p_order text, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('paid','collected','cancelled') then
    raise exception 'bad_status';
  end if;
  update shk_merch_orders
     set status = p_status,
         collected_at = case when p_status = 'collected' then now() else collected_at end
   where store_order_id = p_order;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 6. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_pay_status(text)                       to anon, authenticated;
grant execute on function public.shk_merch_order_record(text,text,text,text,int,text,text) to anon, authenticated;
-- the fulfilment list is staff-only: sign in on /venue-dashboard with the Supabase login
grant execute on function public.shk_merch_orders_list()                     to authenticated;
grant execute on function public.shk_merch_order_fulfil(text,text)            to authenticated;

-- the service-role-only functions must NOT be callable from a browser
revoke execute on function public.shk_service_payment_pending(text,text,text,text,int,jsonb) from anon, authenticated;
revoke execute on function public.shk_service_log_callback(text,int,text,numeric,jsonb)     from anon, authenticated;
revoke execute on function public.shk_service_expire_pay_intents()                        from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7. Check it worked
-- ---------------------------------------------------------------------------
select public.shk_pay_status('does-not-exist') as status_probe;   -- expect {"status":"unknown"}
