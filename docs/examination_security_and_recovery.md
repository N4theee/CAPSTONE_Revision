# Examination security and recovery

## Scope and implemented behavior

ProXamity retains Flutter navigation, the current exam access tokens and device validation, Supabase, assigned examination papers, answers, scoring and rankings. No new account role, database project, Android permission or package is introduced.

1. **Back lock:** both the answer route and its monitoring parent use `PopScope`. System Back, Back gestures and app-bar Back are blocked while an attempt is unfinished. A throttled message explains the restriction. The old monitoring route's voluntary Leave bypass is removed. This flow has no drawer or alternate application navigation. Explicit submission, server-finalized completion, auto-ended/flagged attempts and ended/cancelled sessions release navigation. Pausing, connectivity loss and backgrounding do not release it. Completed submissions may leave, matching the existing attempt completion workflow.
2. **Interruption observations:** the monitoring parent owns the lifecycle observer, including while its answer route is above it. `hidden` and `paused` open one UUID-identified incident; `resumed` closes it. Inactive alone is ignored to reduce system-dialog false positives. Encrypted pending incidents survive process reconstruction and upload again on resume and periodic checks. The server upserts the same incident ID and pairs its return. Interruptions never call the BLE violation, alert, scoring or ranking paths. They are observations for teacher review, not findings of cheating.
3. **Progress and recovery:** student-scoped secure storage checkpoints choice IDs and the examination list scroll position during interaction. The server's assigned question and choice order is reused. Student dashboard initialization opens a recovery verification route when a saved journal or usable exam token exists. Recovery validates the exam token, registered device, actor, original attempt and session; it never creates a replacement attempt. Expired access requires reauthentication. A pending-verification route provides Retry when the server cannot be reached. The answer screen also checks authoritative state periodically and on resume, disabling answering during failed verification or pause.

## Files changed for this task

| File | Purpose |
| --- | --- |
| `lib/services/exam_recovery_service.dart` | Serialized encrypted progress/incident journal, idempotent upload and recovery/teacher RPC calls |
| `lib/screens/take_exam_screen.dart` | Navigation guard, secure checkpointing and scroll restoration, server-adjusted deadline, authoritative edit checks |
| `lib/screens/student_exam_monitoring_screen.dart` | Parent navigation lock, lifecycle event ownership, incident retries, verified BLE restart, terminal state release |
| `lib/screens/exam_recovery_screen.dart` | Startup verification and original-attempt routing with retry |
| `lib/screens/student_dashboard_screen.dart` | Startup recovery entry after login or bootstrap |
| `lib/screens/teacher_exam_monitoring_screen.dart` | Four-second polling of scoped interruption records, incident counts, return/duration/status display |
| `supabase/examination_security_and_recovery.sql` | Additive interruption table and token-checked RPCs; exact deadline enforcement and saved-answer expiration grading |
| `test/exam_recovery_test.dart` | Persistent journal, lifecycle deduplication, offline replay, student isolation and concurrent network/local-write tests |
| `test/exam_library_ui_test.dart` | Existing paper/autosave test now mocks recovery and checks active Back lock, route reconstruction, submitted release and teacher interruption details |
| `test/examination_security_sql.cjs` | Reuses existing PostgreSQL fixtures and adds migration, access control, expiration and incident checks |
| `docs/examination_security_and_recovery.md` | Implementation and deployment/manual testing guide |

Existing uncommitted exam-library, administration and other project changes were preserved. This list describes additions for this task rather than the whole working-tree diff.

## Database deployment order

Use the **existing** Supabase project. Do not execute fresh-install/reset scripts on deployed data.

1. Ensure the existing exam schema, question/scoring schema, device-management migrations and `exam_library.sql` are already applied in their documented order.
2. Apply `supabase/examination_security_and_recovery.sql` in one SQL Editor transaction.
3. Deploy the updated Flutter application after the SQL migration. Do not rerun `exam_library.sql` afterward without reapplying this migration's privilege changes if relevant.

