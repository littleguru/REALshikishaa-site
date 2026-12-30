-- ============================================================================
-- Shikishaa: roadmap pack (29 Dec 2026)
-- Run in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
-- Safe to run again. Run after 2026-12-29_launch_ready.sql.
--
-- 1. Follow DJs and artists (shk_follows).
-- 2. Event reminders (shk_reminders).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Follow DJs and artists
-- ---------------------------------------------------------------------------
create table if not exists public.shk_follows (
  device     text not null,
  kind       text not null check (kind in ('dj', 'artist')),
  name       text not null,
  created_at timestamptz not null default now(),
  primary key (device, kind, name)
);
alter table public.shk_follows enable row level security;

create or replace function public.shk_follow_toggle(p_device text, p_kind text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text := lower(coalesce(p_kind, ''));
        nm text := left(btrim(coalesce(p_name, '')), 60);
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if k not in ('dj', 'artist') then raise exception 'bad_kind'; end if;
  if length(nm) < 2 then raise exception 'bad_input'; end if;
  if exists (select 1 from public.shk_follows where device = p_device and kind = k and name = nm) then
    delete from public.shk_follows where device = p_device and kind = k and name = nm;
    return jsonb_build_object('following', false);
  end if;
  insert into public.shk_follows (device, kind, name) values (p_device, k, nm);
  return jsonb_build_object('following', true);
end $$;

create or replace function public.shk_follow_list(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'name', name) order by kind, name), '[]'::jsonb)
    from public.shk_follows
   where device = p_device and p_device ~ '^[A-Za-z0-9_-]{8,64}$';
$$;

create or replace function public.shk_follow_counts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(kind || ':' || name, n), '{}'::jsonb)
    from (select kind, name, count(*)::int as n from public.shk_follows group by kind, name) x;
$$;

-- ---------------------------------------------------------------------------
-- 2. Event reminders
-- ---------------------------------------------------------------------------
create table if not exists public.shk_reminders (
  device      text not null,
  event_key   text not null,
  event_name  text not null default '',
  starts_at   timestamptz,
  created_at  timestamptz not null default now(),
  notified_at timestamptz,
  primary key (device, event_key)
);
alter table public.shk_reminders enable row level security;

create or replace function public.shk_reminder_toggle(p_device text, p_event_key text, p_event_name text default '', p_starts timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text := left(btrim(coalesce(p_event_key, '')), 80);
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'bad_device'; end if;
  if length(k) < 1 then raise exception 'bad_input'; end if;
  if exists (select 1 from public.shk_reminders where device = p_device and event_key = k) then
    delete from public.shk_reminders where device = p_device and event_key = k;
    return jsonb_build_object('on', false);
  end if;
  insert into public.shk_reminders (device, event_key, event_name, starts_at)
  values (p_device, k, left(coalesce(p_event_name, ''), 120), p_starts);
  return jsonb_build_object('on', true);
end $$;

create or replace function public.shk_reminder_list(p_device text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('event_key', event_key, 'event_name', event_name, 'starts_at', starts_at) order by starts_at nulls last), '[]'::jsonb)
    from public.shk_reminders
   where device = p_device and p_device ~ '^[A-Za-z0-9_-]{8,64}$';
$$;

create or replace function public.shk_reminder_due(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare out jsonb;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,64}$' then return '[]'::jsonb; end if;
  select coalesce(jsonb_agg(jsonb_build_object('event_key', event_key, 'event_name', event_name, 'starts_at', starts_at) order by starts_at), '[]'::jsonb)
    into out
    from public.shk_reminders
   where device = p_device and notified_at is null
     and starts_at is not null
     and starts_at <= now() + interval '1 hour'
     and starts_at >= now() - interval '2 hours';
  update public.shk_reminders set notified_at = now()
   where device = p_device and notified_at is null
     and starts_at is not null
     and starts_at <= now() + interval '1 hour'
     and starts_at >= now() - interval '2 hours';
  return out;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Permissions
-- ---------------------------------------------------------------------------
revoke all on function public.shk_follow_toggle(text, text, text) from public;
revoke all on function public.shk_follow_list(text) from public;
revoke all on function public.shk_follow_counts() from public;
revoke all on function public.shk_reminder_toggle(text, text, text, timestamptz) from public;
revoke all on function public.shk_reminder_list(text) from public;
revoke all on function public.shk_reminder_due(text) from public;

grant execute on function public.shk_follow_toggle(text, text, text) to anon, authenticated;
grant execute on function public.shk_follow_list(text) to anon, authenticated;
grant execute on function public.shk_follow_counts() to anon, authenticated;
grant execute on function public.shk_reminder_toggle(text, text, text, timestamptz) to anon, authenticated;
grant execute on function public.shk_reminder_list(text) to anon, authenticated;
grant execute on function public.shk_reminder_due(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Probes
-- ---------------------------------------------------------------------------
select public.shk_follow_counts() as follows;
select public.shk_follow_list('probe-device-1234') as follow_list;
select public.shk_reminder_list('probe-device-1234') as reminders;
