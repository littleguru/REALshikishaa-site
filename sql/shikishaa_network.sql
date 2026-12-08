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