The new `exam_app_interruptions` table is necessary because `exam_proximity_logs` models range readings and `exam_alerts` restricts event types to BLE alerts. Reusing either would mix unrelated observations or corrupt existing reporting. The table references existing attempts rather than duplicating sessions/students. RLS is enabled and direct public/anonymous/authenticated access is revoked. `exam_sync_interruption`, `exam_teacher_interruptions` and `exam_recover_attempt` use the existing token validator, including registered-device session revocation. Execute privileges on these RPCs do not grant unrestricted table writes: each RPC validates the caller. Students can synchronize their own attempts; only the session's supervising teacher can read its interruption records.

`exam_recover_attempt` locks the session then the original attempt. It returns server time, deadline, session and attempt and whether answering is permitted. The deadline is the earlier of the original attempt start plus duration and the session end; reopening never moves it. Expired/teacher-ended attempts grade **only previously server-saved selections** and rebuild the existing derived rankings. Cancelled sessions use `auto_ended` without accepting additional answers. This explicitly closes the previous behavior where elapsed attempts could remain `in_progress` and could not submit. Finalization is idempotent. The exact-deadline trigger additionally rejects changed selections arriving within the older submit RPC's ten-second transport grace.

## Persistence and synchronization policy

The existing server APIs (`exam_student_attempt`, `exam_student_paper`, `exam_submit_answers`) remain responsible for stable assignment, saved answers and manual submission. Local pending selections override server-saved selections only after a fresh authoritative check permits editing; server validation applies again on every save/submit. Saved server answers remain authoritative after terminal state or expiration. The answer screen retries pending selections while active. It retains local data on failed uploads rather than discarding it.

`flutter_secure_storage`, already a dependency, holds only student/attempt-associated selection IDs, scroll offset, local save time, last successful answer synchronization time, session/deadline metadata and pending lifecycle observations. It contains no question text, answer keys or privileged credentials. Server RPC responses provide current status and deadline rather than trusting a persisted local status. Progress is removed after authoritative finalization; pending observations are retained until acknowledged. Journal writes serialize independently of network upload, so a slow upload cannot hold up a new checkpoint or erase a concurrently recorded return. Storage failure is surfaced on the answer screen.

The teacher sees background/return device-observed times, the device-derived duration, server receipt time, current return status, session status at receipt and incident count. Device times/durations are explicitly unverified; server receipt times are authoritative synchronization timestamps, not proof of when a student backgrounded an offline device. Awaiting-return events stay open until a later resume. Teacher polling uses the existing refresh cadence and does not send repeated snackbars/push notifications. Unsynchronized offline incidents cannot be shown to the teacher until uploaded.

## BLE and lifecycle behavior

The monitoring parent stops BLE resources at actual background transitions and ignores late callbacks while backgrounded. Foreground reentry revalidates the original attempt before restarting scanning. No RSSI value is manufactured for shutdown/background intervals and no background incident increments `violation_count`. Existing BLE smoothing/grace rules still apply to observed foreground readings. Observers, timers and scroll controllers are disposed. A completed/terminal attempt stops monitoring and releases navigation. Terminal parent handling does not blindly pop a child answer route that may be above it.

## Android and reliability limitations

This is application navigation control on personal devices. Home, Recent Apps, power, emergency functions and system overlays remain available. Android does not report which specific button caused a lifecycle transition. Calls/overlays can produce legitimate interruptions; inactive-only transitions are ignored and recorded events require teacher interpretation. No automatic cheating decision or disqualification is added.

The OS can terminate the process before a pending secure-storage write or network request finishes. Checkpointing on interaction reduces loss but cannot guarantee capture of the final in-flight edit or a lifecycle transition that is never delivered. Killing or powering off the device need not generate a background incident. Clearing application data/uninstalling removes unsynced local progress. Cold recovery without connectivity is intentionally read-only/pending verification. A successful verification can become stale between polling ticks, but server deadline/session validation still rejects unauthorized saves. The timer display uses server offset; the server enforces the deadline.

## Security findings affecting deployment

The existing base schema uses open anonymous read/write policies for multiple exam tables. `exam_library.sql` restricts answer keys, papers, grades and inserts, but still grants anonymous/authenticated updates to attempt status/violation counts and session status/time, and older monitoring reads/writes are not scoped through the new token flow. A modified client can exploit those **pre-existing** paths to alter status or view legacy exam/monitoring metadata. This task does not claim to secure the entire existing application. New interruption storage and recovery enforce token ownership, but deployment for adversarial/high-stakes use requires a separate migration of legacy session/BLE operations to authorized RPCs and revocation of those broad grants. Do not describe device binding as proof of student identity.

