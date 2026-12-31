-- ============================================================================
-- Shikishaa: patrons connect in the club
-- Run the whole file in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Additive only. Replaces shk_presence_ping and shk_presence_list with wider
-- signatures (old calls still work because the new arguments have defaults).
--
-- A patron in a club can:
--   1. say the kind of music they want tonight  -> shk_presence.music
--   2. show their face or just their name       -> shk_presence.photo (optional)
--   3. invite another patron in the club to come
--   4. ask another patron in the club to buy them a drink (paid as a gift)
--   5. see the other patrons in the club: face, name, music, vibe and spot
--
-- Privacy: a patron is listed only while they leave the radar on and only for
-- 90 minutes. The list never returns another patron's device id. It returns
-- an opaque tag (shk_patron_tag) that only works while that patron is visible.
-- ============================================================================

alter table public.shk_presence add column if not exists music text not null default '';
alter table public.shk_presence add column if not exists photo text not null default '';

-- Invites between patrons. No money moves here: a drink invite opens the
-- normal gift checkout (kind 'gift', 90% venue / 10% Shikishaa) when accepted.
create table if not exists public.shk_patron_invites (
  id          bigserial primary key,
  kind        text not null default 'come',        -- come | drink
  from_device text not null,
  from_name   text not null default '',
  to_device   text not null,
  to_name     text not null default '',
  venue       text not null default 'trap-house',
  message     text not null default '',
  status      text not null default 'open',        -- open | accepted | declined | done
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists shk_patron_invites_to   on public.shk_patron_invites (to_device, created_at desc);
create index if not exists shk_patron_invites_from on public.shk_patron_invites (from_device, created_at desc);
alter table public.shk_patron_invites enable row level security;
-- no policies: everything runs through the security definer functions below.

-- Opaque public tag for a patron. It does not reveal the device id.
create or replace function public.shk_patron_tag(p_device text)
returns text language sql immutable set search_path = public as $$
  select 'p' || substr(md5(coalesce(p_device, '')), 1, 10);
$$;

-- ---------------------------------------------------------------------------
-- 1. Radar ping: name, vibe, spot, venue, music wish and optional face
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_ping(text,text,text,text);
create or replace function public.shk_presence_ping(
  p_device text, p_name text, p_vibe text default '', p_where text default '',
  p_venue text default 'trap-house', p_music text default '', p_photo text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_photo text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  -- A face is a small data URL (the app resizes it) or an https link. Anything else is dropped.
  v_photo := case
    when p_photo is null then null
    when p_photo = '' then ''
    when p_photo like 'data:image/%' and length(p_photo) <= 300000 then p_photo
    when p_photo like 'https://%' and length(p_photo) <= 500 then p_photo
    else '' end;
  insert into shk_presence (device_id, display_name, vibe, spot, venue, music, photo, open, updated_at)
  values (p_device, left(p_name,40), left(coalesce(p_vibe,''),40), left(coalesce(p_where,''),60),
          left(coalesce(nullif(p_venue,''),'trap-house'),40), left(coalesce(p_music,''),80),
          coalesce(v_photo,''), true, now())
  on conflict (device_id) do update
    set display_name = excluded.display_name,
        vibe         = excluded.vibe,
        spot         = excluded.spot,
        venue        = excluded.venue,
        music        = excluded.music,
        photo        = case when v_photo is null then shk_presence.photo else v_photo end,
        open         = true,
        updated_at   = now();
  return jsonb_build_object('ok', true, 'pid', public.shk_patron_tag(p_device));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Radar list: who is in this club now (face, name, music, vibe, spot)
-- ---------------------------------------------------------------------------
drop function if exists public.shk_presence_list(text);
create or replace function public.shk_presence_list(
  p_device text default null, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'pid',   public.shk_patron_tag(device_id),
           'name',  display_name,
           'vibe',  vibe,
           'where', spot,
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
-- 3. What music the club wants tonight (counts per wish, for patrons and DJ)
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_music_wanted(p_venue text default 'trap-house')
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('music', music, 'n', n) order by n desc), '[]'::jsonb)
  from (
    select music, count(*)::int as n
      from shk_presence
     where open
       and updated_at > now() - interval '90 minutes'
       and music <> ''
       and (coalesce(p_venue,'') = '' or venue = p_venue)
     group by music
     order by count(*) desc
     limit 12
  ) x;
$$;

-- ---------------------------------------------------------------------------
-- 4. Send an invite to another patron who is in the club now
--    kind 'come'  = come to the club
--    kind 'drink' = ask them to buy you a drink
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invite_send(
  p_device text, p_name text, p_to text, p_kind text default 'come',
  p_message text default '', p_venue text default 'trap-house'
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_to text; v_to_name text; v_kind text; v_id bigint; v_n int; v_venue text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  if coalesce(p_name,'') = '' then raise exception 'no_name'; end if;
  if coalesce(p_to,'') = '' then raise exception 'patron_gone'; end if;
  v_kind := case when p_kind = 'drink' then 'drink' else 'come' end;
  v_venue := left(coalesce(nullif(p_venue,''),'trap-house'),40);

  select device_id, display_name into v_to, v_to_name
    from shk_presence
   where open
     and updated_at > now() - interval '90 minutes'
     and public.shk_patron_tag(device_id) = p_to
   limit 1;
  if v_to is null then raise exception 'patron_gone'; end if;
  if v_to = p_device then raise exception 'self_invite'; end if;

  select count(*) into v_n from shk_patron_invites
   where from_device = p_device and created_at > now() - interval '10 minutes';
  if v_n >= 8 then raise exception 'slow_down'; end if;

  -- One open invite of the same kind to the same patron; reuse it.
  select id into v_id from shk_patron_invites
   where from_device = p_device and to_device = v_to and kind = v_kind
     and status = 'open' and created_at > now() - interval '2 hours'
   limit 1;
  if v_id is null then
    insert into shk_patron_invites (kind, from_device, from_name, to_device, to_name, venue, message)
    values (v_kind, p_device, left(p_name,40), v_to,
            left(coalesce(nullif(v_to_name,''),'Patron'),40), v_venue,
            left(coalesce(p_message,''),140))
    returning id into v_id;
  else
    update shk_patron_invites
       set from_name = left(p_name,40),
           message   = left(coalesce(p_message,''),140),
           venue     = v_venue,
           updated_at = now()
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'kind', v_kind,
                            'to', coalesce(nullif(v_to_name,''),'Patron'));
end $$;

-- ---------------------------------------------------------------------------
-- 5. Invites for me and from me (last 8 hours)
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invites_list(
  p_device text, p_venue text default null
) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id',       id,
           'kind',     kind,
           'dir',      dir,
           'from_name', from_name,
           'to_name',  to_name,
           'message',  message,
           'status',   status,
           'venue',    venue,
           'mins',     greatest(0, round(extract(epoch from (now() - created_at)) / 60)::int)
         ) order by created_at desc), '[]'::jsonb)
  from (
    select i.*, case when i.to_device = p_device then 'in' else 'out' end as dir
      from shk_patron_invites i
     where (i.to_device = p_device or i.from_device = p_device)
       and i.created_at > now() - interval '8 hours'
       and (coalesce(p_venue,'') = '' or i.venue = p_venue)
     order by i.created_at desc
     limit 40
  ) x;
