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
