-- Apply after examination_security_and_recovery.sql and exam_sessions_schema.sql.
-- Publishes app-background journal events in the same incident report as BLE alerts.
begin;

alter table public.exam_alerts
  add column if not exists source_event_id uuid;

create unique index if not exists uq_exam_alerts_source_event
  on public.exam_alerts(source_event_id)
  where source_event_id is not null;

alter table public.exam_alerts
  drop constraint if exists exam_alerts_alert_type_check;
alter table public.exam_alerts
  add constraint exam_alerts_alert_type_check
  check (alert_type in (
    'out_of_range', 'returned_in_range', 'auto_ended', 'app_background'
  ));

-- Backfill interruptions already collected by the encrypted student journal.
insert into public.exam_alerts(
  source_event_id, exam_session_id, exam_attempt_id, student_id,
  alert_type, message, created_at
)
select
  i.id, a.exam_session_id, a.id, a.student_id, 'app_background',
  case
    when i.observed_return_at is null then 'Student left the exam app.'
    else 'Student left the exam app and returned.'
  end,
  i.observed_at
from public.exam_app_interruptions i
join public.exam_attempts a on a.id = i.attempt_id
on conflict (source_event_id) where source_event_id is not null do nothing;

create or replace function public.exam_sync_interruption(
  p_token text,
  p_attempt_id uuid,
  p_id uuid,
  p_observed_at timestamptz,
  p_return_at timestamptz default null
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  actor public.exam_access_tokens%rowtype;
  a public.exam_attempts%rowtype;
  s public.exam_sessions%rowtype;
begin
  actor := public.exam_actor(p_token);
  select * into a
  from public.exam_attempts
  where id = p_attempt_id and student_id = actor.actor_id;
  if not found or actor.actor_role <> 'student' then
    raise exception 'This attempt does not belong to you.' using errcode = '42501';
  end if;
  select * into s from public.exam_sessions where id = a.exam_session_id;
  if p_observed_at is null or (p_return_at is not null and p_return_at < p_observed_at) then
    raise exception 'Invalid observation times.';
  end if;
  if exists (
    select 1 from public.exam_app_interruptions
    where id = p_id and attempt_id <> a.id
  ) then
    raise exception 'Incident belongs to another attempt.';
  end if;

  insert into public.exam_app_interruptions(
    id, attempt_id, observed_at, observed_return_at, return_received_at, session_status
  ) values (
    p_id, a.id, p_observed_at, p_return_at,
    case when p_return_at is not null then clock_timestamp() end, s.status
  )
  on conflict (id) do update set
    observed_return_at = coalesce(exam_app_interruptions.observed_return_at, excluded.observed_return_at),
    return_received_at = coalesce(exam_app_interruptions.return_received_at, excluded.return_received_at)
  where exam_app_interruptions.attempt_id = excluded.attempt_id;

  insert into public.exam_alerts(
    source_event_id, exam_session_id, exam_attempt_id, student_id,
    alert_type, message, created_at
  ) values (
    p_id, a.exam_session_id, a.id, a.student_id, 'app_background',
    case when p_return_at is null
      then 'Student left the exam app.'
      else 'Student left the exam app and returned.'
    end,
    p_observed_at
  )
  on conflict (source_event_id) where source_event_id is not null
  do update set message = excluded.message;
end;
$$;

create or replace function public.exam_teacher_exam_history(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  actor public.exam_access_tokens%rowtype;
begin
  actor := public.exam_actor(p_token);
  if actor.actor_role <> 'teacher' then
    raise exception 'Teacher access is required.' using errcode = '42501';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(history_row) order by history_row.created_at desc), '[]'::jsonb)
    from (
      select
        s.id,
        s.exam_title,
        s.status,
        s.starts_at,
        s.ends_at,
        s.created_at,
        jsonb_build_object(
          'subjects', jsonb_build_object(
            'subject_code', sub.subject_code,
            'subject_title', sub.subject_title
          ),
          'sections', jsonb_build_object('section_name', sec.section_name)
        ) as subject_offerings,
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', a.id,
            'student_id', a.student_id,
            'status', a.status,
            'exam_score', a.exam_score,
            'percentage_score', a.percentage_score,
            'completion_seconds', a.completion_seconds,
            'violation_count', a.violation_count,
            'started_at', a.started_at,
            'ended_at', a.ended_at,
            'submitted_at', a.submitted_at,
            'students', jsonb_build_object('full_name', st.full_name)
          ) order by a.started_at)
          from public.exam_attempts a
          join public.students st on st.id = a.student_id
          where a.exam_session_id = s.id
        ), '[]'::jsonb) as exam_attempts
      from public.exam_sessions s
      join public.subject_offerings o on o.id = s.subject_offering_id
      join public.subjects sub on sub.id = o.subject_id
      join public.sections sec on sec.id = o.section_id
      where s.teacher_id = actor.actor_id
        and s.status in ('ended', 'cancelled')
      order by s.created_at desc
      limit 200
    ) history_row
  );
end;
$$;

revoke all on function public.exam_sync_interruption(text,uuid,uuid,timestamptz,timestamptz)
  from public;
grant execute on function public.exam_sync_interruption(text,uuid,uuid,timestamptz,timestamptz)
  to anon, authenticated;
revoke all on function public.exam_teacher_exam_history(text) from public;
grant execute on function public.exam_teacher_exam_history(text) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
