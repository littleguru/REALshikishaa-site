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
