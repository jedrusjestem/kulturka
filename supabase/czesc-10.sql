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
