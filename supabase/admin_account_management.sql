-- Apply after ble_attendance_schema.sql and the current security hardening.
-- Admin credentials are checked inside each privileged account operation because
-- this application uses database-backed login instead of Supabase Auth sessions.
begin;

alter table public.students add column if not exists deleted_at timestamptz;
alter table public.teachers add column if not exists deleted_at timestamptz;

create or replace function public.admin_create_teacher_account_verified(
  p_admin_username text,
  p_admin_password text,
  p_full_name text,
  p_email text,
  p_new_password text,
  p_max_students integer default 30
) returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null or nullif(trim(p_email), '') is null then
    raise exception 'Enter the full name and email address.' using errcode = '22023';
  end if;
  if length(coalesce(p_new_password, '')) < 8 then
    raise exception 'The new password must contain at least 8 characters.' using errcode = '22023';
  end if;
  if exists (select 1 from public.teachers t where lower(trim(t.email)) = lower(trim(p_email))) then
    raise exception 'An account with this email already exists.' using errcode = '23505';
  end if;

  insert into public.teachers(full_name, email, password_hash, max_students)
  values (
    trim(p_full_name), trim(p_email),
    extensions.crypt(trim(p_new_password), extensions.gen_salt('bf')),
    least(greatest(coalesce(p_max_students, 30), 1), 300)
  ) returning id into v_id;
  return v_id::text;
end;
$$;

create or replace function public.admin_create_student_account(
  p_admin_username text,
  p_admin_password text,
  p_full_name text,
  p_email text,
  p_student_number text,
  p_new_password text
) returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null or nullif(trim(p_email), '') is null then
    raise exception 'Enter the full name and email address.' using errcode = '22023';
  end if;
  if length(coalesce(p_new_password, '')) < 8 then
    raise exception 'The new password must contain at least 8 characters.' using errcode = '22023';
  end if;
  if exists (select 1 from public.students s where lower(trim(s.email)) = lower(trim(p_email))) then
    raise exception 'An account with this email already exists.' using errcode = '23505';
  end if;

  insert into public.students(full_name, email, password_hash, student_number)
  values (
    trim(p_full_name), trim(p_email),
    extensions.crypt(trim(p_new_password), extensions.gen_salt('bf')),
    nullif(trim(p_student_number), '')
  ) returning id into v_id;
  return v_id::text;
end;
$$;

create or replace function public.admin_create_admin_account_verified(
  p_admin_username text,
  p_admin_password text,
  p_full_name text,
  p_email text,
  p_new_password text
) returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null or nullif(trim(p_email), '') is null then
    raise exception 'Enter the full name and email address.' using errcode = '22023';
  end if;
  if length(coalesce(p_new_password, '')) < 8 then
    raise exception 'The new password must contain at least 8 characters.' using errcode = '22023';
  end if;
  if exists (select 1 from public.admins a where lower(trim(a.email)) = lower(trim(p_email))) then
    raise exception 'An administrator with this username already exists.' using errcode = '23505';
  end if;

  insert into public.admins(full_name, email, password_hash)
  values (
    trim(p_full_name), trim(p_email),
    extensions.crypt(trim(p_new_password), extensions.gen_salt('bf'))
  ) returning id into v_id;
  return v_id::text;
end;
$$;

