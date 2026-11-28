-- Apply AFTER exam_library.sql; additive migration for the existing project.
begin;
create table if not exists public.exam_app_interruptions (
 id uuid primary key,
 attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
 observed_at timestamptz not null,
 observed_return_at timestamptz,
 received_at timestamptz not null default clock_timestamp(),
 return_received_at timestamptz,
 session_status text not null,
 check(observed_return_at is null or observed_return_at>=observed_at)
);
create index if not exists exam_app_interruptions_attempt on public.exam_app_interruptions(attempt_id,received_at);
alter table public.exam_app_interruptions enable row level security;
revoke all on public.exam_app_interruptions from public,anon,authenticated;

create or replace function public.exam_sync_interruption(p_token text,p_attempt_id uuid,p_id uuid,p_observed_at timestamptz,p_return_at timestamptz default null)
returns void language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype; a public.exam_attempts%rowtype; s public.exam_sessions%rowtype;
begin
 actor:=public.exam_actor(p_token);
 select * into a from public.exam_attempts where id=p_attempt_id and student_id=actor.actor_id;
 if not found or actor.actor_role<>'student' then raise exception 'This attempt does not belong to you.' using errcode='42501'; end if;
 select * into s from public.exam_sessions where id=a.exam_session_id;
 if p_observed_at is null or (p_return_at is not null and p_return_at<p_observed_at) then raise exception 'Invalid observation times.'; end if;
 if exists(select 1 from public.exam_app_interruptions where id=p_id and attempt_id<>a.id) then raise exception 'Incident belongs to another attempt.'; end if;
 insert into public.exam_app_interruptions(id,attempt_id,observed_at,observed_return_at,return_received_at,session_status)
 values(p_id,a.id,p_observed_at,p_return_at,case when p_return_at is not null then clock_timestamp() end,s.status)
 on conflict(id) do update set observed_return_at=coalesce(exam_app_interruptions.observed_return_at,excluded.observed_return_at),
 return_received_at=coalesce(exam_app_interruptions.return_received_at,excluded.return_received_at)
 where exam_app_interruptions.attempt_id=excluded.attempt_id;
end $$;

create or replace function public.exam_teacher_interruptions(p_token text,p_session_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype;
begin
 actor:=public.exam_actor(p_token);
 if actor.actor_role<>'teacher' or not exists(select 1 from public.exam_sessions where id=p_session_id and teacher_id=actor.actor_id) then
 raise exception 'You cannot supervise this examination.' using errcode='42501'; end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.received_at desc),'[]') from (
 select i.*,a.student_id,st.full_name student_name from public.exam_app_interruptions i
 join public.exam_attempts a on a.id=i.attempt_id join public.students st on st.id=a.student_id where a.exam_session_id=p_session_id) x);
end $$;

create or replace function public.exam_recover_attempt(p_token text,p_attempt_id uuid default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype; a public.exam_attempts%rowtype; s public.exam_sessions%rowtype;
 deadline timestamptz; raw integer; total integer; pct numeric;
begin
 actor:=public.exam_actor(p_token);
 if actor.actor_role<>'student' then raise exception 'Student access is required.' using errcode='42501'; end if;
 select * into a from public.exam_attempts where student_id=actor.actor_id and
 ((p_attempt_id is null and status='in_progress') or id=p_attempt_id) order by started_at desc limit 1;
 if not found then return null; end if;
 select * into s from public.exam_sessions where id=a.exam_session_id for share;
 select * into a from public.exam_attempts where id=a.id for update;
 deadline:=least(a.started_at+make_interval(mins=>s.duration_minutes),coalesce(s.ends_at,'infinity'::timestamptz));
 if a.status='in_progress' and (clock_timestamp()>=deadline or s.status in ('ended','cancelled')) then
  if s.status='cancelled' then
   update public.exam_attempts set status='auto_ended',ended_at=clock_timestamp() where id=a.id returning * into a;
  else
   update public.exam_answers ans set is_correct=coalesce(ans.selected_choice_id=k.correct_choice_id,false),
    points_awarded=case when ans.selected_choice_id=k.correct_choice_id then q.points else 0 end
    from public.exam_attempt_papers ap join public.exam_questions q on q.id=ap.question_id join public.exam_answer_keys k on k.question_id=q.id
    where ap.attempt_id=a.id and ans.exam_attempt_id=a.id and ans.exam_question_id=ap.question_id;
   select coalesce(sum(q.points),0) into total from public.exam_attempt_papers ap join public.exam_questions q on q.id=ap.question_id where ap.attempt_id=a.id;
   select coalesce(sum(points_awarded),0) into raw from public.exam_answers where exam_attempt_id=a.id;
   pct:=case when total>0 then raw*100.0/total else 0 end;
   update public.exam_attempts set status='completed',raw_score=raw,total_points=total,percentage_score=pct,exam_score=pct,
    submitted_at=clock_timestamp(),ended_at=clock_timestamp(),completion_seconds=greatest(0,extract(epoch from least(clock_timestamp(),deadline)-a.started_at)::integer)
    where id=a.id returning * into a;
   perform pg_advisory_xact_lock(hashtextextended(s.id::text,3));
   perform public.exam_rebuild_rankings(s.id);
  end if;
 end if;
 return jsonb_build_object('attempt',to_jsonb(a),'session',to_jsonb(s),'deadline',deadline,'server_now',clock_timestamp(),
 'editable',a.status='in_progress' and s.status='active' and clock_timestamp()<deadline);
end $$;

-- The submit RPC previously allowed ten seconds' transport grace. Changed
-- selections must now arrive before the exact authoritative deadline.
create or replace function public.exam_answer_deadline_guard() returns trigger language plpgsql set search_path=public as $$
declare a public.exam_attempts%rowtype; s public.exam_sessions%rowtype;
begin
 if tg_op='UPDATE' and new.selected_choice_id is not distinct from old.selected_choice_id then return new; end if;
 select * into a from public.exam_attempts where id=new.exam_attempt_id;
 select * into s from public.exam_sessions where id=a.exam_session_id;
 if a.status<>'in_progress' or s.status<>'active' or clock_timestamp()>=least(a.started_at+make_interval(mins=>s.duration_minutes),coalesce(s.ends_at,'infinity'::timestamptz)) then
 raise exception 'Answers cannot be changed after release or deadline.'; end if;
 return new;
end $$;
drop trigger if exists exam_answer_deadline_guard on public.exam_answers;
create trigger exam_answer_deadline_guard before insert or update on public.exam_answers for each row execute function public.exam_answer_deadline_guard();
revoke all on function public.exam_sync_interruption(text,uuid,uuid,timestamptz,timestamptz),public.exam_teacher_interruptions(text,uuid),public.exam_recover_attempt(text,uuid) from public;
grant execute on function public.exam_sync_interruption(text,uuid,uuid,timestamptz,timestamptz),public.exam_teacher_interruptions(text,uuid),public.exam_recover_attempt(text,uuid) to anon,authenticated;
commit;
