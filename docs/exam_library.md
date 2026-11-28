# Reusable subject exams and randomized student papers

## Deployment

Apply `supabase/exam_library.sql` after the existing exam/question schemas and
`supabase/device_management.sql`. This is an additive migration for an existing
project, not a fresh-install script. Deploy the updated teacher, student and
admin apps together: old versions cannot use client-side grading after this
migration. Do not reapply older scripts that restore public exam write grants.
Use a backup/staging copy before applying to school records.

The migration preserves existing sessions, attempts, scores, attendance and
device bindings. It moves correct-choice IDs into a protected table and clears
the old publicly readable correctness flags. Usable legacy exams become private
reusable templates for their original teacher. Invalid old pools (missing keys,
duplicate question text, invalid choices/points) remain intact but are skipped
as templates; the SQL reports a notice. Completed attempt results are not recalculated; the ranking cache is refreshed from those stored results. Ranking reads never write scores from the client.

## Teacher workflow

Open a subject → **Exam sessions** → **Subject question bank & templates**, or
open **Create Exam Session** directly.

- Every created exam saves a reusable template and its questions in the subject
  bank in the same transaction as creating the session.
- **Save template only** saves content without starting a session or Bluetooth.
- **Reuse exam template** loads a copy of its title, question pool and shuffle
  settings. Confirm replacement of the current editor content. The original is
  unchanged; the saved copy records its source template.
- **Choose from question bank** supports selection across 25-question pages and
  subject-scoped text search. Duplicate question texts in the current editor are
  skipped when adding a selection.
- Sharing is on by default and can be switched off. Private content is visible
  only to its author (and authenticated admin review); shared content is
  accessible only to teachers with an active assignment for the same subject ID.
  Matching a subject code or a section name alone does not grant access.
- Reusing content creates a separate scheduled session with its own exam code,
  teacher, class, BLE beacon settings, attempts and results. The existing beacon
  preparation/start flow remains in charge of activating it.

The teacher can set **Questions per student** to 10 for a pool of 50; blank means
all pool questions. Subset selection is random. **Shuffle question order** and
**Shuffle answer choices** are independent settings. Question overlap between
students remains possible. Random selection is not a guarantee of unique papers
and does not implement topic/difficulty quotas. Equal points are required across
the pool when drawing a subset so all students have the same total possible
score. Topic and difficulty are currently organizational metadata.

## Excel format and preview

Use **Download Excel template**. The `Questions` sheet contains these headers:

`Subject Code`, `Question`, `Choice A`, `Choice B`, `Choice C`, `Choice D`,
`Correct Answer`, `Points`, `Topic`, `Difficulty`.

The separate Instructions sheet is never imported. No example question is
silently included. Each question must have the current subject code, four
nonempty distinct choices and one correct answer A–D. Points must be an integer
from 1–100 (blank defaults to 1). Difficulty is easy/medium/hard (blank defaults
to medium); Topic is optional. Question text is capped at 10000 characters and
choice text at 2000 characters.

Only `.xlsx` is supported, up to 5 MB and 1000 question rows. Legacy `.xls`, Word
documents, password-protected workbooks and formula cells are not supported.
The preview displays original Excel row numbers, validation errors, choices and
correct answers. Any invalid row blocks confirmation. Fix the file and upload
again, or cancel without saving. Duplicate question texts within the file or
current editor are flagged. Reimporting into the bank skips an author's existing
question texts and reports added/skipped counts; existing entries retain their
original content and sharing setting. This avoids silently rewriting questions
already used in exams.

Import in the creation screen adds questions to the current draft; they are
saved only on Save template only/Create. Import in the subject bank saves the
previewed questions after confirmation.

## Student behavior and trusted grading

On joining, the server validates the student account, current device login,
class enrollment and active exam. It creates one attempt and permanently saves
the selected question IDs and answer-choice ordering. Rejoining/refreshing uses
that same paper, with no duplicate questions or redraw. Session questions are
snapshots, so later template copies cannot change an existing paper.

Answers are debounced and saved as selected choice IDs. Returning to the paper
restores saved choices. The UI reports autosave failures, displays remaining
attempt time and tries to submit on expiry. Server time enforces the configured
attempt duration; a 10-second transport grace is allowed. Teacher-ended or paused
sessions reject submissions; offline students should keep the screen open and
contact the teacher if they cannot submit in time. Pause does not extend the
original attempt deadline.

Correct answers, template content and generated paper rows have no direct client
table access. The student's paper response contains no correct-choice flags.
Graded answer rows are also protected to prevent learning keys from classmates'
completed attempts. Submission validates ownership and every question/choice,
locks the attempt, calculates points and percentage on the server, finalizes
answers/attempt/rankings atomically and returns the stored result on retries.
Clients cannot write scores, answers or ranking rows, delete attempts to redraw,
or reopen a terminal attempt. Existing BLE monitoring can still report a
proximity termination; the broader app authentication/proximity policy is not
replaced by this feature.

Exam access uses password-verified, random, expiring tokens (8 hours). Teacher
and admin tokens stay in memory; student tokens use secure storage. Normal
login establishes access when the migration is present; older saved sessions or
expired access get a sign-in dialog. Passwords are not retained by this feature.
Device reset/sign-out invalidates student exam access. Missing migration/access
fails explicitly for exams; there is no client-grading fallback.

Clearing student history now hides terminal attempts while retaining teacher
records and the one-attempt rule. Exam deletion and ranking clearing use verified
teacher/admin operations. Deleting a live session does not delete its reusable
template or bank content. Teacher/admin key review requires exam access.

## Verification

- `test/exam_library_sql.cjs` runs the real baseline plus both additive
  migrations in isolated PostgreSQL/pgcrypto, including repeat migration,
  legacy keys/templates, subject/privacy checks, independent reuse, 50→10
  selection, stable shuffled papers, autosave, ownership, deadlines, grading,
  retry behavior, write protections, deletion and device revocation.
- `test/exam_excel_import_test.dart` covers real in-memory XLSX templates,
  valid 50-question pools and invalid/malformed/duplicate/formula inputs.
- `test/exam_library_ui_test.dart` covers import preview/cancellation, template
  reuse, cross-page bank selection, student paper/answer saving and narrow layouts.

Run SQL checks with `node test/exam_library_sql.cjs <absolute-pglite-package-path>`.
These tests never connect to live Supabase. Verify the deployed migration and
native file selection on a teacher phone, then join from separate student
devices and confirm each paper survives reopening before school rollout.
