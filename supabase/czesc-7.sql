-- =====================================================================
--  CZĘŚĆ 7 – lista członków komisji, obecność bez logowania na spotkaniach
--  ogólnych, automatyczne przypisywanie kont, wyłącznik Społeczności
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================

-- wyłącznik Społeczności (posty, story) – zarządza przewodniczący / admin
alter table public.app_settings add column if not exists community_enabled boolean not null default true;

-- e-maile: nazwa nadawcy i adres do odpowiedzi (zmieniane w panelu przy zmianie zarządu)
-- mail_reply_to puste = odpowiedzi trafiają automatycznie do aktualnego przewodniczącego
alter table public.app_settings add column if not exists mail_sender_name text not null default 'Kulturka – KKiP SS PWr';
alter table public.app_settings add column if not exists mail_reply_to text not null default '';

-- spotkanie ogólne = obecność można potwierdzić bez logowania, wybierając siebie z listy
alter table public.meetings add column if not exists is_general boolean not null default false;

-- porównywanie nazwisk bez wielkości liter, polskich znaków i podwójnych spacji
create or replace function public.name_key(t text) returns text
language sql immutable as $$
  select regexp_replace(translate(lower(trim(coalesce(t, ''))), 'ąćęłńóśźż', 'acelnoszz'), '\s+', ' ', 'g')
$$;

-- lista członków komisji (także osób bez konta w aplikacji)
create table if not exists public.member_roster (
  id           uuid primary key default gen_random_uuid(),
  full_name    text not null check (char_length(trim(full_name)) between 3 and 120),
  badge_stary  boolean not null default false,   -- odznaka „Stary / Stara”
  badge_e      boolean not null default false,   -- odznaka „[E]”
  profile_id   uuid unique references public.profiles (id) on delete set null,
  created_by   uuid references public.profiles (id) on delete set null,
  created_at   timestamptz not null default now()
);
create index if not exists member_roster_key_idx on public.member_roster (public.name_key(full_name));

-- obecność osób z listy, które nie mają (jeszcze) konta
create table if not exists public.guest_attendance (
  meeting_id  uuid not null references public.meetings (id) on delete cascade,
  roster_id   uuid not null references public.member_roster (id) on delete cascade,
  marked_at   timestamptz not null default now(),
  primary key (meeting_id, roster_id)
);

alter table public.member_roster    enable row level security;
alter table public.guest_attendance enable row level security;

drop policy if exists roster_read  on public.member_roster;
drop policy if exists roster_write on public.member_roster;
create policy roster_read  on public.member_roster for select to authenticated using (public.is_active_member());
create policy roster_write on public.member_roster for all to authenticated using (public.is_board()) with check (public.is_board());

drop policy if exists guest_att_read   on public.guest_attendance;
drop policy if exists guest_att_delete on public.guest_attendance;
create policy guest_att_read   on public.guest_attendance for select to authenticated using (public.has_meeting_perm(meeting_id, 'scan'));
create policy guest_att_delete on public.guest_attendance for delete to authenticated using (public.has_meeting_perm(meeting_id, 'scan'));
drop policy if exists guest_att_insert on public.guest_attendance;
create policy guest_att_insert on public.guest_attendance for insert to authenticated with check (public.has_meeting_perm(meeting_id, 'scan'));

-- zmiana obecności gości → odśwież arkusz spotkania
create or replace function public.guest_attendance_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.meetings set dirty = true where id = coalesce(new.meeting_id, old.meeting_id);
  return coalesce(new, old);
end $$;
drop trigger if exists guest_attendance_touch on public.guest_attendance;
create trigger guest_attendance_touch after insert or delete on public.guest_attendance
  for each row execute function public.guest_attendance_touch();

