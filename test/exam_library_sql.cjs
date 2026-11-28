// Runs isolated PostgreSQL; never connects to Supabase.
// node test/exam_library_sql.cjs <absolute path to @electric-sql/pglite>
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const runtime=path.resolve(process.argv[2]);
const {PGlite}=require(runtime),{pgcrypto}=require(path.join(runtime,'dist/contrib/pgcrypto.cjs'));
const sql=n=>fs.readFileSync(path.join(__dirname,'../supabase',n),'utf8');
(async()=>{
 const db=new PGlite({extensions:{pgcrypto}});
 await db.exec(`create publication supabase_realtime; create schema extensions; create role anon;create role authenticated;
  grant usage on schema public,extensions to anon,authenticated;`);
 await db.exec(sql('NEW_PROJECT_SETUP.sql'));
 await db.exec(`grant select,insert,update,delete on all tables in schema public to anon,authenticated;
  insert into public.teachers(full_name,email,password_hash) select 'Teacher '||n,'teacher'||n,extensions.crypt('test-password',extensions.gen_salt('bf')) from generate_series(1,3)n;
  insert into public.subjects(subject_code,subject_title) values('MATH','Mathematics'),('SCI','Science');
  insert into public.sections(section_name) values('Class A'),('Class B'),('Class C');
  insert into public.subject_offerings(teacher_id,subject_id,section_id,beacon_uuid,beacon_name)
   select t.id,s.id,c.id,'12345678-1234-1234-1234-123456789012','EXAM' from public.teachers t,public.subjects s,public.sections c
   where (t.email='teacher1' and s.subject_code='MATH' and c.section_name='Class A')
    or (t.email='teacher2' and s.subject_code='MATH' and c.section_name='Class B')
    or (t.email='teacher3' and s.subject_code='SCI' and c.section_name='Class C');`);
 const teachers=(await db.query('select * from public.teachers order by email')).rows;
 const subjects=(await db.query('select * from public.subjects order by subject_code')).rows;
 const offerings=(await db.query('select o.*,t.email from public.subject_offerings o join public.teachers t on t.id=o.teacher_id order by t.email')).rows;
 const legacy=(await db.query(`insert into public.exam_sessions(subject_offering_id,teacher_id,exam_title,exam_code,ble_uuid,status)
  values($1,$2,'Legacy quiz','LEGACY-1','beacon','active') returning id`,[offerings[0].id,teachers[0].id])).rows[0].id;
 const legacyQ=(await db.query(`insert into public.exam_questions(exam_session_id,question_text,points,question_order) values($1,'Legacy question',1,1) returning id`,[legacy])).rows[0].id;
 for(let i=0;i<4;i++)await db.query('insert into public.exam_choices(exam_question_id,choice_text,is_correct,choice_order) values($1,$2,$3,$4)',[legacyQ,`Legacy ${i}`,i===2,i+1]);
 const oldStudent=(await db.query('select public.register_student($1,$2,$3,$4,$5,$6) id',['legacy-student','Legacy Student','legacy-student','test-password','legacy-phone','Legacy phone'])).rows[0].id;
 const oldAttempt=(await db.query("insert into public.exam_attempts(exam_session_id,student_id,status,raw_score,total_points,percentage_score,exam_score,submitted_at) values($1,$2,'completed',1,1,100,100,now()) returning id",[legacy,oldStudent])).rows[0].id;
 await db.exec(sql('device_management.sql'));
 await db.exec(sql('exam_library.sql'));
 await db.exec(sql('exam_library.sql'));
 assert.equal((await db.query('select count(*)::int n from public.exam_templates where legacy_session_id=$1',[legacy])).rows[0].n,1);
 assert.equal((await db.query('select count(*)::int n from public.exam_answer_keys where question_id=$1',[legacyQ])).rows[0].n,1);
 assert.equal((await db.query('select count(*)::int n from public.exam_choices where is_correct')).rows[0].n,0);
 assert.equal(Number((await db.query('select percentage_score from public.exam_attempts where id=$1',[oldAttempt])).rows[0].percentage_score),100);
 assert.equal(Number((await db.query('select exam_score from public.exam_rankings where exam_session_id=$1 and student_id=$2',[legacy,oldStudent])).rows[0].exam_score),100);
 const signIn=async(role,name,device=null)=>(await db.query('select public.exam_access_sign_in($1,$2,$3,$4) data',[role,name,'test-password',device])).rows[0].data.token;
 const tokens=[];for(let i=1;i<=3;i++)tokens.push(await signIn('teacher',`teacher${i}`));
 const command=async(token,subject,action,data={})=>(await db.query('select public.exam_library_command($1,$2,$3,$4::jsonb) data',[token,subject,action,JSON.stringify(data)])).rows[0].data;
 const questions=Array.from({length:50},(_,i)=>({text:`Question ${i+1}`,points:1,choices:[`A ${i}`,`B ${i}`,`C ${i}`,`D ${i}`],correct_index:i%4,topic:'Arithmetic',difficulty:'medium'}));
 const content={title:'50-question pool',questions,questions_per_student:10,shared:true,shuffle_questions:true,shuffle_choices:true};
 await db.exec('set role anon');
 await assert.rejects(()=>command(tokens[2],subjects[0].id,'templates'),/assigned subjects/);
 await assert.rejects(()=>command('forged',subjects[0].id,'templates'),/access expired/);
 for(const t of ['exam_answer_keys','exam_templates','subject_question_bank','exam_access_tokens','exam_attempt_papers','exam_answers'])await assert.rejects(()=>db.exec(`select * from public.${t}`),/permission denied/);
 const template=await command(tokens[0],subjects[0].id,'save_template',content);
 assert.equal(template.added,50);
 const repeated=await command(tokens[0],subjects[0].id,'import',{questions,shared:true});
 assert.deepEqual(repeated,{added:0,duplicates:50});
 const secondTeacher=await command(tokens[1],subjects[0].id,'template',{id:template.id});
 assert.equal(secondTeacher.pool.length,50);
 const own=await command(tokens[0],subjects[0].id,'save_template',{...content,title:'Private',shared:false});
 await assert.rejects(()=>command(tokens[1],subjects[0].id,'template',{id:own.id}),/not available/);
 await assert.rejects(()=>command(tokens[0],subjects[0].id,'save_template',{...content,questions_per_student:51}),/fit the available pool/);
 await assert.rejects(()=>command(tokens[0],subjects[0].id,'save_template',{...content,questions:[{...questions[0],points:2},...questions.slice(1)]}),/equal points/);
 await assert.rejects(()=>command(tokens[0],subjects[0].id,'import',{questions:[questions[0],questions[0]]}),/duplicate/);
 await assert.rejects(()=>command(tokens[0],subjects[0].id,'import',{questions:[{...questions[0],correct_index:8}]}),/correct answer/);
 const create=async(token,tid,offering)=>(await db.query('select public.exam_create_from_template($1,$2,$3,$4::jsonb) data',[token,tid,offering,JSON.stringify({duration_minutes:60})])).rows[0].data;
 await assert.rejects(()=>create(tokens[1],template.id,offerings[0].id),/not assigned/);
 const session=await create(tokens[0],template.id,offerings[0].id);
 const reused=await create(tokens[1],template.id,offerings[1].id);
 assert.notEqual(session.id,reused.id);assert.notEqual(session.exam_code,reused.exam_code);
 assert.equal(session.status,'scheduled');
 await db.query('update public.exam_sessions set status=$1 where id=$2',['active',session.id]);
 await db.exec('reset role');
 const students=[];
 for(let i=1;i<=8;i++){
  const id=(await db.query('select public.register_student($1,$2,$3,$4,$5,$6) id',[`s${i}`,`Student ${i}`,`student${i}`,'test-password',`phone${i}`,'Test phone'])).rows[0].id;
  await db.query('select * from public.app_student_login_with_device($1,$2,$3,$4,$5)',[`student${i}`,'test-password',`phone${i}`,'Test phone',`fp${i}`]);
  await db.query('insert into public.student_subject_enrollments(student_id,subject_offering_id) values($1,$2)',[id,offerings[0].id]);
  students.push({id,token:await signIn('student',`student${i}`,`phone${i}`)});
 }
 await db.exec('set role anon');
 const attempt=async(token,sid=session.id)=>(await db.query('select public.exam_student_attempt($1,$2) data',[token,sid])).rows[0].data;
 const paper=async(token,id)=>(await db.query('select public.exam_student_paper($1,$2) data',[token,id])).rows[0].data;
 const submit=async(token,id,answers,finalize=true)=>(await db.query('select public.exam_submit_answers($1,$2,$3::jsonb,$4) data',[token,id,JSON.stringify(answers),finalize])).rows[0].data;
 const attempts=[],papers=[];
 for(const student of students){
  const a=await attempt(student.token);attempts.push(a);
  const p=await paper(student.token,a.id);papers.push(p);
  assert.equal(p.questions.length,10);assert.equal(new Set(p.questions.map(q=>q.id)).size,10);
  assert.equal(JSON.stringify(p).includes('correct'),false);
  assert.deepEqual(await paper(student.token,a.id),p);
  assert.equal((await attempt(student.token)).id,a.id);
  for(const q of p.questions){assert.equal(q.choices.length,4);assert.deepEqual(q.choices.map(c=>c.choice_order),[1,2,3,4]);}
 }
 assert.ok(new Set(papers.map(p=>p.questions.map(q=>q.id).sort().join(','))).size>1);
 await assert.rejects(()=>paper(students[1].token,attempts[0].id),/does not belong/);
 await assert.rejects(()=>command(students[0].token,subjects[0].id,'bank'),/Teacher access/);
 await assert.rejects(()=>db.query('select public.exam_review_keys($1,$2)',[students[0].token,session.id]),/cannot review/);
 await assert.rejects(()=>db.query('select public.exam_review_keys($1,$2)',[tokens[1],session.id]),/cannot review/);
 await assert.rejects(()=>db.query('update public.exam_attempts set percentage_score=100 where id=$1',[attempts[0].id]),/permission denied/);
 await assert.rejects(()=>db.query('update public.exam_questions set question_text=$1 where id=$2',['Forged',papers[0].questions[0].id]),/permission denied/);
 await assert.rejects(()=>db.exec('insert into public.exam_rankings(exam_session_id,student_id) select exam_session_id,student_id from public.exam_attempts limit 1'),/permission denied/);
 const first=papers[0].questions[0];
 await submit(students[0].token,attempts[0].id,{[first.id]:first.choices[0].id},false);
 assert.equal((await paper(students[0].token,attempts[0].id)).answers[first.id],first.choices[0].id);
 const foreign=papers[0].questions[1].choices[0].id;
 await assert.rejects(()=>submit(students[0].token,attempts[0].id,{[first.id]:foreign}),/does not belong/);
 await db.exec('reset role');
 const keys=(await db.query('select * from public.exam_answer_keys')).rows;
 const originalOrders=Object.fromEntries((await db.query('select exam_question_id,array_agg(id order by choice_order,id) ids from public.exam_choices group by exam_question_id')).rows.map(r=>[r.exam_question_id,r.ids]));
 assert.ok(papers.some(p=>p.questions.some(q=>q.choices.map(c=>c.id).join(',')!==originalOrders[q.id].join(','))),'choice IDs are actually shuffled, not just relabelled');

 const answers=Object.fromEntries(papers[0].questions.map(q=>[q.id,keys.find(k=>k.question_id===q.id).correct_choice_id]));
 await db.exec('set role anon');
 const result=await submit(students[0].token,attempts[0].id,answers);
 assert.equal(result.raw_score,10);assert.equal(result.total_points,10);assert.equal(Number(result.percentage_score),100);
 assert.deepEqual(await submit(students[0].token,attempts[0].id,{}),result); // idempotent
 await assert.rejects(()=>db.query('update public.exam_attempts set status=$1 where id=$2',['in_progress',attempts[0].id]),/cannot be reopened/);
 await assert.rejects(()=>db.query('delete from public.exam_attempts where id=$1',[attempts[0].id]),/permission denied/);
 await db.query('select public.exam_hide_student_history($1,$2)',[students[0].token,offerings[0].id]);
 await assert.rejects(()=>attempt(students[0].token),/already finished/);
 await assert.rejects(()=>db.query('select public.exam_delete_session($1,$2)',[students[0].token,session.id]),/cannot delete/);
 await assert.rejects(()=>db.query('select public.exam_delete_session($1,$2)',[tokens[1],session.id]),/cannot delete/);
 await db.query('select public.exam_delete_session($1,$2)',[tokens[1],reused.id]);
 assert.equal((await command(tokens[0],subjects[0].id,'template',{id:template.id})).pool.length,50);
 const prior=(await command(tokens[0],subjects[0].id,'templates')).rows.length;
 await assert.rejects(()=>db.query('select public.exam_create_with_pool($1,$2,$3::jsonb,$4::jsonb)',[tokens[0],offerings[0].id,JSON.stringify({...content,title:'Must roll back'}),JSON.stringify({duration_minutes:0})]),/Duration/);
 assert.equal((await command(tokens[0],subjects[0].id,'templates')).rows.length,prior);

 await db.query('update public.exam_sessions set status=$1 where id=$2',['paused',session.id]);
 await assert.rejects(()=>submit(students[1].token,attempts[1].id,{}),/paused or has ended/);
 await db.query('update public.exam_sessions set status=$1 where id=$2',['active',session.id]);
 await db.exec('reset role');
 await db.query("update public.exam_attempts set started_at=now()-interval '2 hours' where id=$1",[attempts[1].id]);
 await db.exec('set role anon');
 await assert.rejects(()=>submit(students[1].token,attempts[1].id,{}),/time limit/);
 const legacyAttempt=await attempt(students[2].token,legacy);
 assert.equal((await paper(students[2].token,legacyAttempt.id)).questions.length,1);
 assert.deepEqual((await paper(students[2].token,legacyAttempt.id)).questions[0].choices.map(c=>c.id),originalOrders[legacyQ]);
 const copy=await command(tokens[1],subjects[0].id,'save_template',{...content,title:'My independent copy',source_template_id:template.id,questions:questions.map((q,i)=>i? q:{...q,text:'Edited copy question'})});
 assert.notEqual(copy.id,template.id);
 assert.equal((await command(tokens[0],subjects[0].id,'template',{id:template.id})).pool[0].text,'Question 1');
 assert.deepEqual((await paper(students[3].token,attempts[3].id)).questions,papers[3].questions);
 await db.exec('reset role');
 await db.query("update public.exam_access_tokens set expires_at=now()-interval '1 second' where actor_id=$1",[teachers[2].id]);
 await db.exec('set role anon');
 await assert.rejects(()=>command(tokens[2],subjects[1].id,'bank'),/access expired/);
 await db.query('select public.admin_device_management($1,$2,$3,$4,$5,$6,$7,$8)', ['ADMIN-Nath','1234567890','reset_student_device',students[3].id,null,'Broken phone','Approval',0]);
 await assert.rejects(()=>paper(students[3].token,attempts[3].id),/access expired|device login/);
 await db.exec('reset role');
 assert.equal((await db.query('select status from public.exam_attempts where id=$1',[attempts[3].id])).rows[0].status,'in_progress');
 assert.equal((await db.query('select count(*)::int n from public.exam_rankings where exam_session_id=$1',[session.id])).rows[0].n,1);
 await db.close();console.log('Exam SQL checks passed: subject/private sharing, reuse, legacy preservation, 50-to-10 stable sampling, shuffled papers, autosave, protected keys/grades, ownership, atomic grading, deadlines, idempotency and device revocation.');
})().catch(e=>{console.error(e.message);process.exitCode=1;});
