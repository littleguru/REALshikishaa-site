-- ============================================================================
-- Shikishaa: clean the stage artist roster
-- Run in the Supabase SQL editor. Safe to run again.
-- Keeps MWAOO AHUH, Baldcult and Mlami Official. Removes the old rows for
-- MC Gigo, Bien Khalif and Mauru Gwash and their stage votes.
-- ============================================================================

-- 1. Remove the old stage artists and their votes.
delete from shikishaa.artist_voters
 where idx in (select idx from shikishaa.artists
                where lower(btrim(name)) in ('mc gigo', 'bien khalif', 'mauru gwash'));

delete from shikishaa.artists
 where lower(btrim(name)) in ('mc gigo', 'bien khalif', 'mauru gwash');

-- 2. Normalise the names of the three approved artists.
update shikishaa.artists set name = 'MWAOO AHUH'
 where lower(btrim(name)) in ('mwaoo', 'mwaoo ahuh');

update shikishaa.artists set name = 'Baldcult'
 where lower(btrim(name)) = 'baldcult';

update shikishaa.artists set name = 'Mlami Official'
 where lower(btrim(name)) in ('mlami', 'mlami official');

-- 3. Add an approved artist only when the row is missing.
insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'MWAOO AHUH', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'mwaoo ahuh');

insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'Baldcult', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'baldcult');

insert into shikishaa.artists (idx, name, free_votes, boost_votes, boost_kes)
select coalesce((select max(idx) from shikishaa.artists), -1) + 1, 'Mlami Official', 0, 0, 0
 where not exists (select 1 from shikishaa.artists where lower(btrim(name)) = 'mlami official');

-- 4. Probe: expect only MWAOO AHUH, Baldcult and Mlami Official.
select idx, name, free_votes, boost_votes from shikishaa.artists order by idx;