## Automated verification

Executed results:

| Check | Result |
| --- | --- |
| `dart --suppress-analytics analyze lib test` | Passed; no issues found |
| Complete Flutter test suite | 493 passed, 0 failed |
| Recovery journal tests | Passed; event deduplication, offline replay, reconstruction, account isolation and network/write races |
| Exam widget checks | Passed; Back restriction, submitted release, secure answer restoration after route reconstruction, teacher incident count/paired duration, existing library/import workflows |
| `test/examination_security_sql.cjs` (includes existing exam-library SQL suite) | Passed; repeatable migration, token/teacher scope, private table permissions, event retry/return pairing, unchanged BLE count, original attempt reuse, pause, exact deadline, expired saved-answer grading and teacher end |
| `test/device_management_sql.cjs` | Passed; device replacement/revocation, protected history and academic-data preservation |
| `test/section_enrollment_sql.cjs` | Passed; drafts/approval, enrollment/capacity/conflict guards and legacy preservation |
| Android phones, physical restart, real Bluetooth and live Supabase deployment | Not executed in this environment |

The original SDK installation was read-only in this environment; Flutter tests ran using a temporary writable copy of the same installed SDK and cached artifacts. Initial test assertion/finder/snackbar interaction issues were fixed before the successful complete run. No production migration was executed. The SQL runner uses an isolated PGlite PostgreSQL instance with the existing fixture setup; it never connects to a live Supabase project.

Commands for a normal writable SDK installation:

```powershell
flutter analyze --no-pub
flutter test --no-pub
node test/examination_security_sql.cjs <absolute-path-to-@electric-sql/pglite>
```

The journal tests simulate service reconstruction against persistent storage, not an actual Android reboot or Android keystore. The widget checks cover Flutter route guards, not OEM Back gesture delivery. Real-device and deployed Supabase tests below remain mandatory.

## Manual verification with a teacher and student Android phone

1. Apply the migration to the test deployment. Sign in with the supervising teacher and an enrolled student on its registered device. Start a short examination and open teacher Monitor Exam. Confirm an empty interruption list renders normally.
2. Join on the student phone and open the assigned paper. Select several answers and scroll. Press Android Back/button/gesture repeatedly; the paper remains and messages are throttled. Verify there is no app-bar Leave bypass. Also test Back on the monitoring parent before answering.
3. Press Home, wait five seconds, then return. The teacher should see one interruption and then its return/device duration after synchronization. Repeat with Recent Apps and another app. Check that BLE violation counts and rankings do not change merely because of the lifecycle incident. A Recent Apps interaction that never backgrounds the app may create no incident.
4. Turn off student internet; background and return twice. Restore connectivity. Verify two paired incidents appear once each. Confirm teacher-side rows have both device-observed and server-received timestamps. Repeat network flapping to check retry idempotency.
5. Select answers and scroll; wait for local writes, force-close, then relaunch. Verify automatic recovery to the original attempt, open Answer exam and confirm selections/order/position and the original remaining time. Compare attempt IDs on the server before/after; only one exists. Repeat with a phone reboot.
6. Close while offline and relaunch offline: the verification screen must retain Retry and prevent editing. Restore internet and verify the same attempt becomes available if still valid. Repeat with an expired exam-access token and reauthenticate.
7. Leave the app closed beyond the examination deadline. Relaunch online; no editable paper should open. Verify grading uses server-saved answers and excludes unsynced local changes. Repeat with the teacher ending and cancelling the session while the student is away.
8. Pause the examination: answering stops and Back remains locked. Resume without extending the deadline: answering becomes available only when valid. Submit normally: repeat submission/reopen must not alter the final grade or permit answering. Verify authorized Back release.
9. Test incoming calls, permission dialogs, notification shade and locking/unlocking the phone. Record any false-positive lifecycle observations and BLE recovery time. Verify Android Home/emergency functions are never blocked. Test several Android models before classroom-scale testing.
10. Use another teacher and another student account to invoke the new RPCs for this attempt/session; access must be denied (or no owned attempt returned). Revoke the student's device login and verify recovery is denied. Run existing attendance, ranking, enrollment, device and exam-library regression checks as well.
