-- ============================================================================
-- 2026-12-31 · Free votes for MC go-home and DJ set scoring
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- The paid path (KSh 50) stays as it is: shk_money_vote_after_pay counts a
-- paid payment into shikishaa.mc_votes / shikishaa.dj_votes.
-- This file adds a FREE path: one free vote per phone per night per side / DJ,
-- counted in the same tables with 0 KSh. Free votes do not move money.
-- ============================================================================

-- ---- free-vote tracking (one row per phone per night per side / DJ) ----------
create table if not exists shikishaa.mc_voters (
  night  int  not null,
  side   text not null check (side in ('home', 'stay')),
  device text not null,
  primary key (night, side, device)
);

create table if not exists shikishaa.dj_voters (
  night  int  not null,
  dj     text not null,
  device text not null,
  primary key (night, dj, device)
);

-- ---- free MC vote -----------------------------------------------------------
create or replace function public.shk_mc_vote_free(p_device text, p_side text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_side text; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  v_side := lower(coalesce(p_side, ''));
  if v_side not in ('home', 'stay') then raise exception 'bad_side'; end if;
  insert into mc_voters (night, side, device) values (c.night, v_side, p_device)
  on conflict do nothing;
  ins := found;
  if ins then
    insert into mc_votes (night, side, votes, kes)
    values (c.night, v_side, 1, 0)
    on conflict (night, side) do update
      set votes = mc_votes.votes + 1;
  end if;
  return jsonb_build_object('ok', true, 'already', not ins);
end $function$;

-- ---- free DJ score ----------------------------------------------------------
create or replace function public.shk_dj_score_free(p_device text, p_dj text)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; v_dj text; ins boolean;
begin
  c := _guest(p_device);
  perform _rl(p_device, 'vote', 10, 8, 900);
  v_dj := btrim(coalesce(p_dj, ''));
  if v_dj = '' then raise exception 'bad_dj'; end if;
  insert into dj_voters (night, dj, device) values (c.night, v_dj, p_device)
  on conflict do nothing;
  ins := found;
  if ins then
    insert into dj_votes (night, dj, votes, kes)
    values (c.night, v_dj, 1, 0)
    on conflict (night, dj) do update
      set votes = dj_votes.votes + 1;
  end if;
  return jsonb_build_object('ok', true, 'already', not ins);
end $function$;

revoke all on function public.shk_mc_vote_free(text, text) from public;
grant execute on function public.shk_mc_vote_free(text, text) to anon, authenticated;
revoke all on function public.shk_dj_score_free(text, text) from public;
grant execute on function public.shk_dj_score_free(text, text) to anon, authenticated;

-- Probe: should return ok=true, already=false on first call from a fresh device.
select public.shk_mc_poll() as mc_poll_probe;
select public.shk_dj_scores() as dj_scores_probe;
