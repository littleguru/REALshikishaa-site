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
