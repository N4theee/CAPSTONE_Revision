# Proxamity: manual exam-feature test scripts

Subject: **DRAFT-11-ICT-04 — Life and Career Skills**  
Workbook: **life-and-career-skills-50-questions.xlsx**  
Question IDs: **Q01–Q50**  
Main trial: **10 questions per student, 1 point each, both shuffles ON**

These are manual actions to perform in the app, not SQL scripts to paste into Supabase. Your database migration is already applied. Use separate test accounts and test exams.

## Before starting

- Rebuild/install the updated app on the teacher and student phones. Adding the file picker requires a full rebuild; hot reload alone is insufficient.
- Sign out and back in on the updated apps. If prompted to sign in to exams, use that person's own account.
- Use an updated Android/iOS teacher app for live exam broadcasting. Web can prepare/import/save templates but cannot broadcast the BLE beacon.
- For the full comparison test, prepare one teacher phone and two separate student phones. Grant Bluetooth permissions, turn Bluetooth on, keep the phones nearby, and keep the teacher app visible and unlocked.
- Teacher A must have an active class for **DRAFT-11-ICT-04**. Students A and B must be enrolled in that class.
- For sharing tests, Teacher B needs an active assignment to the **same subject**, usually in another class section. Teacher C needs an assignment to a different subject and no assignment to ICT-04. If these accounts are unavailable, record the related tests as NOT RUN.
- Use 20-minute sessions and a 60-second proximity grace for the normal trial. Leave the existing RSSI setting unchanged. The separate timer test uses 1 minute.
- Keep the original workbook unchanged. Make separate copies for invalid-file tests.
- Keep the answer key with the teacher/tester. It is a functional test pool, not an approved official assessment.

**Important:** students' answer letters can be shuffled. Match a question's Q-number to the **correct answer text** on Answer Key. Do not select the workbook's original A/B/C/D letter blindly.

For every test, record: Case ID, PASS/FAIL/NOT RUN, actual result, test account labels, exam code, device/OS, and screenshot reference. Do not record passwords.

## TC01 — Setup and subject match

1. Log in as Teacher A.
2. Open the class for **DRAFT-11-ICT-04**.
3. Open **Exam sessions → Subject question bank & templates**.
4. Open the workbook in Excel and check Questions!A2:A51.

**Expected:** the app subject and all 50 Subject Code cells match DRAFT-11-ICT-04. The library opens without a missing-setup or permission error. The workbook has 50 question rows, four choices per row, and numeric Points of 1.

## TC02 — Preview and cancel without saving

1. In the subject library, open **Question bank**.
2. Click **Import Excel questions** and select the original workbook.
3. Review the 50-question preview. Expand a few questions and inspect their choices and correct-answer markers.
4. Click **Cancel**.

**Expected:** all 50 rows are valid and confirmation is enabled, but cancellation adds no questions and creates no exam/session/template.

## TC03 — Import the 50-question bank

1. In Question bank, leave **Share imported questions with subject teachers** ON.
2. Import the original workbook again.
3. Confirm **Import 50 questions**.
4. Check the success message, question text, points, and next page.

**Expected on the first import by this teacher:** 50 questions added and 0 existing questions skipped. The bank uses 25-row pages. Q-numbers may appear in a different bank order; they need not be sorted numerically.

**If you already imported this kit:** 0 added and 50 skipped is correct. Existing unrelated questions can mean more than two total bank pages.

## TC04 — Reimport without duplicates

1. Repeat the same bank import using Teacher A and the unchanged workbook.
2. Confirm the preview.

**Expected:** 0 added and 50 existing questions skipped. The same author's bank does not gain another 50 copies. Existing questions retain their content and sharing setting.

## TC05 — Reuse bank questions across pages

1. Open **Create Exam Session → Choose from question bank**.
2. Select one question on the first page, then select a different question on the next page.
3. Click **Use 2 selected questions**.
4. Enter title **TEST ICT04 BANK PICK** and Questions per student **2**.
5. Click **Save template only**.

**Expected:** both selected questions reach the editor, including the first-page selection. A reusable two-question template is saved. No live session or Bluetooth broadcast starts.

