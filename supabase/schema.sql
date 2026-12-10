-- =====================================================================
--  Kulturka – Komisja Kultury i Projektów SS PWr
--  Schemat bazy dla Supabase (darmowy plan).
--  Wklej CAŁOŚĆ w Supabase → SQL Editor → Run. Skrypt można uruchomić
--  ponownie (jest idempotentny tam, gdzie to możliwe).
--
--  Zasada: WSZYSTKIE uprawnienia są egzekwowane w bazie (RLS + triggery),
--  a nie tylko przez ukrywanie przycisków w aplikacji.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------
--  Ustawienia aplikacji (jeden wiersz, id = 1)
-- ---------------------------------------------------------------------
create table if not exists public.app_settings (
  id                    int primary key default 1 check (id = 1),
  committee_name        text not null default 'Komisja Kultury i Projektów',
  allowed_email_domain  text not null default '',        -- np. student.pwr.edu.pl ('' = dowolna)
  drive_folder_id       text not null default '',        -- folder Google Drive na agendy i listy
  apps_script_url       text not null default '',        -- URL wdrożonego Apps Script (do "Synchronizuj teraz")
  agenda_template_id    text not null default '',        -- opcjonalny szablon agendy (ID Google Docs)
  updated_at            timestamptz not null default now()
);
insert into public.app_settings (id) values (1) on conflict (id) do nothing;
-- udostępnianie agend (Google Docs) do edycji osobom z uprawnieniami do spotkania
alter table public.app_settings add column if not exists share_agendas boolean not null default false;

-- ---------------------------------------------------------------------
--  Profile użytkowników
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  email        text not null,
  full_name    text not null default '',
  role         text not null default 'pending'
               check (role in ('pending', 'member', 'board', 'chair', 'admin', 'rejected', 'alumni')),
  faculty      text not null default '',
  study_field  text not null default '',
  study_year   text not null default '',
  bio          text not null default '' check (char_length(bio) <= 1500),
  phone        text not null default '',
  instagram    text not null default '',
  facebook     text not null default '',
  show_email   boolean not null default true,
  show_phone   boolean not null default false,
  avatar_url   text not null default '',
  consent_at   timestamptz,
  approved_by  uuid references public.profiles (id) on delete set null,
  approved_at  timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists profiles_role_idx on public.profiles (role);
-- aktualizacja istniejącej bazy: dodanie roli 'admin' (administrator techniczny, osobno od przewodniczącego)
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('pending', 'member', 'board', 'chair', 'admin', 'rejected', 'alumni'));

-- Sekret do rotującego kodu QR obecności (widoczny tylko dla właściciela)
create table if not exists public.qr_secrets (
  user_id  uuid primary key references public.profiles (id) on delete cascade,
  secret   text not null default encode(extensions.gen_random_bytes(20), 'hex')
);

-- ---------------------------------------------------------------------
--  Role niestandardowe / tymczasowe
-- ---------------------------------------------------------------------
create table if not exists public.custom_roles (
  id                    uuid primary key default gen_random_uuid(),
  name                  text not null check (char_length(name) between 1 and 60),
  color                 text not null default '#4FB3E8',
  description           text not null default '',
  can_post_important    boolean not null default false,  -- publikuje w "Ważne" bez akceptacji
  can_scan              boolean not null default false,  -- sprawdza obecność / skanuje QR
  can_manage_meetings   boolean not null default false,  -- tworzy i edytuje spotkania
  created_by            uuid references public.profiles (id) on delete set null,
  created_at            timestamptz not null default now()
);
-- edytuje własne treści (ogłoszenia, spotkania) także po akceptacji / publikacji
alter table public.custom_roles add column if not exists can_edit_own boolean not null default false;

create table if not exists public.custom_role_assignments (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  role_id     uuid not null references public.custom_roles (id) on delete cascade,
  expires_at  timestamptz,                                -- null = bezterminowo
  granted_by  uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now()
);
create index if not exists cra_user_idx on public.custom_role_assignments (user_id);

-- ---------------------------------------------------------------------
--  "Ważne" – ogłoszenia
-- ---------------------------------------------------------------------
create table if not exists public.announcements (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (char_length(title) between 1 and 140),
  body         text not null default '' check (char_length(body) <= 5000),
  author_id    uuid references public.profiles (id) on delete set null,
  status       text not null default 'pending' check (status in ('pending', 'published', 'rejected')),
  pinned       boolean not null default false,
  reviewed_by  uuid references public.profiles (id) on delete set null,
  reviewed_at  timestamptz,
  created_at   timestamptz not null default now()
);
create index if not exists announcements_status_idx on public.announcements (status, created_at desc);

-- ---------------------------------------------------------------------
--  Spotkania i obecność
-- ---------------------------------------------------------------------
create table if not exists public.meetings (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (char_length(title) between 1 and 140),
  description  text not null default '',
  location     text not null default '',
  starts_at    timestamptz not null,
  ends_at      timestamptz,
  agenda_url   text not null default '',   -- link do Google Docs (wklejony albo utworzony automatycznie)
  sheet_url    text not null default '',   -- link do arkusza obecności (tworzony przez Apps Script)
  auto_agenda  boolean not null default true,
  dirty        boolean not null default true,   -- wymaga synchronizacji z Google
  synced_at    timestamptz,
  created_by   uuid references public.profiles (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists meetings_starts_idx on public.meetings (starts_at);

create table if not exists public.attendance (
  meeting_id  uuid not null references public.meetings (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  present     boolean not null default true,
  method      text not null default 'manual' check (method in ('manual', 'qr')),
  marked_by   uuid references public.profiles (id) on delete set null,
  marked_at   timestamptz not null default now(),
  primary key (meeting_id, user_id)
);

-- Dostęp roli tymczasowej do KONKRETNEGO spotkania (nadaje zarząd)
create table if not exists public.meeting_role_access (
  meeting_id  uuid not null references public.meetings (id) on delete cascade,
  role_id     uuid not null references public.custom_roles (id) on delete cascade,
  can_edit    boolean not null default true,    -- edycja spotkania i jego agendy
  can_scan    boolean not null default false,   -- sprawdzanie obecności na tym spotkaniu
  granted_by  uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  primary key (meeting_id, role_id)
);

-- ---------------------------------------------------------------------
--  Dziennik zmian (audyt)
-- ---------------------------------------------------------------------
create table if not exists public.audit_log (
  id          bigint generated always as identity primary key,
  actor_id    uuid,
  action      text not null,
  target_id   uuid,
  details     jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);

-- =====================================================================
--  Funkcje pomocnicze uprawnień
-- =====================================================================
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid()
$$;

create or replace function public.is_active_member() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('member', 'board', 'chair', 'admin'), false)
$$;

create or replace function public.is_board() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('board', 'chair', 'admin'), false)
$$;

-- uprawnienia na poziomie przewodniczącego (ma je też administrator)
create or replace function public.is_chair() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('chair', 'admin'), false)
$$;

-- administrator techniczny aplikacji
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'admin', false)
$$;

