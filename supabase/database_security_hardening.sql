-- ProXamity security hardening: safe authentication step (additive, data-preserving).
-- Apply only after the existing baseline, device_management.sql and exam_library.sql.
-- This file intentionally does NOT claim to close the direct-table/RLS findings:
-- those require the Flutter client/API transition documented in docs/security_audit.md.
-- It does not connect to a database and must be reviewed/applied manually.

begin;

do $$
declare
  v_non_bcrypt bigint;
begin
  if to_regprocedure('public.app_login(text,text,text)') is null
     or to_regprocedure('public.app_student_login_with_device(text,text,text,text,text)') is null then
    raise exception 'Required custom-login functions are missing. Apply the baseline and device-management migration first.';
  end if;

  select count(*) into v_non_bcrypt from (
    select password_hash from public.admins
    union all select password_hash from public.teachers
    union all select password_hash from public.students
  ) accounts
  where password_hash is null
     or left(password_hash, 4) not in ('$2a$', '$2b$', '$2y$');

  if v_non_bcrypt > 0 then
    raise exception 'Security migration stopped: % account password hash(es) are not bcrypt. Do not remove the legacy fallback until those accounts are securely reset or migrated.', v_non_bcrypt;
  end if;
end;
$$;

-- Preserve the existing app_login return contract while disabling its historic
-- plaintext comparison. Hashes created by crypt(..., gen_salt('bf')) continue to work.
create or replace function public.app_login(
  p_username text,
  p_password text,
  p_role text
)
returns table (
  role text,
  linked_id text,
  full_name text,
  username text
)
language sql
security definer
set search_path = public, extensions
as $$
  with wanted as (
    select lower(trim(p_username)) as u, lower(trim(p_role)) as r, trim(p_password) as p
  )
  select 'admin'::text, a.id::text, a.full_name, a.email
  from public.admins a, wanted w
  where w.r = 'admin' and lower(a.email) = w.u
    and a.password_hash = extensions.crypt(w.p, a.password_hash)
  union all
  select 'teacher'::text, t.id::text, t.full_name, t.email
  from public.teachers t, wanted w
  where w.r in ('teacher','professor') and lower(t.email) = w.u
    and t.password_hash = extensions.crypt(w.p, t.password_hash)
  union all
  select 'student'::text, s.id::text, s.full_name, s.email
  from public.students s, wanted w
  where w.r = 'student' and lower(s.email) = w.u
    and s.password_hash = extensions.crypt(w.p, s.password_hash)
  limit 1;
$$;

-- Remove only the plaintext alternative from the installed device-aware login
-- implementation. Keep its device binding, advisory locks and result contract.
do $$
declare
  v_definition text;
  v_original text;
begin
  select pg_get_functiondef(
    'public.app_student_login_with_device(text,text,text,text,text)'::regprocedure
  ) into v_definition;
  v_original := v_definition;
  v_definition := replace(v_definition, 'or s.password_hash = trim(p_password)', 'or false');
  if v_definition = v_original then
    if position('or false' in v_definition) = 0 then
      raise exception 'Could not locate the expected student plaintext fallback; inspect the installed function before applying this migration.';
    end if;
  else
    execute v_definition;
  end if;
end;
$$;

-- Ensure the intended caller grants remain explicit after CREATE OR REPLACE.
revoke all on function public.app_login(text,text,text) from public;
grant execute on function public.app_login(text,text,text) to anon, authenticated;
revoke all on function public.app_student_login_with_device(text,text,text,text,text) from public;
grant execute on function public.app_student_login_with_device(text,text,text,text,text) to anon, authenticated;

commit;

notify pgrst, 'reload schema';
