-- Apply after NEW_PROJECT_SETUP.sql and exam_background_incident_reporting.sql.
-- Keeps submitted attempts in the monitored waiting state and ends an attempt
-- after five completed app departures while saving the student's latest local answers.
begin;

drop function if exists public.exam_sync_interruption(text, uuid, uuid, timestamptz, timestamptz);

create or replace function public.exam_sync_interruption(
  p_token text,
  p_attempt_id uuid,
  p_id uuid,
  p_observed_at timestamptz,
  p_return_at timestamptz default null,
  p_answers jsonb default null
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  actor public.exam_access_tokens%rowtype;
  a public.exam_attempts%rowtype;
  s public.exam_sessions%rowtype;
  completed_departures integer;
  raw integer;
  total integer;
  pct numeric;
begin
  actor := public.exam_actor(p_token);
  select * into a
  from public.exam_attempts
  where id = p_attempt_id and student_id = actor.actor_id
  for update;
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

  if a.status <> 'in_progress' or p_return_at is null then
    return;
  end if;

  select count(*) into completed_departures
  from public.exam_app_interruptions
  where attempt_id = a.id and observed_return_at is not null;

  if completed_departures < 5 or s.status <> 'active' then
    return;
  end if;

  -- The encrypted device journal is the freshest answer snapshot after a
  -- process restart. Save it before locking the attempt against further edits.
  if jsonb_typeof(p_answers) = 'object'
     and clock_timestamp() < least(
       a.started_at + make_interval(mins => s.duration_minutes),
       coalesce(s.ends_at, 'infinity'::timestamptz)
     ) then
    perform public.exam_submit_answers(p_token, a.id, p_answers, false);
  end if;

  update public.exam_answers ans
  set is_correct = coalesce(ans.selected_choice_id = k.correct_choice_id, false),
      points_awarded = case when ans.selected_choice_id = k.correct_choice_id then q.points else 0 end
  from public.exam_attempt_papers ap
  join public.exam_questions q on q.id = ap.question_id
  join public.exam_answer_keys k on k.question_id = q.id
  where ap.attempt_id = a.id
    and ans.exam_attempt_id = a.id
    and ans.exam_question_id = ap.question_id;

  select coalesce(sum(q.points), 0) into total
  from public.exam_attempt_papers ap
  join public.exam_questions q on q.id = ap.question_id
  where ap.attempt_id = a.id;
  select coalesce(sum(points_awarded), 0) into raw
  from public.exam_answers where exam_attempt_id = a.id;
  pct := case when total > 0 then raw * 100.0 / total else 0 end;

  update public.exam_attempts
  set status = 'auto_ended',
      raw_score = raw,
      total_points = total,
      percentage_score = pct,
      exam_score = pct,
      ended_at = clock_timestamp(),
      completion_seconds = greatest(0, extract(epoch from clock_timestamp() - started_at)::integer)
  where id = a.id and status = 'in_progress';

  if not exists (
    select 1 from public.exam_alerts
    where exam_attempt_id = a.id and alert_type = 'auto_ended'
  ) then
    insert into public.exam_alerts(
      exam_session_id, exam_attempt_id, student_id, alert_type, message
    ) values (
      a.exam_session_id, a.id, a.student_id, 'auto_ended',
      'Student exam was automatically ended after five app departures.'
    );
  end if;
end;
$$;

-- Finalizes a proximity violation atomically: accept the local answer snapshot,
-- score all recorded answers, mark the attempt auto_ended, and alert the teacher.
create or replace function public.exam_auto_end_attempt(
  p_token text,
  p_attempt_id uuid,
  p_answers jsonb,
  p_violation_count integer
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  actor public.exam_access_tokens%rowtype;
  a public.exam_attempts%rowtype;
  s public.exam_sessions%rowtype;
  raw integer;
  total integer;
  pct numeric;
begin
  actor := public.exam_actor(p_token);
  select * into a
  from public.exam_attempts
  where id = p_attempt_id and student_id = actor.actor_id
  for update;
  if not found or actor.actor_role <> 'student' then
    raise exception 'This attempt does not belong to you.' using errcode = '42501';
  end if;
  select * into s from public.exam_sessions where id = a.exam_session_id for share;
  if a.status <> 'in_progress' then
    return to_jsonb(a);
  end if;

  if jsonb_typeof(p_answers) = 'object'
     and s.status = 'active'
     and clock_timestamp() < least(
       a.started_at + make_interval(mins => s.duration_minutes),
       coalesce(s.ends_at, 'infinity'::timestamptz)
     ) then
    perform public.exam_submit_answers(p_token, a.id, p_answers, false);
  end if;

  update public.exam_answers ans
  set is_correct = coalesce(ans.selected_choice_id = k.correct_choice_id, false),
      points_awarded = case when ans.selected_choice_id = k.correct_choice_id then q.points else 0 end
  from public.exam_attempt_papers ap
  join public.exam_questions q on q.id = ap.question_id
  join public.exam_answer_keys k on k.question_id = q.id
  where ap.attempt_id = a.id
    and ans.exam_attempt_id = a.id
    and ans.exam_question_id = ap.question_id;
  select coalesce(sum(q.points), 0) into total
  from public.exam_attempt_papers ap
  join public.exam_questions q on q.id = ap.question_id
  where ap.attempt_id = a.id;
  select coalesce(sum(points_awarded), 0) into raw
  from public.exam_answers where exam_attempt_id = a.id;
  pct := case when total > 0 then raw * 100.0 / total else 0 end;

  update public.exam_attempts
  set status = 'auto_ended',
      raw_score = raw,
      total_points = total,
      percentage_score = pct,
      exam_score = pct,
      violation_count = greatest(coalesce(violation_count, 0), coalesce(p_violation_count, 0)),
      ended_at = clock_timestamp(),
      completion_seconds = greatest(0, extract(epoch from clock_timestamp() - started_at)::integer)
  where id = a.id returning * into a;

  if not exists (
    select 1 from public.exam_alerts
    where exam_attempt_id = a.id and alert_type = 'auto_ended'
  ) then
    insert into public.exam_alerts(
      exam_session_id, exam_attempt_id, student_id, alert_type, message
    ) values (
      a.exam_session_id, a.id, a.student_id, 'auto_ended',
      'Student was automatically ended after a proximity violation.'
    );
  end if;
  return to_jsonb(a);
end;
$$;

-- Default recovery also finds completed or terminated attempts while the
-- teacher's session remains active, so relaunch returns to the locked waiting
-- screen until the teacher ends the session.
create or replace function public.exam_recover_attempt(p_token text, p_attempt_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  actor public.exam_access_tokens%rowtype;
  a public.exam_attempts%rowtype;
  s public.exam_sessions%rowtype;
  deadline timestamptz;
  completed_departures integer := 0;
  termination_reason text;
  raw integer;
  total integer;
  pct numeric;
begin
  actor := public.exam_actor(p_token);
  if actor.actor_role <> 'student' then
    raise exception 'Student access is required.' using errcode = '42501';
  end if;

  select candidate.* into a
  from public.exam_attempts candidate
  where candidate.student_id = actor.actor_id
    and (
      (p_attempt_id is not null and candidate.id = p_attempt_id)
      or (p_attempt_id is null and (
        candidate.status = 'in_progress'
        or (candidate.status in ('completed', 'auto_ended', 'flagged') and exists (
          select 1 from public.exam_sessions live
          where live.id = candidate.exam_session_id and live.status = 'active'
        ))
      ))
    )
  order by candidate.started_at desc
  limit 1;
  if not found then return null; end if;

  select * into s from public.exam_sessions where id = a.exam_session_id for share;
  select * into a from public.exam_attempts where id = a.id for update;
  if a.status in ('auto_ended', 'flagged') then
    select count(*) into completed_departures
    from public.exam_app_interruptions
    where attempt_id = a.id and observed_return_at is not null;
    termination_reason := case
      when completed_departures >= 5 then 'The exam was terminated after five app departures.'
      when coalesce(a.violation_count, 0) > 0 then 'The exam was terminated after the out-of-range grace period expired.'
      else 'The exam was terminated after an exam monitoring violation.'
    end;
  end if;
  deadline := least(
    a.started_at + make_interval(mins => s.duration_minutes),
    coalesce(s.ends_at, 'infinity'::timestamptz)
  );
  if a.status = 'in_progress' and
     (clock_timestamp() >= deadline or s.status in ('ended', 'cancelled')) then
    if s.status = 'cancelled' then
      update public.exam_attempts
      set status = 'auto_ended', ended_at = clock_timestamp()
      where id = a.id returning * into a;
    else
      update public.exam_answers ans
      set is_correct = coalesce(ans.selected_choice_id = k.correct_choice_id, false),
          points_awarded = case when ans.selected_choice_id = k.correct_choice_id then q.points else 0 end
      from public.exam_attempt_papers ap
      join public.exam_questions q on q.id = ap.question_id
      join public.exam_answer_keys k on k.question_id = q.id
      where ap.attempt_id = a.id
        and ans.exam_attempt_id = a.id
        and ans.exam_question_id = ap.question_id;
      select coalesce(sum(q.points), 0) into total
      from public.exam_attempt_papers ap
      join public.exam_questions q on q.id = ap.question_id
      where ap.attempt_id = a.id;
      select coalesce(sum(points_awarded), 0) into raw
      from public.exam_answers where exam_attempt_id = a.id;
      pct := case when total > 0 then raw * 100.0 / total else 0 end;
      update public.exam_attempts
      set status = 'completed', raw_score = raw, total_points = total,
          percentage_score = pct, exam_score = pct,
          submitted_at = clock_timestamp(), ended_at = clock_timestamp(),
          completion_seconds = greatest(0, extract(epoch from least(clock_timestamp(), deadline) - a.started_at)::integer)
      where id = a.id returning * into a;
      perform pg_advisory_xact_lock(hashtextextended(s.id::text, 3));
      perform public.exam_rebuild_rankings(s.id);
    end if;
  end if;
  return jsonb_build_object(
    'attempt', to_jsonb(a), 'session', to_jsonb(s), 'deadline', deadline,
    'server_now', clock_timestamp(), 'termination_reason', termination_reason,
    'editable', a.status = 'in_progress' and s.status = 'active' and clock_timestamp() < deadline
  );
end;
$$;

revoke all on function public.exam_sync_interruption(text, uuid, uuid, timestamptz, timestamptz, jsonb) from public;
grant execute on function public.exam_sync_interruption(text, uuid, uuid, timestamptz, timestamptz, jsonb) to anon, authenticated;
revoke all on function public.exam_auto_end_attempt(text, uuid, jsonb, integer) from public;
grant execute on function public.exam_auto_end_attempt(text, uuid, jsonb, integer) to anon, authenticated;
revoke all on function public.exam_recover_attempt(text, uuid) from public;
grant execute on function public.exam_recover_attempt(text, uuid) to anon, authenticated;
notify pgrst, 'reload schema';
commit;

