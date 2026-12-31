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
