-- =====================================================================
--  CZĘŚĆ 14 – stanowiska w sztabie (koordynatorzy ds. …)
--   * koordynator główny tworzy stanowiska (role wydarzenia) z nazwą i uprawnieniami,
--   * zgłaszający się do sztabu wybiera konkretne stanowisko – widzi tylko nazwę
--     i opis, bez uprawnień,
--   * koordynator główny wybiera osobę: przyjęcie do sztabu + nadanie stanowiska.
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
alter table public.event_roles add column if not exists in_recruitment boolean not null default true;
alter table public.event_members add column if not exists position_id uuid references public.event_roles (id) on delete set null;

-- stanowisko obsadzone = ma aktualnie przypisaną osobę
create or replace function public.event_position_filled(p_role uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.event_role_assignments a
                  where a.role_id = p_role and (a.expires_at is null or a.expires_at > now()))
$$;
revoke execute on function public.event_position_filled(uuid) from public, anon;
grant execute on function public.event_position_filled(uuid) to authenticated;

-- stanowiska w rekrutacji – dla zgłaszających się (bez uprawnień)
create or replace function public.event_positions(p_event uuid)
returns table (id uuid, name text, color text, description text, filled boolean)
language sql stable security definer set search_path = public as $$
  select r.id, r.name, r.color, r.description, public.event_position_filled(r.id)
    from public.event_roles r
   where r.event_id = p_event and r.in_recruitment and public.event_visible(p_event)
   order by r.name
$$;
revoke execute on function public.event_positions(uuid) from public, anon;
grant execute on function public.event_positions(uuid) to authenticated;

-- koordynator główny wybiera osobę na stanowisko, na które się zgłosiła
create or replace function public.accept_staff_position(p_event uuid, p_user uuid, p_position uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_pos uuid;
begin
  if not public.is_event_admin(p_event) then raise exception 'Na stanowiska wybiera koordynator główny'; end if;
  select coalesce(p_position, position_id) into v_pos from public.event_members where event_id = p_event and user_id = p_user;
  if not found then raise exception 'Ta osoba nie zgłosiła się do wydarzenia'; end if;
  if v_pos is not null and not exists (select 1 from public.event_roles where id = v_pos and event_id = p_event) then
    raise exception 'Nie ma takiego stanowiska';
  end if;
  update public.event_members set status = 'accepted', role = case when role = 'coordinator' then role else 'staff' end, position_id = v_pos
   where event_id = p_event and user_id = p_user;
  if v_pos is not null then
    insert into public.event_role_assignments (event_id, role_id, user_id)
    values (p_event, v_pos, p_user)
    on conflict (role_id, user_id) do update set expires_at = null;
  end if;
end $$;
revoke execute on function public.accept_staff_position(uuid, uuid, uuid) from public, anon;
grant execute on function public.accept_staff_position(uuid, uuid, uuid) to authenticated;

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
      -- stanowisko (koordynator ds. …): tylko przy zgłoszeniu do sztabu
      if new.role <> 'staff' then
        new.position_id := null;
      elsif exists (select 1 from public.event_roles r where r.event_id = new.event_id and r.in_recruitment) then
        if new.position_id is null then raise exception 'Wybierz stanowisko, na które się zgłaszasz'; end if;
        if not exists (select 1 from public.event_roles r where r.id = new.position_id and r.event_id = new.event_id and r.in_recruitment) then
          raise exception 'Nie ma takiego stanowiska w rekrutacji';
        end if;
        if public.event_position_filled(new.position_id) then raise exception 'To stanowisko jest już obsadzone'; end if;
      else
        new.position_id := null;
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
    new.position_id := old.position_id;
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
