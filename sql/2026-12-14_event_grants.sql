-- ============================================================================
-- Shikishaa: event operations and signed-in console access
-- Run this in the Supabase SQL editor (project eygqsukulturxmbjhaxq).
--
-- Why this file exists
--   shk_event_start, shk_event_end and shk_event_cancel already exist in this
--   project, but the venue and DJ accounts could not run them. The API answered:
--      42501  permission denied for function shk_event_start
--   so pressing "Start" never started the night. The anon key is deliberately
--   NOT granted: only a signed-in account (venue, owner or DJ) may open or
--   close a night. Anything that must be checked is still checked inside the
--   function.
--
--   The grants are written as a loop, so the file works whatever the exact
--   argument list of each function turns out to be. Safe to run again.
-- ============================================================================

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
        'shk_event_start',
        'shk_event_end',
        'shk_event_cancel',
        'shk_event_create',
        'shk_events',
        'shk_venue_board',
        'shk_venue_director_board',
        'shk_dj_board'
      )
  loop
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

-- Proof: list what a signed-in account can now run. Expect each row to say true.
select p.proname,
       p.oid::regprocedure::text                       as signature,
       has_function_privilege('authenticated', p.oid, 'execute') as signed_in_can_run,
       has_function_privilege('anon',          p.oid, 'execute') as public_can_run
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('shk_event_start','shk_event_end','shk_event_cancel',
                    'shk_event_create','shk_venue_director_board')
order by 1;
