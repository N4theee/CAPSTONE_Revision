# ProXamity

ProXamity is a Flutter mobile examination and classroom monitoring app for New Era High School. It uses Supabase for application data and Bluetooth Low Energy (BLE) for teacher-led proximity monitoring. The repository also contains the web-capable admin panel, SQL setup and migrations, feature documentation, and test materials.

## What you need

- Git
- Flutter SDK compatible with the Dart constraint in `pubspec.yaml` (currently Dart `^3.11.4`)
- Android Studio with the Android SDK and platform tools, for Android builds
- VS Code or Android Studio (optional, for editing)
- A Supabase project and its Project URL and publishable/anon key
- A physical Android phone for BLE broadcast and proximity testing; BLE behavior is not fully testable on an emulator

Check the local toolchain before building:

```bash
flutter doctor
flutter --version
git --version
```

## Get the project

```bash
git clone https://github.com/N4theee/CAPSTONE_Revision.git
cd CAPSTONE_Revision
flutter pub get
```

If you already have the project folder, open a terminal there and run `git pull` before `flutter pub get`.

## Connect the app to Supabase

The app initializes Supabase in `lib/main.dart` using the values in `lib/config.dart`.

1. In the Supabase dashboard, open the project and copy its Project URL and legacy **anon/public key**, which matches the app's current `anonKey` setup.
2. Replace `AppConfig.supabaseUrl` and `AppConfig.supabaseKey` in `lib/config.dart` with those two values.
3. Save the file, then do a full app restart or rebuild. Hot reload does not reload the Supabase initialization.

Use only the client publishable/anon key in a Flutter app. **Never put a `service_role` or secret key in `lib/config.dart`, an APK, or a public repository.** The client key is not an account password; database access still depends on the project's policies and functions.

### Database setup for a new, empty Supabase project

Only use this sequence for a brand-new project with an empty `public` schema. Back up any project that has data before applying SQL.

1. In Supabase, open **SQL Editor** and run the complete [`supabase/NEW_PROJECT_SETUP.sql`](supabase/NEW_PROJECT_SETUP.sql) file once. It installs the core attendance and exam schema and baseline functions.
2. Run these additive migrations, one file at a time, in this order:
   1. [`supabase/section_enrollment.sql`](supabase/section_enrollment.sql)
   2. [`supabase/device_management.sql`](supabase/device_management.sql)
   3. [`supabase/teacher_single_device_login.sql`](supabase/teacher_single_device_login.sql)
   4. [`supabase/exam_library.sql`](supabase/exam_library.sql)
   5. [`supabase/examination_security_and_recovery.sql`](supabase/examination_security_and_recovery.sql)
   6. [`supabase/exam_background_incident_reporting.sql`](supabase/exam_background_incident_reporting.sql)
   7. [`supabase/exam_student_lifecycle_fixes.sql`](supabase/exam_student_lifecycle_fixes.sql)
   8. [`supabase/database_security_hardening.sql`](supabase/database_security_hardening.sql)
   9. [`supabase/admin_account_management.sql`](supabase/admin_account_management.sql)
3. If you need the sample/research curriculum drafts, run [`supabase/section_curriculum_drafts.sql`](supabase/section_curriculum_drafts.sql) after `section_enrollment.sql`. It inserts draft curriculum data; it is not required for app startup.
4. Copy that project's URL and publishable/anon key into `lib/config.dart` as described above.
5. Start the app and sign in with an account created in the database. The base setup creates a default admin account; review the SQL file for its initial credentials and replace them before using the project beyond local setup.

The numbered migrations above bring a fresh database up to the current app's enrollment, device login, question bank, recovery, interruption alert, exam termination and scoring, and admin-account features. Run each once, in order. `database_security_hardening.sql` checks that existing account passwords are already bcrypt hashes; the fresh installer and account-creation functions create bcrypt hashes. If this check fails, stop and review the account data rather than bypassing it. Do not include optional test-data scripts unless you intentionally want test records.

`NEW_PROJECT_SETUP.sql` intentionally stops if the `public` schema already contains tables. Do not run it, `FRESH_INSTALL_ATTENDXIMITY.sql`, or `RUN_ALL_ATTENDXIMITY.sql` against an existing school database as a way to update it; use only the needed additive migration after reviewing the feature docs and taking a backup. The older `FRESH_INSTALL_ATTENDXIMITY.sql` and `RUN_ALL_ATTENDXIMITY.sql` are retained as historical setup references.