$$;

-- ---------------------------------------------------------------------------
-- 6. Answer an invite: accepted | declined | done (the drink was paid)
--    The invited patron answers. The sender may cancel with 'declined'.
-- ---------------------------------------------------------------------------
create or replace function public.shk_patron_invite_answer(
  p_device text, p_id bigint, p_answer text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_status text; v_out text;
begin
  if coalesce(p_device,'') = '' then raise exception 'bad_device'; end if;
  v_out := case when p_answer in ('accepted','declined','done') then p_answer else 'accepted' end;
  update shk_patron_invites
     set status = v_out, updated_at = now()
   where id = p_id
     and (to_device = p_device or (from_device = p_device and v_out in ('declined','done')))
     and status in ('open','accepted')
  returning status into v_status;
  if v_status is null then raise exception 'gone'; end if;
  return jsonb_build_object('ok', true, 'id', p_id, 'status', v_status);
end $$;

-- ---------------------------------------------------------------------------
-- 7. Permissions
-- ---------------------------------------------------------------------------
grant execute on function public.shk_presence_ping(text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.shk_presence_off(text)                                   to anon, authenticated;
grant execute on function public.shk_presence_list(text,text)                             to anon, authenticated;
grant execute on function public.shk_patron_music_wanted(text)                            to anon, authenticated;
grant execute on function public.shk_patron_invite_send(text,text,text,text,text,text)    to anon, authenticated;
grant execute on function public.shk_patron_invites_list(text,text)                       to anon, authenticated;
grant execute on function public.shk_patron_invite_answer(text,bigint,text)               to anon, authenticated;
revoke execute on function public.shk_patron_tag(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. Probes (expect [] for each list until patrons switch the radar on)
-- ---------------------------------------------------------------------------
select public.shk_presence_list(null,'trap-house')        as club_probe;
select public.shk_patron_music_wanted('trap-house')       as music_probe;
select public.shk_patron_invites_list('probe-device','trap-house') as invites_probe;
