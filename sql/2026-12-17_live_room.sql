-- Live room counters, QR scan counting, next event and the test-room simulator.
-- Run after 2026-12-16_lock_ai_rpc.sql. Additive only.

alter table shikishaa.presence add column if not exists qr boolean not null default false;
alter table shikishaa.presence add column if not exists sim boolean not null default false;
alter table shikishaa.presence add column if not exists joined_at timestamptz not null default now();
alter table shikishaa.app_config add column if not exists sim_people integer not null default 0;

-- Count a phone that came in from a QR code. Also keeps the phone present in the room.
create or replace function public.shk_qr_scan(p_device text)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config; v_scans int; v_online int;
begin
  c := _cfg();
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  perform _rl(p_device, 'qr', 60, 20, 5000);
  insert into presence (device, night, at, qr, joined_at) values (p_device, c.night, now(), true, now())
  on conflict (device) do update set
    at = now(),
    qr = true,
    joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end,
    sim = case when presence.night = excluded.night then presence.sim else false end,
    checked_in = case when presence.night = excluded.night then presence.checked_in else false end,
    night = excluded.night;
  select count(*) into v_scans from presence where night = c.night and qr;
  select count(*) into v_online from presence where night = c.night and at > now() - interval '2 minutes';
  return jsonb_build_object('ok', true, 'scans', v_scans, 'online', v_online);
end $$;
grant execute on function public.shk_qr_scan(text) to anon, authenticated;

-- Check-in keeps the join time when the same night continues.
create or replace function public.shk_checkin(p_device text, p_token text)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config;
begin
  c := _cfg();
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  perform _rl(p_device, 'checkin', 60, 10, 3000);
  if p_token is null or length(p_token) <> 10 or (p_token <> _door_token(0) and p_token <> _door_token(1)) then raise exception 'bad_token'; end if;
  insert into presence (device, night, at, checked_in, joined_at) values (p_device, c.night, now(), true, now())
  on conflict (device) do update set
    night = excluded.night, at = now(), checked_in = true,
    joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end;
  return jsonb_build_object('ok', true);
end $$;

