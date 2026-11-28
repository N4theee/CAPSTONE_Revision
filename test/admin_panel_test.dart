import 'package:ble_attendance/services/exam_access_service.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ble_attendance/screens/admin_web_panel_screen.dart';
import 'package:ble_attendance/screens/admin_class_form.dart';
import 'package:ble_attendance/services/admin_data_service.dart';
import 'package:ble_attendance/services/supabase_service.dart';

// Fictional, deterministic fixtures for widget tests only; no school records are loaded.
final _student = {
  'id': 'student-1',
  'full_name': 'Riley Sample',
  'student_number': 'SAMPLE-0001',
  'email': 'student.sample',
  'created_at': '2026-10-02T09:00:00Z',
};
final _teacher = {
  'id': 'teacher-1',
  'full_name': 'Casey Sample',
  'email': 'teacher.sample',
  'max_students': 45,
  'created_at': '2026-10-01T09:00:00Z',
};
final _class = {
  'id': 'class-1',
  'teacher_id': 'teacher-1',
  'subject_id': 'subject-1',
  'section_id': 'section-1',
  'beacon_uuid': '12345678-1234-1234-1234-123456789012',
  'beacon_name': 'TEST-101',
  'is_active': true,
  'created_at': '2026-10-01T09:00:00Z',
  'subjects': {
    'subject_code': 'TEST-101',
    'subject_title': 'Sample Subject',
  },
  'sections': {'section_name': 'Sample Section A'},
  'teachers': {'full_name': 'Casey Sample'},
};
final _exam = {
  'id': 'exam-1',
  'exam_title': 'Prelim Examination',
  'exam_code': 'EXM-ABCDE',
  'status': 'active',
  'teacher_id': 'teacher-1',
  'subject_offering_id': 'class-1',
  'created_at': '2026-10-02T09:00:00Z',
  'subject_offerings': _class,
  'teachers': {'full_name': 'Casey Sample'},
};
final _enrollment = {
  'id': 'enroll-1',
  'student_id': 'student-1',
  'subject_offering_id': 'class-1',
  'created_at': '2026-10-02T09:00:00Z',
  'students': _student,
  'subject_offerings': _class,
};
final _attempt = {
  'id': 'attempt-1',
  'student_id': 'student-1',
  'exam_session_id': 'exam-1',
  'status': 'completed',
  'exam_score': 85,
  'violation_count': 1,
  'completion_seconds': 1800,
  'started_at': '2026-10-02T09:00:00Z',
  'students': _student,
  'exam_sessions': _exam,
};
final _session = {
  'id': 'session-1',
  'is_active': false,
  'subject_offering_id': 'class-1',
  'started_at': '2026-10-02T09:00:00Z',
  'subject_offerings': _class,
};
final _record = {
  'id': 'record-1',
  'student_id': 'student-1',
  'attendance_session_id': 'session-1',
  'status': 'Present',
  'marked_at': '2026-10-02T09:00:00Z',
  'device_name': 'Android',
  'students': _student,
  'attendance_sessions': _session,
};

