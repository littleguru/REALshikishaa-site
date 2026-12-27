-- ============================================================================
-- Shikishaa: Street Colaa prize by The Trap House, winner-only unlock
-- Run in the Supabase SQL editor after 2026-12-15_experience_api.sql.
-- Additive and safe to run again.
--
-- 1. The launch prize now says Street Colaa (not Coca-Cola). The prize is a
--    Trap House prize.
-- 2. shk_sponsored_list marks 'won' for the winning phone and keeps the drawn
--    prize on that phone's list.
-- 3. shk_sponsored_my_win tells the app if this phone is the winner. Only the
--    winner can open the Trap House experience.
-- 4. shk_sponsor_draw runs once per prize.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Rebrand the launch prize to Street Colaa, by The Trap House
-- ---------------------------------------------------------------------------
update public.shk_sponsors
   set name = 'Street Colaa',
       about = 'The Trap House launch prize. The prize is the Street Colaa vibe simulation on the winner phone.'
 where slug in ('coca-cola', 'street-colaa') or name ilike '%coca%cola%';

update public.shk_sponsors set slug = 'street-colaa'
 where slug = 'coca-cola'
   and not exists (select 1 from public.shk_sponsors where slug = 'street-colaa');

update public.shk_experiences
   set sponsor = 'The Trap House'
 where join_code = 'LAUNCH' or sponsor ilike '%coca%cola%';

update public.shk_sponsored_experiences
   set title = regexp_replace(title, 'coca[\s-]?cola', 'Street Colaa', 'gi'),
       prize = regexp_replace(prize, 'coca[\s-]?cola', 'Street Colaa', 'gi'),
       terms = regexp_replace(terms, 'coca[\s-]?cola', 'Street Colaa', 'gi')
 where title ilike '%coca%' or prize ilike '%coca%' or terms ilike '%coca%';

-- ---------------------------------------------------------------------------
-- 2. Prize list: only the winning phone sees the drawn prize, marked won
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsored_list(p_device text default '')
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'experience_id', s.experience_id, 'experience', e.title,
           'experience_code', e.join_code, 'sponsor', coalesce(sp.name, 'The Trap House'),
           'sponsor_color', coalesce(sp.color, '#ff2e93'), 'sponsor_logo', coalesce(sp.logo_url, ''),
           'title', s.title, 'action', s.action, 'prize', s.prize, 'terms', s.terms,
           'is_sample', s.is_sample, 'ends_at', s.ends_at,
           'entries', (select count(*) from shk_sponsor_entries x where x.sponsored_id = s.id),
           'my_entries', (select count(*) from shk_sponsor_entries x
                           where x.sponsored_id = s.id and x.device_id = coalesce(trim(p_device), '')),
           'open', (s.status = 'live' and s.ends_at > now() and e.status = 'live'),
           'won', exists (select 1 from shk_sponsor_winners w
                            join shk_sponsor_entries we on we.id = w.entry_id
                           where w.sponsored_id = s.id and we.device_id = coalesce(trim(p_device), '')
                             and coalesce(trim(p_device), '') <> '')
         ) order by s.is_sample, s.created_at desc), '[]'::jsonb)
  from (select * from public.shk_sponsored_experiences x
         where x.ends_at > now() - interval '1 hour'
           and (x.status = 'live'
                or exists (select 1 from public.shk_sponsor_winners w
                             join public.shk_sponsor_entries we on we.id = w.entry_id
                            where w.sponsored_id = x.id and we.device_id = coalesce(trim(p_device), '')
                              and coalesce(trim(p_device), '') <> ''))
         order by x.created_at desc limit 30) s
  join public.shk_experiences e on e.id = s.experience_id
  left join public.shk_sponsors sp on sp.id = s.sponsor_id;
$$;

-- ---------------------------------------------------------------------------
-- 3. Winner check for the phone that opens the Trap House experience
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsored_my_win(p_sponsored uuid, p_device text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare w record;
begin
  if length(coalesce(trim(p_device), '')) < 6 then
    return jsonb_build_object('ok', true, 'won', false);
  end if;
  select w0.prize, w0.drawn_at into w
    from public.shk_sponsor_winners w0
    join public.shk_sponsor_entries e on e.id = w0.entry_id
   where w0.sponsored_id = p_sponsored and e.device_id = trim(p_device)
   order by w0.drawn_at desc limit 1;
  if not found then return jsonb_build_object('ok', true, 'won', false); end if;
  return jsonb_build_object('ok', true, 'won', true,
    'prize', regexp_replace(coalesce(w.prize, ''), 'coca[\s-]?cola', 'Street Colaa', 'gi'),
    'drawn_at', w.drawn_at);
end $$;

-- ---------------------------------------------------------------------------
-- 4. Draw one winner per prize. A second draw is refused.
-- ---------------------------------------------------------------------------
create or replace function public.shk_sponsor_draw(p_sponsored uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; e record; tot int;
begin
  select * into s from public.shk_sponsored_experiences where id = p_sponsored;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_sponsor'); end if;
  if exists (select 1 from public.shk_sponsor_winners where sponsored_id = p_sponsored) then
    return jsonb_build_object('ok', false, 'why', 'already_drawn');
  end if;
  select count(*) into tot from public.shk_sponsor_entries where sponsored_id = p_sponsored;
  if tot = 0 then return jsonb_build_object('ok', false, 'why', 'no_entries'); end if;
  select * into e from public.shk_sponsor_entries
   where sponsored_id = p_sponsored
   order by random() limit 1;
  insert into public.shk_sponsor_winners (sponsored_id, entry_id, device_ref, prize, is_sample)
  values (p_sponsored, e.id, substr(md5(e.device_id), 1, 8), s.prize, s.is_sample);
  update public.shk_sponsored_experiences set status = 'closed' where id = p_sponsored;
  return jsonb_build_object('ok', true, 'reference', substr(md5(e.device_id), 1, 8),
                            'prize', regexp_replace(coalesce(s.prize, ''), 'coca[\s-]?cola', 'Street Colaa', 'gi'),
                            'entries', tot,
                            'message', 'One winner drawn. Only the winning phone unlocks the Trap House experience.');
end $$;

-- ---------------------------------------------------------------------------
-- 5. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_sponsored_list(text)              to anon, authenticated;
grant execute on function public.shk_sponsored_my_win(uuid, text)       to anon, authenticated;
grant execute on function public.shk_sponsor_draw(uuid)                 to authenticated;

revoke execute on function public.shk_sponsored_list(text)         from public;
revoke execute on function public.shk_sponsored_my_win(uuid, text) from public;
revoke execute on function public.shk_sponsor_draw(uuid)           from public, anon;

-- ---------------------------------------------------------------------------
-- 6. Probes (safe to run again)
-- ---------------------------------------------------------------------------
select public.shk_sponsored_list('') as sponsored;
select public.shk_sponsored_my_win('00000000-0000-0000-0000-000000000000', 'probe') as win_probe;
