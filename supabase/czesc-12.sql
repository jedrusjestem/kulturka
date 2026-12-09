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