final _schoolSection = {
  'id': 'school-section-1',
  'section_id': 'section-1',
  'school_year': '2026-2027',
  'grade': 11,
  'program': 'ICT',
  'capacity': 45,
  'sections': {'section_name': 'Sample Section D (2026-2027)'},
  'teachers': {'full_name': 'Casey Sample'},
  'school_section_placements': [
    {'count': 1},
  ],
};
final _schoolTerm = {
  'id': 'term-1',
  'school_section_id': 'school-section-1',
  'curriculum_id': 'curriculum-1',
  'semester': 1,
  'ready': true,
  'closed': false,
  'school_curricula': {'version': 'Approved test'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  bool fail = false, duplicateClass = false;
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
    SharedPreferences.setMockInitialValues({});
    await (FontLoader('Preview')..addFont(
          Future.value(
            ByteData.sublistView(
              File('C:/Windows/Fonts/segoeui.ttf').readAsBytesSync(),
            ),
          ),
        ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await Supabase.initialize(
      url: 'https://admin-test.invalid',
      anonKey: 'test',
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        requests.add(request);
        if (duplicateClass &&
            request.url.path.endsWith('/admin_create_class_section')) {
          return http.Response(
            '{"message":"duplicate class","code":"23505"}',
            409,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        if (fail) {
          return http.Response(
            '{"message":"Offline","code":"ERROR"}',
            503,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        final path = request.url.path.split('/').last;
        dynamic data = switch (path) {
          'exam_access_sign_in' => {
            'token': 'admin-token',
            'actor_id': 'admin-1',
            'role': 'admin',
            'expires_at': DateTime.now()
                .add(const Duration(hours: 8))
                .toIso8601String(),
          },
          'exam_delete_session' => null,
          'exam_review_keys' => {'q1': 'c1'},
          'school_sections' => [_schoolSection],
          'school_section_terms' => [_schoolTerm],
          'school_section_placements' => [
            {
              'student_id': 'student-1',
              'students': _student,
              'created_at': '2026-10-01',
            },
          ],
          'school_curricula' => [
            {
              'id': 'curriculum-1',
              'grade': 11,
              'program': 'ICT',
              'version': 'Approved test',
              'approved': true,
            },
          ],
          'school_curriculum_subjects' => [
            {
              'subject_id': 'subject-1',
              'semester': 1,
              'subjects': {
                'subject_title': 'Sample Subject',
                'subject_code': 'TEST-101',
              },
            },
          ],
          'school_teaching_assignments' => [
            {
              'subject_id': 'subject-1',
              'offering_id': 'class-1',
              'subject_offerings': _class,
            },
          ],
          'school_student_requests' => [],
          'admin_school_command' => {'enrolled': 1},
          'students' => [_student],
          'teachers' => [_teacher],
          'admins' => [
            {
              'id': 'admin-1',
              'full_name': 'School Admin',
              'email': 'admin',
              'created_at': '2026-10-01T09:00:00Z',
            },
          ],
          'subjects' => [
            {
              'id': 'subject-1',
              'subject_code': 'TEST-101',
              'subject_title': 'Sample Subject',
              'created_at': '2026-10-01T09:00:00Z',
            },
          ],
          'sections' => [
            {
              'id': 'section-1',
              'section_name': 'Sample Section A',
              'created_at': '2026-10-01T09:00:00Z',
            },
          ],
          'subject_offerings' => [_class],
          'student_subject_enrollments' => [_enrollment],
          'exam_sessions' => [_exam],
          'exam_attempts' => [_attempt],
          'attendance_sessions' => [_session],
          'attendance_records' => [_record],
          'exam_questions' => [
            {
              'id': 'q1',
              'question_text': 'What is a database index?',
              'points': 1,
              'question_order': 1,
              'exam_session_id': 'exam-1',
              'exam_sessions': _exam,
              'created_at': '2026-10-02T09:00:00Z',
            },
          ],
          'exam_choices' => [
            {
              'id': 'c1',
              'exam_question_id': 'q1',
              'choice_text': 'A structure that speeds up lookup',
              'is_correct': true,
              'choice_order': 1,
            },
          ],
          'exam_alerts' => [
            {
              'id': 'alert-1',
              'student_id': 'student-1',
              'exam_attempt_id': 'attempt-1',
              'exam_session_id': 'exam-1',
              'alert_type': 'out_of_range',
              'message': 'Student moved out of range',
              'created_at': '2026-10-02T09:00:00Z',
              'students': _student,
              'exam_sessions': _exam,
            },
          ],
          'exam_proximity_logs' => [
            {
              'id': 'log-1',
              'is_in_range': false,
              'rssi': -95,
              'created_at': '2026-10-02T09:15:00Z',
            },
          ],
          'admin_dashboard_summary' => {
            'enrollment_sections': [
              {'label': 'Sample Section A', 'value': 35},
              {'label': 'Sample Section B', 'value': 40},
              {'label': 'Sample Section C', 'value': 42},
            ],
            'exam_statuses': [
              {'label': 'ended', 'value': 14},
              {'label': 'active', 'value': 2},
              {'label': 'scheduled', 'value': 2},
            ],
            'attendance_daily': [
              for (var i = 0; i < 5; i++)
                {'day': '2026-09-${26 + i}', 'value': 120 + i * 12},
            ],
            'activity': [
              {
                'title': 'Student enrolled',
                'detail': 'Riley Sample → TEST-101',
                'event_at': '2026-10-02T09:00:00Z',
                'destination': 'enrollments',
              },
            ],
          },
          'get_admin_enrollments' => [
            {
              'student_id': 'student-1',
              'student_name': 'Riley Sample',
              'offering_id': 'class-1',
              'teacher_id': 'teacher-1',
              'teacher_name': 'Casey Sample',
              'subject_code': 'TEST-101',
              'subject_title': 'Sample Subject',
              'section': 'Sample Section A',
            },
          ],
          'admin_create_teacher_account' => 'teacher-2',
          'admin_create_class_section' => 'class-2',
          'admin_create_subject_offering' => null,
          'admin_assign_student_to_offering' => true,
          _ => [],
        };
        if (request.headers['accept']?.contains('vnd.pgrst.object') == true &&
            data is List) {
          data = data.first;
        }
        return http.Response(
          request.method == 'HEAD' ? '' : jsonEncode(data),
          200,
          request: request,
          headers: {
            'content-type': 'application/json',
            'content-range': '0-0/1',
          },
        );
      }),
    );
  });
  setUp(() async {
    fail = false;
    duplicateClass = false;
    await ExamAccessService().signIn(
      role: 'admin',
      username: 'admin',
      password: 'unit-test-password',
    );
    requests.clear();
  });
  tearDownAll(() async => Supabase.instance.dispose());

  Future<void> mount(
    WidgetTester tester, {
    double width = 1440,
    double scale = 1,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 1000));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.dark,
          useMaterial3: true,
          fontFamily: 'Preview',
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: Size(width, 1000),
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: const RepaintBoundary(
          key: ValueKey('admin-preview'),
          child: AdminWebPanelScreen(
            user: AppUser(
              role: 'admin',
              linkedId: 'admin-1',
              fullName: 'Casey Sample',
              username: 'admin',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  }

  Future<void> navigate(WidgetTester tester, String label) async {
    final target = find.descendant(
      of: find.byKey(const ValueKey('admin-navigation')),
      matching: find.text(label),
    );
    await tester.scrollUntilVisible(
      target,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label, String choice) async {
    await tester.tap(find.text('Select $label').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining(choice).last);
    await tester.pumpAndSettle();
  }

  testWidgets('dashboard shows real summaries and saves desktop preview', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Good day, Casey!'), findsOneWidget);
    expect(find.text('Class Enrollments'), findsOneWidget);
    expect(find.text('Recent Exam Sessions'), findsOneWidget);
    expect(find.text('Create Teacher'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('admin-preview')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory('artifacts').createSync(recursive: true);
      File(
        'artifacts/admin-dashboard.png',
      ).writeAsBytesSync(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await finish(tester);
  });
  for (final label in [
    'Students',
    'Teachers',
    'Admins',
    'Device Management',
    'Subjects',
    'Class Sections',
    'Enrollments',
    'Exams',
    'Question Bank',
    'Attempt Logs',
    'Attendance Sessions',
    'Attendance Records',
    'Analytics & Reports',
    'Settings',
    'Activity Logs',
  ]) {
    testWidgets('$label navigation loads its page', (tester) async {
      await mount(tester);
      final target = find.descendant(
        of: find.byKey(const ValueKey('admin-navigation')),
        matching: find.text(label),
      );
      await tester.scrollUntilVisible(
        target,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(find.text(label), findsWidgets);
      expect(find.textContaining('Could not load'), findsNothing);
      if (label == 'Settings') {
        expect(find.text('Save preferences'), findsOneWidget);
      }
      await finish(tester);
    });
  }
  testWidgets('Class Sections is searchable and read only, including details', (
    tester,
  ) async {
    await mount(tester);
    await navigate(tester, 'Class Sections');
    expect(find.text('Create section'), findsNothing);
    expect(find.text('Enroll students'), findsNothing);
    expect(find.text('Curricula'), findsNothing);
    requests.clear();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search sections'),
      'ICT',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      requests.any(
        (r) => r.url.queryParameters['sections.section_name'] == 'ilike.%ICT%',
      ),
      isTrue,
    );
    await tester.tap(find.text('Sample Section D (2026-2027)').first);
    await tester.pumpAndSettle();
    expect(find.text('Riley Sample'), findsOneWidget);
    expect(find.text('Enroll students / enroll next semester'), findsNothing);
    await tester.tap(find.text('Subjects & Teachers'));
    await tester.pumpAndSettle();
    expect(find.text('Set up semester'), findsNothing);
    expect(find.text('Make semester ready'), findsNothing);
    expect(find.text('Close semester'), findsNothing);
    expect(find.text('Handling teacher: Casey Sample'), findsOneWidget);
    expect(requests.any((r) => r.method != 'GET'), isFalse);
    await finish(tester);
  });

  testWidgets(
    'exam deletion requires confirmation and cancellation preserves records',
    (tester) async {
      await mount(tester);
      await navigate(tester, 'Exams');
      requests.clear();
      await tester.tap(find.byTooltip('Delete exam').first);
      await tester.pumpAndSettle();
      expect(find.text('Delete exam?'), findsOneWidget);
      expect(find.textContaining('cannot be undone'), findsOneWidget);
      expect(requests.any((r) => r.method == 'DELETE'), isFalse);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(requests.any((r) => r.method == 'DELETE'), isFalse);
      await finish(tester);
    },
  );

  testWidgets(
    'confirmed exam deletion uses the authenticated atomic server operation',
    (tester) async {
      await mount(tester);
      await navigate(tester, 'Exams');
      requests.clear();
      await tester.tap(find.byTooltip('Delete exam').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete exam'));
      await tester.pumpAndSettle();
      final command = requests.singleWhere(
        (r) => r.url.path.endsWith('/exam_delete_session'),
      );
      expect(jsonDecode(command.body)['p_session_id'], 'exam-1');
      expect(requests.any((r) => r.method == 'DELETE'), isFalse);
      expect(find.text('Exam deleted.'), findsOneWidget);
      await finish(tester);
    },
  );

  testWidgets(
    'section directory opens scoped student roster and teaching assignments',
    (tester) async {
      await mount(tester);
      await navigate(tester, 'Enrollments');
      expect(find.textContaining('1/45 seats'), findsOneWidget);
      requests.clear();
      await tester.tap(find.text('Sample Section D (2026-2027)').first);
      await tester.pumpAndSettle();
      expect(find.text('Riley Sample'), findsOneWidget);
      expect(
        requests.any(
          (r) =>
              r.url.path.endsWith('/school_section_placements') &&
              r.url.queryParameters['school_section_id'] ==
                  'eq.school-section-1',
        ),
        isTrue,
      );
      await tester.tap(find.text('Subjects & Teachers'));
      await tester.pumpAndSettle();
      expect(find.text('Sample Subject'), findsOneWidget);
      expect(
        requests.any(
          (r) =>
              r.url.path.endsWith('/school_teaching_assignments') &&
              r.url.queryParameters['term_id'] == 'eq.term-1',
        ),
        isTrue,
      );
      await finish(tester);
    },
  );
  for (final width in [320.0, 390.0]) {
    testWidgets(
      'section workflow fits narrow screen $width with enlarged text',
      (tester) async {
        await mount(tester, width: width, scale: 2);
        await tester.tap(find.byTooltip('Toggle navigation'));
        await tester.pumpAndSettle();
        await navigate(tester, 'Enrollments');
        await tester.ensureVisible(find.text('Sample Section D (2026-2027)').first);
        await tester.tap(find.text('Sample Section D (2026-2027)').first);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Subjects & Teachers'));
        await tester.tap(find.text('Subjects & Teachers'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Students').last);
        await tester.tap(find.text('Students').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.text('Enroll students / enroll next semester'),
        );
        await tester.tap(find.text('Enroll students / enroll next semester'));
        await tester.pumpAndSettle();
        expect(find.text('Section enrollment'), findsOneWidget);
        await finish(tester);
      },
    );
  }
  testWidgets('question bank loads questions only after selecting an exam', (
    tester,
  ) async {
    await mount(tester);
    requests.clear();
    await tester.scrollUntilVisible(
      find.text('Question Bank'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Question Bank'));
    await tester.pumpAndSettle();
    expect(find.text('What is a database index?'), findsNothing);
    expect(
      requests.any((r) => r.url.path.endsWith('/exam_questions')),
      isFalse,
    );
    await tester.tap(find.text('Prelim Examination').first);
    await tester.pumpAndSettle();
    expect(find.text('What is a database index?'), findsOneWidget);
    expect(
      requests.any(
        (r) => r.url.queryParameters['exam_session_id'] == 'eq.exam-1',
      ),
      isTrue,
    );
    await finish(tester);
  });
  for (final width in [320.0, 390.0, 768.0, 1440.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('dashboard responsive width=$width scale=$scale', (
        tester,
      ) async {
        await mount(tester, width: width, scale: scale);
        if (width < 1000) {
          await tester.tap(find.byTooltip('Toggle navigation'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Students'));
          await tester.pumpAndSettle();
        }
        await finish(tester);
      });
    }
  }
  testWidgets('create subject saves to the database', (tester) async {
    await mount(tester);
    await tester.tap(find.text('Create Subject'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'CS101');
    await tester.enterText(fields.at(1), 'Computer Science');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final inserts = requests
        .where((r) => r.method == 'POST' && r.url.path.endsWith('/subjects'))
        .toList();
    expect(inserts, hasLength(1));
    expect(jsonDecode(inserts.single.body)['subject_code'], 'CS101');
    await finish(tester);
  });
  testWidgets('attempt details display monitoring history', (tester) async {
    await mount(tester);
    await tester.scrollUntilVisible(
      find.text('Attempt Logs'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Attempt Logs'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('View details'));
    await tester.pumpAndSettle();
    expect(find.text('Bluetooth monitoring history'), findsOneWidget);
    expect(find.text('Out of range'), findsOneWidget);
    await finish(tester);
  });
  test('paged queries are scoped and never fetch account hashes', () async {
    await AdminDataService().page('students', page: 2);
    final r = requests.single;
    expect(r.url.queryParameters['offset'], '50');
    expect(r.url.queryParameters['limit'], '25');
    expect(r.url.queryParameters['select'], isNot(contains('unit-test-password')));
  });
  testWidgets('failed data load offers retry', (tester) async {
    fail = true;
    await mount(tester);
    expect(find.text('Retry'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not load'), findsNothing);
    await finish(tester);
  });
  testWidgets('class creation chooses existing records and generates beacon', (
    tester,
  ) async {
    await mount(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: const Scaffold(body: AdminClassForm()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Subject Code (ex: TEST-101)'), findsNothing);
    await choose(tester, 'Teacher', 'Casey Sample ·');
    await choose(tester, 'Subject', 'TEST-101 —');
    await choose(tester, 'Section', 'Sample Section A');
    await tester.tap(
      find.descendant(
        of: find.byType(AdminClassForm),
        matching: find.widgetWithText(FilledButton, 'Create Class Section'),
      ),
    );
    await tester.pumpAndSettle();
    final request = requests.singleWhere(
      (r) => r.url.path.endsWith('/admin_create_class_section'),
    );
    final body = jsonDecode(request.body) as Map;
    expect(body['p_subject_id'], 'subject-1');
    expect(body['p_teacher_id'], 'teacher-1');
    expect(body['p_section_name'], 'Sample Section A');
    expect(body['p_beacon_name'], 'TEST-101 · Sample Section A');
    expect(body['p_beacon_uuid'], matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(
      requests.any((r) => r.url.path.endsWith('/get_admin_enrollments')),
      isFalse,
    );
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('class form requires choices and supports a new section', (
    tester,
  ) async {
    await mount(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: const Scaffold(body: AdminClassForm()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AdminClassForm),
        matching: find.widgetWithText(FilledButton, 'Create Class Section'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Select a teacher, subject, and section.'),
      findsOneWidget,
    );
    expect(
      requests.any((r) => r.url.path.endsWith('/admin_create_class_section')),
      isFalse,
    );
    await choose(tester, 'Teacher', 'Casey Sample ·');
    await choose(tester, 'Subject', 'TEST-101 —');
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.enterText(
      find
          .descendant(
            of: find.byType(AdminClassForm),
            matching: find.byType(TextField),
          )
          .first,
      'Sample Section B',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AdminClassForm),
        matching: find.widgetWithText(FilledButton, 'Create Class Section'),
      ),
    );
    await tester.pumpAndSettle();
    final request = requests.singleWhere(
      (r) => r.url.path.endsWith('/admin_create_class_section'),
    );
    expect(jsonDecode(request.body)['p_section_name'], 'Sample Section B');
    await finish(tester);
  });

  for (final pageTitle in ['Question Bank', 'Attempt Logs']) {
    testWidgets(
      '$pageTitle filters in the database and resets dependent exam',
      (tester) async {
        await mount(tester);
        await navigate(tester, pageTitle);
        await choose(tester, 'Teacher', 'Casey Sample ·');
        await choose(tester, 'Subject', 'TEST-101 —');
        await choose(tester, 'Exam', 'Prelim Examination ·');
        final table = pageTitle == 'Question Bank'
            ? 'exam_sessions'
            : 'exam_attempts';
        final query = requests
            .lastWhere((r) => r.url.path.endsWith('/$table'))
            .url
            .queryParameters;
        expect(
          query[pageTitle == 'Question Bank'
              ? 'teacher_id'
              : 'exam_sessions.teacher_id'],
          'eq.teacher-1',
        );
        expect(
          query[pageTitle == 'Question Bank'
              ? 'subject_offerings.subject_id'
              : 'exam_sessions.subject_offerings.subject_id'],
          'eq.subject-1',
        );
        expect(
          query[pageTitle == 'Question Bank' ? 'id' : 'exam_session_id'],
          'eq.exam-1',
        );
        if (pageTitle != 'Question Bank') {
          expect(query['select'], contains('exam_sessions!inner'));
        }
        expect(query['select'], contains('subject_offerings!inner'));
        await tester.tap(find.text('Clear exam filters'));
        await tester.pumpAndSettle();
        final clear = requests
            .lastWhere((r) => r.url.path.endsWith('/$table'))
            .url
            .queryParameters;
        expect(
          clear.containsKey(
            pageTitle == 'Question Bank' ? 'id' : 'exam_session_id',
          ),
          isFalse,
        );
        expect(
          clear.containsKey(
            pageTitle == 'Question Bank'
                ? 'teacher_id'
                : 'exam_sessions.teacher_id',
          ),
          isFalse,
        );
        await finish(tester);
      },
    );
  }

  testWidgets(
    'section enrollment previews subjects and uses verified bulk RPC',
    (tester) async {
      await mount(tester);
      await tester.tap(find.text('Enroll Student').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enroll students'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select section'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Sample Section D (2026-2027)').last);
      await tester.pumpAndSettle();
      await choose(tester, 'Student (add to selection)', 'Riley Sample ·');
      expect(find.text('Sample Subject'), findsOneWidget);
      await tester.ensureVisible(
        find.text('Confirm enrollment for 1 student(s)'),
      );
      await tester.tap(find.text('Confirm enrollment for 1 student(s)'));
      await tester.pumpAndSettle();
      expect(
        requests.any((r) => r.url.path.endsWith('/admin_school_command')),
        isFalse,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Admin password'),
        'test-password',
      );
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      final request = requests.singleWhere(
        (r) => r.url.path.endsWith('/admin_school_command'),
      );
      final data = jsonDecode(request.body);
      expect(data['p_action'], 'enroll');
      expect(data['p_data'], {
        'term_id': 'term-1',
        'student_ids': ['student-1'],
      });
      expect(data['p_username'], 'admin');
      expect(
        requests.any(
          (r) => r.url.path.endsWith('/admin_assign_student_to_offering'),
        ),
        isFalse,
      );
      await finish(tester);
    },
  );

  test(
    'dropdown search and exam options are scoped to a bounded page',
    () async {
      await AdminDataService().lookup(
        'exams',
        search: 'Prelim',
        page: 2,
        teacherId: 'teacher-1',
        subjectId: 'subject-1',
      );
      final query = requests.last.url.queryParameters;
      expect(query['teacher_id'], 'eq.teacher-1');
      expect(query['subject_offerings.subject_id'], 'eq.subject-1');
      expect(query['exam_title'], 'ilike.%Prelim%');
      expect(query['offset'], '50');
      expect(query['limit'], '25');
      expect(query['select'], contains('subject_offerings!inner'));
    },
  );
  testWidgets('duplicate class response preserves the form and allows retry', (
    tester,
  ) async {
    await mount(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: const Scaffold(body: AdminClassForm()),
      ),
    );
    await tester.pumpAndSettle();
    await choose(tester, 'Teacher', 'Casey Sample ·');
    await choose(tester, 'Subject', 'TEST-101 —');
    await choose(tester, 'Section', 'Sample Section A');
    duplicateClass = true;
    await tester.tap(
      find.descendant(
        of: find.byType(AdminClassForm),
        matching: find.widgetWithText(FilledButton, 'Create Class Section'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('This class already exists. Open it from Class Sections.'),
      findsOneWidget,
    );
    expect(find.byType(AdminClassForm), findsOneWidget);
    expect(
      requests
          .where((r) => r.url.path.endsWith('/admin_create_class_section'))
          .length,
      1,
    );
    await finish(tester);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('class choices fit narrow screen $width with enlarged text', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 1000));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: Size(width, 1000),
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: const AdminClassForm(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Select Teacher'));
      await tester.tap(find.text('Select Teacher'));
      await tester.pumpAndSettle();
      expect(find.text('Search teacher'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await finish(tester);
    });
  }
}
