-- =====================================================================
--  CZĘŚĆ 13 – rekrutacja do sztabu i do kadry otwierana osobno
--   * sztab: otwiera / zamyka koordynator główny (domyślnie otwarta przy tworzeniu),
--   * kadra: otwiera osobno sztab (albo rola z uprawnieniem do zespołu),
--   * wydarzenie widzą wszyscy, dopóki trwa którakolwiek rekrutacja; poza nią tylko
--     uczestnicy; po zakończeniu – tylko przewodniczący i administrator („Zakończone”).
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
alter table public.events add column if not exists staff_recruit_open boolean;
alter table public.events add column if not exists crew_recruit_open boolean;
update public.events set staff_recruit_open = recruitment_open where staff_recruit_open is null;
update public.events set crew_recruit_open = false where crew_recruit_open is null;
alter table public.events alter column staff_recruit_open set default true;
alter table public.events alter column staff_recruit_open set not null;
alter table public.events alter column crew_recruit_open set default false;
alter table public.events alter column crew_recruit_open set not null;

create or replace function public.event_track_open(p_event uuid, p_track text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select e.status = 'active'
       and case p_track when 'staff' then e.staff_recruit_open else e.crew_recruit_open end
       and now() < coalesce(case p_track when 'staff' then e.staff_recruit_until else e.crew_recruit_until end, 'infinity'::timestamptz)
       and now() < coalesce(case p_track when 'staff' then e.staff_ends_at else e.crew_ends_at end, e.ends_at, 'infinity'::timestamptz)
    from public.events e where e.id = p_event), false)
$$;

-- otwarcie / zamknięcie rekrutacji i terminy części
drop function if exists public.set_event_track(uuid, text, timestamptz, timestamptz);
create or replace function public.set_event_track(p_event uuid, p_track text, p_open boolean, p_recruit_until timestamptz, p_ends_at timestamptz)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_recruit_until is not null and p_ends_at is not null and p_ends_at < p_recruit_until then
    raise exception 'Zakończenie nie może być przed końcem rekrutacji';
  end if;
  if p_track = 'crew' then
    if not public.can_event(p_event, 'team') then raise exception 'Rekrutację do kadry prowadzi sztab wydarzenia'; end if;
    update public.events set crew_recruit_open = coalesce(p_open, false), crew_recruit_until = p_recruit_until, crew_ends_at = p_ends_at where id = p_event;
  elsif p_track = 'staff' then
    if not public.is_event_admin(p_event) then raise exception 'Rekrutację do sztabu prowadzi koordynator główny'; end if;
    update public.events set staff_recruit_open = coalesce(p_open, false), staff_recruit_until = p_recruit_until, staff_ends_at = p_ends_at where id = p_event;
  else
    raise exception 'Nieznana część wydarzenia';
  end if;
end $$;
revoke execute on function public.set_event_track(uuid, text, boolean, timestamptz, timestamptz) from public, anon;
grant execute on function public.set_event_track(uuid, text, boolean, timestamptz, timestamptz) to authenticated;
