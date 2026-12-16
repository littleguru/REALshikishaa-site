-- ============================================================================
-- Shikishaa autonomy: Layer 1 (live autopilot) + Layer 2 (AI assist for every
-- stakeholder). Additive only. Safe to run again.
--
-- Hard limits live in the database, not in the browser:
--   * no money movement, refunds or payouts
--   * no track skipping or queue changes
--   * no payment mode changes
--   * no publishing a guest's name or phone
--   * autopilot runs at most max_actions_hour per hour and max_actions_day per day
--   * at least 60 seconds between automatic actions
--   * the pause switch always works without a confirmation code
-- ============================================================================

create table if not exists public.shk_ai_settings (
  id               int primary key default 1 check (id = 1),
  autopilot        boolean not null default false,
  mode             text not null default 'assist',
  max_actions_hour int not null default 12,
  max_actions_day  int not null default 80,
  updated_at       timestamptz not null default now()
);
insert into public.shk_ai_settings (id) values (1) on conflict (id) do nothing;

create table if not exists public.shk_ai_inbox (
  id         bigserial primary key,
  role       text not null,
  title      text not null,
  body       text not null default '',
  kind       text not null default 'suggestion',
  seen       boolean not null default false,
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists shk_ai_inbox_role on public.shk_ai_inbox (role, created_at desc);

create table if not exists public.shk_ai_actions (
  id         bigserial primary key,
  role       text not null default 'all',
  kind       text not null,
  message    text not null default '',
  trigger    text not null default 'auto',
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists shk_ai_actions_at on public.shk_ai_actions (created_at desc);

alter table public.shk_ai_settings enable row level security;
alter table public.shk_ai_inbox    enable row level security;
alter table public.shk_ai_actions  enable row level security;

create or replace function public.shk_ai_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'ok', true,
    'autopilot', s.autopilot,
    'mode', s.mode,
    'max_actions_hour', s.max_actions_hour,
    'max_actions_day', s.max_actions_day,
    'actions_hour', (select count(*) from shk_ai_actions where created_at > now() - interval '1 hour'),
    'actions_day', (select count(*) from shk_ai_actions where created_at > now() - interval '24 hours'),
    'inbox', (select count(*) from shk_ai_inbox),
    'inbox_unseen', (select count(*) from shk_ai_inbox where not seen),
    'updated_at', s.updated_at,
    'limits', jsonb_build_array(
      'No money movement, refunds or payouts.',
      'No track skipping and no queue changes.',
      'No payment mode changes.',
      'No guest names or phone numbers are published.',
      'Automatic actions stay under the hourly and daily caps.',
      'At least 60 seconds between automatic actions.',
      'The pause switch always works.'
    )
  )
  from shk_ai_settings s where s.id = 1;
$$;

create or replace function public.shk_ai_set(
  p_autopilot boolean default null,
  p_max_hour int default null,
  p_max_day int default null,
  p_confirm text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  select * into s from shk_ai_settings where id = 1;
  if p_autopilot is true and coalesce(upper(trim(p_confirm)), '') <> 'AUTOPILOT' then
    return jsonb_build_object('ok', false, 'why', 'confirm_needed');
  end if;
  update shk_ai_settings set
    autopilot = coalesce(p_autopilot, autopilot),
    max_actions_hour = least(20, greatest(1, coalesce(p_max_hour, max_actions_hour))),
    max_actions_day = least(120, greatest(5, coalesce(p_max_day, max_actions_day))),
    updated_at = now()
  where id = 1;
  insert into shk_ai_actions (role, kind, message, trigger)
  values ('all', case when coalesce(p_autopilot, s.autopilot) then 'autopilot_on' else 'autopilot_off' end,
          'Autopilot switch changed by the owner.', 'owner');
  return shk_ai_state();
end $$;

create or replace function public.shk_ai_advice(p_role text default 'crowd')
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare
  rl text := lower(coalesce(trim(p_role), 'crowd'));
  c record;
  live_now boolean := false;
  top_title text := '';
  top_artist text := '';
  top_votes int := 0;
  star_name text := '';
  star_votes int := 0;
  pulse int := 0;
  people int := 0;
  open_poll text := '';
  next_ev text := '';
  entries int := 0;
  exp_count int := 0;
begin
  if rl not in ('crowd','dj','venue','brands','artists','promoters') then rl := 'crowd'; end if;
  select * into c from shikishaa.app_config order by id limit 1;
  if c.id is not null then
    live_now := coalesce(c.live, false);
    select r.title, coalesce(r.artist, ''), coalesce(r.free_votes + r.boost_votes, 0)
      into top_title, top_artist, top_votes
      from shikishaa.requests r
     where r.night = c.night and r.status = 'queued' and r.approval = 'approved'
     order by r.free_votes + r.boost_votes desc, r.created_at limit 1;
    select coalesce(sum(r.free_votes + r.boost_votes), 0) into pulse
      from shikishaa.requests r where r.night = c.night;
    select p.question into open_poll from shikishaa.polls p
     where p.night = c.night and p.status = 'open' order by p.created_at desc limit 1;
    select e.name into next_ev from shikishaa.events e
     where e.status = 'upcoming' and e.starts_at > now() - interval '3 hours'
     order by e.starts_at limit 1;
  end if;
  select a.name, coalesce(a.free_votes + a.boost_votes, 0) into star_name, star_votes
    from shikishaa.artists a order by coalesce(a.free_votes + a.boost_votes, 0) desc limit 1;
  select count(distinct device) into people from shikishaa.presence where at > now() - interval '10 minutes';
  select count(*) into exp_count from public.shk_experiences where status = 'live';
  select count(*) into entries from public.shk_sponsor_entries where created_at > now() - interval '24 hours';

  if rl = 'crowd' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when live_now then 'The room is live now' else 'Get ready for the next night' end,
        'body', case when top_title <> '' then 'Vote for ' || top_title || ' or request your own song. Every vote pushes it up the wall.' else 'Open Songs and request the first track of the night.' end),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 2,
        'title', 'Win the Coca-Cola vibe',
        'body', 'Vote for a track to earn a draw entry. The winner opens the Coca-Cola vibe simulation: a catchy song, a cold drink and good energy.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Bring your people',
        'body', 'Share the room link. The wall shows the live queue, the crowd pulse and the poster with the QR in rotation.')
    );
  elsif rl = 'dj' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when top_title <> '' then 'Crowd favourite: ' || top_title else 'Open the first request' end,
        'body', case when top_title <> '' then 'It has ' || top_votes || ' vote(s). Keep it in earshot and let the room feel heard.' else 'Ask the crowd to request songs. The queue is empty right now.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Read the room energy',
        'body', 'Crowd pulse is ' || pulse || ' votes. ' || case when pulse < 10 then 'Open a quick poll to wake the room up.' when pulse < 40 then 'Call out the top two requests and ask for a vote.' else 'The room is moving. Announce the next drop and keep the run going.' end),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Help the wall help you',
        'body', 'The wall rotates the live panels, the poster for 6 minutes and the QR for 7 minutes. Tell the crowd to scan when the QR shows.')
    );
  elsif rl = 'venue' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when live_now then 'Night is live · keep the floor moving' else 'Start the night when the room is ready' end,
        'body', case when live_now then 'Pulse is ' || pulse || ' votes and about ' || people || ' phone(s) are active. Watch the money ledger and keep the floor staff ready.' else 'Open the night from the venue dashboard, then the wall and phones will follow within seconds.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Close the night clean',
        'body', 'At the end, open the venue dashboard and close the night. Held money is recognised, alerts are listed and nothing is lost.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Merch and tickets at the door',
        'body', 'Point patrons to the Shop tab and the wall QR. Orders wait in the venue dashboard until staff mark them collected.')
    );
  elsif rl = 'brands' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', 'Coca-Cola prize is live',
        'body', entries || ' draw entr' || case when entries = 1 then 'y' else 'ies' end || ' in the last 24 hours. The winner gets the Coca-Cola vibe simulation on their phone.'),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Give the room a reason to act',
        'body', 'A clear action works best: vote for a track, join the experience, or request a song. The sponsor desk draws a winner from real entries.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Sponsor without clutter',
        'body', 'One prize, one action. The phones stay clean, the room sees the brand on the prize card and the wall keeps the night moving.')
    );
  elsif rl = 'artists' then
    return jsonb_build_array(
      jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
        'title', case when coalesce(star_name, '') <> '' then star_name || ' is leading the stage vote' else 'Get on the stage vote' end,
        'body', case when coalesce(star_name, '') <> '' then 'They have ' || star_votes || ' vote(s). Share your artist page and ask the room to vote for you.' else 'Ask the room to vote for you in Nani Anapanda Stage.' end),
      jsonb_build_object('role', rl, 'kind', 'suggest', 'priority', 2,
        'title', 'Use the freestyle round',
        'body', 'When the DJ opens the 3-word round, the wall shows the words and the room votes. Prepare a short, clean bar for any three words.'),
      jsonb_build_object('role', rl, 'kind', 'tip', 'priority', 3,
        'title', 'Sell your work at the door',
        'body', 'Add your merch or art to the store. 90% goes to you and 10% to Shikishaa. Buyers collect at the door.')
    );
  else
    return jsonb_build_array(
      jsonb_build_object('role', 'promoters', 'kind', 'action', 'priority', 1,
        'title', exp_count || ' experience(s) live right now',
        'body', 'Create a night in Create, share the join code and set one clear goal. The room can join with one tap and no sign-in.'),
      jsonb_build_object('role', 'promoters', 'kind', 'suggest', 'priority', 2,
        'title', 'Give the room a simple action',
        'body', 'One action beats five. Ask people to vote the next track or join the night, then let the count grow on the screen.'),
      jsonb_build_object('role', 'promoters', 'kind', 'tip', 'priority', 3,
        'title', 'Next up: ' || coalesce(next_ev, 'your next night'),
        'body', 'Use the wall poster rotation and the QR to turn the room into joiners. The poster shows for 6 minutes and the QR for 7 minutes in each cycle.')
    );
  end if;