## TC06 — Save the full 50-question reusable template

1. Open a fresh **Create Exam Session** screen.
2. Enter title **TEST ICT04 50-TO-10**.
3. Click **Import Excel**, choose the original workbook, and confirm the valid preview.
4. Confirm **Question pool: 50 items**.
5. Set **Questions per student = 10**.
6. Set **Shuffle question order = ON**, **Shuffle answer choices = ON**, and **Share template and questions with subject teachers = ON**.
7. Click **Save template only**, then return to the subject library.

**Expected:** the template appears as 10 of 50 questions. Saving a template does not create an exam code or start BLE. Questions already in this author's bank are not duplicated.

## TC07 — Reuse the template and start a live test exam

1. On Teacher A's phone, open a fresh **Create Exam Session**.
2. Choose **Reuse exam template → TEST ICT04 50-TO-10 → Use template**.
3. Change the title to **TEST ICT04 LIVE A**.
4. Confirm the 50-question pool, draw count 10, both shuffles ON, duration 20 minutes, and grace 60 seconds.
5. Create the exam for immediate use, with no future schedule.
6. Confirm Bluetooth is ready before giving its code to the student testers.

**Expected:** a new session/code is created and its content is also saved as a reusable template. The original TEST ICT04 50-TO-10 template remains unchanged. If BLE startup fails, the saved session remains available for retry through Exam Active; do not create duplicate sessions to retry it.

## TC08 — Two students receive valid randomized papers

1. Keep Teacher A's beacon active and the phones nearby.
2. Students A and B open the correct subject, enter the same exam code, pass proximity checking, and open the exam.
3. On each phone, record the ten Q-numbers in order and the displayed choice order for two questions.

**Expected:** each student receives exactly 10 unique questions from Q01–Q50, not all 50. Each paper totals 10 possible points. Question/choice order generally differs between students. Shared questions between students are allowed; randomization does not guarantee disjoint papers.

An identical question set on two attempts is not alone a failure. If repeated fresh test sessions consistently produce identical papers with both shuffles ON, record it for investigation. Do not expect a fresh draw when reopening the same attempt.

## TC09 — Saved paper and answers survive reopening

1. On Student A's phone, answer three questions and record the selected answer texts.
2. With internet connected, wait about three seconds for autosave; wait longer if the connection is slow.
3. Return to monitoring and reopen the exam.
4. If the in-app check passes, briefly close and reopen the student app, then join the same active exam again using the same account/phone.

**Expected:** the same ten Q-numbers, question order, and choice order return. Previously saved choices remain selected. The teacher sees one attempt for that student. Reopening must not restart the attempt timer or draw another paper.

Keep the teacher phone broadcasting throughout this test.

## TC10 — Offline answers can be retried without changing the paper

1. On an in-progress student paper, turn off that student's internet connection while leaving Bluetooth on.
2. Change an answer and wait for the save attempt.
3. Observe the autosave warning; keep the exam screen open.
4. Restore internet well before the deadline, then tap/change an answer again to trigger saving, or submit the current answers.
5. After a successful save, reopen the paper if it has not yet been submitted.

**Expected:** the app reports that answers are not saved while offline. It does not silently claim a successful save or change the selected paper. After a successful retry, current selections are retained. Do not expect an unsaved offline change to survive closing the app before reconnection.

## TC11 — Verify exact scores with the answer key

1. For Student A's ten selected Q-numbers, use the workbook Answer Key to choose all ten correct **answer texts** in the app.
2. Submit and confirm.
3. For Student B, answer exactly seven selected questions correctly and deliberately choose a different, wrong answer text on exactly three questions.
4. Submit and confirm.
5. Review results in teacher monitoring/history/rankings and, if needed, admin Attempt Logs filtered to this exam.

**Expected:** Student A = **10/10, 100%**; Student B = **7/10, 70%**. Rankings place the higher percentage first. Scores are based on each assigned ten questions, not a denominator of 50. Shuffled answer letters do not change grading.