create or replace function public.admin_delete_account_verified(
  p_admin_username text,
  p_admin_password text,
  p_account_role text,
  p_account_id uuid
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_deleted integer;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;

  if p_account_role = 'student' then
    update public.students
    set full_name = 'Deleted Student',
        email = 'deleted+' || id::text || '@deleted.invalid',
        student_number = null,
        password_hash = extensions.crypt(gen_random_uuid()::text, extensions.gen_salt('bf')),
        deleted_at = coalesce(deleted_at, now())
    where id = p_account_id and deleted_at is null;
    get diagnostics v_deleted = row_count;
    if to_regclass('public.student_login_sessions') is not null then
      update public.student_login_sessions set is_active = false where student_id = p_account_id;
    end if;
    if to_regclass('public.student_devices') is not null then
      update public.student_devices set is_active = false where student_id = p_account_id;
    end if;
  elsif p_account_role = 'teacher' then
    update public.teachers
    set full_name = 'Deleted Teacher',
        email = 'deleted+' || id::text || '@deleted.invalid',
        password_hash = extensions.crypt(gen_random_uuid()::text, extensions.gen_salt('bf')),
        deleted_at = coalesce(deleted_at, now())
    where id = p_account_id and deleted_at is null;
    get diagnostics v_deleted = row_count;
  else
    raise exception 'Only student and teacher accounts can be deleted here.' using errcode = '22023';
  end if;
  if v_deleted = 0 then
    raise exception 'The account no longer exists. Refresh the list and try again.' using errcode = 'P0002';
  end if;
exception
  when foreign_key_violation then
    raise exception 'The account could not be deactivated because a related record prevented the change.' using errcode = '23503';
end;
$$;

create or replace function public.admin_delete_attendance_record_verified(
  p_admin_username text,
  p_admin_password text,
  p_record_id uuid
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_session_id uuid;
  v_active boolean;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;
  select attendance_session_id into v_session_id
  from public.attendance_records where id = p_record_id for update;
  if not found then
    raise exception 'The attendance record no longer exists. Refresh and try again.' using errcode = 'P0002';
  end if;
  select is_active into v_active from public.attendance_sessions where id = v_session_id for update;
  if coalesce(v_active, false) then
    raise exception 'End the active attendance session before deleting a record.' using errcode = '55000';
  end if;
  delete from public.attendance_records where id = p_record_id;
end;
$$;

create or replace function public.admin_reassign_closed_teacher_verified(
  p_admin_username text,
  p_admin_password text,
  p_term_id uuid,
  p_subject_id uuid,
  p_teacher_id uuid
) returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_term public.school_section_terms%rowtype;
  v_section public.school_sections%rowtype;
  v_old_offering uuid;
  v_new_offering uuid;
  v_subject_code text;
  v_section_name text;
begin
  if not exists (
    select 1 from public.admins a
    where lower(trim(a.email)) = lower(trim(p_admin_username))
      and a.password_hash = extensions.crypt(trim(p_admin_password), a.password_hash)
  ) then
    raise exception 'Administrator verification failed.' using errcode = '42501';
  end if;
  select * into strict v_term from public.school_section_terms where id = p_term_id for update;
  if not v_term.closed then
    raise exception 'This change is for a closed semester only.' using errcode = '22023';
  end if;
  select * into strict v_section from public.school_sections where id = v_term.school_section_id;
  if not exists (
    select 1 from public.school_curriculum_subjects
    where curriculum_id = v_term.curriculum_id
      and subject_id = p_subject_id and semester in (0, v_term.semester)
  ) then
    raise exception 'Subject is not part of this semester.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.teachers where id = p_teacher_id and deleted_at is null) then
    raise exception 'Choose an active teacher account.' using errcode = '22023';
  end if;

  select offering_id into strict v_old_offering
  from public.school_teaching_assignments
  where term_id = p_term_id and subject_id = p_subject_id;
  if exists (select 1 from public.attendance_sessions where subject_offering_id = v_old_offering and is_active)
     or exists (select 1 from public.exam_sessions where subject_offering_id = v_old_offering and status in ('active','paused')) then
    raise exception 'End active sessions before changing this teacher.' using errcode = '55000';
  end if;
  select subject_code into strict v_subject_code from public.subjects where id = p_subject_id;
  select section_name into strict v_section_name from public.sections where id = v_section.section_id;
  insert into public.subject_offerings(
    subject_id, teacher_id, section_id, school_year, semester,
    beacon_uuid, beacon_name, is_active
  ) values (
    p_subject_id, p_teacher_id, v_section.section_id, v_section.school_year,
    v_term.semester::text, gen_random_uuid()::text,
    v_subject_code || ' - ' || v_section_name, false
  ) on conflict do nothing returning id into v_new_offering;
  if v_new_offering is null then
    select id into strict v_new_offering
    from public.subject_offerings
    where subject_id = p_subject_id and teacher_id = p_teacher_id
      and section_id = v_section.section_id
      and coalesce(school_year, '') = coalesce(v_section.school_year, '')
      and coalesce(semester, '') = v_term.semester::text;
  end if;

  update public.school_teaching_assignments
  set offering_id = v_new_offering
  where term_id = p_term_id and subject_id = p_subject_id;
  insert into public.student_subject_enrollments(student_id, subject_offering_id)
  select student_id, v_new_offering
  from public.student_subject_enrollments
  where subject_offering_id = v_old_offering
  on conflict (student_id, subject_offering_id) do nothing;
  return v_new_offering;
end;
$$;

revoke all on function public.admin_create_teacher_account_verified(text,text,text,text,text,integer) from public;
revoke all on function public.admin_create_student_account(text,text,text,text,text,text) from public;
revoke all on function public.admin_create_admin_account_verified(text,text,text,text,text) from public;
revoke all on function public.admin_delete_account_verified(text,text,text,uuid) from public;
revoke all on function public.admin_delete_attendance_record_verified(text,text,uuid) from public;
revoke all on function public.admin_reassign_closed_teacher_verified(text,text,uuid,uuid,uuid) from public;
grant execute on function public.admin_create_teacher_account_verified(text,text,text,text,text,integer) to anon, authenticated;
grant execute on function public.admin_create_student_account(text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.admin_create_admin_account_verified(text,text,text,text,text) to anon, authenticated;
grant execute on function public.admin_delete_account_verified(text,text,text,uuid) to anon, authenticated;
grant execute on function public.admin_delete_attendance_record_verified(text,text,uuid) to anon, authenticated;
grant execute on function public.admin_reassign_closed_teacher_verified(text,text,uuid,uuid,uuid) to anon, authenticated;

-- The original function did not verify an administrator and must not remain callable.
revoke all on function public.admin_create_teacher_account(text,text,text,text,integer) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('public.admin_create_professor_account(text,text,text,text,integer)') is not null then
    execute 'revoke all on function public.admin_create_professor_account(text,text,text,text,integer) from public, anon, authenticated';
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