end $$;

create or replace function public.shk_ai_dispatch(p_role text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; n int := 0; ttl text; bdy text; knd text;
begin
  foreach r in array roles loop
    if coalesce(trim(p_role), '') <> '' and lower(trim(p_role)) <> r then continue; end if;
    for item in select jsonb_array_elements(shk_ai_advice(r)) loop
      ttl := coalesce(item->>'title', '');
      bdy := coalesce(item->>'body', '');
      knd := coalesce(item->>'kind', 'suggestion');
      if ttl = '' then continue; end if;
      if exists (select 1 from shk_ai_inbox x where x.role = r and x.title = ttl
                  and x.created_at > now() - interval '30 minutes') then continue; end if;
      insert into shk_ai_inbox (role, title, body, kind, meta)
      values (r, ttl, bdy, knd, jsonb_build_object('priority', coalesce((item->>'priority')::int, 2)));
      n := n + 1;
    end loop;
  end loop;
  if n > 0 then
    insert into shk_ai_actions (role, kind, message, trigger)
    values (coalesce(nullif(trim(p_role), ''), 'all'), 'dispatch', 'Sent ' || n || ' suggestion(s) to stakeholder inboxes.', 'manual');
  end if;
  return jsonb_build_object('ok', true, 'sent', n);
end $$;

create or replace function public.shk_ai_run(p_trigger text default 'auto')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s shk_ai_settings;
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; h int; d int; gap int; last_at timestamptz; n int;
begin
  select * into s from shk_ai_settings where id = 1;
  if not coalesce(s.autopilot, false) then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'paused');
  end if;
  select count(*) into h from shk_ai_actions where created_at > now() - interval '1 hour';
  select count(*) into d from shk_ai_actions where created_at > now() - interval '24 hours';
  if h >= s.max_actions_hour then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_hour', 'actions_hour', h, 'limit', s.max_actions_hour);
  end if;
  if d >= s.max_actions_day then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'hard_limit_day', 'actions_day', d, 'limit', s.max_actions_day);
  end if;
  select max(created_at) into last_at from shk_ai_actions where trigger <> 'owner';
  if last_at is not null and last_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', true, 'ran', false, 'why', 'cooldown');
  end if;
  select count(*) into n from shk_ai_actions where trigger <> 'owner';
  r := roles[(n % 6) + 1];
  select value into item from jsonb_array_elements(shk_ai_advice(r)) limit 1;
  insert into shk_ai_inbox (role, title, body, kind, meta)
  values (r, coalesce(item->>'title', 'Shikishaa AI suggestion'), coalesce(item->>'body', ''), 'autopilot',
          jsonb_build_object('priority', 1, 'trigger', coalesce(p_trigger, 'auto')));
  insert into shk_ai_actions (role, kind, message, trigger, meta)
  values (r, 'auto_suggest', left(coalesce(item->>'title', '') || ' — ' || coalesce(item->>'body', ''), 400),
          coalesce(p_trigger, 'auto'), jsonb_build_object('inbox_role', r));
  return jsonb_build_object('ok', true, 'ran', true, 'role', r, 'title', coalesce(item->>'title', ''),
                            'actions_hour', h + 1, 'max_hour', s.max_actions_hour,
                            'actions_day', d + 1, 'max_day', s.max_actions_day);
