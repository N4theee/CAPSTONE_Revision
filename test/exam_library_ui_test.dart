import 'dart:convert';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ble_attendance/screens/create_exam_session_screen.dart';
import 'package:ble_attendance/screens/exam_library_screen.dart';
import 'package:ble_attendance/screens/take_exam_screen.dart';
import 'package:ble_attendance/screens/teacher_exam_monitoring_screen.dart';
import 'package:ble_attendance/services/exam_access_service.dart';
import 'package:ble_attendance/services/exam_service.dart';
import 'package:ble_attendance/services/exam_excel_import.dart';
import 'ui_fixtures.dart' show offering;

class _Picker extends FilePicker {
  Uint8List? input, download;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => input == null
      ? null
      : FilePickerResult([
          PlatformFile(
            name: 'questions.xlsx',
            size: input!.length,
            bytes: input,
          ),
        ]);
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    download = bytes;
    return 'template.xlsx';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  final picker = _Picker();
  final payload = {
    'text': 'Imported arithmetic question',
    'points': 1,
    'choices': ['One', 'Two', 'Three', 'Four'],
    'correct_index': 1,
    'topic': 'Arithmetic',
    'difficulty': 'medium',
  };
  final now = DateTime.now();
  final examRow = {
    'id': 'exam-1',
    'subject_offering_id': offering.id,
    'teacher_id': offering.teacherId,
    'exam_title': 'Random quiz',
    'exam_code': 'EXM-RANDOM',
    'ble_uuid': offering.beaconUuid,
    'status': 'active',
    'rssi_threshold': -100,
    'grace_period_seconds': 30,
    'duration_minutes': 60,
    'created_at': now.toUtc().toIso8601String(),
  };
  final attemptRow = {
    'id': 'attempt-1',
    'exam_session_id': 'exam-1',
    'student_id': 'student-1',
    'status': 'in_progress',
    'started_at': now.toUtc().toIso8601String(),
  };
  bool failLibrary = false;
  bool showInterruptions = false;
  final secureDisk = <String, String>{};
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = call.arguments as Map? ?? {};
            final key = args['key'] as String?;
            switch (call.method) {
              case 'read':
                return secureDisk[key];
              case 'write':
                secureDisk[key!] = args['value'] as String;
                return null;
              case 'delete':
                secureDisk.remove(key);
                return null;
              case 'deleteAll':
                secureDisk.clear();
                return null;
              default:
                return null;
            }
          },
        );
    FilePicker.platform = picker;
    await Supabase.initialize(
      url: 'https://exam-test.invalid',
      anonKey: 'test',
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((r) async {
        requests.add(r);
        final name = r.url.path.split('/').last;
        final body = r.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(r.body) as Map;
        dynamic data = [];
        var status = 200;
        if (name == 'exam_access_sign_in') {
          data = {
            'token': 'token-${body['p_role']}',
            'role': body['p_role'],
            'actor_id': body['p_role'] == 'student' ? 'student-1' : 'teacher-1',
            'expires_at': DateTime.now()
                .add(const Duration(hours: 8))
                .toIso8601String(),
          };
        } else if (name == 'exam_teacher_interruptions') {
          data = showInterruptions
              ? [
                  {
                    'id': 'incident-1',
                    'student_id': 'student-1',
                    'student_name': 'Jordan Sample',
                    'observed_at': now.toUtc().toIso8601String(),
                    'observed_return_at': now
                        .add(const Duration(seconds: 9))
                        .toUtc()
                        .toIso8601String(),
                    'received_at': now.toUtc().toIso8601String(),
                    'session_status': 'active',
                  },
                ]
              : [];
        } else if (name == 'exam_recover_attempt') {
          data = {
            'attempt': attemptRow,
            'session': examRow,
            'editable': true,
            'deadline': now
                .add(const Duration(hours: 1))
                .toUtc()
                .toIso8601String(),
            'server_now': DateTime.now().toUtc().toIso8601String(),
          };
        } else if (name == 'exam_library_command') {
          if (failLibrary) {
            status = 403;
            data = {
              'code': '42501',
              'message':
                  'You can only use question banks for your assigned subjects.',
            };
          } else {
            final d = body['p_data'] as Map;
            final page = d['page'] as int? ?? 0;
            data = switch (body['p_action']) {
              'templates' => {
                'rows': [
                  {
                    'id': 'template-1',
                    'title': 'Saved subject quiz',
                    'author_name': 'Another subject teacher',
                    'shared': true,
                    'questions_per_student': 1,
                    'pool_count': 2,
                  },
                ],
              },
              'template' => {
                'id': 'template-1',
                'title': 'Saved subject quiz',
                'pool': [
                  payload,
                  {...payload, 'text': 'Second template question'},
                ],
                'questions_per_student': 1,
                'shuffle_questions': true,
                'shuffle_choices': true,
              },
              'bank' => {
                'rows': [
                  for (var i = 0; i < 25; i++)
                    {
                      'id': 'bank-$page-$i',
                      'payload': {...payload, 'text': 'Bank question $page-$i'},
                      'author_name': 'Subject teacher',
                      'shared': true,
                    },
                ],
              },
              'import' => {'added': 1, 'duplicates': 0},
              'save_template' => {'id': 'new-template', 'added': 1},
              _ => {},
            };
          }
        } else if (name == 'exam_create_with_pool') {
          data = {...examRow, 'status': 'scheduled'};
        } else if (name == 'exam_sessions') {
          data = examRow;
        } else if (name == 'exam_student_attempt') {
          data = attemptRow;
        } else if (name == 'exam_attempts') {
          data = [attemptRow];
        } else if (name == 'exam_student_paper') {
          data = {
            'questions': [
              {
                'id': 'q1',
                'question_text': 'Your assigned question',
                'points': 1,
                'question_order': 1,
                'choices': [
                  {
                    'id': 'c3',
                    'choice_text': 'Choice shown first',
                    'choice_order': 1,
                  },
                  {
                    'id': 'c1',
                    'choice_text': 'Restored selected choice',
                    'choice_order': 2,
                  },
                  {
                    'id': 'c4',
                    'choice_text': 'Third choice',
                    'choice_order': 3,
                  },
                  {
                    'id': 'c2',
                    'choice_text': 'Fourth choice',
                    'choice_order': 4,
                  },
                ],
              },
            ],
            'answers': {'q1': 'c1'},
          };
        } else if (name == 'exam_submit_answers') {
          data = body['p_finalize'] == false
              ? {'saved': true}
              : {
                  ...attemptRow,
                  'status': 'completed',
                  'raw_score': 1,
                  'total_points': 1,
                  'percentage_score': 100,
                  'completion_seconds': 12,
                  'submitted_at': now.toUtc().toIso8601String(),
                };
        }
        return http.Response(
          jsonEncode(data),
          status,
          request: r,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  });
  setUp(() async {
    failLibrary = false;
    picker.input = null;
    picker.download = null;
    await ExamAccessService().clear();
    await ExamAccessService().signIn(
      role: 'teacher',
      username: 'teacher',
      password: 'unit-test-password',
    );
    requests.clear();
  });
  tearDownAll(() async => Supabase.instance.dispose());
  Future<void> mount(
    WidgetTester tester,
    Widget screen, {
    double width = 1100,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: screen,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final target = find.text(text);
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        300,
        scrollable: find.byType(Scrollable).first,
      );
    }
    final f = target.first;
    await tester.ensureVisible(f);
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Uint8List spreadsheet({bool invalid = false}) {
    final b = Excel.decodeBytes(ExamExcelImport.template(offering.subjectCode));
    b['Questions'].appendRow([
      TextCellValue(invalid ? 'OTHER' : offering.subjectCode),
      TextCellValue('Imported arithmetic question'),
      TextCellValue('One'),
      TextCellValue('Two'),
      TextCellValue('Three'),
      TextCellValue('Four'),
      TextCellValue('B'),
      IntCellValue(1),
      TextCellValue('Arithmetic'),
      TextCellValue('medium'),
    ]);
    return Uint8List.fromList(b.encode()!);
  }

  testWidgets(
    'Excel preview confirms import and template save without starting BLE',
    (tester) async {
      picker.input = spreadsheet();
      await mount(tester, CreateExamSessionScreen(offering: offering));
      await tap(tester, 'Import Excel');
      expect(find.text('Import preview - 1 questions'), findsOneWidget);
      expect(
        requests.where((r) => r.url.path.endsWith('/exam_library_command')),
        isEmpty,
      );
      await tap(tester, 'Import 1 questions');
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Exam title'),
        'My imported quiz',
      );
      await tap(tester, 'Save template only');
      final req = requests.singleWhere(
        (r) => r.url.path.endsWith('/exam_library_command'),
      );
      final body = jsonDecode(req.body) as Map;
      expect(body['p_subject_id'], offering.subjectId);
      expect(body['p_action'], 'save_template');
      expect(body['p_data']['questions'][0]['correct_index'], 1);
      expect(body['p_data']['questions_per_student'], 1);
      expect(
        requests.any((r) => r.url.path.endsWith('/exam_create_with_pool')),
        isFalse,
      );
      await finish(tester);
    },
  );

  testWidgets(
    'invalid spreadsheet preview blocks confirmation and supports cancellation',
    (tester) async {
      picker.input = spreadsheet(invalid: true);
      await mount(tester, CreateExamSessionScreen(offering: offering));
      await tap(tester, 'Import Excel');
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Import 1 questions'),
      );
      expect(button.onPressed, isNull);
      expect(find.textContaining('Subject Code must be'), findsOneWidget);
      await tap(tester, 'Cancel');
      expect(
        requests.where((r) => r.url.path.endsWith('/exam_library_command')),
        isEmpty,
      );
      await finish(tester);
    },
  );

  testWidgets('template reuse loads a copy and retains source provenance', (
    tester,
  ) async {
    await mount(tester, CreateExamSessionScreen(offering: offering));
    await tap(tester, 'Reuse exam template');
    await tap(tester, 'Saved subject quiz');
    await tap(tester, 'Use template');
    expect(find.text('Question pool: 2 items'), findsOneWidget);
    await tap(tester, 'Save template only');
    final data = jsonDecode(
      requests
          .lastWhere((r) => r.url.path.endsWith('/exam_library_command'))
          .body,
    )['p_data'];
    expect(data['source_template_id'], 'template-1');
    expect(data['questions_per_student'], 1);
    expect(data['questions'].length, 2);
    expect(data['shuffle_choices'], true);
    await finish(tester);
  });

  testWidgets('bank selection persists across server pages', (tester) async {
    await mount(tester, CreateExamSessionScreen(offering: offering));
    await tap(tester, 'Choose from question bank');
    await tap(tester, 'Bank question 0-0');
    await tap(tester, 'Next');
    await tap(tester, 'Bank question 1-0');
    await tap(tester, 'Use 2 selected questions');
    expect(find.text('Question pool: 2 items'), findsOneWidget);
    await finish(tester);
  });

  testWidgets(
    'student gets persisted order and saved answers, and autosaves choice IDs only',
    (tester) async {
      await ExamAccessService().signIn(
        role: 'student',
        username: 'student',
        password: 'unit-test-password',
        deviceUuid: 'phone',
      );
      final session = ExamSession(
        id: 'exam-1',
        subjectOfferingId: offering.id,
        teacherId: offering.teacherId,
        examTitle: 'Random quiz',
        examCode: 'EXM-RANDOM',
        bleUuid: offering.beaconUuid,
        rssiThreshold: -100,
        gracePeriodSeconds: 30,
        status: 'active',
        createdAt: now,
      );
      final attempt = ExamAttempt(
        id: 'attempt-1',
        examSessionId: 'exam-1',
        studentId: 'student-1',
        status: 'in_progress',
        startedAt: now,
      );
      await mount(
        tester,
        TakeExamScreen(session: session, attempt: attempt, offering: offering),
      );
      expect(find.text('Your assigned question'), findsOneWidget);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      expect(await navigator.maybePop(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Your assigned question'), findsOneWidget);
      final guard = tester.widget<PopScope<dynamic>>(
        find.byWidgetPredicate((w) => w is PopScope).first,
      );
      expect(guard.canPop, isFalse);
      expect(find.byType(BackButton), findsNothing);
      ScaffoldMessenger.of(
        tester.element(find.byType(TakeExamScreen)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      expect(
        requests.any((r) => r.url.path.endsWith('/exam_choices')),
        isFalse,
      );
      await tap(tester, 'Choice shown first');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      final save = requests.lastWhere(
        (r) => r.url.path.endsWith('/exam_submit_answers'),
      );
      final body = jsonDecode(save.body) as Map;
      expect(body['p_answers'], {'q1': 'c3'});
      expect(body['p_finalize'], false);
      expect(body.containsKey('raw_score'), isFalse);
      expect(body.containsKey('correct_index'), isFalse);
      // Reconstruct the route while server fixtures still contain the older c1
      // answer. The encrypted local c3 selection must survive reconstruction.
      await finish(tester);
      await mount(
        tester,
        TakeExamScreen(session: session, attempt: attempt, offering: offering),
      );
      final restored = requests.lastWhere(
        (r) => r.url.path.endsWith('/exam_submit_answers'),
      );
      expect((jsonDecode(restored.body) as Map)['p_answers'], {'q1': 'c3'});
      await tap(tester, 'Submit exam');
      await tap(tester, 'Submit');
      expect(find.text('Exam submitted'), findsOneWidget);
      expect(
        tester
            .widget<PopScope<dynamic>>(
              find.byWidgetPredicate((w) => w is PopScope).first,
            )
            .canPop,
        isTrue,
      );
      await finish(tester);
    },
  );

  testWidgets('teacher sees paired lifecycle observations and incident count', (
    tester,
  ) async {
    await ExamAccessService().signIn(
      role: 'teacher',
      username: 'teacher',
      password: 'unit-test-password',
    );
    showInterruptions = true;
    final session = ExamSession(
      id: 'exam-1',
      subjectOfferingId: offering.id,
      teacherId: offering.teacherId,
      examTitle: 'Random quiz',
      examCode: 'EXM-RANDOM',
      bleUuid: offering.beaconUuid,
      rssiThreshold: -100,
      gracePeriodSeconds: 30,
      status: 'active',
      createdAt: now,
    );
    await mount(
      tester,
      TeacherExamMonitoringScreen(offering: offering, session: session),
    );
    expect(find.textContaining('Jordan Sample'), findsOneWidget);
    final incident = find.widgetWithText(ExpansionTile, 'Jordan Sample');
    expect(find.text('1 app interruption recorded'), findsOneWidget);
    await tester.ensureVisible(incident);
    await tester.tap(incident);
    await tester.pumpAndSettle();
    expect(find.text('Left ProXamity'), findsOneWidget);
    expect(find.textContaining('Returned after 9 sec'), findsOneWidget);
    showInterruptions = false;
    await finish(tester);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'exam creation and library fit width $width with enlarged text',
      (tester) async {
        await mount(
          tester,
          CreateExamSessionScreen(offering: offering),
          width: width,
          scale: 2,
        );
        await tester.scrollUntilVisible(
          find.text('Save template only'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await mount(
          tester,
          ExamLibraryScreen(offering: offering),
          width: width,
          scale: 2,
        );
        expect(tester.takeException(), isNull);
        await finish(tester);
      },
    );
  }
  testWidgets('subject access denial is visible and retryable', (tester) async {
    failLibrary = true;
    await mount(tester, ExamLibraryScreen(offering: offering));
    expect(find.textContaining('assigned subjects'), findsOneWidget);
    failLibrary = false;
    await tap(tester, 'Refresh');
    expect(find.text('Saved subject quiz'), findsOneWidget);
    await finish(tester);
  });
  test(
    'ranking reads never write or recompute results on the client',
    () async {
      await ExamService().getExamRankings('exam-1');
      expect(requests.isNotEmpty, isTrue);
      expect(requests.every((r) => r.method == 'GET'), isTrue);
    },
  );
}
