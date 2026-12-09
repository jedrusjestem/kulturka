-- =====================================================================
--  CZĘŚĆ 11 – osobne terminy rekrutacji i zakończenia dla kadry i sztabu,
--  widoczność wydarzeń:
--   * wszyscy członkowie widzą wydarzenie, dopóki trwa rekrutacja (kadry lub sztabu),
--   * osoby zapisane (zgłoszone / przyjęte) widzą je do końca swojej części
--     (kadra – do zakończenia kadry, sztab i koordynator – do zakończenia sztabu),
--   * przewodniczący widzi zawsze; po zakończeniu wydarzenie trafia do „Zakończone”.
--  Terminy kadry ustala sztab (lub rola z uprawnieniem do zespołu), terminy sztabu
--  – koordynator główny (lub przewodniczący).
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
alter table public.events add column if not exists crew_recruit_until  timestamptz;
alter table public.events add column if not exists crew_ends_at        timestamptz;
alter table public.events add column if not exists staff_recruit_until timestamptz;
alter table public.events add column if not exists staff_ends_at       timestamptz;

-- rekrutacja do części ('crew' | 'staff') jest otwarta
create or replace function public.event_track_open(p_event uuid, p_track text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select e.status = 'active' and e.recruitment_open
       and now() < coalesce(case p_track when 'staff' then e.staff_recruit_until else e.crew_recruit_until end, 'infinity'::timestamptz)
       and now() < coalesce(case p_track when 'staff' then e.staff_ends_at else e.crew_ends_at end, e.ends_at, 'infinity'::timestamptz)
    from public.events e where e.id = p_event), false)
$$;

-- wydarzenie zakończone: ręcznie albo po ostatnim terminie zakończenia
create or replace function public.event_is_finished(p_event uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select e.status = 'finished'
        or now() > coalesce(greatest(e.crew_ends_at, e.staff_ends_at, e.ends_at), 'infinity'::timestamptz)
    from public.events e where e.id = p_event), false)
$$;

