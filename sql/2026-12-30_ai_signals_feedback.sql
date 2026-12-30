-- ============================================================================
-- Shikishaa AI: more signals, one step at a time, feedback scoring.
-- Additive only. Safe to run again.
-- ============================================================================

-- 1. Feedback column on the inbox.
alter table public.shk_ai_inbox
  add column if not exists useful boolean;

-- 2. More signals in advice: queue length, total votes, wall queue, MC vote,
--    DJ scores, sponsor entries, experiences. Returns ONE suggestion per role.
create or replace function public.shk_ai_advice(p_role text default 'crowd')
returns jsonb language plpgsql stable security definer set search_path = public, shikishaa as $$
declare
  rl text := lower(coalesce(trim(p_role), 'crowd'));
  c record;
  live_now boolean := false;
  queue_count int := 0;
  top_title text := '';
  top_artist text := '';
  top_votes int := 0;
  pulse int := 0;
  people int := 0;
  open_poll text := '';
  next_ev text := '';
  star_name text := '';
  star_votes int := 0;
  exp_count int := 0;
  sponsor_entries int := 0;
  wall_pending int := 0;
  mc_home int := 0;
  mc_stay int := 0;
  dj_top text := '';
  dj_top_score int := 0;
begin
  if rl not in ('crowd','dj','venue','brands','artists','promoters') then rl := 'crowd'; end if;
  select * into c from shikishaa.app_config order by id limit 1;
  if c.id is not null then
    live_now := coalesce(c.live, false);
    select count(*) into queue_count from shikishaa.requests r
      where r.night = c.night and r.status = 'queued' and r.approval = 'approved';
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
  select count(*) into sponsor_entries from public.shk_sponsor_entries where created_at > now() - interval '24 hours';
  select count(*) into wall_pending from public.shk_wall_posts where status = 'pending';
  select count(*) into mc_home from public.shk_payments
    where kind = 'mcvote' and status = 'recognised' and coalesce(payload->>'side','') = 'home';
  select count(*) into mc_stay from public.shk_payments
    where kind = 'mcvote' and status = 'recognised' and coalesce(payload->>'side','') = 'stay';
  select coalesce(payload->>'dj', ''), count(*) into dj_top, dj_top_score
    from public.shk_payments
    where kind = 'djvote' and status = 'recognised'
    group by payload->>'dj'
    order by count(*) desc limit 1;

  if rl = 'crowd' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when live_now then 'The room is live now' else 'Get ready for the next night' end,
      'body', case when top_title <> '' then 'Top request: ' || top_title || ' (' || top_votes || ' votes). Vote or request your own song. Queue has ' || queue_count || ' track(s).' else 'Open Songs and request the first track. About ' || people || ' phone(s) are here.' end));
  elsif rl = 'dj' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when top_title <> '' then 'Crowd favourite: ' || top_title else 'Open the first request' end,
      'body', case when top_title <> '' then 'It has ' || top_votes || ' vote(s). Pulse is ' || pulse || '. ' || case when pulse < 10 then 'Open a quick poll to wake the room.' when pulse < 40 then 'Call out the top two requests.' else 'Room is moving. Announce the next drop.' end else 'Queue is empty. Ask the crowd to request songs.' end));
  elsif rl = 'venue' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when live_now then 'Night is live' else 'Start the night when ready' end,
      'body', case when live_now then 'Pulse ' || pulse || ' votes, ' || people || ' phone(s), ' || wall_pending || ' wall post(s) pending, ' || mc_home || ' go-home vs ' || mc_stay || ' stay votes.' else 'Open the night from the dashboard. Wall and phones follow in seconds.' end));
  elsif rl = 'brands' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', 'Trap House prize is live',
      'body', sponsor_entries || ' draw entr' || case when sponsor_entries = 1 then 'y' else 'ies' end || ' in 24h. Only the winner opens the Street Colaa Trap House experience on their phone.'));
  elsif rl = 'artists' then
    return jsonb_build_array(jsonb_build_object('role', rl, 'kind', 'action', 'priority', 1,
      'title', case when coalesce(star_name, '') <> '' then star_name || ' leads the stage vote' else 'Get on the stage vote' end,
      'body', case when coalesce(star_name, '') <> '' then star_name || ' has ' || star_votes || ' vote(s). Share your artist page. Top DJ: ' || coalesce(dj_top, 'none') || ' (' || dj_top_score || ').' else 'Ask the room to vote for you in Nani Anapanda Stage.' end));
  else
    return jsonb_build_array(jsonb_build_object('role', 'promoters', 'kind', 'action', 'priority', 1,
      'title', exp_count || ' experience(s) live now',
      'body', 'Create a night in Create, share the join code, set one clear goal. Next event: ' || coalesce(next_ev, 'your next night') || '.'));
  end if;
end $$;

-- 3. Feedback RPC: staff marks a suggestion useful or not.
create or replace function public.shk_ai_feedback(p_id bigint, p_useful boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.shk_ai_inbox set useful = p_useful where id = p_id;
  insert into public.shk_ai_actions (role, kind, message, trigger, meta)
  select role, 'feedback', case when p_useful then 'Marked useful' else 'Marked not useful' end, 'staff',
         jsonb_build_object('inbox_id', p_id, 'useful', p_useful)
  from public.shk_ai_inbox where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.shk_ai_advice(text) from public;
revoke all on function public.shk_ai_feedback(bigint, boolean) from public;
grant execute on function public.shk_ai_advice(text) to anon, authenticated;
grant execute on function public.shk_ai_feedback(bigint, boolean) to anon, authenticated;

select public.shk_ai_advice('crowd') as crowd_advice;
