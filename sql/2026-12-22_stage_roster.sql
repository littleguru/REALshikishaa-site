-- 2026-12-22 · Stage votes by artist name + calm 5-phone simulation
--
-- 1. Artists on the stage are real rows in shikishaa.artists. The app used to
--    show a hard-coded roster (Baldcult, MWAOO AHUH, Mlami Official) while
--    votes went to the database index. When the roster changed, the screen
--    showed one name and the vote landed on another artist.
--    shk_vote_artist_name() takes the artist NAME, looks up the current index
--    and records the vote. The old shk_vote_artist(p_idx) stays for old phones.
--
-- 2. Simulated phones are not real QR scans. _sim_room() marks them qr = false
--    so the QR counter shows only phones that really scanned the code.
--
-- 3. shk_sim_tick() still keeps the 5 simulated phones alive every minute, but
--    it adds only a small, slow vote drift. Before, it added 3-9 votes every
--    minute for days, so fake songs reached 2,000 votes and buried real ones.

create or replace function public.shk_vote_artist_name(p_device text, p_artist text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_idx int; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  select idx into v_idx from artists where lower(name) = lower(btrim(coalesce(p_artist, '')));
  if v_idx is null then raise exception 'gone'; end if;
  insert into artist_voters (night, idx, device) values (c.night, v_idx, p_device)
  on conflict do nothing;
  ins := found;
  if ins then update artists set free_votes = free_votes + 1 where idx = v_idx; end if;
  return jsonb_build_object('ok', true, 'already', not ins, 'idx', v_idx);
end $function$;

revoke all on function public.shk_vote_artist_name(text, text) from public;
grant execute on function public.shk_vote_artist_name(text, text) to anon, authenticated;

create or replace function shikishaa._sim_room(p_people integer default 5)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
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
  -- qr = false: only real phones that scanned the code count as QR scans.
  for i in 1..n loop
    dev := 'sim' || v_night || '_' || i;
    insert into presence (device, night, at, checked_in, qr, sim, joined_at)
    values (dev, v_night, now(), true, false, true, now() - make_interval(secs => (n - i + 30)))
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
end $function$;

create or replace function public.shk_sim_tick()
returns void
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_people int; v_rid uuid;
begin
  c := _cfg();
  v_people := coalesce(c.sim_people, 0);
  if v_people <= 0 then return; end if;
  -- Keep the simulated phones in the room.
  update presence set at = now() where night = c.night and sim;
  -- Slow, small vote drift: about 20 votes an hour for the whole room, not 9 a minute.
  if random() < 0.34 then
    select id into v_rid from requests where night = c.night and status = 'queued' order by random() limit 1;
    if v_rid is not null then
      update requests set free_votes = free_votes + 1 where id = v_rid;
      insert into request_voters (request_id, device, at)
      values (v_rid, 'sim' || c.night || '_' || (1 + floor(random() * v_people))::int, now())
      on conflict (request_id, device) do update set at = excluded.at;
    end if;
  end if;
  if c.now_playing is not null and random() < 0.25 then
    update app_config set now_playing = jsonb_set(now_playing, '{v}', to_jsonb(coalesce((now_playing->>'v')::int, 0) + 1)) where id = 1;
  end if;
end $function$;

grant execute on function public.shk_sim_tick() to anon, authenticated;
