-- ============================================================================
-- 2026-12-30 · Thumbs-down react, MC go-home vote, DJ set score with money
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- 1. Thumbs-down react (shk_react_down) writes kind 'down' to reaction_buckets.
-- 2. MC vote: every paid payment with kind 'mcvote' and payload.side = 'home'
--    or 'stay' adds votes (KSh 50 = 1 vote) to tonight's MC poll.
-- 3. DJ score: every paid payment with kind 'djvote' and payload.dj = DJ name
--    adds score votes (KSh 50 = 1 score) to tonight's DJ table.
-- 4. Both new money kinds pay the same split as stage boosts:
--    60% venue, 20% DJ, 20% Shikishaa.
-- Counts live in shikishaa.mc_votes and shikishaa.dj_votes and reset when the
-- night number goes up (sim / new night).
-- ============================================================================

-- ---- share rules ------------------------------------------------------------
insert into public.shk_share_rules
  (kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct, brand_pct, promoter_pct) values
  ('mcvote', 0, 20, 60, 20, 0, 0, 0),
  ('djvote', 0, 20, 60, 20, 0, 0, 0)
on conflict (kind) do update set
  artist_pct = excluded.artist_pct, dj_pct = excluded.dj_pct, venue_pct = excluded.venue_pct,
  platform_pct = excluded.platform_pct, mc_pct = excluded.mc_pct,
  brand_pct = excluded.brand_pct, promoter_pct = excluded.promoter_pct;

-- ---- tables -----------------------------------------------------------------
create table if not exists shikishaa.mc_votes (
  night int  not null,
  side  text not null check (side in ('home', 'stay')),
  votes int  not null default 0,
  kes   int  not null default 0,
  primary key (night, side)
);

create table if not exists shikishaa.dj_votes (
  night int  not null,
  dj    text not null,
  votes int  not null default 0,
  kes   int  not null default 0,
  primary key (night, dj)
);

-- ---- paid money becomes a vote ---------------------------------------------
create or replace function public.shk_money_vote_after_pay()
returns trigger
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare
  v_night int; v_votes int; v_kes int; v_side text; v_dj text;
begin
  if coalesce(new.is_test, false) then return new; end if;
  if new.kind not in ('mcvote', 'djvote') then return new; end if;
  if new.status not in ('held', 'paid', 'recognised') then return new; end if;
  if coalesce(new.amount_kes, 0) < 50 then return new; end if;

  select night into v_night from app_config where id = 1;
  if v_night is null then return new; end if;

  v_kes := new.amount_kes;
  v_votes := floor(new.amount_kes / 50.0)::int;
  if v_votes < 1 then return new; end if;

  if new.kind = 'mcvote' then
    v_side := lower(coalesce(new.payload->>'side', ''));
    if v_side not in ('home', 'stay') then return new; end if;
    insert into mc_votes (night, side, votes, kes)
    values (v_night, v_side, v_votes, v_kes)
    on conflict (night, side) do update
      set votes = mc_votes.votes + excluded.votes,
          kes   = mc_votes.kes   + excluded.kes;
  else
    v_dj := btrim(coalesce(new.payload->>'dj', new.ref, ''));
    if v_dj = '' then return new; end if;
    insert into dj_votes (night, dj, votes, kes)
    values (v_night, v_dj, v_votes, v_kes)
    on conflict (night, dj) do update
      set votes = dj_votes.votes + excluded.votes,
          kes   = dj_votes.kes   + excluded.kes;
  end if;
  return new;
end $function$;

drop trigger if exists shk_money_vote_pay on public.shk_payments;
create trigger shk_money_vote_pay
  after insert on public.shk_payments
  for each row execute function public.shk_money_vote_after_pay();

-- ---- read RPCs --------------------------------------------------------------
create or replace function public.shk_mc_poll()
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare c app_config; hn int := 0; hk int := 0; sn int := 0; sk int := 0;
begin
  c := _cfg();
  select coalesce(sum(votes), 0)::int, coalesce(sum(kes), 0)::int into hn, hk
    from mc_votes where night = c.night and side = 'home';
  select coalesce(sum(votes), 0)::int, coalesce(sum(kes), 0)::int into sn, sk
    from mc_votes where night = c.night and side = 'stay';
  return jsonb_build_object(
    'home', jsonb_build_object('n', hn, 'kes', hk),
    'stay', jsonb_build_object('n', sn, 'kes', sk));
end $function$;

create or replace function public.shk_dj_scores()
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'public', 'pg_temp'
as $function$
declare c app_config; j jsonb;
begin
  c := _cfg();
  select jsonb_agg(jsonb_build_object('dj', d.dj, 'n', coalesce(v.votes, 0), 'kes', coalesce(v.kes, 0))
                   order by coalesce(v.votes, 0) desc, d.ord)
    into j
    from (values ('DJ Vicky', 1), ('DJ Tendo', 2), ('DJ Shiv', 3)) as d(dj, ord)
    left join (
      select lower(dj) as dj, sum(votes)::int as votes, sum(kes)::int as kes
        from dj_votes where night = c.night group by lower(dj)
    ) v on v.dj = lower(d.dj);
  return coalesce(j, '[]'::jsonb);
end $function$;

-- ---- thumbs-down react ------------------------------------------------------
create or replace function public.shk_react_down(p_device text, p_n int default 1)
returns jsonb
language plpgsql
security definer
set search_path to 'shikishaa', 'pg_temp'
as $function$
declare c app_config; n int := greatest(1, least(coalesce(p_n, 1), 5));
begin
  c := _guest(p_device);
  perform _rl(p_device, 'react', 30, 15, 900);
  insert into reaction_buckets (night, bucket, kind, n)
  values (c.night, date_trunc('minute', now()), 'down', n)
  on conflict (night, bucket, kind) do update set n = reaction_buckets.n + excluded.n;
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.shk_mc_poll() from public;
grant execute on function public.shk_mc_poll() to anon, authenticated;
revoke all on function public.shk_dj_scores() from public;
grant execute on function public.shk_dj_scores() to anon, authenticated;
revoke all on function public.shk_react_down(text, int) from public;
grant execute on function public.shk_react_down(text, int) to anon, authenticated;

-- Probe: check these rows after the file runs.
select kind, venue_pct, dj_pct, platform_pct from public.shk_share_rules where kind in ('mcvote', 'djvote');
select public.shk_mc_poll() as mc_poll_probe;
select public.shk_dj_scores() as dj_scores_probe;