-- The app board: now returns live room counts, QR scan count and the caller's place in the room.
create or replace function public.shk_board(p_device text default null::text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare
  c app_config; q jsonb; s jsonb; ce jsonb; mr jsonb; ma jsonb; mh jsonb; mom jsonb; mc jsonb; pulse bigint;
  ts jsonb; ta jsonb; ev jsonb; nx jsonb; ci boolean := false; hz jsonb; stats jsonb; you_no int := null;
begin
  c := _cfg();
  if p_device ~ '^[A-Za-z0-9_-]{8,64}$' then
    -- presence: at most one write a minute per phone
    insert into presence (device, night, at, joined_at) values (p_device, c.night, now(), now())
    on conflict (device) do update
      set at = now(),
          joined_at = case when presence.night = excluded.night then presence.joined_at else excluded.joined_at end,
          qr = case when presence.night = excluded.night then presence.qr else false end,
          sim = case when presence.night = excluded.night then presence.sim else false end,
          checked_in = case when presence.night = excluded.night then presence.checked_in else false end,
          night = excluded.night
      where presence.at < now() - interval '45 seconds' or presence.night <> excluded.night;
    select coalesce(checked_in, false) into ci from presence where device = p_device and night = c.night;
    select count(*) + 1 into you_no from presence p
      join presence me on me.device = p_device and me.night = c.night
     where p.night = c.night and (p.joined_at, p.device) < (me.joined_at, me.device);
    if random() < 0.01 then delete from presence where at < now() - interval '2 days' and not sim; end if;
  end if;
  select jsonb_build_object('id', e.id, 'name', e.name, 'starts', e.starts_at, 'status', e.status) into ev from events e where e.id = c.event_id;
  select jsonb_build_object('id', e.id, 'name', e.name, 'venue', e.venue, 'area', e.area, 'starts', e.starts_at, 'note', e.note, 'dj', e.dj_name) into nx
    from events e where e.status = 'upcoming' and e.starts_at > now() - interval '3 hours' order by e.starts_at limit 1;
  if not c.live then
    return jsonb_build_object('live', false, 'message', c.message, 'payments_mode', c.payments_mode,
      'venue', c.venue, 'area', c.area, 'dj_name', c.dj_name, 'event', ev, 'next', nx,
      'checkin_required', c.require_checkin, 'checked_in', ci,
      'now', null, 'pulse', 0, 'main', null, 'moments', '[]'::jsonb, 'queue','[]'::jsonb,'stage','[]'::jsonb,'celebs','[]'::jsonb,
      'stats', jsonb_build_object(
        'online',  (select count(*) from presence where night = c.night and at > now() - interval '2 minutes'),
        'guests',  (select count(*) from presence where night = c.night),
        'scans',   (select count(*) from presence where night = c.night and qr),
        'sim',     (select count(*) from presence where night = c.night and sim)),
      'you_no', you_no,
      'my', jsonb_build_object('requests','[]'::jsonb,'artists','[]'::jsonb,'hearts','[]'::jsonb));
  end if;
  select coalesce(jsonb_agg(x), '[]') into q from (
    select jsonb_build_object('id', id, 'title', title, 'artist', artist, 'bpm', bpm, 'cover', cover, 'ded', dedication,
             'v', free_votes + boost_votes, 't', (extract(epoch from created_at) * 1000)::bigint) as x
      from requests where night = c.night and status = 'queued' and approval = 'approved'
     order by free_votes + boost_votes desc, created_at limit 100) z;
  select coalesce(jsonb_agg(jsonb_build_object('i', idx, 'name', name, 'n', free_votes + boost_votes) order by idx), '[]') into s from artists;
  select coalesce(jsonb_agg(x), '[]') into ce from (
    select jsonb_build_object('id', id, 'name', name, 'occ', occasion, 'n', gift_n, 'g', gift_kes, 'h', hearts,
             't', (extract(epoch from created_at) * 1000)::bigint) as x
      from celebrations where night = c.night order by created_at desc limit 50) z;
  select coalesce(jsonb_agg(rv.request_id), '[]') into mr
    from request_voters rv join requests r on r.id = rv.request_id
   where rv.device = p_device and r.night = c.night and r.status = 'queued';
  select coalesce(jsonb_agg(idx), '[]') into ma from artist_voters where night = c.night and device = p_device;
  select coalesce(jsonb_agg(h.celebration_id), '[]') into mh
    from celebration_hearts h join celebrations cc on cc.id = h.celebration_id where h.device = p_device and cc.night = c.night;
  select coalesce(sum(free_votes + boost_votes), 0) into pulse from requests where night = c.night;
  select jsonb_build_object('name', name, 'occ', occasion, 'n', gift_n, 'g', gift_kes, 'h', hearts) into mc
    from celebrations where night = c.night order by (gift_kes / 50.0 + hearts) desc, created_at desc limit 1;
  select coalesce(jsonb_agg(m.x order by m.t desc), '[]') into mom from (
    select jsonb_build_object('type', 'shout', 'to', to_name, 'msg', message, 'from', from_name, 't', (extract(epoch from created_at) * 1000)::bigint) as x,
           extract(epoch from created_at) as t
      from shouts where night = c.night and approved and not dismissed
    union all
    select jsonb_build_object('type', 'celeb', 'name', name, 'occ', occasion, 't', (extract(epoch from created_at) * 1000)::bigint),
           extract(epoch from created_at)
      from celebrations where night = c.night
    order by t desc limit 12) m;
  -- trending: what is gaining fastest in the last 10 minutes (free votes count 1, paid boosts count 2)
  select coalesce(jsonb_agg(x), '[]') into ts from (
    select jsonb_build_object('id', r.id, 'title', r.title, 'artist', r.artist, 'cover', r.cover, 'up', t.score) as x
      from requests r join (
        select request_id, sum(w)::int as score from (
          select request_id, 1 as w from request_voters where at > now() - interval '10 minutes'
          union all
          select ref::uuid, 2 from payments where night = c.night and kind = 'boost' and status = 'paid' and created_at > now() - interval '10 minutes') u
        group by 1) t on t.request_id = r.id
     where r.night = c.night and r.status = 'queued' and r.approval = 'approved'
     order by t.score desc, r.created_at limit 3) z;
  select coalesce(jsonb_agg(x), '[]') into ta from (
    select jsonb_build_object('i', a.idx, 'name', a.name, 'up', t.score) as x
      from artists a join (
        select idx, sum(w)::int as score from (
          select idx, 1 as w from artist_voters where night = c.night and at > now() - interval '10 minutes'
          union all
          select ref::int, 2 from payments where night = c.night and kind = 'stage' and status = 'paid' and created_at > now() - interval '10 minutes') u
        group by 1) t on t.idx = a.idx
     order by t.score desc, a.idx limit 3) z;
  hz := _heat();
  stats := jsonb_build_object(
    'online',  (select count(*) from presence where night = c.night and at > now() - interval '2 minutes'),
    'guests',  (select count(*) from presence where night = c.night),
    'scans',   (select count(*) from presence where night = c.night and qr),
    'sim',     (select count(*) from presence where night = c.night and sim),
    'requests',(select count(*) from requests where night = c.night and approval <> 'rejected'),
    'shouts',  (select count(*) from shouts where night = c.night and not dismissed),
    'celebs',  (select count(*) from celebrations where night = c.night),
    'reactions',(select coalesce(sum(n), 0) from reaction_buckets where night = c.night));
  return jsonb_build_object('live', true, 'message', c.message, 'payments_mode', c.payments_mode,
    'venue', c.venue, 'area', c.area, 'dj_name', c.dj_name, 'event', ev, 'next', nx,
    'checkin_required', c.require_checkin, 'checked_in', ci,
    'now', c.now_playing, 'pulse', pulse, 'main', mc, 'moments', mom, 'trending_songs', ts, 'trending_artists', ta,
    'heat', hz -> 'heat', 'acts', hz -> 'acts', 'stats', stats, 'you_no', you_no,
    'battle', _battle_json(c.night, p_device), 'poll', _poll_json(c.night, p_device),
    'rx', _reactions(c.night, 15),
    'queue', q, 'stage', s, 'celebs', ce, 'my', jsonb_build_object('requests', mr, 'artists', ma, 'hearts', mh));
end $function$;

-- ---------------------------------------------------------------------------
-- Test room: clears tonight's live data and fills the room with simulated people and songs.
-- p_people = 0 clears the live data and stops the simulation. Call with 5 to make the real
-- phone the 6th person in the room, or 190 to test how it runs with a full room.
-- ---------------------------------------------------------------------------
create or replace function shikishaa._sim_room(p_people int default 5)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare
  c app_config;
  n int := greatest(0, least(coalesce(p_people, 5), 500));
  i int; j int; rid uuid; top jsonb; v_night int; dev text; w numeric;
  songs jsonb := '[["Calm Down","Rema",107],["Essence","Wizkid ft. Tems",104],["Last Last","Burna Boy",86],["Suzanna","Sauti Sol",102],["Unavailable","Davido",108],["Terminator","King Promise",105],["Rush","Ayra Starr",103],["Bandana","Fireboy DML",101],["understand","Omah Lay",98],["Love Nwantiti","CKay",96],["Baby Riddim","Fave",100],["Asiwaju","Ruger",104],["Sungba","Asake",110],["Organise","Asake",108],["Tshwala Bam","TitoM & Yuppe",112],["Water","Tyla",117],["Mnike","Tyler ICU",115],["Sensational","Chris Brown",100],["Mbwe","Falz",95],["Nakupenda","Patoranking",102],["Woman","Rema",99],["Kante","Davido",105],["Joha","Asake",106],["Dai Dai","Sauti Sol",100]]'::jsonb;
begin
  c := _cfg();
  -- clear tonight's live data
  delete from request_voters;
  delete from celebration_hearts;
  delete from battle_voters;
  delete from poll_voters;
  delete from poll_options;
  delete from requests;
  delete from celebrations;
  delete from shouts;
  delete from presence;
  delete from reaction_buckets;
  delete from battles;
  delete from polls;
  delete from artist_voters;
  delete from payments where coalesce(mode, '') <> 'live';
  update artists set free_votes = 0, boost_votes = 0, boost_kes = 0;
  update app_config set night = night + 1, wall_pick = null, now_playing = null,
         sim_people = n, updated_at = now() where id = 1 returning * into c;
  v_night := c.night;
  if n = 0 then
    return jsonb_build_object('ok', true, 'people', 0, 'night', v_night);
  end if;

  -- simulated people. They join before the real phone, so the real phone comes next.
  for i in 1..n loop
    dev := 'sim' || v_night || '_' || i;
    insert into presence (device, night, at, checked_in, qr, sim, joined_at)
    values (dev, v_night, now(), true, true, true, now() - make_interval(secs => (n - i + 30)))
    on conflict (device) do update set
      night = excluded.night, at = excluded.at, checked_in = excluded.checked_in,
      qr = excluded.qr, sim = excluded.sim, joined_at = excluded.joined_at;
  end loop;

  -- songs with votes scaled to the size of the room
  for i in 0 .. jsonb_array_length(songs) - 1 loop
    top := songs -> i;
    w := case when i < 8 then (1.0 - i * 0.11) else 0.12 end;
    insert into requests (night, title, artist, bpm, free_votes, boost_votes, boost_kes, status, approval, device, created_at)
    values (v_night, top->>0, top->>1, (top->>2)::numeric,
            greatest(1, round(n * w)::int), 0, 0, 'queued', 'approved',
            'sim' || v_night || '_seed', now() - make_interval(secs => i * 90))
    returning id into rid;
    if i < 6 then
      for j in 1..n loop
        insert into request_voters (request_id, device, at)
        values (rid, 'sim' || v_night || '_' || j, now() - make_interval(secs => ((j + i * 3) % 540)))
        on conflict do nothing;
      end loop;
    end if;
  end loop;

  insert into reaction_buckets (night, bucket, kind, n)
  values
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'fire', greatest(1, round(n * 1.6)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'heart', greatest(1, round(n * 0.9)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'hands', greatest(1, round(n * 0.5)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'dance', greatest(1, round(n * 0.4)::int)),
    (v_night, date_trunc('minute', now()) - interval '1 minute', 'party', greatest(1, round(n * 0.3)::int))
  on conflict (night, bucket, kind) do update set n = excluded.n;

  update app_config set now_playing = jsonb_build_object(
    't', (extract(epoch from now()) * 1000)::bigint,
    'title', (songs->0->>0), 'artist', (songs->0->>1), 'bpm', (songs->0->>2)::numeric,
    'v', greatest(1, n), 'ded', null, 'cover', null
  ) where id = 1;

  return jsonb_build_object('ok', true, 'people', n, 'songs', jsonb_array_length(songs), 'night', v_night);
end $$;
revoke all on function shikishaa._sim_room(int) from public, anon, authenticated;

-- Staff-callable wrapper for the DJ / venue console.
create or replace function public.shk_sim_room(p_people int default 5)
returns jsonb language plpgsql security definer set search_path = shikishaa, pg_temp as $$
begin
  perform _require_staff();
  return shikishaa._sim_room(p_people);
end $$;
revoke all on function public.shk_sim_room(int) from public, anon;
grant execute on function public.shk_sim_room(int) to authenticated;

-- Every minute: keep simulated people present and add a few votes so songs move like a live room.
create or replace function public.shk_sim_tick()
returns void language plpgsql security definer set search_path = shikishaa, pg_temp as $$
declare c app_config; v_people int;
begin
  c := _cfg();
  v_people := coalesce(c.sim_people, 0);
  if v_people <= 0 then return; end if;
  update presence set at = now() where night = c.night and sim;
  update requests set free_votes = free_votes + 1 + (random() * 2)::int
   where id in (select id from requests where night = c.night and status = 'queued' order by random() limit 3);
  insert into request_voters (request_id, device, at)
  select r.id, 'sim' || c.night || '_' || (((g + floor(extract(epoch from now()) / 60)::int) % v_people) + 1)::text, now()
    from (select id from requests where night = c.night and status = 'queued' order by free_votes desc limit 3) r
    cross join generate_series(1, least(v_people, 8)) g
  on conflict (request_id, device) do update set at = excluded.at;
  insert into reaction_buckets (night, bucket, kind, n)
  values (c.night, date_trunc('minute', now()), 'fire', greatest(1, round(v_people * 0.1)::int))
  on conflict (night, bucket, kind) do update set n = reaction_buckets.n + excluded.n;
  if c.now_playing is not null then
    update app_config set now_playing = jsonb_set(now_playing, '{v}', to_jsonb(coalesce((now_playing->>'v')::int, 0) + 1 + (random() * 2)::int)) where id = 1;
  end if;
end $$;
revoke all on function public.shk_sim_tick() from public, anon, authenticated;

do $$
declare jid bigint;
begin
  select jobid into jid from cron.job where jobname = 'shk_sim_tick' limit 1;
  if jid is not null then perform cron.unschedule(jid); end if;
  perform cron.schedule('shk_sim_tick', '* * * * *', 'select public.shk_sim_tick()');
end $$;

-- Put the next event on the calendar: next Tuesday, 8pm to 4am at Alfakher.
-- 8pm Nairobi time is 17:00 UTC.
update shikishaa.events
   set starts_at = case when date_trunc('week', now()) + interval '1 day 17 hours' > now()
                        then date_trunc('week', now()) + interval '1 day 17 hours'
                        else date_trunc('week', now()) + interval '8 days 17 hours' end,
       venue = 'ALFAKHER LOUNGE',
       note = '8PM to 4AM',
       status = 'upcoming'
 where id = (select id from shikishaa.events where name = 'SHIKISHAA LAUNCH' limit 1);

grant execute on function public.shk_board(text) to anon, authenticated;
