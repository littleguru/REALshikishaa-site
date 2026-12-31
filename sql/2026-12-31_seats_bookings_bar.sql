-- ============================================================================
-- Shikishaa: seats in the club, bookings and the bar from your seat
-- Run the whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Additive only. Replaces shk_presence_ping and shk_presence_list again.
--
-- A patron can now:
--   1. say where they are seated (table near DJ booth, bar area, ...) -> shk_presence.seat
--   2. see where other patrons are seated, grouped by seat
--   3. book a DJ or an artist from their profile (request, no money through Shikishaa)
--   4. order from the bar from their seat (paid as a gift, 90% venue / 10% Shikishaa)
-- ============================================================================
alter table public.shk_presence add column if not exists seat text not null default '';

-- Bookings requested by patrons. No money moves here: the venue follows up.
create table if not exists public.shk_bookings (
  id           bigserial primary key,
  kind         text not null default 'artist',   -- dj | artist
  target_name  text not null default '',
  patron_device text not null default '',
  patron_name  text not null default '',
  event_date   text not null default '',
  venue        text not null default 'trap-house',
  contact      text not null default '',
  message      text not null default '',
  status       text not null default 'requested', -- requested | accepted | declined | done
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists shk_bookings_target on public.shk_bookings (target_name, created_at desc);
create index if not exists shk_bookings_patron on public.shk_bookings (patron_device, created_at desc);
alter table public.shk_bookings enable row level security;

-- Bar orders placed from a seat. Payment runs through the normal gift checkout first.
create table if not exists public.shk_bar_orders (
  id           bigserial primary key,
  patron_device text not null default '',
  patron_name  text not null default '',
  venue        text not null default 'trap-house',
  seat         text not null default '',
  items        jsonb not null default '[]'::jsonb,
  total_kes    int not null default 0,
  status       text not null default 'paid',     -- paid | preparing | delivered | cancelled
  created_at   timestamptz not null default now()
);
create index if not exists shk_bar_orders_venue on public.shk_bar_orders (venue, created_at desc);
alter table public.shk_bar_orders enable row level security;

-- ---------------------------------------------------------------------------
-- 1. Radar ping: now also stores the seat/area
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_ping(text,text,text,text,text,text,text);
create or replace function public.shk_presence_ping(
  p_device text, p_name text, p_vibe text default '', p_where text default '',
  p_venue text default 'trap-house', p_music text default '', p_photo text default null,
  p_seat text default ''
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_photo text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  v_photo := case
    when p_photo is null then null
    when p_photo = '' then ''
    when p_photo like 'data:image/%' and length(p_photo) <= 300000 then p_photo
    when p_photo like 'https://%' and length(p_photo) <= 500 then p_photo
    else '' end;
  insert into shk_presence (device_id, display_name, vibe, spot, seat, venue, music, photo, open, updated_at)
  values (p_device, left(p_name,40), left(coalesce(p_vibe,''),40), left(coalesce(p_where,''),60),
          left(coalesce(p_seat,''),60), left(coalesce(nullif(p_venue,''),'trap-house'),40),
          left(coalesce(p_music,''),80), coalesce(v_photo,''), true, now())
  on conflict (device_id) do update
    set display_name = excluded.display_name,
        vibe         = excluded.vibe,
        spot         = excluded.spot,
        seat         = excluded.seat,
        venue        = excluded.venue,
        music        = excluded.music,
        photo        = case when v_photo is null then shk_presence.photo else v_photo end,
        open         = true,
        updated_at   = now();
  return jsonb_build_object('ok', true, 'pid', public.shk_patron_tag(p_device));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Radar list: now returns seat too
-- ---------------------------------------------------------------------------
create or replace function public.shk_presence_list(
  p_device text default null, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'pid',   public.shk_patron_tag(device_id),
           'name',  display_name,
           'vibe',  vibe,
           'where', spot,
           'seat',  seat,
           'music', music,
           'photo', photo,
           'venue', venue,
           'mine',  device_id = coalesce(p_device,''),
           'mins',  greatest(0, round(extract(epoch from (now() - updated_at)) / 60)::int)
         ) order by updated_at desc), '[]'::jsonb)
  from shk_presence
  where open
    and display_name <> ''
    and updated_at > now() - interval '90 minutes'
    and (coalesce(p_venue,'') = '' or venue = p_venue);
$$;

-- ---------------------------------------------------------------------------
-- 3. Request a booking for a DJ or an artist
-- ---------------------------------------------------------------------------
create or replace function public.shk_booking_request(
  p_device text, p_name text, p_kind text default 'artist', p_target text default '',
  p_date text default '', p_venue text default 'trap-house', p_contact text default '',
  p_message text default ''
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_kind text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  if coalesce(p_target,'') = '' then raise exception 'no_target'; end if;
  v_kind := case when p_kind = 'dj' then 'dj' else 'artist' end;
  insert into shk_bookings (kind, target_name, patron_device, patron_name, event_date, venue, contact, message)
  values (v_kind, left(p_target,60), p_device, left(p_name,40), left(coalesce(p_date,''),40),
          left(coalesce(nullif(p_venue,''),'trap-house'),40), left(coalesce(p_contact,''),80),
          left(coalesce(p_message,''),200))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'kind', v_kind, 'target', left(p_target,60));
end $$;

create or replace function public.shk_my_bookings(p_device text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'kind', kind, 'target', target_name, 'date', event_date,
           'venue', venue, 'status', status, 'mins', greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from shk_bookings
  where patron_device = p_device and created_at > now() - interval '30 days';
$$;

-- ---------------------------------------------------------------------------
-- 4. Record a bar order placed from a seat (payment already done as a gift)
-- ---------------------------------------------------------------------------
create or replace function public.shk_bar_order_create(
  p_device text, p_name text, p_venue text default 'trap-house', p_seat text default '',
  p_items jsonb default '[]'::jsonb, p_total int default 0
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  insert into shk_bar_orders (patron_device, patron_name, venue, seat, items, total_kes, status)
  values (p_device, left(p_name,40), left(coalesce(nullif(p_venue,''),'trap-house'),40),
          left(coalesce(p_seat,''),60), coalesce(p_items,'[]'::jsonb), greatest(0, coalesce(p_total,0)), 'paid')
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.shk_my_bar_orders(p_device text, p_venue text default null)
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'seat', seat, 'items', items, 'total', total_kes,
           'status', status, 'mins', greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from shk_bar_orders
  where patron_device = p_device
    and created_at > now() - interval '12 hours'
    and (coalesce(p_venue,'') = '' or venue = p_venue);
$$;

-- ---------------------------------------------------------------------------
-- 5. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_presence_ping(text,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_presence_list(text,text)                             to anon, authenticated;
grant execute on function public.shk_booking_request(text,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_my_bookings(text)                                   to anon, authenticated;
grant execute on function public.shk_bar_order_create(text,text,text,text,jsonb,int)      to anon, authenticated;
grant execute on function public.shk_my_bar_orders(text,text)                            to anon, authenticated;
revoke execute on function public.shk_patron_tag(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Probes (expect [] for each)
-- ---------------------------------------------------------------------------
select public.shk_presence_list(null,'trap-house') as seats_probe;
select public.shk_my_bookings('probe-device') as bookings_probe;
select public.shk_my_bar_orders('probe-device','trap-house') as bar_probe;