For screenshots and a fuller walkthrough of creating the Supabase project, changing the temporary admin credentials, and checking the install, see [`docs/new_supabase_setup.md`](docs/new_supabase_setup.md).

## Run on another Android device

Every build you install must use the same Supabase project if the devices are meant to share accounts, classes, exams, and attendance. To test separately, point the build at a separate test Supabase project and apply the schema there.

### Run from a computer over USB

1. Enable **Developer options** and **USB debugging** on the Android phone.
2. Connect it by USB and accept the debugging prompt on the phone.
3. From the project folder, confirm Flutter sees the device:

   ```bash
   flutter devices
   ```

4. Build and install the current debug app:

   ```bash
   flutter run
   ```

   If more than one device is connected, use `flutter run -d <device-id>` with an ID shown by `flutter devices`.

The first launch asks for Bluetooth permissions. Allow Bluetooth, turn Bluetooth on, and keep it enabled during BLE attendance/exam sessions. BLE testing needs physical phones; an emulator cannot reliably reproduce phone-to-phone beacon behavior.

### Build an APK to copy to a phone

```bash
flutter pub get
flutter build apk --release
```

The APK is created at `build/app/outputs/flutter-apk/app-release.apk`. Copy it to the phone and open it to install. Android may ask you to allow installs from the app used to open the APK. Treat a release APK as an installable build, not as a Play Store release; app signing and store publishing are separate steps.

## Run the web admin panel

The same Flutter project can run in a browser for the admin interface:

```bash
flutter run -d chrome
```

Some features depend on native Bluetooth APIs. The web app is suitable for admin pages and supported setup/import work, but use a physical Android app for BLE broadcast and proximity monitoring.

## Common commands

```bash
flutter pub get                 # install dependencies
flutter analyze                 # static analysis
flutter test                    # run automated tests
flutter run                     # run on a connected device
flutter build apk --release     # build Android APK
```

## Project map

| Path | Contents |
| --- | --- |
| `lib/` | Flutter application, screens, services, and configuration |
| `lib/config.dart` | Supabase client URL/key and BLE tuning defaults |
| `supabase/NEW_PROJECT_SETUP.sql` | Baseline install for a new, empty database |
| `supabase/*.sql` | Schema and feature migrations; apply in the documented order |
| `docs/` | Feature behavior, deployment notes, and manual verification guidance |
| `test/` | Flutter and SQL-oriented automated tests |
| `outputs/01a11037-exam-test-kit/` | Sample XLSX exam and manual exam-feature test scripts |

## Feature deployment notes

- For the reusable question bank, Excel import, randomized student papers, and protected grading, follow [`docs/exam_library.md`](docs/exam_library.md). It requires `device_management.sql` before `exam_library.sql`.
- For exam interruption recording and recovery, apply `examination_security_and_recovery.sql` after `exam_library.sql` and follow [`docs/examination_security_and_recovery.md`](docs/examination_security_and_recovery.md).
- For the latest exam termination, saved-answer scoring, teacher alerts, and recovery-to-waiting behavior, apply `exam_background_incident_reporting.sql` and then `exam_student_lifecycle_fixes.sql` after the recovery migration.
- For teacher single-device login and admin account management on a fresh install, apply `teacher_single_device_login.sql`, then `database_security_hardening.sql`, then `admin_account_management.sql` in the order listed above.
- For admin pages and database changes, see [`docs/admin_panel.md`](docs/admin_panel.md).
- Do not describe device binding or BLE proximity as proof of a student's identity. Review the feature documentation and test on the actual phone models used in class before deployment.

## Troubleshooting

- **Supabase initialization or data errors:** check the URL/key in `lib/config.dart`, confirm the matching SQL migrations were applied to that project, and perform a full restart.
- **A new screen reports a missing function/table:** compare the project's migration history with the deployment section of that feature's document; do not run a fresh-install script on an existing database.
- **Phone is missing from `flutter devices`:** reconnect USB, accept the debugging prompt, and check that Android platform tools are installed (`adb devices`).
- **BLE device is not detected:** test with physical phones, enable Bluetooth and the requested permissions on both devices, keep the teacher app in the foreground, and check the BLE troubleshooting notes and thresholds in `lib/config.dart`.
- **Excel file cannot be selected/imported:** use `.xlsx`, not `.xls`, and follow the required columns and validation rules in [`docs/exam_library.md`](docs/exam_library.md).