-- p: 'post_important' | 'scan' | 'manage_meetings'
create or replace function public.has_perm(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_board() or (
    public.is_active_member() and exists (
      select 1
      from public.custom_role_assignments a
      join public.custom_roles r on r.id = a.role_id
      where a.user_id = auth.uid()
        and (a.expires_at is null or a.expires_at > now())
        and case p
              when 'post_important'  then r.can_post_important
              when 'scan'            then r.can_scan
              when 'manage_meetings' then r.can_manage_meetings
              when 'edit_own'        then r.can_edit_own
              else false
            end
    )
  )
$$;

-- p: 'edit' | 'scan' – uprawnienie do konkretnego spotkania
create or replace function public.has_meeting_perm(p_meeting uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select
    public.has_perm(case p when 'edit' then 'manage_meetings' else 'scan' end)
    or (
      public.is_active_member() and exists (
        select 1
        from public.meeting_role_access mra
        join public.custom_role_assignments a on a.role_id = mra.role_id
        where mra.meeting_id = p_meeting
          and a.user_id = auth.uid()
          and (a.expires_at is null or a.expires_at > now())
          and case p when 'edit' then mra.can_edit when 'scan' then mra.can_scan else false end
      )
    )
    or (
      p = 'edit' and public.has_perm('edit_own')
      and exists (select 1 from public.meetings m where m.id = p_meeting and m.created_by = auth.uid())
    )
$$;

create or replace function public.log_action(p_action text, p_target uuid, p_details jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.audit_log (actor_id, action, target_id, details) values (auth.uid(), p_action, p_target, p_details)
$$;

-- =====================================================================
--  Rejestracja: tworzenie profilu po założeniu konta
-- =====================================================================
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_domain text;
  v_role   text := 'pending';
begin
  select allowed_email_domain into v_domain from public.app_settings where id = 1;
  if coalesce(v_domain, '') <> '' and lower(new.email) not like '%@' || lower(v_domain) then
    raise exception 'Rejestracja możliwa tylko z adresem @%', v_domain;
  end if;

  -- Pierwsza osoba w systemie zostaje administratorem (bootstrap).
  if not exists (select 1 from public.profiles where role in ('admin', 'chair')) then
    v_role := 'admin';
  end if;

  insert into public.profiles (id, email, full_name, role, consent_at, approved_at)
  values (
    new.id,
    new.email,
    coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), split_part(new.email, '@', 1)),
    v_role,
    case when (new.raw_user_meta_data ->> 'consent') = 'true' then now() end,
    case when v_role = 'admin' then now() end
  );
  insert into public.qr_secrets (user_id) values (new.id);
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- =====================================================================
--  Ochrona zmian ról i pól systemowych w profilu
-- =====================================================================
create or replace function public.profiles_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  new.id := old.id;
  new.email := old.email;
  new.created_at := old.created_at;

  -- Zmiany wykonywane z SQL Editora / Apps Script (bez zalogowanego użytkownika) są dozwolone.
  if auth.uid() is null then
    return new;
  end if;

  if new.role is distinct from old.role then
    if not public.is_board() then
      raise exception 'Brak uprawnień do zmiany roli';
    end if;
    if (old.role = 'admin' or new.role = 'admin') and not public.is_admin() then
      raise exception 'Tylko administrator może nadawać lub odbierać rolę administratora';
    end if;
    if (old.role in ('board', 'chair') or new.role in ('board', 'chair')) and not public.is_chair() then
      raise exception 'Tylko przewodniczący lub administrator może nadawać lub odbierać role zarządu i przewodniczącego';
    end if;
    if old.role = 'admin' and (select count(*) from public.profiles where role = 'admin') <= 1 then
      raise exception 'Musi zostać co najmniej jeden administrator – najpierw nadaj tę rolę komuś innemu';
    end if;
    if old.role = 'chair' and (select count(*) from public.profiles where role = 'chair') <= 1
       and not exists (select 1 from public.profiles where role = 'admin') then
      raise exception 'Musi zostać co najmniej jeden przewodniczący – najpierw nadaj tę rolę komuś innemu';
    end if;
    if old.role = 'pending' and new.role in ('member', 'board', 'chair', 'admin') then
      new.approved_by := auth.uid();
      new.approved_at := now();
    end if;
    perform public.log_action('role_change', new.id, jsonb_build_object('from', old.role, 'to', new.role));
    -- nowi/usunięci członkowie → odśwież listy obecności nadchodzących spotkań
    update public.meetings set dirty = true where starts_at > now() - interval '1 day';
  else
    new.approved_by := old.approved_by;
    new.approved_at := old.approved_at;
  end if;

  if old.consent_at is not null then
    new.consent_at := old.consent_at;
  end if;
  return new;
end $$;

drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before update on public.profiles
  for each row execute function public.profiles_guard();

-- =====================================================================
--  Ogłoszenia: status ustawiany przez bazę, nie przez klienta
-- =====================================================================
create or replace function public.announcements_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.author_id := auth.uid();
    new.created_at := now();
    if public.has_perm('post_important') then
      new.status := 'published';
      new.reviewed_by := auth.uid();
      new.reviewed_at := now();
    else
      new.status := 'pending';
      new.pinned := false;
      new.reviewed_by := null;
      new.reviewed_at := null;
    end if;
    return new;
  end if;

  -- UPDATE
  new.author_id := old.author_id;
  new.created_at := old.created_at;
  if auth.uid() is not null and not public.is_board() then
    new.status := old.status;
    new.pinned := old.pinned;
    new.reviewed_by := old.reviewed_by;
    new.reviewed_at := old.reviewed_at;
  elsif new.status is distinct from old.status then
    new.reviewed_by := auth.uid();
    new.reviewed_at := now();
  end if;
  return new;
end $$;

drop trigger if exists announcements_guard on public.announcements;
create trigger announcements_guard before insert or update on public.announcements
  for each row execute function public.announcements_guard();

-- =====================================================================
--  Spotkania: znacznik "dirty" do synchronizacji z Google
-- =====================================================================
create or replace function public.meetings_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.dirty := true;
    return new;
  end if;
  new.updated_at := now();
  -- Apps Script ustawia synced_at + dirty=false; każda inna zmiana oznacza "do synchronizacji"
  if new.synced_at is not distinct from old.synced_at then
    new.dirty := true;
  end if;
  return new;
end $$;

drop trigger if exists meetings_touch on public.meetings;
create trigger meetings_touch before insert or update on public.meetings
  for each row execute function public.meetings_touch();

create or replace function public.attendance_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.meetings set dirty = true
   where id = coalesce(new.meeting_id, old.meeting_id);
  if tg_op <> 'DELETE' then
    new.marked_by := coalesce(auth.uid(), new.marked_by);
    new.marked_at := now();
    return new;
  end if;
  return old;
end $$;

drop trigger if exists attendance_touch on public.attendance;
create trigger attendance_touch before insert or update or delete on public.attendance
  for each row execute function public.attendance_touch();

create or replace function public.mra_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.meetings set dirty = true where id = coalesce(new.meeting_id, old.meeting_id);
  return coalesce(new, old);
end $$;

drop trigger if exists mra_touch on public.meeting_role_access;
create trigger mra_touch after insert or update or delete on public.meeting_role_access
  for each row execute function public.mra_touch();

-- =====================================================================
--  RPC: skanowanie QR obecności (weryfikacja po stronie serwera)
--  Format kodu: KKP1.<user_uuid>.<okno_30s>.<hmac10>
-- =====================================================================
create or replace function public.scan_attendance(p_meeting uuid, p_payload text, p_scanned_at timestamptz default now())
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  parts     text[];
  v_user    uuid;
  v_window  bigint;
  v_code    text;
  v_secret  text;
  v_scan_w  bigint;
  v_prof    public.profiles;
  v_already boolean;
begin
  if not public.has_meeting_perm(p_meeting, 'scan') then
    raise exception 'Brak uprawnień do sprawdzania obecności na tym spotkaniu';
  end if;
  if p_scanned_at > now() + interval '5 minutes' or p_scanned_at < now() - interval '7 days' then
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowy czas skanu');
  end if;

  parts := string_to_array(coalesce(p_payload, ''), '.');
  if array_length(parts, 1) <> 4 or parts[1] <> 'KKP1' then
    return jsonb_build_object('ok', false, 'error', 'To nie jest kod obecności Kulturki');
  end if;
  begin
    v_user := parts[2]::uuid;
    v_window := parts[3]::bigint;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'Uszkodzony kod');
  end;
  v_code := parts[4];

  v_scan_w := floor(extract(epoch from p_scanned_at) / 30);
  if abs(v_scan_w - v_window) > 2 then
    return jsonb_build_object('ok', false, 'error', 'Kod wygasł – poproś o odświeżenie kodu (to może być zrzut ekranu)');
  end if;

  select secret into v_secret from public.qr_secrets where user_id = v_user;
  if v_secret is null or left(encode(hmac(v_window::text, v_secret, 'sha256'), 'hex'), 10) <> v_code then
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowy kod');
  end if;

  select * into v_prof from public.profiles where id = v_user;
  if v_prof.role not in ('member', 'board', 'chair') then
    return jsonb_build_object('ok', false, 'error', case when v_prof.role = 'admin'
      then 'Administrator nie jest liczony jako członek komisji' else 'Ta osoba nie jest aktywnym członkiem' end);
  end if;
  if not exists (select 1 from public.meetings where id = p_meeting) then
    return jsonb_build_object('ok', false, 'error', 'Nie ma takiego spotkania');
  end if;

  select present into v_already from public.attendance where meeting_id = p_meeting and user_id = v_user;
  insert into public.attendance (meeting_id, user_id, present, method)
  values (p_meeting, v_user, true, 'qr')
  on conflict (meeting_id, user_id) do update set present = true, method = 'qr';

  return jsonb_build_object(
    'ok', true,
    'already', coalesce(v_already, false),
    'user_id', v_prof.id,
    'full_name', v_prof.full_name,
    'avatar_url', v_prof.avatar_url
  );
end $$;

create or replace function public.regenerate_qr_secret() returns void
language sql security definer set search_path = public, extensions as $$
  update public.qr_secrets set secret = encode(gen_random_bytes(20), 'hex') where user_id = auth.uid()
$$;

-- RODO: usunięcie własnego konta (kasuje profil, obecności itd. kaskadowo)
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = public as $$
begin
  if public.is_admin() and (select count(*) from public.profiles where role = 'admin') <= 1 then
    raise exception 'Jesteś jedynym administratorem – najpierw nadaj tę rolę komuś innemu';
  end if;
  if public.my_role() = 'chair' and (select count(*) from public.profiles where role = 'chair') <= 1
     and not exists (select 1 from public.profiles where role = 'admin') then
    raise exception 'Jesteś jedynym przewodniczącym – najpierw przekaż tę rolę';
  end if;
  delete from auth.users where id = auth.uid();
end $$;

-- Ustawienia publiczne (dostępne przed zalogowaniem)
create or replace function public.get_public_settings() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('committee_name', committee_name, 'allowed_email_domain', allowed_email_domain)
  from public.app_settings where id = 1
$$;

-- =====================================================================
--  Row Level Security
-- =====================================================================
alter table public.app_settings            enable row level security;
alter table public.profiles                enable row level security;
alter table public.qr_secrets              enable row level security;
alter table public.custom_roles            enable row level security;
alter table public.custom_role_assignments enable row level security;
alter table public.announcements           enable row level security;
alter table public.meetings                enable row level security;
alter table public.attendance              enable row level security;
alter table public.audit_log               enable row level security;
alter table public.meeting_role_access     enable row level security;

-- usuń stare polityki (pozwala ponownie uruchomić skrypt)
do $$
declare r record;
begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public' loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

-- app_settings
create policy settings_read   on public.app_settings for select to authenticated using (true);
create policy settings_update on public.app_settings for update to authenticated using (public.is_chair()) with check (public.is_chair());

-- profiles
create policy profiles_read on public.profiles for select to authenticated using (
  id = auth.uid()
  or public.is_board()
  or (public.is_active_member() and role in ('member', 'board', 'chair', 'admin', 'alumni'))
);
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_board())
  with check (id = auth.uid() or public.is_board());

-- qr_secrets: tylko właściciel
create policy qr_read on public.qr_secrets for select to authenticated using (user_id = auth.uid());

-- custom roles
create policy croles_read  on public.custom_roles for select to authenticated using (public.is_active_member());
create policy croles_write on public.custom_roles for all to authenticated using (public.is_board()) with check (public.is_board());

create policy cra_read  on public.custom_role_assignments for select to authenticated using (public.is_active_member() or user_id = auth.uid());
create policy cra_write on public.custom_role_assignments for all to authenticated using (public.is_board()) with check (public.is_board());

-- announcements
create policy ann_read on public.announcements for select to authenticated using (
  (status = 'published' and public.is_active_member())
  or author_id = auth.uid()
  or public.is_board()
);
create policy ann_insert on public.announcements for insert to authenticated with check (public.is_active_member());
create policy ann_update on public.announcements for update to authenticated
  using (
    public.is_board()
    or (author_id = auth.uid() and status = 'pending')
    or (author_id = auth.uid() and status = 'published' and public.has_perm('edit_own'))
  )
  with check (public.is_board() or author_id = auth.uid());
create policy ann_delete on public.announcements for delete to authenticated
  using (public.is_board() or author_id = auth.uid());

-- meetings
create policy meet_read  on public.meetings for select to authenticated using (public.is_active_member());
create policy meet_insert on public.meetings for insert to authenticated with check (public.has_perm('manage_meetings'));
create policy meet_update on public.meetings for update to authenticated
  using (public.has_meeting_perm(id, 'edit')) with check (public.has_meeting_perm(id, 'edit'));
create policy meet_delete on public.meetings for delete to authenticated using (public.has_perm('manage_meetings'));

-- dostęp ról do spotkań: widzą członkowie, nadaje zarząd
create policy mra_read  on public.meeting_role_access for select to authenticated using (public.is_active_member());
create policy mra_write on public.meeting_role_access for all to authenticated
  using (public.is_board()) with check (public.is_board());

-- attendance
create policy att_read  on public.attendance for select to authenticated
  using (user_id = auth.uid() or public.has_meeting_perm(meeting_id, 'scan'));
create policy att_write on public.attendance for all to authenticated
  using (public.has_meeting_perm(meeting_id, 'scan')) with check (public.has_meeting_perm(meeting_id, 'scan'));

-- audit log
create policy audit_read on public.audit_log for select to authenticated using (public.is_board());

-- uprawnienia do wywołań RPC
revoke execute on function public.scan_attendance(uuid, text, timestamptz) from public, anon;
revoke execute on function public.delete_my_account() from public, anon;
revoke execute on function public.regenerate_qr_secret() from public, anon;
grant execute on function public.scan_attendance(uuid, text, timestamptz) to authenticated;
grant execute on function public.delete_my_account() to authenticated;
grant execute on function public.regenerate_qr_secret() to authenticated;
grant execute on function public.get_public_settings() to anon, authenticated;

-- =====================================================================
--  Storage: zdjęcia profilowe (publiczny bucket "avatars")
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = true, file_size_limit = 2097152,
  allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];

drop policy if exists "avatars insert own" on storage.objects;
drop policy if exists "avatars update own" on storage.objects;
drop policy if exists "avatars delete own" on storage.objects;
create policy "avatars insert own" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "avatars update own" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "avatars delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);