**Optional blank test:** use a third enrolled student, or a NEW exam session with an existing student. Leave every question unanswered and confirm **Submit anyway**. Expected result: **0/10, 0%**. Do not try to create another attempt in a session the student already finished.

## TC12 — Completed attempts cannot be reopened or redrawn

1. After submission, try to open/join the same exam again.
2. Reload the app and check the recorded result.
3. Use **Clear exam history** for that student's class, then try the same exam code again.
4. Check teacher/admin records.

**Expected:** the result stays fixed and no second attempt or fresh paper is created. Clearing student history hides terminal entries from that student's view; it preserves the teacher's academic records and does not grant a retake. Existing active attempts are not erased by the history action.

## TC13 — Another teacher of the same subject reuses the template

1. Finish/end Teacher A's live test before borrowing that phone for another teacher, if you do not have a second teacher phone.
2. Log in as Teacher B, assigned to the same subject in their own class.
3. Open the subject library and find **TEST ICT04 50-TO-10**.
4. Use a copy, change its title to **TEST ICT04 LIVE B**, and edit one question in the copied draft.
5. Create the exam in Teacher B's class. Record its code, then end it after verification.
6. Check Teacher A's original template and earlier results.

**Expected:** Teacher B can reuse the shared subject template. The new session has its own code, teacher, class and results. The edited copy does not change Teacher A's template, earlier student papers or 100%/70% results.

## TC14 — Private templates and private bank questions

1. As Teacher A, load a template into a new draft, title it **TEST ICT04 PRIVATE**, turn sharing OFF, and use **Save template only**.
2. As Teacher B, refresh the same subject's template directory.

**Expected:** Teacher B cannot see TEST ICT04 PRIVATE. Shared templates remain available. Making a template private does not unshare bank questions that were already shared earlier.

**Optional private-bank check:** make a COPY of the workbook, keep only the first question row, and change its Question text to start with **PRIVATE CHECK** so it is a new question. Teacher A imports that copy in Question bank with sharing OFF. Search for PRIVATE CHECK as Teacher A and Teacher B. Expected: A can see it; B cannot. Keep this edited copy separate from the 50-question scoring workbook.

## TC15 — Subject isolation

1. Log in as Teacher C, who has no active assignment to DRAFT-11-ICT-04.
2. Open a different subject that Teacher C actually handles.
3. Check its bank/templates for Teacher A's ICT04 test titles.
4. Attempt to import the unchanged ICT04 workbook under that other subject.

**Expected:** the ICT04 content is not listed in the other subject's library. The import preview reports the subject-code mismatch and blocks confirmation. No questions are added to the wrong subject.

## TC16 — Invalid Excel input is blocked

For each variation below, make a separate COPY of the original file and test it in a fresh, empty creation draft. Select the file, inspect the preview, and cancel. Do not repeatedly import into an editor that already contains all 50 questions, because its existing-question checks would mask the specific error being tested.

- Change **A2** to a different subject code: subject mismatch reported.
- Clear **C2**: missing choice reported.
- Copy **C2** into **D2**: duplicate choices reported.
- Change **G2** to **E**: correct answer must be A–D.
- Change **H2** to **0**: points must be 1–100.
- Copy **B2** into **B3**: duplicate question text reported at the affected row.
- Enter the actual Excel formula **=1+1** in **B2**, rather than plain text: formula rejected even if Excel displays its calculated value.
- Rename **G1** from Correct Answer to another name: missing required header reported.

**Expected for every variation:** errors are visible and import confirmation is disabled. No partial questions, template or live exam is saved. The workbook row number must identify the affected row where applicable. Other correct rows do not make an invalid file importable.

## TC17 — Invalid draw counts and unequal points

1. Load the valid 50-question pool in a new draft with a test title.
2. Set Questions per student to **51**, then try to save a template.
3. Repeat with **0**.
4. Set the count to **10**, change one question to **2 points** while the others remain 1, and try saving again.
5. Restore all points to 1 and save with count 10.

**Expected:** counts 51 and 0 are rejected. The mixed-point subset is rejected to keep all students' possible totals equal. Correcting the pool allows saving. Blank draw count means all pool questions; it does not automatically mean 10.

