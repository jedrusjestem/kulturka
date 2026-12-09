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