-- #####################################################################
--  CZĘŚĆ 2: WYDARZENIA, ANKIETY DOSTĘPNOŚCI, POWIADOMIENIA, ZGŁOSZENIA
-- #####################################################################
--
--  Role w wydarzeniu (niezależne od ról w komisji):
--   • koordynator główny (coordinator) – jak przewodniczący, ale tylko w tym wydarzeniu
--   • sztab (staff)                    – jak zarząd w tym wydarzeniu
--   • kadra (crew)                     – jak członkowie w tym wydarzeniu
--  Przewodniczący i administrator komisji mają w każdym wydarzeniu pełne uprawnienia.
--  Zarząd komisji NIE ma w wydarzeniu dodatkowych uprawnień (traktowany jak członek).

-- ---------------------------------------------------------------------
--  Nowe kolumny
-- ---------------------------------------------------------------------
alter table public.profiles add column if not exists notify_email boolean not null default true;
alter table public.profiles add column if not exists last_seen_at timestamptz;
alter table public.app_settings add column if not exists meeting_reminders boolean not null default false;
alter table public.app_settings add column if not exists backups_enabled boolean not null default true;
alter table public.app_settings add column if not exists app_url text not null default '';
alter table public.announcements add column if not exists notify boolean not null default false;
alter table public.meetings add column if not exists reminder_sent_at timestamptz;

-- ---------------------------------------------------------------------
--  Wydarzenia
-- ---------------------------------------------------------------------
create table if not exists public.events (
  id                uuid primary key default gen_random_uuid(),
  name              text not null check (char_length(name) between 1 and 120),
  description       text not null default '' check (char_length(description) <= 5000),
  location          text not null default '',
  starts_at         timestamptz,
  ends_at           timestamptz,
  color             text not null default '#45B0E5',
  recruitment_open  boolean not null default true,
  status            text not null default 'active' check (status in ('active', 'finished')),
  created_by        uuid references public.profiles (id) on delete set null,
  created_at        timestamptz not null default now()
);

