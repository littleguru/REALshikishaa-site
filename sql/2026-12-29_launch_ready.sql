-- ============================================================================
-- Shikishaa: launch-ready changes (29 Dec 2026)
-- Run in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Safe to run again. Run after 2026-12-24_checkout_payouts_autopilot.sql.
--
-- 1. Shikishaa Launch: the 5 January event is called SHIKISHAA LAUNCH, with the
--    real DJ and artist names and time (Tue 5 Jan, 6PM till late, DJ Vicky, DJ Tendo,
--    DJ Shiv; artists MWAOO AHUH, Baldcult, Mlami Official).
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
           venue     = 'Nairobi',
           area      = 'Kenya',
           starts_at = timestamptz '2027-01-05 18:00:00+03',
           note      = '6PM till late · DJ Vicky · DJ Tendo · DJ Shiv · Artists: MWAOO AHUH · Baldcult · Mlami Official · Free at the door',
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
       'Nairobi', 'Kenya',
       timestamptz '2027-01-05 18:00:00+03',
       '6PM till late · DJ Vicky · DJ Tendo · DJ Shiv · Artists: MWAOO AHUH · Baldcult · Mlami Official · Free at the door',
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
