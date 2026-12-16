-- ============================================================================
-- Lock Shikishaa AI RPCs behind admin auth (or a secret) and keep the AI in
-- the background. Run this in the Supabase SQL editor AFTER
-- 2026-12-16_autonomy.sql. Additive constraints only, safe to run again.
--
-- What changes
--   * anon (patrons) can no longer call any shk_ai_* RPC.
--   * Write RPCs -- shk_ai_set, shk_ai_dispatch, shk_ai_run, shk_ai_seen --
--     require a signed-in OWNER account, the service role, the shared secret
--     header, or a direct database call (pg_cron / SQL editor).
--   * Read RPCs -- shk_ai_state, shk_ai_log -- are owner-only.
--   * shk_ai_inbox_list lets DJ and venue accounts read only their own
--     inbox, so suggestions reach each stakeholder's phone.
--   * The AI keeps running in the background through pg_cron every 2 minutes.
--
-- Optional shared secret (for scripts or external automation):
--   in the SQL editor run:
--     alter database postgres set app.ai_write_secret = 'a-long-random-string';
--   then send the header  x-shikishaa-ai-key: a-long-random-string
-- ============================================================================

create or replace function public.shk_ai_guard()
returns void language plpgsql stable security definer set search_path = public, auth as $$
declare
  raw_hdr text := nullif(current_setting('request.headers', true), '');
  hdr jsonb;
  claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  jwt_role text := coalesce(claims->>'role', nullif(current_setting('request.jwt.claim.role', true), ''), '');
  secret text := nullif(current_setting('app.ai_write_secret', true), '');
  rl text := '';
begin
  -- Direct database calls (pg_cron, SQL editor) have no HTTP headers.
  if raw_hdr is null then return; end if;
  hdr := raw_hdr::jsonb;

  -- Edge functions using the service role key.
  if jwt_role = 'service_role' then return; end if;

  -- Shared secret header, when the owner sets app.ai_write_secret.
  if secret is not null and coalesce(hdr->>'x-shikishaa-ai-key', '') = secret then
    return;
  end if;

  -- Real admin auth: a signed-in Supabase account whose role is owner.
  if auth.uid() is not null then
    begin
      if to_regprocedure('public.shk_my_role()') is not null then
        execute 'select public.shk_my_role()' into rl;
      end if;
    exception when others then
      rl := '';
    end;
    if lower(coalesce(rl, '')) in ('owner', 'director', 'admin') then
      return;
    end if;
  end if;

  raise exception 'admin_only' using errcode = '42501';
end $$;
revoke all on function public.shk_ai_guard() from public;

-- Only the owner account may change autopilot settings.
create or replace function public.shk_ai_set(
  p_autopilot boolean default null,
  p_max_hour int default null,
  p_max_day int default null,
  p_confirm text default ''
) returns jsonb language plpgsql security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  perform public.shk_ai_guard();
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

-- Dispatch suggestions to stakeholder phone inboxes (owner only).
create or replace function public.shk_ai_dispatch(p_role text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; n int := 0; ttl text; bdy text; knd text;
begin
  perform public.shk_ai_guard();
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

-- Background autopilot tick. pg_cron calls this directly as postgres (allowed);
-- HTTP callers need owner auth or the secret.
create or replace function public.shk_ai_run(p_trigger text default 'auto')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s shk_ai_settings;
  roles text[] := array['crowd','dj','venue','brands','artists','promoters'];
  r text; item jsonb; h int; d int; gap int; last_at timestamptz; n int;
begin
  perform public.shk_ai_guard();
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

-- Mark suggestions as read (owner only).
create or replace function public.shk_ai_seen(p_id bigint default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.shk_ai_guard();
  update shk_ai_inbox set seen = true
   where (p_id is not null and id = p_id) or (p_id is null and not seen);
  return jsonb_build_object('ok', true);
end $$;

-- Owner-only console state.
create or replace function public.shk_ai_state()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s shk_ai_settings;
begin
  perform public.shk_ai_guard();
  select * into s from shk_ai_settings where id = 1;
  return jsonb_build_object(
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
      'The pause switch always works; autopilot runs in the background.'
    )
  );
end $$;

-- Owner-only action log.
create or replace function public.shk_ai_log(p_limit int default 40)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  perform public.shk_ai_guard();
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'kind', kind, 'message', message, 'trigger', trigger,
    'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb) into out
  from (
    select * from shk_ai_actions order by created_at desc
    limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
  return out;
end $$;

-- Stakeholder inbox: owner sees all roles; DJ and venue see only their own role.
create or replace function public.shk_ai_inbox_list(p_role text default '', p_limit int default 40)
returns jsonb language plpgsql stable security definer set search_path = public, auth as $$
declare
  rl text := '';
  want text := lower(trim(coalesce(p_role, '')));
  out jsonb;
begin
  if auth.uid() is null then
    raise exception 'admin_only' using errcode = '42501';
  end if;
  begin
    if to_regprocedure('public.shk_my_role()') is not null then
      execute 'select public.shk_my_role()' into rl;
    end if;
  exception when others then
    rl := '';
  end;
  rl := lower(coalesce(rl, ''));
  if rl not in ('owner', 'director', 'admin') then
    if rl in ('dj', 'venue') then
      want := rl;
    else
      want := '__no_role__';
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'role', role, 'title', title, 'body', body, 'kind', kind,
    'seen', seen, 'meta', meta, 'created_at', created_at
  ) order by created_at desc), '[]'::jsonb) into out
  from (
    select * from shk_ai_inbox
     where want = '' or role = want
     order by created_at desc
     limit least(100, greatest(1, coalesce(p_limit, 40)))
  ) x;
  return out;
end $$;

-- Grants: nothing for anon; signed-in accounts only, and the DB guard decides.
revoke all on function public.shk_ai_state() from public, anon;
revoke all on function public.shk_ai_set(boolean,int,int,text) from public, anon;
revoke all on function public.shk_ai_advice(text) from public, anon;
revoke all on function public.shk_ai_dispatch(text) from public, anon;
revoke all on function public.shk_ai_run(text) from public, anon;
revoke all on function public.shk_ai_inbox_list(text,int) from public, anon;
revoke all on function public.shk_ai_log(int) from public, anon;
revoke all on function public.shk_ai_seen(bigint) from public, anon;

grant execute on function public.shk_ai_state() to authenticated;
grant execute on function public.shk_ai_set(boolean,int,int,text) to authenticated;
grant execute on function public.shk_ai_advice(text) to authenticated;
grant execute on function public.shk_ai_dispatch(text) to authenticated;
grant execute on function public.shk_ai_run(text) to authenticated;
grant execute on function public.shk_ai_inbox_list(text,int) to authenticated;
grant execute on function public.shk_ai_log(int) to authenticated;
grant execute on function public.shk_ai_seen(bigint) to authenticated;

-- Keep the AI running in the background even when no page is open.
select cron.schedule('shk_ai_tick', '*/2 * * * *', $$select public.shk_ai_run('cron')$$);

-- Probe: anon must not be able to execute any shk_ai_* function.
select p.proname,
       has_function_privilege('anon', p.oid, 'execute')          as anon_can_run,
       has_function_privilege('authenticated', p.oid, 'execute') as signed_in_can_run
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname like 'shk_ai_%'
order by 1;