create table if not exists public.event_members (
  event_id    uuid not null references public.events (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  role        text not null default 'crew' check (role in ('coordinator', 'staff', 'crew')),
  status      text not null default 'applied' check (status in ('applied', 'accepted', 'rejected')),
  note        text not null default '' check (char_length(note) <= 1000),   -- notatka przy zgłoszeniu
  decided_by  uuid references public.profiles (id) on delete set null,
  decided_at  timestamptz,
  created_at  timestamptz not null default now(),
  primary key (event_id, user_id)
);
create index if not exists event_members_user_idx on public.event_members (user_id);
-- jeden koordynator główny na wydarzenie
create unique index if not exists event_one_coordinator on public.event_members (event_id)
  where role = 'coordinator' and status = 'accepted';

alter table public.meetings add column if not exists event_id uuid references public.events (id) on delete cascade;
create index if not exists meetings_event_idx on public.meetings (event_id);

create table if not exists public.event_announcements (
  id           uuid primary key default gen_random_uuid(),
  event_id     uuid not null references public.events (id) on delete cascade,
  title        text not null check (char_length(title) between 1 and 140),
  body         text not null default '' check (char_length(body) <= 5000),
  author_id    uuid references public.profiles (id) on delete set null,
  status       text not null default 'pending' check (status in ('pending', 'published', 'rejected')),
  pinned       boolean not null default false,
  notify       boolean not null default false,
  reviewed_by  uuid references public.profiles (id) on delete set null,
  reviewed_at  timestamptz,
  created_at   timestamptz not null default now()
);
create index if not exists event_ann_idx on public.event_announcements (event_id, created_at desc);

-- ---------------------------------------------------------------------
--  Ankiety dostępności (jak Crab Fit) – przypięte do ogłoszenia
-- ---------------------------------------------------------------------
create table if not exists public.availability_polls (
  id                     uuid primary key default gen_random_uuid(),
  announcement_id        uuid unique references public.announcements (id) on delete cascade,
  event_announcement_id  uuid unique references public.event_announcements (id) on delete cascade,
  dates                  date[] not null check (cardinality(dates) between 1 and 31),
  start_minute           int not null default 540 check (start_minute between 0 and 1425),
  end_minute             int not null default 1260 check (end_minute between 15 and 1440),
  slot_minutes           int not null default 30 check (slot_minutes in (15, 30, 60)),
  created_by             uuid references public.profiles (id) on delete set null,
  created_at             timestamptz not null default now(),
  check (num_nonnulls(announcement_id, event_announcement_id) = 1),
  check (end_minute > start_minute)
);

create table if not exists public.availability_responses (
  poll_id     uuid not null references public.availability_polls (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  slots       text[] not null default '{}' check (cardinality(slots) <= 3000),   -- 'RRRR-MM-DD GG:MM'
  note        text not null default '' check (char_length(note) <= 500),
  updated_at  timestamptz not null default now(),
  primary key (poll_id, user_id)
);

-- ---------------------------------------------------------------------
--  Powiadomienia e-mail (kolejka – wysyła Apps Script) i zgłoszenia problemów
-- ---------------------------------------------------------------------
create table if not exists public.notifications (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  subject     text not null,
  body        text not null default '',
  link        text not null default '',
  created_at  timestamptz not null default now(),
  sent_at     timestamptz,
  error       text
);
create index if not exists notifications_pending_idx on public.notifications (created_at) where sent_at is null;

create table if not exists public.feedback (
  id          bigint generated always as identity primary key,
  user_id     uuid references public.profiles (id) on delete set null,
  message     text not null check (char_length(message) between 1 and 3000),
  page        text not null default '',
  resolved    boolean not null default false,
  created_at  timestamptz not null default now()
);

-- =====================================================================
--  Funkcje uprawnień w wydarzeniach
-- =====================================================================
create or replace function public.event_role(p_event uuid) returns text
language sql stable security definer set search_path = public as $$
  select role from public.event_members
  where event_id = p_event and user_id = auth.uid() and status = 'accepted'
$$;

-- pełne uprawnienia w wydarzeniu: koordynator główny + przewodniczący/administrator komisji
create or replace function public.is_event_admin(p_event uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_chair() or (public.is_active_member() and coalesce(public.event_role(p_event) = 'coordinator', false))
$$;

-- "zarząd wydarzenia": sztab + wyżej
create or replace function public.is_event_staff(p_event uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_event_admin(p_event)
      or (public.is_active_member() and coalesce(public.event_role(p_event) = 'staff', false))
$$;

-- członek zespołu wydarzenia (kadra + wyżej)
create or replace function public.is_event_member(p_event uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_event_staff(p_event)
      or (public.is_active_member() and public.event_role(p_event) is not null)
$$;

-- Spotkania wydarzenia: uprawnienia wynikają z ról w wydarzeniu (zarząd komisji ich nie ma)
create or replace function public.has_meeting_perm(p_meeting uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when (select event_id from public.meetings where id = p_meeting) is not null then
      public.is_event_staff((select event_id from public.meetings where id = p_meeting))
      or (
        public.is_active_member() and exists (
          select 1 from public.meeting_role_access mra
          join public.custom_role_assignments a on a.role_id = mra.role_id
          where mra.meeting_id = p_meeting and a.user_id = auth.uid()
            and (a.expires_at is null or a.expires_at > now())
            and case p when 'edit' then mra.can_edit when 'scan' then mra.can_scan else false end
        )
      )
    else
      public.has_perm(case p when 'edit' then 'manage_meetings' else 'scan' end)
      or (
        public.is_active_member() and exists (
          select 1 from public.meeting_role_access mra
          join public.custom_role_assignments a on a.role_id = mra.role_id
          where mra.meeting_id = p_meeting and a.user_id = auth.uid()
            and (a.expires_at is null or a.expires_at > now())
            and case p when 'edit' then mra.can_edit when 'scan' then mra.can_scan else false end
        )
      )
      or (
        p = 'edit' and public.has_perm('edit_own')
        and exists (select 1 from public.meetings m where m.id = p_meeting and m.created_by = auth.uid())
      )
  end
$$;

-- Synchronizacja tylko przy zmianie istotnych pól (np. wysłanie przypomnienia nie wymusza resynchronizacji)
create or replace function public.meetings_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.dirty := true;
    return new;
  end if;
  new.updated_at := now();
  if new.synced_at is not distinct from old.synced_at and (
       new.title is distinct from old.title or new.starts_at is distinct from old.starts_at
    or new.ends_at is distinct from old.ends_at or new.location is distinct from old.location
    or new.description is distinct from old.description or new.agenda_url is distinct from old.agenda_url
    or new.auto_agenda is distinct from old.auto_agenda or new.event_id is distinct from old.event_id
    or new.dirty is distinct from old.dirty
  ) then
    new.dirty := true;
  end if;
  return new;
end $$;

-- =====================================================================
--  Powiadomienia – funkcje i wyzwalacze
-- =====================================================================
create or replace function public.notify_user(p_user uuid, p_subject text, p_body text, p_link text default '')
returns void language sql security definer set search_path = public as $$
  insert into public.notifications (user_id, subject, body, link)
  select p_user, p_subject, p_body, p_link
  where exists (select 1 from public.profiles where id = p_user and notify_email)
$$;

-- konto zatwierdzone
create or replace function public.profiles_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.role = 'pending' and new.role in ('member', 'board', 'chair', 'admin') then
    perform public.notify_user(new.id, 'Twoje konto w Kulturce zostało zatwierdzone 🎉',
      'Zarząd zatwierdził Twoje konto. Zaloguj się, uzupełnij profil i sprawdź najbliższe spotkania.', '#/');
  end if;
  return new;
end $$;
drop trigger if exists profiles_notify on public.profiles;
create trigger profiles_notify after update on public.profiles
  for each row execute function public.profiles_notify();

-- "Ważne" z zaznaczonym powiadomieniem
create or replace function public.announcements_notify_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.has_perm('post_important') then
    new.notify := case when tg_op = 'UPDATE' then old.notify else false end;
  end if;
  return new;
end $$;
drop trigger if exists announcements_notify_guard on public.announcements;
create trigger announcements_notify_guard before insert or update on public.announcements
  for each row execute function public.announcements_notify_guard();

create or replace function public.announcements_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'published' and new.notify
     and (tg_op = 'INSERT' or old.status is distinct from 'published' or old.notify is distinct from true) then
    perform public.notify_user(p.id, 'Ważne: ' || new.title, left(new.body, 1500), '#/wazne')
    from public.profiles p
    where p.role in ('member', 'board', 'chair') and p.id is distinct from new.author_id;
  end if;
  return new;
end $$;
drop trigger if exists announcements_notify on public.announcements;
create trigger announcements_notify after insert or update on public.announcements
  for each row execute function public.announcements_notify();

-- =====================================================================
--  Wydarzenia – wyzwalacze ochronne
-- =====================================================================
create or replace function public.events_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
  end if;
  return new;
end $$;
drop trigger if exists events_guard on public.events;
create trigger events_guard before insert on public.events
  for each row execute function public.events_guard();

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
    if not public.is_event_staff(old.event_id) then raise exception 'Brak uprawnień'; end if;
    return old;
  end if;

  if not exists (select 1 from public.profiles where id = new.user_id and role in ('member', 'board', 'chair', 'admin')) then
    raise exception 'Do wydarzenia można dodać tylko aktywnych członków komisji';
  end if;

  if tg_op = 'INSERT' then
    new.created_at := now();
    if new.user_id = auth.uid() and not public.is_event_staff(new.event_id) then
      -- zgłoszenie się do wydarzenia
      if not coalesce(v_open, false) then raise exception 'Rekrutacja do tego wydarzenia jest zamknięta'; end if;
      if new.role = 'coordinator' then new.role := 'staff'; end if;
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
    if not public.is_event_staff(new.event_id) then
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
  if new.user_id = auth.uid() and not public.is_event_staff(new.event_id) then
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
  if not public.is_event_staff(new.event_id) then raise exception 'Brak uprawnień'; end if;
  if new.status is distinct from old.status or new.role is distinct from old.role then
    new.decided_by := auth.uid();
    new.decided_at := now();
  end if;
  return new;
end $$;
drop trigger if exists event_members_guard on public.event_members;
create trigger event_members_guard before insert or update or delete on public.event_members
  for each row execute function public.event_members_guard();

create or replace function public.event_members_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_name text;
  v_label text;
begin
  select name into v_name from public.events where id = new.event_id;
  v_label := case new.role when 'coordinator' then 'koordynatora głównego' when 'staff' then 'sztabu' else 'kadry' end;
  if new.status = 'accepted' and (tg_op = 'INSERT' or old.status is distinct from 'accepted' or old.role is distinct from new.role) then
    perform public.notify_user(new.user_id, 'Dołączono Cię do ' || v_label || ': ' || v_name,
      'Wydarzenie „' || v_name || '” pojawiło się w sekcji „Twoje wydarzenia”.', '#/wydarzenia/' || new.event_id);
  elsif new.status = 'applied' and tg_op = 'INSERT' then
    perform public.notify_user(m.user_id, 'Nowe zgłoszenie do wydarzenia: ' || v_name,
      'Ktoś zgłosił się do ' || v_label || '. Rozpatrz zgłoszenie w zakładce „Zespół”.', '#/wydarzenia/' || new.event_id)
    from public.event_members m
    where m.event_id = new.event_id and m.status = 'accepted' and m.role in ('coordinator', 'staff');
  end if;
  return new;
end $$;
drop trigger if exists event_members_notify on public.event_members;
create trigger event_members_notify after insert or update on public.event_members
  for each row execute function public.event_members_notify();

-- Ogłoszenia wydarzenia: status i powiadomienia decyduje baza
create or replace function public.event_announcements_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.author_id := auth.uid();
    new.created_at := now();
    if public.is_event_staff(new.event_id) then
      new.status := 'published';
      new.reviewed_by := auth.uid();
      new.reviewed_at := now();
    else
      new.status := 'pending';
      new.pinned := false;
      new.notify := false;
      new.reviewed_by := null;
      new.reviewed_at := null;
    end if;
    return new;
  end if;
  new.event_id := old.event_id;
  new.author_id := old.author_id;
  new.created_at := old.created_at;
  if auth.uid() is not null and not public.is_event_staff(old.event_id) then
    new.status := old.status;
    new.pinned := old.pinned;
    new.notify := old.notify;
    new.reviewed_by := old.reviewed_by;
    new.reviewed_at := old.reviewed_at;
  elsif new.status is distinct from old.status then
    new.reviewed_by := auth.uid();
    new.reviewed_at := now();
  end if;
  return new;
end $$;
drop trigger if exists event_announcements_guard on public.event_announcements;
create trigger event_announcements_guard before insert or update on public.event_announcements
  for each row execute function public.event_announcements_guard();

create or replace function public.event_announcements_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_name text;
begin
  if new.status = 'published' and new.notify
     and (tg_op = 'INSERT' or old.status is distinct from 'published' or old.notify is distinct from true) then
    select name into v_name from public.events where id = new.event_id;
    perform public.notify_user(m.user_id, v_name || ': ' || new.title, left(new.body, 1500), '#/wydarzenia/' || new.event_id)
    from public.event_members m
    where m.event_id = new.event_id and m.status = 'accepted' and m.user_id is distinct from new.author_id;
  end if;
  return new;
end $$;
drop trigger if exists event_announcements_notify on public.event_announcements;
create trigger event_announcements_notify after insert or update on public.event_announcements
  for each row execute function public.event_announcements_notify();

-- =====================================================================
--  Ankiety – funkcje widoczności
-- =====================================================================
create or replace function public.can_see_poll(p_poll uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.availability_polls p
    left join public.announcements a on a.id = p.announcement_id
    left join public.event_announcements e on e.id = p.event_announcement_id
    where p.id = p_poll and (
      (a.id is not null and ((a.status = 'published' and public.is_active_member()) or a.author_id = auth.uid() or public.is_board()))
      or
      (e.id is not null and public.is_event_member(e.event_id)
        and (e.status = 'published' or e.author_id = auth.uid() or public.is_event_staff(e.event_id)))
    )
  )
$$;

-- widoczność ankiety na podstawie ogłoszenia-rodzica (bez odpytywania samej tabeli ankiet)
create or replace function public.can_see_poll_parent(p_ann uuid, p_event_ann uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select
    (p_ann is not null and exists (select 1 from public.announcements a where a.id = p_ann
       and ((a.status = 'published' and public.is_active_member()) or a.author_id = auth.uid() or public.is_board())))
    or
    (p_event_ann is not null and exists (select 1 from public.event_announcements e where e.id = p_event_ann
       and public.is_event_member(e.event_id)
       and (e.status = 'published' or e.author_id = auth.uid() or public.is_event_staff(e.event_id))))
$$;

-- tworzyć/edytować ankietę może autor ogłoszenia oraz zarząd (komisja) / sztab (wydarzenie)
create or replace function public.can_manage_poll_parent(p_ann uuid, p_event_ann uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select
    (p_ann is not null and exists (select 1 from public.announcements a where a.id = p_ann and (a.author_id = auth.uid() or public.is_board())))
    or
    (p_event_ann is not null and exists (select 1 from public.event_announcements e
       where e.id = p_event_ann and (e.author_id = auth.uid() or public.is_event_staff(e.event_id))))
$$;

create or replace function public.availability_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  new.user_id := coalesce(auth.uid(), new.user_id);
  return new;
end $$;
drop trigger if exists availability_touch on public.availability_responses;
create trigger availability_touch before insert or update on public.availability_responses
  for each row execute function public.availability_touch();

-- aktywność (ostatnie wejście) – do statystyk w panelu
create or replace function public.touch_seen() returns void
language sql security definer set search_path = public as $$
  update public.profiles set last_seen_at = now() where id = auth.uid()
    and (last_seen_at is null or last_seen_at < now() - interval '1 hour')
$$;

-- =====================================================================
--  RLS – część 2
-- =====================================================================
alter table public.events                 enable row level security;
alter table public.event_members          enable row level security;
alter table public.event_announcements    enable row level security;
alter table public.availability_polls     enable row level security;
alter table public.availability_responses enable row level security;
alter table public.notifications          enable row level security;
alter table public.feedback               enable row level security;

-- spotkania: spotkania wydarzenia widzi tylko jego zespół (i przewodniczący/admin)
drop policy if exists meet_read on public.meetings;
drop policy if exists meet_insert on public.meetings;
drop policy if exists meet_delete on public.meetings;
create policy meet_read on public.meetings for select to authenticated
  using (public.is_active_member() and (event_id is null or public.is_event_member(event_id)));
create policy meet_insert on public.meetings for insert to authenticated
  with check (case when event_id is null then public.has_perm('manage_meetings') else public.is_event_staff(event_id) end);
create policy meet_delete on public.meetings for delete to authenticated
  using (case when event_id is null then public.has_perm('manage_meetings') else public.is_event_admin(event_id) end);

create policy events_read   on public.events for select to authenticated using (public.is_active_member());
create policy events_insert on public.events for insert to authenticated with check (public.is_chair());
create policy events_update on public.events for update to authenticated
  using (public.is_event_admin(id)) with check (public.is_event_admin(id));
create policy events_delete on public.events for delete to authenticated using (public.is_chair());

create policy evm_read on public.event_members for select to authenticated using (
  user_id = auth.uid() or public.is_event_staff(event_id) or (status = 'accepted' and public.is_active_member())
);
create policy evm_insert on public.event_members for insert to authenticated with check (public.is_active_member());
create policy evm_update on public.event_members for update to authenticated
  using (user_id = auth.uid() or public.is_event_staff(event_id))
  with check (user_id = auth.uid() or public.is_event_staff(event_id));
create policy evm_delete on public.event_members for delete to authenticated
  using (user_id = auth.uid() or public.is_event_staff(event_id));

create policy evann_read on public.event_announcements for select to authenticated using (
  public.is_event_member(event_id) and (status = 'published' or author_id = auth.uid() or public.is_event_staff(event_id))
);
create policy evann_insert on public.event_announcements for insert to authenticated with check (public.is_event_member(event_id));
create policy evann_update on public.event_announcements for update to authenticated
  using (public.is_event_staff(event_id) or (author_id = auth.uid() and status = 'pending'))
  with check (public.is_event_staff(event_id) or author_id = auth.uid());
create policy evann_delete on public.event_announcements for delete to authenticated
  using (public.is_event_staff(event_id) or author_id = auth.uid());

create policy poll_read   on public.availability_polls for select to authenticated
  using (public.can_see_poll_parent(announcement_id, event_announcement_id));
create policy poll_insert on public.availability_polls for insert to authenticated
  with check (public.can_manage_poll_parent(announcement_id, event_announcement_id));
create policy poll_update on public.availability_polls for update to authenticated
  using (public.can_manage_poll_parent(announcement_id, event_announcement_id))
  with check (public.can_manage_poll_parent(announcement_id, event_announcement_id));
create policy poll_delete on public.availability_polls for delete to authenticated
  using (public.can_manage_poll_parent(announcement_id, event_announcement_id));

create policy avr_read  on public.availability_responses for select to authenticated using (public.can_see_poll(poll_id));
create policy avr_write on public.availability_responses for insert to authenticated
  with check (user_id = auth.uid() and public.can_see_poll(poll_id));
create policy avr_update on public.availability_responses for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.can_see_poll(poll_id));
create policy avr_delete on public.availability_responses for delete to authenticated using (user_id = auth.uid());

create policy notif_read on public.notifications for select to authenticated using (user_id = auth.uid());

create policy feedback_insert on public.feedback for insert to authenticated with check (user_id = auth.uid());
create policy feedback_read   on public.feedback for select to authenticated using (public.is_chair() or user_id = auth.uid());
create policy feedback_update on public.feedback for update to authenticated using (public.is_chair()) with check (public.is_chair());

revoke execute on function public.touch_seen() from public, anon;
grant execute on function public.touch_seen() to authenticated;
revoke execute on function public.notify_user(uuid, text, text, text) from public, anon, authenticated;


-- #####################################################################
--  CZĘŚĆ 3: KULTURKOWE SPRAWY (zawiadomienia do zarządu)
-- #####################################################################
--  • członkowie tylko wysyłają zawiadomienia (jawnie albo anonimowo),
--  • zarząd (zarząd, przewodniczący, administrator) widzi listę i prowadzi sprawy,
--  • przy zgłoszeniu ANONIMOWYM baza NIE zapisuje, kto zgłosił – zgłaszający dostaje
--    prywatny kod śledzenia (trzymany tylko na jego urządzeniu), po którym widzi status i odpowiedź.

create table if not exists public.cases (
  id              uuid primary key default gen_random_uuid(),
  category        text not null check (category in ('general', 'hr', 'integration', 'zrp', 'events', 'conflicts', 'other')),
  category_other  text not null default '' check (char_length(category_other) <= 120),
  description     text not null check (char_length(description) between 10 and 5000),
  anonymous       boolean not null default false,
  reporter_id     uuid references public.profiles (id) on delete set null,
  tracking_token  text not null default encode(extensions.gen_random_bytes(18), 'hex'),
  status          text not null default 'new' check (status in ('new', 'in_progress', 'resolved', 'rejected')),
  priority        text not null default 'normal' check (priority in ('low', 'normal', 'high')),
  assigned_to     uuid references public.profiles (id) on delete set null,
  board_note      text not null default '' check (char_length(board_note) <= 5000),
  response        text not null default '' check (char_length(response) <= 3000),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  resolved_at     timestamptz,
  check (category <> 'other' or char_length(trim(category_other)) >= 3),
  check (not anonymous or reporter_id is null)
);
create index if not exists cases_status_idx on public.cases (status, created_at desc);
create unique index if not exists cases_token_idx on public.cases (tracking_token);

-- Wysłanie zawiadomienia – jedyna droga dodania sprawy (klient nie podstawi cudzego zgłaszającego)
create or replace function public.submit_case(p_category text, p_category_other text, p_description text, p_anonymous boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_case public.cases;
  v_label text;
begin
  if not public.is_active_member() then
    raise exception 'Zawiadomienia mogą wysyłać tylko aktywni członkowie';
  end if;
  insert into public.cases (category, category_other, description, anonymous, reporter_id)
  values (p_category,
          case when p_category = 'other' then trim(coalesce(p_category_other, '')) else '' end,
          trim(coalesce(p_description, '')),
          coalesce(p_anonymous, false),
          case when coalesce(p_anonymous, false) then null else auth.uid() end)
  returning * into v_case;

  v_label := case p_category when 'general' then 'Ogólne' when 'hr' then 'HR' when 'integration' then 'Integracje'
    when 'zrp' then 'ZRP' when 'events' then 'Wydarzenia' when 'conflicts' then 'Konflikty' else 'Inne' end;
  -- powiadomienie zarządu bez treści (szczegóły tylko w aplikacji)
  perform public.notify_user(p.id, 'Nowa kulturkowa sprawa: ' || v_label,
    'W skrzynce „Kulturkowe sprawy” czeka nowe zawiadomienie' || case when v_case.anonymous then ' (anonimowe).' else '.' end,
    '#/sprawy')
  from public.profiles p where p.role in ('board', 'chair', 'admin');

  return jsonb_build_object('id', v_case.id, 'tracking_token', v_case.tracking_token, 'anonymous', v_case.anonymous);
end $$;

-- Status sprawy po kodach śledzenia (dla zgłaszającego, również anonimowego)
create or replace function public.case_status(p_tokens text[])
returns table (id uuid, category text, category_other text, anonymous boolean, status text, response text,
               created_at timestamptz, updated_at timestamptz)
language sql stable security definer set search_path = public as $$
  select c.id, c.category, c.category_other, c.anonymous, c.status, c.response, c.created_at, c.updated_at
  from public.cases c
  where c.tracking_token = any (p_tokens) and public.is_active_member()
$$;

-- Notatki wewnętrzne zarządu (kolumna niedostępna wprost dla zwykłych zapytań)
create or replace function public.case_board_notes() returns table (id uuid, board_note text)
language sql stable security definer set search_path = public as $$
  select c.id, c.board_note from public.cases c where public.is_board()
$$;

-- Treść zgłoszenia jest niezmienna; zarząd zmienia tylko pola obsługi sprawy
create or replace function public.cases_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.id := old.id;
  new.category := old.category;
  new.category_other := old.category_other;
  new.description := old.description;
  new.anonymous := old.anonymous;
  new.reporter_id := old.reporter_id;
  new.tracking_token := old.tracking_token;
  new.created_at := old.created_at;
  new.updated_at := now();
  if new.status in ('resolved', 'rejected') and old.status not in ('resolved', 'rejected') then
    new.resolved_at := now();
  elsif new.status not in ('resolved', 'rejected') then
    new.resolved_at := null;
  end if;
  -- powiadomienie jawnego zgłaszającego o zmianie statusu lub odpowiedzi
  if old.reporter_id is not null and (new.status is distinct from old.status or new.response is distinct from old.response) then
    perform public.notify_user(old.reporter_id, 'Twoja kulturkowa sprawa: ' ||
      case new.status when 'new' then 'przyjęta' when 'in_progress' then 'w trakcie' when 'resolved' then 'rozwiązana' else 'zamknięta' end,
      coalesce(nullif(new.response, ''), 'Status Twojego zawiadomienia został zaktualizowany.'), '#/sprawy');
  end if;
  return new;
end $$;
drop trigger if exists cases_guard on public.cases;
create trigger cases_guard before update on public.cases
  for each row execute function public.cases_guard();

alter table public.cases enable row level security;
create policy cases_read   on public.cases for select to authenticated using (public.is_board() or reporter_id = auth.uid());
create policy cases_update on public.cases for update to authenticated using (public.is_board()) with check (public.is_board());
create policy cases_delete on public.cases for delete to authenticated using (public.is_chair());

-- Kolumny: kod śledzenia i notatka zarządu nie są dostępne w zwykłych zapytaniach
revoke all on public.cases from anon, authenticated;
grant select (id, category, category_other, description, anonymous, reporter_id, status, priority, assigned_to,
              response, created_at, updated_at, resolved_at) on public.cases to authenticated;
grant update (status, priority, assigned_to, board_note, response) on public.cases to authenticated;
grant delete on public.cases to authenticated;

revoke execute on function public.submit_case(text, text, text, boolean) from public, anon;
grant execute on function public.submit_case(text, text, text, boolean) to authenticated;
revoke execute on function public.case_status(text[]) from public, anon;
grant execute on function public.case_status(text[]) to authenticated;
revoke execute on function public.case_board_notes() from public, anon;
grant execute on function public.case_board_notes() to authenticated;


-- #####################################################################
--  CZĘŚĆ 4: PRYWATNOŚĆ PROFILI, SPOŁECZNOŚĆ, ROLE W WYDARZENIACH
-- #####################################################################

-- =====================================================================
--  4a. Dane poufne – widzi tylko zarząd (zarząd, przewodniczący, admin) i właściciel
-- =====================================================================
alter table public.profiles add column if not exists headline text not null default '' check (char_length(headline) <= 120);
alter table public.profiles add column if not exists cover_color text not null default '#7DC9EE';
alter table public.profiles add column if not exists interests text[] not null default '{}' check (cardinality(interests) <= 20);
alter table public.profiles add column if not exists website text not null default '' check (char_length(website) <= 200);
alter table public.profiles add column if not exists privacy jsonb not null
  default '{"study": true, "bio": true, "interests": true, "socials": true}'::jsonb;

create table if not exists public.profile_private (
  user_id            uuid primary key references public.profiles (id) on delete cascade,
  phone              text not null default '' check (char_length(phone) <= 30),
  student_id         text not null default '' check (char_length(student_id) <= 20),
  birth_date         date,
  emergency_contact  text not null default '' check (char_length(emergency_contact) <= 200),
  info               text not null default '' check (char_length(info) <= 1000),
  updated_at         timestamptz not null default now()
);
-- przeniesienie numerów telefonu ze starego, publicznego pola
insert into public.profile_private (user_id, phone)
select id, phone from public.profiles where coalesce(phone, '') <> ''
on conflict (user_id) do nothing;
update public.profiles set phone = '' where coalesce(phone, '') <> '';

create or replace function public.profile_private_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  if tg_op = 'INSERT' then new.user_id := coalesce(auth.uid(), new.user_id); end if;
  if tg_op = 'UPDATE' then new.user_id := old.user_id; end if;
  return new;
end $$;
drop trigger if exists profile_private_touch on public.profile_private;
create trigger profile_private_touch before insert or update on public.profile_private
  for each row execute function public.profile_private_touch();

alter table public.profile_private enable row level security;
create policy pp_read   on public.profile_private for select to authenticated using (user_id = auth.uid() or public.is_board());
create policy pp_insert on public.profile_private for insert to authenticated with check (user_id = auth.uid());
create policy pp_update on public.profile_private for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Dane poufne + e-mail (dla zarządu: wszystkich; dla członka: tylko własne)
create or replace function public.private_profiles(p_user uuid default null)
returns table (user_id uuid, email text, phone text, student_id text, birth_date date, emergency_contact text, info text, updated_at timestamptz)
language sql stable security definer set search_path = public as $$
  select p.id, p.email, coalesce(pp.phone, ''), coalesce(pp.student_id, ''), pp.birth_date,
         coalesce(pp.emergency_contact, ''), coalesce(pp.info, ''), pp.updated_at
  from public.profiles p
  left join public.profile_private pp on pp.user_id = p.id
  where (p.id = auth.uid() or public.is_board()) and (p_user is null or p.id = p_user)
$$;

-- Widoczność profilu: pola ukryte przez właściciela są puste dla innych członków (zarząd widzi wszystko)
drop view if exists public.member_profiles;
create view public.member_profiles as
select
  p.id, p.full_name, p.role, p.avatar_url, p.headline, p.cover_color, p.approved_at, p.created_at,
  (p.id = auth.uid() or public.is_board()) as full_access,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.faculty else '' end as faculty,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.study_field else '' end as study_field,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.study_year else '' end as study_year,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'bio')::boolean, true) then p.bio else '' end as bio,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'interests')::boolean, true) then p.interests else '{}'::text[] end as interests,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.instagram else '' end as instagram,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.facebook else '' end as facebook,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.website else '' end as website,
  case when p.id = auth.uid() or public.is_board() then p.privacy end as privacy,
  case when p.id = auth.uid() or public.is_board() then p.last_seen_at end as last_seen_at,
  case when p.id = auth.uid() or public.is_board() then p.consent_at end as consent_at,
  case when p.id = auth.uid() then p.notify_email end as notify_email
from public.profiles p
where p.id = auth.uid()
   or public.is_board()
   or (public.is_active_member() and p.role in ('member', 'board', 'chair', 'admin', 'alumni'));

revoke all on public.member_profiles from anon;
grant select on public.member_profiles to authenticated;

-- Tabela profili: zwykłe zapytania widzą tylko pola zawsze publiczne (reszta przez widok / funkcję)
revoke select on public.profiles from anon, authenticated;
grant select (id, full_name, role, avatar_url, headline, cover_color, approved_at, created_at, updated_at)
  on public.profiles to authenticated;

revoke execute on function public.private_profiles(uuid) from public, anon;
grant execute on function public.private_profiles(uuid) to authenticated;

-- =====================================================================
--  4b. Społeczność: posty, polubienia, komentarze, story (24 h)
-- =====================================================================
create table if not exists public.posts (
  id          uuid primary key default gen_random_uuid(),
  author_id   uuid not null references public.profiles (id) on delete cascade,
  body        text not null default '' check (char_length(body) <= 3000),
  image_url   text not null default '',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (body <> '' or image_url <> '')
);
create index if not exists posts_created_idx on public.posts (created_at desc);
create index if not exists posts_author_idx on public.posts (author_id, created_at desc);

create table if not exists public.post_likes (
  post_id     uuid not null references public.posts (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.post_comments (
  id          uuid primary key default gen_random_uuid(),
  post_id     uuid not null references public.posts (id) on delete cascade,
  author_id   uuid not null references public.profiles (id) on delete cascade,
  body        text not null check (char_length(body) between 1 and 1000),
  created_at  timestamptz not null default now()
);
create index if not exists post_comments_idx on public.post_comments (post_id, created_at);

create table if not exists public.stories (
  id          uuid primary key default gen_random_uuid(),
  author_id   uuid not null references public.profiles (id) on delete cascade,
  image_url   text not null default '',
  body        text not null default '' check (char_length(body) <= 300),
  bg_color    text not null default '#45B0E5',
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null default now() + interval '24 hours',
  check (image_url <> '' or body <> '')
);
create index if not exists stories_exp_idx on public.stories (expires_at);

create table if not exists public.story_views (
  story_id   uuid not null references public.stories (id) on delete cascade,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  viewed_at  timestamptz not null default now(),
  primary key (story_id, user_id)
);

-- autor/użytkownik zawsze = zalogowana osoba, story wygasa po 24 h
create or replace function public.community_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return new; end if;
  if tg_table_name in ('posts', 'post_comments', 'stories') then
    if tg_op = 'INSERT' then
      new.author_id := auth.uid();
      new.created_at := now();
    else
      new.author_id := old.author_id;
      new.created_at := old.created_at;
    end if;
  end if;
  if tg_table_name = 'posts' then new.updated_at := now(); end if;
  if tg_table_name = 'stories' then new.expires_at := new.created_at + interval '24 hours'; end if;
  if tg_table_name in ('post_likes', 'story_views') then new.user_id := auth.uid(); end if;
  return new;
end $$;
drop trigger if exists community_touch on public.posts;
create trigger community_touch before insert or update on public.posts for each row execute function public.community_touch();
drop trigger if exists community_touch on public.post_comments;
create trigger community_touch before insert or update on public.post_comments for each row execute function public.community_touch();
drop trigger if exists community_touch on public.stories;
create trigger community_touch before insert or update on public.stories for each row execute function public.community_touch();
drop trigger if exists community_touch on public.post_likes;
create trigger community_touch before insert on public.post_likes for each row execute function public.community_touch();
drop trigger if exists community_touch on public.story_views;
create trigger community_touch before insert on public.story_views for each row execute function public.community_touch();

alter table public.posts         enable row level security;
alter table public.post_likes    enable row level security;
alter table public.post_comments enable row level security;
alter table public.stories       enable row level security;
alter table public.story_views   enable row level security;

create policy posts_read   on public.posts for select to authenticated using (public.is_active_member());
create policy posts_insert on public.posts for insert to authenticated with check (public.is_active_member() and author_id = auth.uid());
create policy posts_update on public.posts for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());
create policy posts_delete on public.posts for delete to authenticated using (author_id = auth.uid() or public.is_board());

create policy likes_read   on public.post_likes for select to authenticated using (public.is_active_member());
create policy likes_insert on public.post_likes for insert to authenticated with check (public.is_active_member() and user_id = auth.uid());
create policy likes_delete on public.post_likes for delete to authenticated using (user_id = auth.uid());

create policy comments_read   on public.post_comments for select to authenticated using (public.is_active_member());
create policy comments_insert on public.post_comments for insert to authenticated with check (public.is_active_member() and author_id = auth.uid());
create policy comments_delete on public.post_comments for delete to authenticated using (
  author_id = auth.uid() or public.is_board()
  or exists (select 1 from public.posts p where p.id = post_id and p.author_id = auth.uid())
);

create policy stories_read   on public.stories for select to authenticated
  using (public.is_active_member() and (expires_at > now() or author_id = auth.uid()));
create policy stories_insert on public.stories for insert to authenticated with check (public.is_active_member() and author_id = auth.uid());
create policy stories_delete on public.stories for delete to authenticated using (author_id = auth.uid() or public.is_board());

create policy sviews_read on public.story_views for select to authenticated using (
  user_id = auth.uid() or exists (select 1 from public.stories s where s.id = story_id and s.author_id = auth.uid())
);
create policy sviews_insert on public.story_views for insert to authenticated with check (public.is_active_member() and user_id = auth.uid());

-- zdjęcia do postów i story (publiczny bucket, każdy wgrywa tylko do swojego folderu)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('community', 'community', true, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = true, file_size_limit = 5242880,
  allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];
drop policy if exists "community insert own" on storage.objects;
drop policy if exists "community delete own" on storage.objects;
create policy "community insert own" on storage.objects for insert to authenticated
  with check (bucket_id = 'community' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "community delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'community' and (storage.foldername(name))[1] = auth.uid()::text);

-- =====================================================================
--  4c. Własne role w wydarzeniach (tworzy koordynator główny / przewodniczący)
-- =====================================================================
create table if not exists public.event_roles (
  id                   uuid primary key default gen_random_uuid(),
  event_id             uuid not null references public.events (id) on delete cascade,
  name                 text not null check (char_length(name) between 1 and 60),
  color                text not null default '#45B0E5',
  description          text not null default '',
  can_post             boolean not null default false,   -- publikuje w Ważne wydarzenia bez akceptacji i akceptuje wpisy
  can_manage_team      boolean not null default false,   -- przyjmuje / dodaje / usuwa kadrę
  can_manage_meetings  boolean not null default false,   -- tworzy i edytuje spotkania wydarzenia
  can_scan             boolean not null default false,   -- sprawdza obecność na spotkaniach wydarzenia
  created_at           timestamptz not null default now()
);

create table if not exists public.event_role_assignments (
  id          uuid primary key default gen_random_uuid(),
  event_id    uuid not null references public.events (id) on delete cascade,
  role_id     uuid not null references public.event_roles (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  expires_at  timestamptz,
  granted_by  uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  unique (role_id, user_id)
);

-- p: 'post' | 'team' | 'meetings' | 'scan'
create or replace function public.has_event_perm(p_event uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_active_member() and exists (
    select 1 from public.event_role_assignments a
    join public.event_roles r on r.id = a.role_id
    join public.event_members m on m.event_id = a.event_id and m.user_id = a.user_id and m.status = 'accepted'
    where a.event_id = p_event and a.user_id = auth.uid()
      and (a.expires_at is null or a.expires_at > now())
      and case p when 'post' then r.can_post when 'team' then r.can_manage_team
                 when 'meetings' then r.can_manage_meetings when 'scan' then r.can_scan else false end
  )
$$;

-- sztab (i wyżej) albo rola wydarzenia z danym uprawnieniem
create or replace function public.can_event(p_event uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_event_staff(p_event) or public.has_event_perm(p_event, p)
$$;

create or replace function public.event_role_assign_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.event_roles r where r.id = new.role_id and r.event_id = new.event_id) then
    raise exception 'Rola nie należy do tego wydarzenia';
  end if;
  if not exists (select 1 from public.event_members m where m.event_id = new.event_id and m.user_id = new.user_id and m.status = 'accepted') then
    raise exception 'Rolę można nadać tylko osobie z zespołu wydarzenia';
  end if;
  new.granted_by := coalesce(auth.uid(), new.granted_by);
  return new;
end $$;
drop trigger if exists event_role_assign_guard on public.event_role_assignments;
create trigger event_role_assign_guard before insert or update on public.event_role_assignments
  for each row execute function public.event_role_assign_guard();

alter table public.event_roles            enable row level security;
alter table public.event_role_assignments enable row level security;
create policy evroles_read  on public.event_roles for select to authenticated using (public.is_event_member(event_id));
create policy evroles_write on public.event_roles for all to authenticated
  using (public.is_event_admin(event_id)) with check (public.is_event_admin(event_id));
create policy evra_read  on public.event_role_assignments for select to authenticated using (public.is_event_member(event_id));
create policy evra_write on public.event_role_assignments for all to authenticated
  using (public.is_event_admin(event_id)) with check (public.is_event_admin(event_id));

-- Spotkania wydarzenia: także role wydarzenia z uprawnieniem do spotkań / obecności
create or replace function public.has_meeting_perm(p_meeting uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when (select event_id from public.meetings where id = p_meeting) is not null then
      public.can_event((select event_id from public.meetings where id = p_meeting), case p when 'edit' then 'meetings' else 'scan' end)
      or (
        public.is_active_member() and exists (
          select 1 from public.meeting_role_access mra
          join public.custom_role_assignments a on a.role_id = mra.role_id
          where mra.meeting_id = p_meeting and a.user_id = auth.uid()
            and (a.expires_at is null or a.expires_at > now())
            and case p when 'edit' then mra.can_edit when 'scan' then mra.can_scan else false end
        )
      )
    else
      public.has_perm(case p when 'edit' then 'manage_meetings' else 'scan' end)
      or (
        public.is_active_member() and exists (
          select 1 from public.meeting_role_access mra
          join public.custom_role_assignments a on a.role_id = mra.role_id
          where mra.meeting_id = p_meeting and a.user_id = auth.uid()
            and (a.expires_at is null or a.expires_at > now())
            and case p when 'edit' then mra.can_edit when 'scan' then mra.can_scan else false end
        )
      )
      or (
        p = 'edit' and public.has_perm('edit_own')
        and exists (select 1 from public.meetings m where m.id = p_meeting and m.created_by = auth.uid())
      )
  end
$$;

drop policy if exists meet_insert on public.meetings;
create policy meet_insert on public.meetings for insert to authenticated
  with check (case when event_id is null then public.has_perm('manage_meetings') else public.can_event(event_id, 'meetings') end);

-- zespół: osoby z rolą "team" widzą zgłoszenia i decydują o kadrze
drop policy if exists evm_read on public.event_members;
drop policy if exists evm_update on public.event_members;
drop policy if exists evm_delete on public.event_members;
create policy evm_read on public.event_members for select to authenticated using (
  user_id = auth.uid() or public.can_event(event_id, 'team') or (status = 'accepted' and public.is_active_member())
);
create policy evm_update on public.event_members for update to authenticated
  using (user_id = auth.uid() or public.can_event(event_id, 'team'))
  with check (user_id = auth.uid() or public.can_event(event_id, 'team'));
create policy evm_delete on public.event_members for delete to authenticated
  using (user_id = auth.uid() or public.can_event(event_id, 'team'));

-- ogłoszenia wydarzenia: osoby z rolą "post" publikują bez akceptacji i akceptują wpisy
drop policy if exists evann_read on public.event_announcements;
drop policy if exists evann_update on public.event_announcements;
drop policy if exists evann_delete on public.event_announcements;
create policy evann_read on public.event_announcements for select to authenticated using (
  public.is_event_member(event_id) and (status = 'published' or author_id = auth.uid() or public.can_event(event_id, 'post'))
);
create policy evann_update on public.event_announcements for update to authenticated
  using (public.can_event(event_id, 'post') or (author_id = auth.uid() and status = 'pending'))
  with check (public.can_event(event_id, 'post') or author_id = auth.uid());
create policy evann_delete on public.event_announcements for delete to authenticated
  using (public.can_event(event_id, 'post') or author_id = auth.uid());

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
      if not coalesce(v_open, false) then raise exception 'Rekrutacja do tego wydarzenia jest zamknięta'; end if;
      if new.role = 'coordinator' then new.role := 'staff'; end if;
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

create or replace function public.event_announcements_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.author_id := auth.uid();
    new.created_at := now();
    if public.can_event(new.event_id, 'post') then
      new.status := 'published';
      new.reviewed_by := auth.uid();
      new.reviewed_at := now();
    else
      new.status := 'pending';
      new.pinned := false;
      new.notify := false;
      new.reviewed_by := null;
      new.reviewed_at := null;
    end if;
    return new;
  end if;
  new.event_id := old.event_id;
  new.author_id := old.author_id;
  new.created_at := old.created_at;
  if auth.uid() is not null and not public.can_event(old.event_id, 'post') then
    new.status := old.status;
    new.pinned := old.pinned;
    new.notify := old.notify;
    new.reviewed_by := old.reviewed_by;
    new.reviewed_at := old.reviewed_at;
  elsif new.status is distinct from old.status then
    new.reviewed_by := auth.uid();
    new.reviewed_at := now();
  end if;
  return new;
end $$;


-- #####################################################################
--  CZĘŚĆ 5: LINKI DO MEDIÓW SPOŁECZNOŚCIOWYCH W PROFILU
-- #####################################################################
alter table public.profiles add column if not exists socials jsonb not null default '{}'::jsonb;
-- przeniesienie dotychczasowych pól (Instagram, Facebook, strona)
update public.profiles
   set socials = jsonb_strip_nulls(jsonb_build_object(
         'instagram', nullif(instagram, ''), 'facebook', nullif(facebook, ''), 'website', nullif(website, '')))
 where socials = '{}'::jsonb and (coalesce(instagram, '') <> '' or coalesce(facebook, '') <> '' or coalesce(website, '') <> '');

drop view if exists public.member_profiles;
create view public.member_profiles as
select
  p.id, p.full_name, p.role, p.avatar_url, p.headline, p.cover_color, p.approved_at, p.created_at,
  (p.id = auth.uid() or public.is_board()) as full_access,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.faculty else '' end as faculty,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.study_field else '' end as study_field,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'study')::boolean, true) then p.study_year else '' end as study_year,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'bio')::boolean, true) then p.bio else '' end as bio,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'interests')::boolean, true) then p.interests else '{}'::text[] end as interests,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.instagram else '' end as instagram,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.facebook else '' end as facebook,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.website else '' end as website,
  case when p.id = auth.uid() or public.is_board() then p.privacy end as privacy,
  case when p.id = auth.uid() or public.is_board() then p.last_seen_at end as last_seen_at,
  case when p.id = auth.uid() or public.is_board() then p.consent_at end as consent_at,
  case when p.id = auth.uid() then p.notify_email end as notify_email,
  case when p.id = auth.uid() or public.is_board() or coalesce((p.privacy ->> 'socials')::boolean, true) then p.socials else '{}'::jsonb end as socials
from public.profiles p
where p.id = auth.uid()
   or public.is_board()
   or (public.is_active_member() and p.role in ('member', 'board', 'chair', 'admin', 'alumni'));

revoke all on public.member_profiles from anon;
grant select on public.member_profiles to authenticated;


-- #####################################################################
--  CZĘŚĆ 6: KOD SALI – SAMODZIELNE ZAZNACZANIE OBECNOŚCI
-- #####################################################################
--  Osoba sprawdzająca obecność wyświetla na ekranie kod QR, który zmienia się co 15 s.
--  Członek skanuje go i potwierdza obecność. Zabezpieczenia przed zdjęciem/zrzutem ekranu:
--   • kod jest ważny ok. 30 s (bieżące + poprzednie okno 15 s),
--   • działa tylko, gdy sprawdzanie jest WŁĄCZONE na ekranie sali,
--   • tylko w czasie spotkania (od 2 h przed do 2 h po),
--   • „przelosowanie” zmienia sekret – wszystkie wcześniejsze kody przestają działać.

alter table public.attendance drop constraint if exists attendance_method_check;
alter table public.attendance add constraint attendance_method_check check (method in ('manual', 'qr', 'self'));

create table if not exists public.meeting_checkin (
  meeting_id  uuid primary key references public.meetings (id) on delete cascade,
  secret      text not null default encode(extensions.gen_random_bytes(20), 'hex'),
  open        boolean not null default false,
  opened_by   uuid references public.profiles (id) on delete set null,
  opened_at   timestamptz,
  rotated_at  timestamptz not null default now()
);
alter table public.meeting_checkin enable row level security;
-- sekret widzi tylko osoba z uprawnieniem do sprawdzania obecności na tym spotkaniu
create policy checkin_read on public.meeting_checkin for select to authenticated using (public.has_meeting_perm(meeting_id, 'scan'));

-- włączenie / wyłączenie kodu sali
create or replace function public.set_checkin_open(p_meeting uuid, p_open boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.has_meeting_perm(p_meeting, 'scan') then
    raise exception 'Brak uprawnień do sprawdzania obecności na tym spotkaniu';
  end if;
  insert into public.meeting_checkin (meeting_id, open, opened_by, opened_at)
  values (p_meeting, p_open, auth.uid(), case when p_open then now() end)
  on conflict (meeting_id) do update
    set open = excluded.open,
        opened_by = case when excluded.open then auth.uid() else meeting_checkin.opened_by end,
        opened_at = case when excluded.open then now() else meeting_checkin.opened_at end;
end $$;

-- przelosowanie kodu (nowy sekret)
create or replace function public.rotate_checkin(p_meeting uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.has_meeting_perm(p_meeting, 'scan') then
    raise exception 'Brak uprawnień do sprawdzania obecności na tym spotkaniu';
  end if;
  insert into public.meeting_checkin (meeting_id) values (p_meeting) on conflict (meeting_id) do nothing;
  update public.meeting_checkin set secret = encode(gen_random_bytes(20), 'hex'), rotated_at = now() where meeting_id = p_meeting;
end $$;

-- samodzielne potwierdzenie obecności kodem z ekranu sali
-- kod = pierwsze 10 znaków hex HMAC-SHA256(sekret, 'CI.<meeting_id>.<okno_15s>')
create or replace function public.self_check_in(p_meeting uuid, p_window bigint, p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_m public.meetings;
  v_c public.meeting_checkin;
  v_now_w bigint := floor(extract(epoch from now()) / 15);
  v_already boolean;
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and role in ('member', 'board', 'chair')) then
    return jsonb_build_object('ok', false, 'error', 'Obecność mogą potwierdzać tylko aktywni członkowie komisji');
  end if;
  select * into v_m from public.meetings where id = p_meeting;
  if v_m.id is null then
    return jsonb_build_object('ok', false, 'error', 'Nie ma takiego spotkania');
  end if;
  if v_m.event_id is not null and not exists (
    select 1 from public.event_members where event_id = v_m.event_id and user_id = auth.uid() and status = 'accepted') then
    return jsonb_build_object('ok', false, 'error', 'To spotkanie zespołu wydarzenia – nie należysz do tego zespołu');
  end if;
  if now() < v_m.starts_at - interval '2 hours' or now() > coalesce(v_m.ends_at, v_m.starts_at + interval '3 hours') + interval '2 hours' then
    return jsonb_build_object('ok', false, 'error', 'Potwierdzanie obecności działa tylko w czasie spotkania');
  end if;
  select * into v_c from public.meeting_checkin where meeting_id = p_meeting;
  if v_c.meeting_id is null or not v_c.open then
    return jsonb_build_object('ok', false, 'error', 'Sprawdzanie obecności kodem z sali jest teraz wyłączone');
  end if;
  if p_window > v_now_w or p_window < v_now_w - 1 then
    return jsonb_build_object('ok', false, 'error', 'Kod wygasł – zeskanuj ponownie kod wyświetlany na sali', 'expired', true);
  end if;
  if left(encode(hmac('CI.' || p_meeting::text || '.' || p_window::text, v_c.secret, 'sha256'), 'hex'), 10) <> coalesce(p_code, '') then
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowy kod (mógł zostać przelosowany) – zeskanuj ponownie');
  end if;

  select present into v_already from public.attendance where meeting_id = p_meeting and user_id = auth.uid();
  insert into public.attendance (meeting_id, user_id, present, method)
  values (p_meeting, auth.uid(), true, 'self')
  on conflict (meeting_id, user_id) do update set present = true, method = case when attendance.present then attendance.method else 'self' end;

  return jsonb_build_object('ok', true, 'already', coalesce(v_already, false), 'title', v_m.title, 'starts_at', v_m.starts_at);
end $$;

revoke execute on function public.set_checkin_open(uuid, boolean) from public, anon;
revoke execute on function public.rotate_checkin(uuid) from public, anon;
revoke execute on function public.self_check_in(uuid, bigint, text) from public, anon;
grant execute on function public.set_checkin_open(uuid, boolean) to authenticated;
grant execute on function public.rotate_checkin(uuid) to authenticated;
grant execute on function public.self_check_in(uuid, bigint, text) to authenticated;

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

-- =====================================================================
--  CZĘŚĆ 8 – e-maile i numery indeksów na liście członków (widzi tylko
--  zarząd), rejestracja po adresie e-mail z listy
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================

create table if not exists public.member_roster_private (
  roster_id   uuid primary key references public.member_roster (id) on delete cascade,
  email       text not null default '' check (char_length(email) <= 200),
  student_id  text not null default '' check (char_length(student_id) <= 20),
  updated_at  timestamptz not null default now()
);
create unique index if not exists member_roster_private_email_idx
  on public.member_roster_private (lower(email)) where email <> '';

alter table public.member_roster_private enable row level security;
drop policy if exists roster_private_board on public.member_roster_private;
create policy roster_private_board on public.member_roster_private for all to authenticated
  using (public.is_board()) with check (public.is_board());
grant select, insert, update, delete on public.member_roster_private to authenticated;

-- dane poufne: zarząd (i funkcje systemowe) może wstawić wiersz za kogoś – np. numer indeksu z listy
create or replace function public.profile_private_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  if tg_op = 'INSERT' and auth.uid() is not null and not public.is_board() then new.user_id := auth.uid(); end if;
  if tg_op = 'UPDATE' then new.user_id := old.user_id; end if;
  return new;
end $$;

-- przypisanie wpisu z listy do konta: obecności „bez logowania” + numer indeksu z listy
create or replace function public._roster_attach(p_roster uuid, p_profile uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_idx text;
begin
  update public.member_roster set profile_id = p_profile where id = p_roster;
  insert into public.attendance (meeting_id, user_id, present, method)
  select g.meeting_id, p_profile, true, 'self' from public.guest_attendance g where g.roster_id = p_roster
  on conflict (meeting_id, user_id) do update set present = true;
  delete from public.guest_attendance where roster_id = p_roster;

  select student_id into v_idx from public.member_roster_private where roster_id = p_roster;
  if coalesce(v_idx, '') <> '' then
    insert into public.profile_private (user_id, student_id) values (p_profile, v_idx)
    on conflict (user_id) do update
      set student_id = case when profile_private.student_id = '' then excluded.student_id else profile_private.student_id end;
  end if;
end $$;
revoke execute on function public._roster_attach(uuid, uuid) from public, anon, authenticated;

-- rejestracja: adres e-mail z listy członków → od razu członek, konto przypisane do listy
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_domain text;
  v_role   text := 'pending';
  v_name   text;
  v_roster uuid;
  v_rname  text;
begin
  select allowed_email_domain into v_domain from public.app_settings where id = 1;

  select r.id, r.full_name into v_roster, v_rname
    from public.member_roster r
    join public.member_roster_private rp on rp.roster_id = r.id
   where r.profile_id is null and rp.email <> '' and lower(rp.email) = lower(new.email)
   limit 1;

  -- osoby dopisane bez adresu e-mail: jak dotąd – jednoznaczne imię i nazwisko
  if v_roster is null then
    select min(r.id::text)::uuid, min(r.full_name) into v_roster, v_rname
      from public.member_roster r
      left join public.member_roster_private rp on rp.roster_id = r.id
     where r.profile_id is null and coalesce(rp.email, '') = ''
       and public.name_key(r.full_name) = public.name_key(new.raw_user_meta_data ->> 'full_name')
    having count(*) = 1;
  end if;

  -- ograniczenie domeny nie dotyczy osób z listy członków (ich adres zna zarząd)
  if v_roster is null and coalesce(v_domain, '') <> '' and lower(new.email) not like '%@' || lower(v_domain) then
    raise exception 'Rejestracja możliwa tylko z adresem @%', v_domain;
  end if;

  v_name := coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), v_rname, split_part(new.email, '@', 1));

  -- Pierwsza osoba w systemie zostaje administratorem (bootstrap).
  if not exists (select 1 from public.profiles where role in ('admin', 'chair')) then
    v_role := 'admin';
    v_roster := null;
  elsif v_roster is not null then
    v_role := 'member';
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

-- rejestracja krok 1: czy ten adres jest na liście członków?
-- zwraca tylko imię i nazwisko (żeby przywitać i podpisać konto) – bez innych danych
create or replace function public.roster_lookup(p_email text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_name text;
  v_has  boolean;
begin
  if coalesce(trim(p_email), '') = '' or position('@' in p_email) = 0 then
    return jsonb_build_object('found', false);
  end if;
  select r.full_name, r.profile_id is not null into v_name, v_has
    from public.member_roster r
    join public.member_roster_private rp on rp.roster_id = r.id
   where rp.email <> '' and lower(rp.email) = lower(trim(p_email))
   limit 1;
  if v_name is null then
    return jsonb_build_object('found', false,
      'has_account', exists (select 1 from public.profiles where lower(email) = lower(trim(p_email))));
  end if;
  return jsonb_build_object(
    'found', true,
    'full_name', v_name,
    'first_name', split_part(v_name, ' ', 1),
    'has_account', v_has or exists (select 1 from public.profiles where lower(email) = lower(trim(p_email))));
end $$;
revoke execute on function public.roster_lookup(text) from public;
grant execute on function public.roster_lookup(text) to anon, authenticated;

-- =====================================================================
--  CZĘŚĆ 9 – numer porządkowy (Lp.) na liście członków: kolejność wierszy
--  jak w głównym pliku obecności zarządu (eksport 0/2 do wklejenia)
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
alter table public.member_roster add column if not exists lp integer check (lp is null or lp between 1 and 9999);
create unique index if not exists member_roster_lp_idx on public.member_roster (lp) where lp is not null;

-- =====================================================================
--  CZĘŚĆ 10 – kod na sali zmienia się co 5 minut (wcześniej co 15 s)
--  Kod jest ważny w bieżącym i poprzednim oknie (5–10 min); bilet listy
--  „bez logowania” tak samo. Przez okres przejściowy działają też kody
--  ze starej wersji strony (okna 15 s, do 5 min wstecz).
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
create or replace function public._checkin_window_ok(p_window bigint, p_back integer) returns boolean
language sql stable as $$
  select (p_window between floor(extract(epoch from now()) / 300)::bigint - p_back and floor(extract(epoch from now()) / 300)::bigint)
      or (p_window between floor(extract(epoch from now()) / 15)::bigint - 20 and floor(extract(epoch from now()) / 15)::bigint)
$$;
revoke execute on function public._checkin_window_ok(bigint, integer) from public;
grant execute on function public._checkin_window_ok(bigint, integer) to anon, authenticated;

create or replace function public.self_check_in(p_meeting uuid, p_window bigint, p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_m public.meetings;
  v_c public.meeting_checkin;
  v_now_w bigint := floor(extract(epoch from now()) / 15);
  v_already boolean;
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and role in ('member', 'board', 'chair')) then
    return jsonb_build_object('ok', false, 'error', 'Obecność mogą potwierdzać tylko aktywni członkowie komisji');
  end if;
  select * into v_m from public.meetings where id = p_meeting;
  if v_m.id is null then
    return jsonb_build_object('ok', false, 'error', 'Nie ma takiego spotkania');
  end if;
  if v_m.event_id is not null and not exists (
    select 1 from public.event_members where event_id = v_m.event_id and user_id = auth.uid() and status = 'accepted') then
    return jsonb_build_object('ok', false, 'error', 'To spotkanie zespołu wydarzenia – nie należysz do tego zespołu');
  end if;
  if now() < v_m.starts_at - interval '2 hours' or now() > coalesce(v_m.ends_at, v_m.starts_at + interval '3 hours') + interval '2 hours' then
    return jsonb_build_object('ok', false, 'error', 'Potwierdzanie obecności działa tylko w czasie spotkania');
  end if;
  select * into v_c from public.meeting_checkin where meeting_id = p_meeting;
  if v_c.meeting_id is null or not v_c.open then
    return jsonb_build_object('ok', false, 'error', 'Sprawdzanie obecności kodem z sali jest teraz wyłączone');
  end if;
  if not public._checkin_window_ok(p_window, 1) then
    return jsonb_build_object('ok', false, 'error', 'Kod wygasł – zeskanuj ponownie kod wyświetlany na sali', 'expired', true);
  end if;
  if left(encode(hmac('CI.' || p_meeting::text || '.' || p_window::text, v_c.secret, 'sha256'), 'hex'), 10) <> coalesce(p_code, '') then
    return jsonb_build_object('ok', false, 'error', 'Nieprawidłowy kod (mógł zostać przelosowany) – zeskanuj ponownie');
  end if;

  select present into v_already from public.attendance where meeting_id = p_meeting and user_id = auth.uid();
  insert into public.attendance (meeting_id, user_id, present, method)
  values (p_meeting, auth.uid(), true, 'self')
  on conflict (meeting_id, user_id) do update set present = true, method = case when attendance.present then attendance.method else 'self' end;

  return jsonb_build_object('ok', true, 'already', coalesce(v_already, false), 'title', v_m.title, 'starts_at', v_m.starts_at);
end $$;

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
  if not public._checkin_window_ok(p_window, 1) then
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
  if not public._checkin_window_ok(p_window, 1)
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

-- =====================================================================
--  CZĘŚĆ 12 – nazwa konta przypisanego do listy członków = imię i nazwisko
--  z listy (zmienia się tylko na liście, w Panelu zarządu); zdjęcia profilowe
--  (uprawnienie do odczytu własnego folderu, wymagane przy wysyłce pliku)
--  (idempotentne – można uruchomić wiele razy)
-- =====================================================================
create or replace function public._roster_attach(p_roster uuid, p_profile uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_idx text;
begin
  update public.member_roster set profile_id = p_profile where id = p_roster;
  -- nazwa konta = imię i nazwisko z listy członków
  update public.profiles p set full_name = r.full_name from public.member_roster r
   where r.id = p_roster and p.id = p_profile and p.full_name is distinct from r.full_name;
  insert into public.attendance (meeting_id, user_id, present, method)
  select g.meeting_id, p_profile, true, 'self' from public.guest_attendance g where g.roster_id = p_roster
  on conflict (meeting_id, user_id) do update set present = true;
  delete from public.guest_attendance where roster_id = p_roster;

  select student_id into v_idx from public.member_roster_private where roster_id = p_roster;
  if coalesce(v_idx, '') <> '' then
    insert into public.profile_private (user_id, student_id) values (p_profile, v_idx)
    on conflict (user_id) do update
      set student_id = case when profile_private.student_id = '' then excluded.student_id else profile_private.student_id end;
  end if;
end $$;
revoke execute on function public._roster_attach(uuid, uuid) from public, anon, authenticated;

-- konto z listy: nazwy nie da się zmienić w profilu – zawsze ta z listy
create or replace function public.profiles_roster_name() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_name text;
begin
  select full_name into v_name from public.member_roster where profile_id = new.id limit 1;
  if v_name is not null then new.full_name := v_name; end if;
  return new;
end $$;
drop trigger if exists profiles_roster_name on public.profiles;
create trigger profiles_roster_name before update of full_name on public.profiles
  for each row execute function public.profiles_roster_name();

-- zmiana imienia i nazwiska na liście (albo przypisanie) → nazwa konta
create or replace function public.roster_name_sync() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.profile_id is not null then
    update public.profiles set full_name = new.full_name where id = new.profile_id and full_name is distinct from new.full_name;
  end if;
  return new;
end $$;
drop trigger if exists roster_name_sync on public.member_roster;
create trigger roster_name_sync after insert or update of full_name, profile_id on public.member_roster
  for each row execute function public.roster_name_sync();

-- konta z adresem e-mail z listy, które nie zostały jeszcze przypisane
do $$
declare x record;
begin
  for x in
    select r.id as rid, p.id as pid
      from public.member_roster r
      join public.member_roster_private rp on rp.roster_id = r.id and rp.email <> ''
      join public.profiles p on lower(p.email) = lower(rp.email)
     where r.profile_id is null
       and not exists (select 1 from public.member_roster y where y.profile_id = p.id)
  loop
    perform public._roster_attach(x.rid, x.pid);
    update public.profiles set role = 'member', approved_at = coalesce(approved_at, now()) where id = x.pid and role = 'pending';
  end loop;
end $$;

-- obecne konta: nazwa z listy
update public.profiles p set full_name = r.full_name
  from public.member_roster r
 where r.profile_id = p.id and p.full_name is distinct from r.full_name;

-- zdjęcia profilowe: odczyt własnego folderu (Supabase wymaga go przy wysyłce z nadpisaniem)
drop policy if exists "avatars read own" on storage.objects;
create policy "avatars read own" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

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
