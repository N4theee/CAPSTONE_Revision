-- Teacher single-device sessions.
-- Run after the core schema and existing login/device migrations.

create table if not exists public.teacher_login_sessions (
  teacher_id uuid primary key references public.teachers(id) on delete cascade,
  device_uuid text not null,
  device_name text,
  device_fingerprint text,
  signed_in_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  is_active boolean not null default true
);

alter table public.teacher_login_sessions enable row level security;
revoke all on table public.teacher_login_sessions from anon, authenticated;

create or replace function public.app_teacher_login_with_device(
  p_username text,
  p_password text,
  p_device_uuid text,
  p_device_name text,
  p_device_fingerprint text
)
returns table (
  role text,
  linked_id text,
  full_name text,
  username text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_teacher_id uuid;
  v_full_name text;
  v_email text;
  v_password_hash text;
  v_device_uuid text := nullif(trim(coalesce(p_device_uuid, '')), '');
  v_active_device text;
begin
  if v_device_uuid is null then
    raise exception 'Device identity is required for teacher login.';
  end if;

  -- Lock the teacher row so two devices attempting login simultaneously cannot
  -- both claim the same account before either session row is written.
  select t.id, t.full_name, t.email, t.password_hash
    into v_teacher_id, v_full_name, v_email, v_password_hash
  from public.teachers t
  where lower(trim(t.email)) = lower(trim(p_username))
  for update;

  if v_teacher_id is null or not coalesce((
    v_password_hash = extensions.crypt(trim(p_password), v_password_hash)
    or v_password_hash = trim(p_password)
  ), false) then
    return;
  end if;

  select s.device_uuid
    into v_active_device
  from public.teacher_login_sessions s
  where s.teacher_id = v_teacher_id
    and s.is_active
  for update;

  if found and v_active_device is distinct from v_device_uuid then
    raise exception 'This teacher account is already signed in on another device.';
  end if;

  insert into public.teacher_login_sessions (
    teacher_id, device_uuid, device_name, device_fingerprint,
    signed_in_at, last_seen_at, is_active
  ) values (
    v_teacher_id, v_device_uuid,
    nullif(trim(coalesce(p_device_name, '')), ''),
    nullif(trim(coalesce(p_device_fingerprint, '')), ''),
    now(), now(), true
  )
  on conflict (teacher_id) do update set
    device_uuid = excluded.device_uuid,
    device_name = excluded.device_name,
    device_fingerprint = excluded.device_fingerprint,
    signed_in_at = case
      when not teacher_login_sessions.is_active
        or teacher_login_sessions.device_uuid is distinct from excluded.device_uuid
      then now()
      else teacher_login_sessions.signed_in_at
    end,
    last_seen_at = now(),
    is_active = true;

  return query select 'teacher'::text, v_teacher_id::text, v_full_name, v_email;
end;
$$;

create or replace function public.teacher_sign_out_device(
  p_teacher_id uuid,
  p_device_uuid text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uuid text := nullif(trim(coalesce(p_device_uuid, '')), '');
begin
  if v_uuid is null then
    raise exception 'Device identity is required to sign out.';
  end if;

  update public.teacher_login_sessions
  set is_active = false,
      last_seen_at = now()
  where teacher_id = p_teacher_id
    and device_uuid = v_uuid
    and is_active;
end;
$$;

-- Prevent older clients from bypassing the device lock through app_login.
-- Admin and student login behavior remains available through app_login;
-- teacher clients must use app_teacher_login_with_device.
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
set search_path = public
as $$
  with wanted as (
    select lower(trim(p_username)) as u, lower(trim(p_role)) as r, trim(p_password) as p
  )
  select 'admin'::text, a.id::text, a.full_name, a.email
  from public.admins a, wanted w
  where w.r = 'admin'
    and lower(a.email) = w.u
    and (
      a.password_hash = extensions.crypt(w.p, a.password_hash)
      or a.password_hash = w.p
    )
  union all
  select 'student'::text, s.id::text, s.full_name, s.email
  from public.students s, wanted w
  where w.r = 'student'
    and lower(s.email) = w.u
    and (
      s.password_hash = extensions.crypt(w.p, s.password_hash)
      or s.password_hash = w.p
    )
  limit 1;
$$;

revoke all on function public.app_teacher_login_with_device(text, text, text, text, text) from public;
revoke all on function public.teacher_sign_out_device(uuid, text) from public;
grant execute on function public.app_teacher_login_with_device(text, text, text, text, text) to anon, authenticated;
grant execute on function public.teacher_sign_out_device(uuid, text) to anon, authenticated;
grant execute on function public.app_login(text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';
