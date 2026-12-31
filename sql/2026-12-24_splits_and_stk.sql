-- ============================================================================
-- Shikishaa: splits and real M-Pesa STK
-- Run in the Supabase SQL editor. Additive and safe to run again.
--
-- Song boosts (boost, stage, golden): 40% venue, 30% DJ, 30% Shikishaa.
-- Tips: 90% to the receiver, 10% to Shikishaa.
--   tip       -> artist
--   tipdj     -> DJ
--   tipmc     -> main character
--   tippatron -> patron celebrating (the gift button on a celebration)
--   shout     -> DJ (shout-out tip)
-- Gifts of a shot, merch and wall posts keep their venue/artist share.
-- ============================================================================

alter table public.shk_share_rules add column if not exists mc_pct       int not null default 0;
alter table public.shk_share_rules add column if not exists brand_pct    int not null default 0;
alter table public.shk_share_rules add column if not exists promoter_pct int not null default 0;

insert into public.shk_share_rules
  (kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct, brand_pct, promoter_pct) values
  ('boost',     0, 30, 40, 30,  0,  0,  0),
  ('stage',     0, 30, 40, 30,  0,  0,  0),
  ('golden',    0, 30, 40, 30,  0,  0,  0),
  ('tip',      90,  0,  0, 10,  0,  0,  0),
  ('tipdj',     0, 90,  0, 10,  0,  0,  0),
  ('tipmc',     0,  0,  0, 10, 90,  0,  0),
  ('tippatron', 0,  0,  0, 10, 90,  0,  0),
  ('shout',     0, 90,  0, 10,  0,  0,  0),
  ('shoutartist',90,  0,  0, 10,  0,  0,  0),
  ('gift',      0,  0, 90, 10,  0,  0,  0),
  ('merch',    90,  0,  0, 10,  0,  0,  0),
  ('wall',      0,  0, 90, 10,  0,  0,  0),
  ('brand',     0,  0, 10, 10,  0, 70, 10),
  ('promo',     0, 10, 10, 10,  0,  0, 70),
  ('default',   0,  0, 90, 10,  0,  0,  0)
on conflict (kind) do update set
  artist_pct = excluded.artist_pct, dj_pct = excluded.dj_pct, venue_pct = excluded.venue_pct,
  platform_pct = excluded.platform_pct, mc_pct = excluded.mc_pct,
  brand_pct = excluded.brand_pct, promoter_pct = excluded.promoter_pct;

-- Recognise a delivered payment and post every stakeholder's share.
-- Patron celebrations post to the patron, not the venue or the main character.
create or replace function public.shk_service_recognise(
  p_checkout text, p_event text default 'delivered'
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p record; r record; a int; d int; v int; pmc int; br int; pr int; pl int;
  subj text; mc_subj text; pat_subj text; br_subj text; pr_subj text; posted int := 0;
begin
  select * into p from shk_payments where checkout_id = p_checkout for update;
  if not found then return jsonb_build_object('ok', false, 'why', 'no_payment'); end if;
  if p.status <> 'held' then
    return jsonb_build_object('ok', true, 'status', p.status, 'repeated', true);
  end if;

  select * into r from shk_share_rules where kind = p.kind;
  if not found then select * into r from shk_share_rules where kind = 'default'; end if;

  a   := floor(p.amount_kes * coalesce(r.artist_pct, 0)   / 100.0);
  d   := floor(p.amount_kes * coalesce(r.dj_pct, 0)       / 100.0);
  v   := floor(p.amount_kes * coalesce(r.venue_pct, 0)    / 100.0);
  pmc := floor(p.amount_kes * coalesce(r.mc_pct, 0)       / 100.0);
  br  := floor(p.amount_kes * coalesce(r.brand_pct, 0)    / 100.0);
  pr  := floor(p.amount_kes * coalesce(r.promoter_pct, 0) / 100.0);
  pl  := p.amount_kes - (a + d + v + pmc + br + pr);

  subj     := coalesce(nullif(p.subject, ''), coalesce(p.payload->>'artist', ''));
  mc_subj  := coalesce(nullif(p.payload->>'to', ''), nullif(p.payload->>'artist', ''), nullif(p.subject, ''), 'Main character');
  pat_subj := coalesce(nullif(p.payload->>'to', ''), nullif(p.subject, ''), 'Patron');
  br_subj  := coalesce(nullif(p.payload->>'brand', ''), nullif(p.subject, ''), 'Brand');
  pr_subj  := coalesce(nullif(p.payload->>'promoter', ''), nullif(p.subject, ''), 'Promoter');

  if shk_ledger_post(p.id, p.receipt, 'artist',     subj,    p.kind, a,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'dj',         '',      p.kind, d,   p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'director',   '',      p.kind, v,   p_event) then posted := posted + 1; end if;
  if p.kind = 'tippatron' then
    if shk_ledger_post(p.id, p.receipt, 'patron',   pat_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  else
    if shk_ledger_post(p.id, p.receipt, 'mc',       mc_subj, p.kind, pmc, p_event) then posted := posted + 1; end if;
  end if;
  if shk_ledger_post(p.id, p.receipt, 'brand',      br_subj, p.kind, br,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'promoter',   pr_subj, p.kind, pr,  p_event) then posted := posted + 1; end if;
  if shk_ledger_post(p.id, p.receipt, 'shikishaa',  '',      p.kind, pl,  p_event) then posted := posted + 1; end if;

  update shk_payments
     set status = 'recognised', recognised_at = now(), event = p_event
   where id = p.id and status = 'held';

  insert into shk_event_log (actor, action, detail)
  values ('ledger', 'recognise',
    jsonb_build_object('checkout', p_checkout, 'kind', p.kind, 'amount', p.amount_kes,
                       'event', p_event, 'entries', posted, 'mc', pmc, 'brand', br, 'promoter', pr));

  return jsonb_build_object('ok', true, 'status', 'recognised', 'entries', posted,
    'artist', a, 'dj', d, 'venue', v, 'platform', pl, 'mc', pmc, 'brand', br, 'promoter', pr);
end $$;

-- Probe: check these rows after the file runs.
select kind, artist_pct, dj_pct, venue_pct, platform_pct, mc_pct
  from public.shk_share_rules order by kind;