create or replace function public.event_visible(p_event uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_chair() or (
    public.is_active_member() and not public.event_is_finished(p_event) and (
      public.event_track_open(p_event, 'crew')
      or public.event_track_open(p_event, 'staff')
      or exists (
        select 1 from public.event_members m join public.events e on e.id = m.event_id
         where m.event_id = p_event and m.user_id = auth.uid() and m.status in ('applied', 'accepted')
           and now() < coalesce(case when m.role = 'crew' then e.crew_ends_at else e.staff_ends_at end, e.ends_at, 'infinity'::timestamptz))
    )
  )
$$;

drop policy if exists events_read on public.events;
create policy events_read on public.events for select to authenticated using (public.event_visible(id));

-- terminy części: kadra – sztab / rola z uprawnieniem do zespołu; sztab – koordynator główny
create or replace function public.set_event_track(p_event uuid, p_track text, p_recruit_until timestamptz, p_ends_at timestamptz)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_track = 'crew' then
    if not public.can_event(p_event, 'team') then raise exception 'Terminy kadry ustala sztab wydarzenia'; end if;
    update public.events set crew_recruit_until = p_recruit_until, crew_ends_at = p_ends_at where id = p_event;
  elsif p_track = 'staff' then
    if not public.is_event_admin(p_event) then raise exception 'Terminy sztabu ustala koordynator główny'; end if;
    update public.events set staff_recruit_until = p_recruit_until, staff_ends_at = p_ends_at where id = p_event;
  else
    raise exception 'Nieznana część wydarzenia';
  end if;
  if p_recruit_until is not null and p_ends_at is not null and p_ends_at < p_recruit_until then
    raise exception 'Zakończenie nie może być przed końcem rekrutacji';
  end if;
end $$;
revoke execute on function public.set_event_track(uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function public.set_event_track(uuid, text, timestamptz, timestamptz) to authenticated;
revoke execute on function public.event_track_open(uuid, text) from public, anon;
revoke execute on function public.event_is_finished(uuid) from public, anon;
revoke execute on function public.event_visible(uuid) from public, anon;
grant execute on function public.event_track_open(uuid, text) to authenticated;
grant execute on function public.event_is_finished(uuid) to authenticated;
grant execute on function public.event_visible(uuid) to authenticated;

-- zgłoszenie się: osobno do kadry i do sztabu, każde w swoim terminie
create or replace function public.event_members_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_open boolean;
  v_name text;
begin
  select recruitment_open, name into v_open, v_name from public.events where id = coalesce(new.event_id, old.event_id);

  if auth.uid() is null then
    return coalesce(new, old);
  end if;

  if tg_op = 'DELETE' then
    if old.user_id = auth.uid() then return old; end if;                       -- rezygnacja / wycofanie zgłoszenia
    if old.role = 'coordinator' and not public.is_chair() then
      raise exception 'Koordynatora głównego może usunąć tylko przewodniczący komisji';
    end if;
    if old.role = 'staff' and not public.is_event_admin(old.event_id) then
      raise exception 'Członków sztabu usuwa koordynator główny';
    end if;
    if not public.can_event(old.event_id, 'team') then raise exception 'Brak uprawnień'; end if;
    return old;
  end if;

  if not exists (select 1 from public.profiles where id = new.user_id and role in ('member', 'board', 'chair', 'admin')) then
    raise exception 'Do wydarzenia można dodać tylko aktywnych członków komisji';
  end if;

  if tg_op = 'INSERT' then
    new.created_at := now();
    if new.user_id = auth.uid() and not public.can_event(new.event_id, 'team') then
      -- zgłoszenie się do wydarzenia
      if new.role = 'coordinator' then new.role := 'staff'; end if;
      if not public.event_track_open(new.event_id, case when new.role = 'staff' then 'staff' else 'crew' end) then
        raise exception 'Rekrutacja do % tego wydarzenia jest zamknięta', case when new.role = 'staff' then 'sztabu' else 'kadry' end;
      end if;
      new.status := 'applied';
      new.decided_by := null;
      new.decided_at := null;
      return new;
    end if;
    -- dodanie kogoś przez zespół wydarzenia
    if new.role = 'coordinator' and not public.is_chair() then
      raise exception 'Koordynatora głównego wyznacza przewodniczący komisji';
    end if;
    if new.role = 'staff' and not public.is_event_admin(new.event_id) then
      raise exception 'Do sztabu dodaje koordynator główny';
    end if;
    if not public.can_event(new.event_id, 'team') then
      raise exception 'Brak uprawnień do dodawania osób do wydarzenia';
    end if;
    if new.status <> 'applied' then
      new.decided_by := auth.uid();
      new.decided_at := now();
    end if;
    return new;
  end if;

  -- UPDATE
  new.event_id := old.event_id;
  new.user_id := old.user_id;
  new.created_at := old.created_at;
  if new.user_id = auth.uid() and not public.can_event(new.event_id, 'team') then
    -- zgłaszający może tylko poprawić notatkę oczekującego zgłoszenia
    if old.status <> 'applied' then raise exception 'Brak uprawnień'; end if;
    new.role := old.role;
    new.status := old.status;
    return new;
  end if;
  if (new.role = 'coordinator' or old.role = 'coordinator') and new.role is distinct from old.role and not public.is_chair() then
    raise exception 'Koordynatora głównego wyznacza przewodniczący komisji';
  end if;
  -- o sztabie decyduje koordynator (sztab może przyjąć zgłoszenie do sztabu jako kadrę)
  if (new.role = 'staff' or (old.role = 'staff' and old.status = 'accepted')) and not public.is_event_admin(new.event_id) then
    raise exception 'O sztabie decyduje koordynator główny';
  end if;
  if not public.can_event(new.event_id, 'team') then raise exception 'Brak uprawnień'; end if;
  if new.status is distinct from old.status or new.role is distinct from old.role then
    new.decided_by := auth.uid();
    new.decided_at := now();
  end if;
  return new;
end $$;
