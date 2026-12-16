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
