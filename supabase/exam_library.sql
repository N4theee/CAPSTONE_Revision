-- Reusable subject exams, private keys and persisted randomized student papers.
-- Apply AFTER device_management.sql and existing exam/question schemas.
begin;
create table if not exists public.exam_access_tokens(
  token_hash text primary key, actor_id uuid not null,
  actor_role text not null check(actor_role in ('teacher','student','admin')),
  device_uuid text, created_at timestamptz not null default now(),
  expires_at timestamptz not null default now()+interval '8 hours'
);
create table if not exists public.subject_question_bank(
  id uuid primary key default gen_random_uuid(), subject_id uuid not null references public.subjects(id),
  author_id uuid not null references public.teachers(id), shared boolean not null default false,
  fingerprint text not null, payload jsonb not null, created_at timestamptz not null default now(),
  unique(subject_id,author_id,fingerprint)
);
create table if not exists public.exam_templates(
  id uuid primary key default gen_random_uuid(), subject_id uuid not null references public.subjects(id),
  author_id uuid not null references public.teachers(id), title text not null,
  shared boolean not null default false, pool jsonb not null,
  questions_per_student integer not null check(questions_per_student>0),
  shuffle_questions boolean not null default true, shuffle_choices boolean not null default true,
  source_template_id uuid references public.exam_templates(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.exam_sessions add column if not exists template_id uuid references public.exam_templates(id) on delete set null;
alter table public.exam_sessions add column if not exists questions_per_student integer;
alter table public.exam_sessions add column if not exists shuffle_questions boolean not null default false;
alter table public.exam_sessions add column if not exists shuffle_choices boolean not null default false;
create table if not exists public.exam_answer_keys(
  question_id uuid primary key references public.exam_questions(id) on delete cascade,
  correct_choice_id uuid not null references public.exam_choices(id) on delete cascade
);
create table if not exists public.exam_attempt_papers(
  attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
  question_id uuid not null references public.exam_questions(id) on delete cascade,
  question_order integer not null, choice_order uuid[] not null,
  primary key(attempt_id,question_id),unique(attempt_id,question_order)
);
alter table public.exam_templates add column if not exists legacy_session_id uuid references public.exam_sessions(id) on delete set null;
create unique index if not exists uq_exam_templates_legacy on public.exam_templates(legacy_session_id) where legacy_session_id is not null;
create index if not exists idx_question_bank_subject on public.subject_question_bank(subject_id,created_at desc,id);
create index if not exists idx_templates_subject on public.exam_templates(subject_id,created_at desc,id);
-- Move legacy keys out of the public choices without replacing an existing key.
insert into public.exam_answer_keys(question_id,correct_choice_id)
  select distinct on (exam_question_id) exam_question_id,id from public.exam_choices
  where is_correct order by exam_question_id,choice_order,id on conflict do nothing;
update public.exam_choices set is_correct=false where is_correct;
do $$ begin
 if not exists(select 1 from pg_constraint where conname='exam_choices_public_no_key') then
  alter table public.exam_choices add constraint exam_choices_public_no_key check(is_correct=false);
 end if;
end $$;
do $$ declare t text; begin
 foreach t in array array['exam_access_tokens','subject_question_bank','exam_templates','exam_answer_keys','exam_attempt_papers'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
 end loop;
end $$;
-- No client can read graded answer rows (they would reveal the keys of classmates),
-- or write answer keys, awarded scores, answers or generated paper rows.
revoke select on public.exam_answers from public,anon,authenticated;
revoke insert,update,delete on public.exam_questions,public.exam_choices,public.exam_answers,public.exam_rankings from public,anon,authenticated;
revoke insert,update,delete on public.exam_attempts from public,anon,authenticated;
grant update(status,ended_at,violation_count) on public.exam_attempts to anon,authenticated;
revoke update,delete on public.exam_sessions from public,anon,authenticated;
grant update(status,starts_at,ends_at) on public.exam_sessions to anon,authenticated;

create or replace function public.exam_access_sign_in(p_role text,p_username text,p_password text,p_device_uuid text default null)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare v_id uuid; v_token text; v_table text;
begin
 v_table:=case p_role when 'teacher' then 'teachers' when 'student' then 'students' when 'admin' then 'admins' end;
 if v_table is null then raise exception 'Invalid exam account role.'; end if;
 execute format('select id from public.%I where lower(trim(email))=lower(trim($1)) and password_hash=extensions.crypt(trim($2),password_hash)',v_table)
  into v_id using p_username,p_password;
 if v_id is null then raise exception 'Sign in to exams with your account credentials.' using errcode='42501'; end if;
 if p_role='student' and not public.student_device_session_valid(v_id,p_device_uuid) then
  raise exception 'Your device login is no longer valid.' using errcode='42501';
 end if;
 v_token:=encode(extensions.gen_random_bytes(32),'hex');
 delete from public.exam_access_tokens where expires_at<=now();
 insert into public.exam_access_tokens(token_hash,actor_id,actor_role,device_uuid)
  values(encode(extensions.digest(v_token,'sha256'),'hex'),v_id,p_role,p_device_uuid);
 return jsonb_build_object('token',v_token,'actor_id',v_id,'role',p_role,'expires_at',now()+interval '8 hours');
end $$;
create or replace function public.exam_actor(p_token text)
returns public.exam_access_tokens language plpgsql security definer set search_path=public,extensions as $$
declare a public.exam_access_tokens%rowtype;
begin
 select * into a from public.exam_access_tokens where token_hash=encode(extensions.digest(p_token,'sha256'),'hex') and expires_at>now();
 if not found then raise exception 'Your exam access expired. Sign in to exams again.' using errcode='42501'; end if;
 if a.actor_role='student' and not public.student_device_session_valid(a.actor_id,a.device_uuid) then
  raise exception 'Your device login is no longer valid.' using errcode='42501';
 end if;
 return a;
end $$;
revoke all on function public.exam_actor(text) from public,anon,authenticated;
create or replace function public.exam_revoke_student_access() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if not new.is_active or new.device_uuid is distinct from old.device_uuid then
  delete from public.exam_access_tokens where actor_role='student' and actor_id=new.student_id;
 end if;
 return new;
end $$;
drop trigger if exists exam_revoke_student_access on public.student_login_sessions;
create trigger exam_revoke_student_access after update of is_active,device_uuid on public.student_login_sessions
 for each row execute function public.exam_revoke_student_access();

create or replace function public.exam_validate_pool(p_pool jsonb) returns void
language plpgsql security definer set search_path=public as $$
declare q jsonb; c jsonb; n integer; p integer;
begin
 if jsonb_typeof(p_pool) is distinct from 'array' or jsonb_array_length(p_pool) not between 1 and 1000 then
  raise exception 'Provide 1 to 1000 valid questions.';
 end if;
 for q in select value from jsonb_array_elements(p_pool) loop
  if jsonb_typeof(q->'text') is distinct from 'string' or length(trim(q->>'text')) not between 1 and 10000 then raise exception 'Every question needs text (maximum 10000 characters).'; end if;
  if coalesce(q->>'points','')!~'^[0-9]+$' then raise exception 'Question points must be a positive integer.'; end if;
  p:=(q->>'points')::integer; if p not between 1 and 100 then raise exception 'Points must be between 1 and 100.'; end if;
  if jsonb_typeof(q->'choices') is distinct from 'array' or jsonb_array_length(q->'choices')<>4 then raise exception 'Each question requires four choices.'; end if;
  for c in select value from jsonb_array_elements(q->'choices') loop
   if jsonb_typeof(c) is distinct from 'string' or length(trim(c#>>'{}')) not between 1 and 2000 then raise exception 'Fill all four choices (maximum 2000 characters each).'; end if;
  end loop;
  select count(distinct lower(trim(value))) into n from jsonb_array_elements_text(q->'choices');
  if n<>4 then raise exception 'The four choices must be distinct.'; end if;
  if coalesce(q->>'correct_index','')!~'^[0-3]$' then raise exception 'Select one correct answer A-D.'; end if;
  if coalesce(q->>'difficulty','medium') not in ('easy','medium','hard') then raise exception 'Difficulty must be easy, medium or hard.'; end if;
 end loop;
 select count(distinct lower(trim(value->>'text'))) into n from jsonb_array_elements(p_pool);
 if n<>jsonb_array_length(p_pool) then raise exception 'Remove duplicate question texts from the pool.'; end if;
end $$;
revoke all on function public.exam_validate_pool(jsonb) from public,anon,authenticated;

create or replace function public.exam_library_command(p_token text,p_subject_id uuid,p_action text,p_data jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare a public.exam_access_tokens%rowtype; v_template public.exam_templates%rowtype;
 q jsonb; v_pool jsonb; v_id uuid; v_rows jsonb; v_count integer:=0; v_added integer; v_n integer; v_page integer;
begin
 a:=public.exam_actor(p_token);
 if a.actor_role not in ('teacher','admin') then raise exception 'Teacher access is required.' using errcode='42501'; end if;
 if a.actor_role='teacher' and not exists(select 1 from public.subject_offerings where teacher_id=a.actor_id and subject_id=p_subject_id and is_active) then
  raise exception 'You can only use question banks for your assigned subjects.' using errcode='42501';
 end if;
 v_page:=coalesce((p_data->>'page')::integer,0);
 if v_page not between 0 and 100000 then raise exception 'Invalid page.'; end if;
 if p_action='templates' then
  select coalesce(jsonb_agg(to_jsonb(r)),'[]'::jsonb) into v_rows from (
   select t.id,t.title,t.author_id,te.full_name author_name,t.shared,t.questions_per_student,t.shuffle_questions,t.shuffle_choices,t.source_template_id,t.created_at,jsonb_array_length(t.pool) pool_count
   from public.exam_templates t join public.teachers te on te.id=t.author_id where t.subject_id=p_subject_id
    and (t.shared or t.author_id=a.actor_id or a.actor_role='admin') order by t.created_at desc,t.id limit 25 offset v_page*25) r;
  return jsonb_build_object('rows',v_rows);
 elsif p_action='template' then
  select * into v_template from public.exam_templates where id=(p_data->>'id')::uuid and subject_id=p_subject_id and (shared or author_id=a.actor_id or a.actor_role='admin');
  if not found then raise exception 'Template not available for this subject.'; end if;
  return to_jsonb(v_template);
 elsif p_action='bank' then
  select coalesce(jsonb_agg(to_jsonb(r)),'[]'::jsonb) into v_rows from (
   select b.*,te.full_name author_name from public.subject_question_bank b join public.teachers te on te.id=b.author_id
   where b.subject_id=p_subject_id and (b.shared or b.author_id=a.actor_id or a.actor_role='admin')
    and (coalesce(p_data->>'search','')='' or strpos(lower(b.payload->>'text'),lower(p_data->>'search'))>0)
   order by b.created_at desc,b.id limit 25 offset v_page*25) r;
  return jsonb_build_object('rows',v_rows);
 end if;
 if a.actor_role<>'teacher' then raise exception 'Only an assigned teacher can author exams.'; end if;
 v_pool:=p_data->'questions'; perform public.exam_validate_pool(v_pool);
 if p_action is null or p_action not in ('import','save_template') then raise exception 'Unknown library action.'; end if;
 for q in select value from jsonb_array_elements(v_pool) loop
  insert into public.subject_question_bank(subject_id,author_id,shared,fingerprint,payload)
   values(p_subject_id,a.actor_id,coalesce((p_data->>'shared')::boolean,false),
    encode(extensions.digest(lower(trim(q->>'text')),'sha256'),'hex'),q)
   on conflict(subject_id,author_id,fingerprint) do nothing;
  get diagnostics v_added=row_count; v_count:=v_count+v_added;
 end loop;
 if p_action='import' then return jsonb_build_object('added',v_count,'duplicates',jsonb_array_length(v_pool)-v_count); end if;
 if length(trim(coalesce(p_data->>'title',''))) not between 1 and 200 then raise exception 'Enter an exam title (maximum 200 characters).'; end if;
 v_n:=(p_data->>'questions_per_student')::integer;
 if v_n is null or v_n<1 or v_n>jsonb_array_length(v_pool) then raise exception 'Questions per student must fit the available pool.'; end if;
 if v_n<jsonb_array_length(v_pool) and (select count(distinct value->>'points') from jsonb_array_elements(v_pool))<>1 then
  raise exception 'Use equal points per question when drawing a subset, so students have equal total points.';
 end if;
 if p_data->>'source_template_id' is not null and not exists(select 1 from public.exam_templates where id=(p_data->>'source_template_id')::uuid and subject_id=p_subject_id and (shared or author_id=a.actor_id)) then
  raise exception 'Source template is not available.';
 end if;
 insert into public.exam_templates(subject_id,author_id,title,shared,pool,questions_per_student,shuffle_questions,shuffle_choices,source_template_id)
  values(p_subject_id,a.actor_id,trim(p_data->>'title'),coalesce((p_data->>'shared')::boolean,false),v_pool,v_n,
   coalesce((p_data->>'shuffle_questions')::boolean,true),coalesce((p_data->>'shuffle_choices')::boolean,true),(p_data->>'source_template_id')::uuid)
  returning id into v_id;
 return jsonb_build_object('id',v_id,'added',v_count);
end $$;

create or replace function public.exam_create_from_template(p_token text,p_template_id uuid,p_offering_id uuid,p_settings jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare a public.exam_access_tokens%rowtype; t public.exam_templates%rowtype; o public.subject_offerings%rowtype;
 s public.exam_sessions%rowtype; q jsonb; c text; qid uuid; cid uuid; i integer:=0; j integer; duration integer;
begin
 a:=public.exam_actor(p_token);
 select * into o from public.subject_offerings where id=p_offering_id and is_active and teacher_id=a.actor_id;
 if not found or a.actor_role<>'teacher' then raise exception 'This class is not assigned to you.' using errcode='42501'; end if;
 select * into t from public.exam_templates where id=p_template_id and subject_id=o.subject_id and (shared or author_id=a.actor_id);
 if not found then raise exception 'Template not available for this subject.'; end if;
 duration:=coalesce((p_settings->>'duration_minutes')::integer,60);
 if duration not between 1 and 480 then raise exception 'Duration must be 1 to 480 minutes.'; end if;
 if coalesce((p_settings->>'rssi_threshold')::integer,-100) not between -127 and -1 then raise exception 'RSSI threshold must be between -127 and -1.'; end if;
 if coalesce((p_settings->>'grace_period_seconds')::integer,30) not between 0 and 600 then raise exception 'Proximity grace must be 0 to 600 seconds.'; end if;
 if (p_settings->>'ends_at')::timestamptz <= (p_settings->>'starts_at')::timestamptz then raise exception 'End time must be after start time.'; end if;
 insert into public.exam_sessions(subject_offering_id,teacher_id,exam_title,exam_code,ble_uuid,rssi_threshold,grace_period_seconds,duration_minutes,status,starts_at,ends_at,template_id,questions_per_student,shuffle_questions,shuffle_choices)
  values(o.id,a.actor_id,t.title,public.generate_unique_exam_code(),o.beacon_uuid,coalesce((p_settings->>'rssi_threshold')::integer,-100),coalesce((p_settings->>'grace_period_seconds')::integer,30),duration,'scheduled',
   (p_settings->>'starts_at')::timestamptz,(p_settings->>'ends_at')::timestamptz,t.id,t.questions_per_student,t.shuffle_questions,t.shuffle_choices) returning * into s;
 for q in select value from jsonb_array_elements(t.pool) loop
  i:=i+1;
  insert into public.exam_questions(exam_session_id,question_text,points,question_order) values(s.id,q->>'text',(q->>'points')::integer,i) returning id into qid;
  j:=0;
  for c in select value from jsonb_array_elements_text(q->'choices') loop
   insert into public.exam_choices(exam_question_id,choice_text,is_correct,choice_order) values(qid,c,false,j+1) returning id into cid;
   if j=(q->>'correct_index')::integer then insert into public.exam_answer_keys values(qid,cid); end if;
   j:=j+1;
  end loop;
 end loop;
 return to_jsonb(s);
end $$;

create or replace function public.exam_student_attempt(p_token text,p_session_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype; s public.exam_sessions%rowtype; a public.exam_attempts%rowtype;
 q record; n integer; i integer:=0; ids uuid[];
begin
 actor:=public.exam_actor(p_token);
 if actor.actor_role<>'student' then raise exception 'Student access is required.'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_session_id::text||actor.actor_id::text,2));
 select * into s from public.exam_sessions where id=p_session_id for share;
 if not found or s.status<>'active' or (s.ends_at is not null and s.ends_at<=now()) then raise exception 'Exam is not active.'; end if;
 if not exists(select 1 from public.student_subject_enrollments e join public.subject_offerings o on o.id=e.subject_offering_id where e.student_id=actor.actor_id and o.id=s.subject_offering_id and o.is_active) then raise exception 'You are not enrolled in this class.'; end if;
 select * into a from public.exam_attempts where exam_session_id=s.id and student_id=actor.actor_id for update;
 if found then
  if a.status<>'in_progress' then raise exception 'You already finished this attempt.'; end if;
 else
  insert into public.exam_attempts(exam_session_id,student_id) values(s.id,actor.actor_id) returning * into a;
 end if;
 if not exists(select 1 from public.exam_attempt_papers where attempt_id=a.id) then
  select count(*) into n from public.exam_questions where exam_session_id=s.id;
  n:=coalesce(s.questions_per_student,n);
  if n<1 then raise exception 'This exam has no questions.'; end if;
  for q in select * from (select id,question_order from public.exam_questions where exam_session_id=s.id
    order by case when n<(select count(*) from public.exam_questions where exam_session_id=s.id) then random() else question_order::double precision end,id limit n) picked
    order by case when s.shuffle_questions then random() else question_order::double precision end,id loop
   select array_agg(id order by sort_key,id) into ids from (select id,case when s.shuffle_choices then random() else choice_order::double precision end sort_key from public.exam_choices where exam_question_id=q.id) c;
   if not exists(select 1 from public.exam_answer_keys where question_id=q.id) then raise exception 'A question has no answer key. Ask the teacher to check this exam.'; end if;
   i:=i+1; insert into public.exam_attempt_papers values(a.id,q.id,i,ids);
  end loop;
  if i<>n then raise exception 'There are fewer available questions than required.'; end if;
 end if;
 return to_jsonb(a);
end $$;

create or replace function public.exam_student_paper(p_token text,p_attempt_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype; a public.exam_attempts%rowtype; rows jsonb; answers jsonb;
begin
 actor:=public.exam_actor(p_token);
 select * into a from public.exam_attempts where id=p_attempt_id and student_id=actor.actor_id;
 if not found or actor.actor_role<>'student' then raise exception 'This attempt does not belong to you.' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'question_text',q.question_text,'points',q.points,'question_order',p.question_order,'choices',
   (select jsonb_agg(jsonb_build_object('id',c.id,'choice_text',c.choice_text,'choice_order',ord.n) order by ord.n)
    from unnest(p.choice_order) with ordinality ord(id,n) join public.exam_choices c on c.id=ord.id)) order by p.question_order),'[]'::jsonb)
  into rows from public.exam_attempt_papers p join public.exam_questions q on q.id=p.question_id where p.attempt_id=a.id;
 select coalesce(jsonb_object_agg(exam_question_id::text,selected_choice_id::text) filter(where selected_choice_id is not null),'{}') into answers from public.exam_answers where exam_attempt_id=a.id;
 return jsonb_build_object('questions',rows,'answers',answers);
end $$;

-- Only grading and migration code can rebuild the derived ranking cache.
create or replace function public.exam_rebuild_rankings(p_session_id uuid) returns void
language sql security definer set search_path=public as $$
 insert into public.exam_rankings(exam_session_id,student_id,exam_score,speed_points,violation_penalty,overall_score,rank_number,remarks)
  select p_session_id,x.student_id,x.percentage_score,0,0,x.percentage_score,
   row_number() over(order by x.percentage_score desc,x.completion_seconds,x.violation_count,x.id),
   case when x.percentage_score>=75 then 'Passed' else 'Needs improvement' end
  from public.exam_attempts x where x.exam_session_id=p_session_id and x.status='completed'
  on conflict(exam_session_id,student_id) do update set exam_score=excluded.exam_score,speed_points=excluded.speed_points,violation_penalty=excluded.violation_penalty,overall_score=excluded.overall_score,rank_number=excluded.rank_number,remarks=excluded.remarks;
$$;
revoke all on function public.exam_rebuild_rankings(uuid) from public,anon,authenticated;

create or replace function public.exam_submit_answers(p_token text,p_attempt_id uuid,p_answers jsonb,p_finalize boolean default true)
returns jsonb language plpgsql security definer set search_path=public as $$
declare actor public.exam_access_tokens%rowtype; a public.exam_attempts%rowtype; s public.exam_sessions%rowtype;
 p record; pair record; choice uuid; correct boolean; raw integer:=0; total integer:=0; pct numeric; seconds integer;
begin
 actor:=public.exam_actor(p_token);
 select * into a from public.exam_attempts where id=p_attempt_id and student_id=actor.actor_id;
 if not found or actor.actor_role<>'student' then raise exception 'This attempt does not belong to you.' using errcode='42501'; end if;
 select * into s from public.exam_sessions where id=a.exam_session_id for share;
 select * into a from public.exam_attempts where id=p_attempt_id and student_id=actor.actor_id for update;
 if a.status='completed' then return to_jsonb(a); end if;
 if a.status<>'in_progress' then raise exception 'This attempt can no longer be submitted.'; end if;
 if s.status<>'active' or (s.ends_at is not null and s.ends_at+interval '10 seconds'<=now()) then raise exception 'Exam is paused or has ended.'; end if;
 if now()>a.started_at+make_interval(mins=>s.duration_minutes)+interval '10 seconds' then raise exception 'The attempt time limit has elapsed.'; end if;
 if jsonb_typeof(p_answers) is distinct from 'object' then raise exception 'Invalid answer submission.'; end if;
 for pair in select * from jsonb_each_text(p_answers) loop
  if not exists(select 1 from public.exam_attempt_papers where attempt_id=a.id and question_id=pair.key::uuid) then raise exception 'Answer references an unassigned question.'; end if;
  if pair.value is not null and not exists(select 1 from public.exam_choices where id=pair.value::uuid and exam_question_id=pair.key::uuid) then raise exception 'Answer choice does not belong to the question.'; end if;
 end loop;
 if not exists(select 1 from public.exam_attempt_papers where attempt_id=a.id) then raise exception 'Open your assigned exam paper before submitting.'; end if;
 for p in select ap.question_id,q.points,k.correct_choice_id from public.exam_attempt_papers ap join public.exam_questions q on q.id=ap.question_id join public.exam_answer_keys k on k.question_id=q.id where ap.attempt_id=a.id loop
  choice:=(p_answers->>p.question_id::text)::uuid; correct:=coalesce(choice=p.correct_choice_id,false);
  total:=total+p.points; if correct then raw:=raw+p.points; end if;
  insert into public.exam_answers(exam_attempt_id,exam_question_id,selected_choice_id,is_correct,points_awarded,answered_at)
   values(a.id,p.question_id,choice,p_finalize and correct,case when p_finalize and correct then p.points else 0 end,now())
   on conflict(exam_attempt_id,exam_question_id) do update set selected_choice_id=excluded.selected_choice_id,is_correct=excluded.is_correct,points_awarded=excluded.points_awarded,answered_at=excluded.answered_at;
 end loop;
 if not p_finalize then return jsonb_build_object('saved',true); end if;
 pct:=case when total>0 then raw*100.0/total else 0 end;
 seconds:=greatest(0,extract(epoch from now()-a.started_at)::integer);
 update public.exam_attempts set status='completed',raw_score=raw,total_points=total,percentage_score=pct,exam_score=pct,submitted_at=now(),ended_at=now(),completion_seconds=seconds where id=a.id returning * into a;
 perform pg_advisory_xact_lock(hashtextextended(s.id::text,3));
 perform public.exam_rebuild_rankings(s.id);
 return to_jsonb(a);
end $$;
-- Saving reusable content and creating its session is atomic.
create or replace function public.exam_create_with_pool(p_token text,p_offering_id uuid,p_content jsonb,p_settings jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare subject uuid; saved jsonb;
begin
 select subject_id into subject from public.subject_offerings where id=p_offering_id;
 if subject is null then raise exception 'Class not found.'; end if;
 saved:=public.exam_library_command(p_token,subject,'save_template',p_content);
 return public.exam_create_from_template(p_token,(saved->>'id')::uuid,p_offering_id,p_settings);
end $$;
revoke all on function public.exam_create_with_pool(text,uuid,jsonb,jsonb) from public;
grant execute on function public.exam_create_with_pool(text,uuid,jsonb,jsonb) to anon,authenticated;

-- Teacher/admin answer review uses authenticated exam access, never a public key column.
create or replace function public.exam_review_keys(p_token text,p_session_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare a public.exam_access_tokens%rowtype; owner uuid; result jsonb;
begin
 a:=public.exam_actor(p_token);
 select teacher_id into owner from public.exam_sessions where id=p_session_id;
 if owner is null or (a.actor_role<>'admin' and (a.actor_role<>'teacher' or a.actor_id<>owner)) then raise exception 'You cannot review this exam.' using errcode='42501'; end if;
 select coalesce(jsonb_object_agg(k.question_id::text,k.correct_choice_id::text),'{}') into result from public.exam_answer_keys k join public.exam_questions q on q.id=k.question_id where q.exam_session_id=p_session_id;
 return result;
end $$;
do $$ declare f text; begin
 foreach f in array array['exam_access_sign_in(text,text,text,text)','exam_library_command(text,uuid,text,jsonb)','exam_create_from_template(text,uuid,uuid,jsonb)','exam_student_attempt(text,uuid)','exam_student_paper(text,uuid)','exam_submit_answers(text,uuid,jsonb,boolean)','exam_review_keys(text,uuid)'] loop
  execute 'revoke all on function public.'||f||' from public';
  execute 'grant execute on function public.'||f||' to anon,authenticated';
 end loop;
end $$;

create or replace function public.exam_access_sign_out(p_token text) returns void
language sql security definer set search_path=public,extensions as $$
 delete from public.exam_access_tokens where token_hash=encode(extensions.digest(p_token,'sha256'),'hex');
$$;
revoke all on function public.exam_access_sign_out(text) from public;
grant execute on function public.exam_access_sign_out(text) to anon,authenticated;

-- Preserve usable legacy exams as PRIVATE templates, including their original keys.
-- Invalid old pools are skipped intact rather than fabricating missing answers.
do $$ declare s record; pool jsonb; tid uuid; begin
 for s in select e.*,o.subject_id from public.exam_sessions e join public.subject_offerings o on o.id=e.subject_offering_id
   where e.template_id is null and not exists(select 1 from public.exam_templates t where t.legacy_session_id=e.id) loop
  select jsonb_agg(jsonb_build_object('text',q.question_text,'points',q.points,'topic','','difficulty','medium',
    'choices',(select jsonb_agg(c.choice_text order by c.choice_order,c.id) from public.exam_choices c where c.exam_question_id=q.id),
    'correct_index',(select (array_position(array_agg(c.id order by c.choice_order,c.id),k.correct_choice_id)-1) from public.exam_choices c where c.exam_question_id=q.id)) order by q.question_order,q.id)
    into pool from public.exam_questions q join public.exam_answer_keys k on k.question_id=q.id where q.exam_session_id=s.id;
  if pool is null or jsonb_array_length(pool)<>(select count(*) from public.exam_questions where exam_session_id=s.id) then continue; end if;
  begin
   perform public.exam_validate_pool(pool);
   insert into public.exam_templates(subject_id,author_id,title,pool,questions_per_student,shuffle_questions,shuffle_choices,legacy_session_id)
    values(s.subject_id,s.teacher_id,s.exam_title,pool,jsonb_array_length(pool),false,false,s.id) returning id into tid;
   update public.exam_sessions set template_id=tid where id=s.id;
  exception when others then raise notice 'Legacy exam % kept without a reusable template: %',s.id,sqlerrm;
  end;
 end loop;
end $$;

-- A client may report a proximity termination, but cannot reopen a terminal attempt.
create or replace function public.exam_attempt_terminal_guard() returns trigger language plpgsql as $$
begin
 if current_user in ('anon','authenticated') and old.status in ('completed','auto_ended','flagged') and new.status is distinct from old.status then
  raise exception 'A finished exam attempt cannot be reopened.';
 end if;
 return new;
end $$;
drop trigger if exists exam_attempt_terminal_guard on public.exam_attempts;
create trigger exam_attempt_terminal_guard before update on public.exam_attempts for each row execute function public.exam_attempt_terminal_guard();
create or replace function public.exam_delete_session(p_token text,p_session_id uuid) returns void
language plpgsql security definer set search_path=public as $$
declare a public.exam_access_tokens%rowtype; s public.exam_sessions%rowtype;
begin
 a:=public.exam_actor(p_token);
 select * into s from public.exam_sessions where id=p_session_id for update;
 if not found then return; end if;
 if a.actor_role<>'admin' and (a.actor_role<>'teacher' or s.teacher_id<>a.actor_id) then raise exception 'You cannot delete this exam.' using errcode='42501'; end if;
 delete from public.exam_answers where exam_attempt_id in (select id from public.exam_attempts where exam_session_id=s.id);
 delete from public.exam_attempt_papers where attempt_id in (select id from public.exam_attempts where exam_session_id=s.id);
 delete from public.exam_choices where exam_question_id in (select id from public.exam_questions where exam_session_id=s.id);
 delete from public.exam_questions where exam_session_id=s.id;
 delete from public.exam_rankings where exam_session_id=s.id;
 delete from public.exam_proximity_logs where exam_session_id=s.id;
 delete from public.exam_alerts where exam_session_id=s.id;
 delete from public.exam_attempts where exam_session_id=s.id;
 delete from public.exam_sessions where id=s.id;
end $$;
revoke all on function public.exam_delete_session(text,uuid) from public;
grant execute on function public.exam_delete_session(text,uuid) to anon,authenticated;
-- Clearing a student's history hides it instead of deleting the attempt and enabling a retake.
alter table public.exam_attempts add column if not exists hidden_by_student boolean not null default false;
create or replace function public.exam_hide_student_history(p_token text,p_offering_id uuid) returns void
language plpgsql security definer set search_path=public as $$
declare a public.exam_access_tokens%rowtype;
begin
 a:=public.exam_actor(p_token);
 if a.actor_role<>'student' then raise exception 'Student access is required.'; end if;
 update public.exam_attempts set hidden_by_student=true where student_id=a.actor_id
  and status in ('completed','auto_ended','flagged') and exam_session_id in (select id from public.exam_sessions where subject_offering_id=p_offering_id);
end $$;
revoke all on function public.exam_hide_student_history(text,uuid) from public;
grant execute on function public.exam_hide_student_history(text,uuid) to anon,authenticated;

create or replace function public.exam_clear_rankings(p_token text,p_offering_id uuid default null,p_session_id uuid default null) returns void
language plpgsql security definer set search_path=public as $$
declare a public.exam_access_tokens%rowtype; offering uuid; owner uuid;
begin
 a:=public.exam_actor(p_token);
 offering:=p_offering_id;
 if p_session_id is not null then select subject_offering_id into offering from public.exam_sessions where id=p_session_id; end if;
 select teacher_id into owner from public.subject_offerings where id=offering;
 if owner is null or (a.actor_role<>'admin' and (a.actor_role<>'teacher' or a.actor_id<>owner)) then raise exception 'You cannot clear these rankings.' using errcode='42501'; end if;
 delete from public.exam_rankings where (p_session_id is not null and exam_session_id=p_session_id)
  or (p_session_id is null and exam_session_id in (select id from public.exam_sessions where subject_offering_id=offering));
end $$;
revoke all on function public.exam_clear_rankings(text,uuid,uuid) from public;
grant execute on function public.exam_clear_rankings(text,uuid,uuid) to anon,authenticated;
-- Preserve legacy completed results in the server-derived ranking cache.
do $$ declare sid uuid; begin
 for sid in select distinct exam_session_id from public.exam_attempts where status='completed' loop
  perform public.exam_rebuild_rankings(sid);
 end loop;
end $$;
notify pgrst,'reload schema';
commit;