## TC18 — Pause, resume and teacher end

1. Use a NEW test session with a 20-minute duration and 60-second grace. Join Students A and B before pausing.
2. Teacher A pauses it. During a brief pause, Student A tries to submit and confirms the prompt.
3. Resume within about ten seconds, before proximity grace can expire, and let Student A submit.
4. End the session while Student B still has an in-progress paper, then have Student B try to continue/submit.

**Expected:** submission is blocked while paused, works after resume while time remains, and is blocked after the teacher ends the session. A blocked request must not fabricate a score. Pausing does not extend the original attempt deadline. The app may navigate a student back when it detects the ended session.

## TC19 — One-minute timer and automatic submission

1. End any other live session on that teacher phone.
2. Create a NEW test exam from the 50-question template with count 10, both shuffles ON, and duration **1 minute**. Do not set an earlier scheduled end time.
3. Join with a student and immediately open Take exam.
4. Use the answer key to answer exactly four assigned questions correctly; leave six blank.
5. Keep the student exam screen open, internet connected, and phones in range until the countdown reaches zero.

**Expected:** the countdown is based on the original attempt start and the app attempts automatic submission. A successful submission of those four correct answers scores **4/10, 40%**. Reloading/rejoining does not grant a fresh minute. Server time enforces the limit, with a short transport grace; an offline/background app is not guaranteed to submit itself at the deadline.

## TC20 — Device reset invalidates exam access (optional integration test)

Use only a disposable student test account and a spare or deliberately released test phone.

1. Start a NEW exam and let the test student join and save two answers.
2. Record that student's Q-numbers and current phone ID.
3. In admin **Device Management**, reset that student's device with reason **Broken phone**, your admin password, and explanation **TEST LETTER 001**.
4. Keep the old student phone online/in the foreground and allow about 20 seconds for session checking.
5. Log the student into an available replacement phone. Rejoin the same exam if it is still active and within the original deadline.
6. Inspect reset history.

**Expected:** the old login loses access after checking with the server. The replacement phone can bind to the account. The original attempt, selected paper and saved answers are retained; the reset does not create a retake, reset time or erase academic records. History records the verified admin, student/device, reason, time and TEST LETTER 001. No active-exam approval restriction is imposed by the app.

An offline old phone cannot receive an immediate sign-out. Do not use another student's still-bound phone as the replacement without explicitly releasing it after that student's tests are complete.

## TC21 — Deleting a test session preserves reusable content

1. Capture the results you need, and end the live test session.
2. In admin **Exams**, choose that clearly named TEST session.
3. Open Delete exam and cancel once. Confirm the session and results remain.
4. Delete it again, confirming the permanent deletion. Sign in to exam access if prompted.
5. Return to the teacher's subject library.

**Expected:** cancellation changes nothing. Confirmed deletion removes that live session and its related questions, attempts, answers, logs and rankings. The independently saved reusable template and bank questions remain available. Reusing a retained template creates a NEW session/code, not the deleted results.

Delete only test sessions. This is intentionally irreversible.

## TC22 — Attendance regression check

1. End/cancel all test exams and stop the teacher's exam beacon.
2. Start a normal attendance session for the test class.
3. Let an enrolled student mark attendance nearby, then attempt to mark it again.
4. Check the teacher's attendee list and history.

**Expected:** normal BLE attendance still works and the session has one attendance record per student. Device binding, enrollments and previous academic records remain intact. Attendance broadcasting should not replace an exam beacon that is still owned by a running exam.

## Suggested order and completion record

Run **TC01–TC12** for the main import/randomization/grading trial, then **TC13–TC22** for sharing, negative tests and integration checks. End the current live exam before starting another on the same teacher phone. Use a new exam code for every test that needs a fresh attempt.

Copy this record for each case:

```text
Case ID:
Outcome: PASS / FAIL / NOT RUN
Tester and date:
Account labels:
Device models / OS:
Exam title and code:
Expected result:
Actual result:
Screenshot / evidence:
Notes or issue to fix:
```

Do not mark a case PASS until you perform it on the deployed app. Automated local tests do not establish a real-phone result for this manual trial.
