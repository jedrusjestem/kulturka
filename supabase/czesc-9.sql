-- =====================================================================
--  CZĘŚĆ 9 – numer porządkowy (Lp.) na liście członków: kolejność wierszy
--  jak w głównym pliku obecności zarządu (eksport 0/2 do wklejenia)
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
alter table public.member_roster add column if not exists lp integer check (lp is null or lp between 1 and 9999);
create unique index if not exists member_roster_lp_idx on public.member_roster (lp) where lp is not null;