-- przypisanie wpisu z listy do konta: przenosi obecności zaznaczone „bez logowania”
create or replace function public._roster_attach(p_roster uuid, p_profile uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.member_roster set profile_id = p_profile where id = p_roster;
  insert into public.attendance (meeting_id, user_id, present, method)
  select g.meeting_id, p_profile, true, 'self' from public.guest_attendance g where g.roster_id = p_roster
  on conflict (meeting_id, user_id) do update set present = true;
  delete from public.guest_attendance where roster_id = p_roster;
end $$;
revoke execute on function public._roster_attach(uuid, uuid) from public, anon, authenticated;

-- ręczne przypisanie / odpięcie przez zarząd (np. gdy ktoś zarejestrował się jako „Jakub” zamiast „Kuba”)
create or replace function public.roster_link(p_roster uuid, p_profile uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_role text;
begin
  if not public.is_board() then
    raise exception 'Tylko zarząd może przypisywać konta do listy członków';
  end if;
  if p_profile is null then
    update public.member_roster set profile_id = null where id = p_roster;
    return;
  end if;
  if exists (select 1 from public.member_roster where profile_id = p_profile and id <> p_roster) then
    raise exception 'To konto jest już przypisane do innej osoby z listy';
  end if;
  select role into v_role from public.profiles where id = p_profile;
  if v_role is null then
    raise exception 'Nie ma takiego konta';
  end if;
  perform public._roster_attach(p_roster, p_profile);
  -- osoba z listy członków = członek komisji (bez czekania na akceptację)
  if v_role = 'pending' then
    update public.profiles set role = 'member' where id = p_profile;
  end if;
end $$;
revoke execute on function public.roster_link(uuid, uuid) from public, anon;
grant execute on function public.roster_link(uuid, uuid) to authenticated;

-- rejestracja: konto na nazwisko z listy członków → od razu członek i przypisane do listy
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_domain text;
  v_role   text := 'pending';
  v_name   text;
  v_roster uuid;
begin
  select allowed_email_domain into v_domain from public.app_settings where id = 1;
  if coalesce(v_domain, '') <> '' and lower(new.email) not like '%@' || lower(v_domain) then
    raise exception 'Rejestracja możliwa tylko z adresem @%', v_domain;
  end if;

  v_name := coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), split_part(new.email, '@', 1));

  -- Pierwsza osoba w systemie zostaje administratorem (bootstrap).
  if not exists (select 1 from public.profiles where role in ('admin', 'chair')) then
    v_role := 'admin';
  else
    -- dokładnie jedna wolna osoba z listy o tym imieniu i nazwisku
    select min(id::text)::uuid into v_roster from public.member_roster
     where profile_id is null and public.name_key(full_name) = public.name_key(v_name)
    having count(*) = 1;
    if v_roster is not null then
      v_role := 'member';
    end if;
  end if;

  insert into public.profiles (id, email, full_name, role, consent_at, approved_at)
  values (
    new.id,
    new.email,
    v_name,
    v_role,
    case when (new.raw_user_meta_data ->> 'consent') = 'true' then now() end,
    case when v_role in ('admin', 'member') then now() end
  );
  insert into public.qr_secrets (user_id) values (new.id);

  if v_roster is not null then
    perform public._roster_attach(v_roster, new.id);
    perform public.log_action('roster_auto_link', new.id, jsonb_build_object('roster_id', v_roster));
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
--  Obecność bez logowania (spotkania ogólne)
--  1) guest_roster: po zeskanowaniu kodu z sali zwraca listę osób i „bilet”
--     ważny 5 minut (czas na znalezienie siebie na liście),
--  2) guest_check_in: zaznacza wybraną osobę jako obecną.
-- ---------------------------------------------------------------------
create or replace function public._guest_check(p_meeting uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare
  v_m public.meetings;
  v_open boolean;
begin
  select * into v_m from public.meetings where id = p_meeting;
  if v_m.id is null then return 'Nie ma takiego spotkania'; end if;
  if not v_m.is_general or v_m.event_id is not null then
    return 'To spotkanie wymaga zalogowania – zaloguj się, aby potwierdzić obecność';
  end if;
  if now() < v_m.starts_at - interval '2 hours' or now() > coalesce(v_m.ends_at, v_m.starts_at + interval '3 hours') + interval '2 hours' then
    return 'Potwierdzanie obecności działa tylko w czasie spotkania';
  end if;
  select open into v_open from public.meeting_checkin where meeting_id = p_meeting;
  if not coalesce(v_open, false) then
    return 'Sprawdzanie obecności kodem z sali jest teraz wyłączone';
  end if;
  return null;
end $$;
revoke execute on function public._guest_check(uuid) from public, anon, authenticated;

create or replace function public.guest_roster(p_meeting uuid, p_window bigint, p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_err    text;
  v_secret text;
  v_now_w  bigint := floor(extract(epoch from now()) / 15);
  v_people jsonb;
begin
  v_err := public._guest_check(p_meeting);
  if v_err is not null then return jsonb_build_object('ok', false, 'error', v_err); end if;
  select secret into v_secret from public.meeting_checkin where meeting_id = p_meeting;
  if p_window > v_now_w or p_window < v_now_w - 1 then
    return jsonb_build_object('ok', false, 'expired', true, 'error', 'Kod wygasł – zeskanuj ponownie kod wyświetlany na sali');
  end if;
  if left(encode(hmac('CI.' || p_meeting::text || '.' || p_window::text, v_secret, 'sha256'), 'hex'), 10) <> coalesce(p_code, '') then
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowy kod (mógł zostać przelosowany) – zeskanuj ponownie');
  end if;

  select coalesce(jsonb_agg(x order by x ->> 'name'), '[]'::jsonb) into v_people from (
    -- osoby z listy członków (z kontem albo bez)
    select jsonb_build_object(
             'kind', 'r', 'id', r.id, 'name', coalesce(nullif(p.full_name, ''), r.full_name),
             'stary', r.badge_stary, 'e', r.badge_e,
             'present', case when r.profile_id is null
                          then exists (select 1 from public.guest_attendance g where g.meeting_id = p_meeting and g.roster_id = r.id)
                          else exists (select 1 from public.attendance a where a.meeting_id = p_meeting and a.user_id = r.profile_id and a.present) end) as x
      from public.member_roster r
      left join public.profiles p on p.id = r.profile_id
     where r.profile_id is null or p.role in ('member', 'board', 'chair')
    union all
    -- członkowie z kontem, których nie ma na liście
    select jsonb_build_object(
             'kind', 'p', 'id', p.id, 'name', p.full_name, 'stary', false, 'e', false,
             'present', exists (select 1 from public.attendance a where a.meeting_id = p_meeting and a.user_id = p.id and a.present))
      from public.profiles p
     where p.role in ('member', 'board', 'chair')
       and not exists (select 1 from public.member_roster r where r.profile_id = p.id)
  ) s;

  return jsonb_build_object(
    'ok', true,
    'title', (select title from public.meetings where id = p_meeting),
    'window', p_window,
    'ticket', left(encode(hmac('GT.' || p_meeting::text || '.' || p_window::text, v_secret, 'sha256'), 'hex'), 16),
    'people', v_people);
end $$;

create or replace function public.guest_check_in(p_meeting uuid, p_window bigint, p_ticket text, p_kind text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_err     text;
  v_secret  text;
  v_now_w   bigint := floor(extract(epoch from now()) / 15);
  v_profile uuid;
  v_name    text;
  v_already boolean;
begin
  v_err := public._guest_check(p_meeting);
  if v_err is not null then return jsonb_build_object('ok', false, 'error', v_err); end if;
  select secret into v_secret from public.meeting_checkin where meeting_id = p_meeting;
  if p_window > v_now_w or p_window < v_now_w - 20
     or left(encode(hmac('GT.' || p_meeting::text || '.' || p_window::text, v_secret, 'sha256'), 'hex'), 16) <> coalesce(p_ticket, '') then
    return jsonb_build_object('ok', false, 'expired', true, 'error', 'Minęło za dużo czasu – zeskanuj ponownie kod wyświetlany na sali');
  end if;

  if p_kind = 'r' then
    select r.profile_id, coalesce(nullif(p.full_name, ''), r.full_name) into v_profile, v_name
      from public.member_roster r left join public.profiles p on p.id = r.profile_id where r.id = p_id;
    if v_name is null then return jsonb_build_object('ok', false, 'error', 'Nie ma takiej osoby na liście'); end if;
    if v_profile is null then
      v_already := exists (select 1 from public.guest_attendance where meeting_id = p_meeting and roster_id = p_id);
      insert into public.guest_attendance (meeting_id, roster_id) values (p_meeting, p_id) on conflict do nothing;
      return jsonb_build_object('ok', true, 'already', v_already, 'name', v_name);
    end if;
  elsif p_kind = 'p' then
    select id, full_name into v_profile, v_name from public.profiles where id = p_id and role in ('member', 'board', 'chair');
    if v_profile is null then return jsonb_build_object('ok', false, 'error', 'Nie ma takiej osoby na liście'); end if;
  else
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowe zapytanie');
  end if;

  select present into v_already from public.attendance where meeting_id = p_meeting and user_id = v_profile;
  insert into public.attendance (meeting_id, user_id, present, method)
  values (p_meeting, v_profile, true, 'self')
  on conflict (meeting_id, user_id) do update set present = true, method = case when attendance.present then attendance.method else 'self' end;
  return jsonb_build_object('ok', true, 'already', coalesce(v_already, false), 'name', v_name);
end $$;

revoke execute on function public.guest_roster(uuid, bigint, text) from public;
revoke execute on function public.guest_check_in(uuid, bigint, text, text, uuid) from public;
grant execute on function public.guest_roster(uuid, bigint, text) to anon, authenticated;
grant execute on function public.guest_check_in(uuid, bigint, text, text, uuid) to anon, authenticated;

-- dostęp przez API
grant select, insert, update, delete on public.member_roster to authenticated;
grant select, insert, delete on public.guest_attendance to authenticated;