end $$;

create or replace function public.shk_ai_inbox_list(p_role text default '', p_limit int default 40)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'title', title, 'body', body, 'kind', kind,
    'seen', seen, 'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb)
  from (
    select * from shk_ai_inbox
     where coalesce(trim(p_role), '') = '' or role = lower(trim(p_role))
     order by created_at desc
     limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
$$;

create or replace function public.shk_ai_log(p_limit int default 40)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'kind', kind, 'message', message, 'trigger', trigger,
    'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb)
  from (
    select * from shk_ai_actions order by created_at desc
    limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
$$;

create or replace function public.shk_ai_seen(p_id bigint default null)
returns jsonb language sql security definer set search_path = public as $$
  with u as (
    update shk_ai_inbox set seen = true
     where (p_id is not null and id = p_id) or (p_id is null and not seen)
    returning 1
  ) select jsonb_build_object('ok', true) from (select count(*) from u) z;
$$;

revoke all on function public.shk_ai_state() from public;
revoke all on function public.shk_ai_set(boolean,int,int,text) from public;
revoke all on function public.shk_ai_advice(text) from public;
revoke all on function public.shk_ai_dispatch(text) from public;
revoke all on function public.shk_ai_run(text) from public;
revoke all on function public.shk_ai_inbox_list(text,int) from public;
revoke all on function public.shk_ai_log(int) from public;
revoke all on function public.shk_ai_seen(bigint) from public;

grant execute on function public.shk_ai_state() to anon, authenticated;
grant execute on function public.shk_ai_set(boolean,int,int,text) to anon, authenticated;
grant execute on function public.shk_ai_advice(text) to anon, authenticated;
grant execute on function public.shk_ai_dispatch(text) to anon, authenticated;
grant execute on function public.shk_ai_run(text) to anon, authenticated;
grant execute on function public.shk_ai_inbox_list(text,int) to anon, authenticated;
grant execute on function public.shk_ai_log(int) to anon, authenticated;
grant execute on function public.shk_ai_seen(bigint) to anon, authenticated;

select public.shk_ai_state() as ai_state;
select public.shk_ai_advice('crowd') as crowd;

-- ---------------------------------------------------------------------------
-- Layer 1 without a browser: database timer. Every 2 minutes the autopilot
-- ticks even when no phone or wall page is open. The hard limits above still
-- apply. The pause switch in shk_ai_set stops it at once.
-- ---------------------------------------------------------------------------
create extension if not exists pg_cron;
select cron.schedule('shk_ai_tick', '*/2 * * * *', $$select public.shk_ai_run('cron')$$);
