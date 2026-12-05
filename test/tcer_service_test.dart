import 'dart:convert';

import 'package:ble_attendance/services/device_identity_service.dart';
import 'package:ble_attendance/services/exam_access_service.dart';
import 'package:ble_attendance/services/exam_service.dart';
import 'package:ble_attendance/services/supabase_service.dart'
    show SupabaseService;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'ui_fixtures.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  late http.Response Function(http.Request) respond;
  late final exam = ExamService();
  late final service = SupabaseService();

  http.Response json(Object? value, {int status = 200}) => http.Response(
    jsonEncode(value),
    status,
    headers: {'content-type': 'application/json'},
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://proxamity-tcer.invalid',
      anonKey: 'test',
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        requests.add(request);
        final response = request.url.path.endsWith('/exam_access_sign_out')
            ? json(null)
            : respond(request);
        return http.Response(
          response.body,
          response.statusCode,
          headers: response.headers,
          request: request,
        );
      }),
    );
  });
  tearDownAll(() async => Supabase.instance.dispose());
  setUp(() {
    requests.clear();
    respond = (request) =>
        throw StateError('Unexpected request ${request.url.path}');
  });
  tearDown(() => ExamAccessService().clear());

  test('login normalizes credentials and handles a rejected login', () async {
    respond = (request) {
      expect(request.url.path, endsWith('/app_login'));
      expect(jsonDecode(request.body), {
        'p_username': 'sample',
        'p_password': 'test-password',
        'p_role': 'teacher',
      });
      return json([]);
    };
    expect(
      await service.login(
        username: ' sample ',
        password: ' test-password ',
        role: ' teacher ',
      ),
      isNull,
    );
    expect(requests, hasLength(1));
  });

  test(
    'create with a question pool sends teacher and session settings',
    () async {
      respond = (request) {
        if (request.url.path.endsWith('/exam_access_sign_in')) {
          return json({
            'token': 'teacher-token',
            'actor_id': fixtures.teacher.linkedId,
            'role': 'teacher',
            'expires_at': DateTime.now()
                .add(const Duration(hours: 1))
                .toIso8601String(),
          });
        }
        expect(request.url.path, endsWith('/exam_create_with_pool'));
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['p_token'], 'teacher-token');
        expect(body['p_offering_id'], fixtures.offering.id);
        expect(body['p_content']['title'], 'Sample exam');
        expect(body['p_content']['questions_per_student'], 1);
        expect(body['p_content']['questions'].single['correct_index'], 1);
        expect(body['p_settings']['rssi_threshold'], -90);
        expect(body['p_settings']['duration_minutes'], 45);
        return json({
          ...fixtures.examRow,
          'status': 'scheduled',
          'rssi_threshold': -90,
        });
      };
      await ExamAccessService().signIn(
        role: 'teacher',
        username: 'sample',
        password: 'test',
      );
      final session = await exam.createExamWithQuestions(
        subjectOfferingId: fixtures.offering.id,
        teacherId: fixtures.teacher.linkedId,
        examTitle: 'Sample exam',
        bleUuid: fixtures.offering.beaconUuid,
        status: 'scheduled',
        durationMinutes: 45,
        rssiThreshold: -90,
        questions: [
          ExamQuestionDraft(
            questionText: 'What is two plus two?',
            choices: [
              '3',
              '4',
              '5',
              '6',
            ].map((text) => ExamChoiceDraft(text: text)).toList(),
            correctChoiceIndex: 1,
          ),
        ],
      );
      expect(session.status, 'scheduled');
      expect(session.rssiThreshold, -90);
    },
  );

  test(
    'session status changes are scoped and distinguish start and end',
    () async {
      final updates = <Map<String, dynamic>>[];
      respond = (request) {
        expect(request.method, 'PATCH');
        expect(request.url.path, endsWith('/exam_sessions'));
        expect(request.url.queryParameters['id'], 'eq.exam-1');
        updates.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('', 204);
      };
      final id = fixtures.session.id;
      await exam.activateExamSession(id);
      await exam.pauseExamSession(id);
      await exam.resumeExamSession(id);
      await exam.endExamSession(id);
      expect(updates.map((row) => row['status']), [
        'active',
        'paused',
        'active',
        'ended',
      ]);
      expect(DateTime.parse(updates[0]['starts_at'] as String).isUtc, isTrue);
      expect(updates[1].keys, ['status']);
      expect(updates[2].keys, ['status']);
      expect(DateTime.parse(updates[3]['ends_at'] as String).isUtc, isTrue);
    },
  );

  test('empty exam code fails before a request is sent', () async {
    await expectLater(
      exam.validateExamCode(
        examCode: '   ',
        subjectOfferingId: fixtures.offering.id,
      ),
      throwsA(isA<ExamServiceException>()),
    );
    expect(requests, isEmpty);
  });

  for (final entry in {
    'scheduled': 'has not started',
    'paused': 'paused',
    'ended': 'already ended',
    'cancelled': 'cancelled',
  }.entries) {
    test('exam code rejects a ${entry.key} session', () async {
      respond = (request) {
        expect(request.url.queryParameters['exam_code'], 'ilike.EXAM123');
        return json([
          {...fixtures.examRow, 'status': entry.key},
        ]);
      };
      await expectLater(
        exam.validateExamCode(
          examCode: ' exam123 ',
          subjectOfferingId: fixtures.offering.id,
        ),
        throwsA(
          isA<ExamServiceException>().having(
            (e) => e.toString(),
            'message',
            contains(entry.value),
          ),
        ),
      );
    });
  }

  test(
    'exam code accepts an active session only for the correct class',
    () async {
      respond = (_) => json([fixtures.examRow]);
      expect(
        (await exam.validateExamCode(
          examCode: ' exam123 ',
          subjectOfferingId: fixtures.offering.id,
        )).id,
        fixtures.session.id,
      );
      await expectLater(
        exam.validateExamCode(
          examCode: 'EXAM123',
          subjectOfferingId: 'other-class',
        ),
        throwsA(
          isA<ExamServiceException>().having(
            (e) => e.toString(),
            'message',
            contains('different class'),
          ),
        ),
      );
    },
  );

  test('attempt creation requires access for the same student', () async {
    respond = (request) {
      expect(request.url.path, endsWith('/exam_access_sign_in'));
      return json({
        'token': 'local-test',
        'actor_id': fixtures.student.linkedId,
        'role': 'student',
        'expires_at': DateTime.now()
            .add(const Duration(hours: 1))
            .toIso8601String(),
      });
    };
    await ExamAccessService().signIn(
      role: 'student',
      username: 'sample',
      password: 'test',
    );
    await expectLater(
      exam.createExamAttempt(
        examSessionId: fixtures.session.id,
        studentId: 'another-student',
      ),
      throwsA(isA<ExamServiceException>()),
    );
    expect(requests, hasLength(1));
  });

  test('attempt creation surfaces an enrollment denial from the RPC', () async {
    respond = (request) {
      if (request.url.path.endsWith('/exam_access_sign_in')) {
        return json({
          'token': 'local-test',
          'actor_id': fixtures.student.linkedId,
          'role': 'student',
          'expires_at': DateTime.now()
              .add(const Duration(hours: 1))
              .toIso8601String(),
        });
      }
      expect(request.url.path, endsWith('/exam_student_attempt'));
      expect(jsonDecode(request.body), {
        'p_token': 'local-test',
        'p_session_id': fixtures.session.id,
      });
      return json({
        'code': 'P0001',
        'message': 'You are not enrolled in this class.',
      }, status: 400);
    };
    await ExamAccessService().signIn(
      role: 'student',
      username: 'sample',
      password: 'test',
    );
    await expectLater(
      exam.createExamAttempt(
        examSessionId: fixtures.session.id,
        studentId: fixtures.student.linkedId,
      ),
      throwsA(
        isA<ExamServiceException>().having(
          (error) => error.message,
          'message',
          contains('not enrolled'),
        ),
      ),
    );
  });

  test('autosave and final submission send distinct RPC flags', () async {
    final finalizeFlags = <bool>[];
    const answers = {'question-1': 'choice-1'};
    respond = (request) {
      if (request.url.path.endsWith('/exam_access_sign_in')) {
        return json({
          'token': 'local-test',
          'actor_id': fixtures.student.linkedId,
          'role': 'student',
          'expires_at': DateTime.now()
              .add(const Duration(hours: 1))
              .toIso8601String(),
        });
      }
      expect(request.url.path, endsWith('/exam_submit_answers'));
      final params = jsonDecode(request.body) as Map<String, dynamic>;
      expect(params['p_token'], 'local-test');
      expect(params['p_attempt_id'], fixtures.attempt.id);
      expect(params['p_answers'], answers);
      finalizeFlags.add(params['p_finalize'] as bool);
      return json({
        'raw_score': 3,
        'total_points': 4,
        'percentage_score': 75,
        'completion_seconds': 42,
        'submitted_at': '2026-01-01T00:00:00Z',
      });
    };
    await ExamAccessService().signIn(
      role: 'student',
      username: 'sample',
      password: 'test',
    );
    await exam.saveStudentAnswers(fixtures.attempt.id, answers);
    final result = await exam.submitExamAttempt(
      attemptId: fixtures.attempt.id,
      answersByQuestionId: answers,
    );
    expect(finalizeFlags, [false, true]);
    expect(
      (
        result.rawScore,
        result.totalPoints,
        result.percentageScore,
        result.completionSeconds,
      ),
      (3, 4, 75.0, 42),
    );
  });

  test('ranking fallback sorts by score, time, then violations', () async {
    const candidates = [
      (id: 'slower', score: 90, seconds: 60, violations: 0),
      (id: 'lower-score', score: 80, seconds: 15, violations: 0),
      (id: 'more-violations', score: 90, seconds: 40, violations: 1),
      (id: 'winner', score: 90, seconds: 40, violations: 0),
    ];
    respond = (request) {
      expect(request.url.queryParameters['exam_session_id'], 'eq.exam-1');
      if (request.url.path.endsWith('/exam_rankings')) {
        return json([
          for (final row in candidates)
            {'student_id': row.id, 'exam_score': row.score},
        ]);
      }
      expect(request.url.path, endsWith('/exam_attempts'));
      expect(request.url.queryParameters['status'], 'eq.completed');
      return json([
        for (final row in candidates)
          {
            'student_id': row.id,
            'completion_seconds': row.seconds,
            'violation_count': row.violations,
          },
      ]);
    };
    final rankings = await exam.getExamRankings(fixtures.session.id);
    expect(rankings.map((row) => row.studentId), [
      'winner',
      'more-violations',
      'slower',
      'lower-score',
    ]);
  });

  test(
    'secure attendance sends bound-device data and honors an RPC denial',
    () async {
      respond = (request) {
        expect(request.url.path, endsWith('/mark_attendance_secure'));
        expect(jsonDecode(request.body), {
          'p_session_id': 'attendance-1',
          'p_student_id': 'student-1',
          'p_student_name': 'Sample Student',
          'p_device_uuid': 'phone-1',
          'p_device_name': 'Test Phone',
          'p_device_fingerprint': 'fingerprint',
        });
        return json(false);
      };
      expect(
        await service.markAttendanceSecure(
          sessionId: 'attendance-1',
          studentId: 'student-1',
          studentName: ' Sample Student ',
          identity: const DeviceIdentity(
            deviceUuid: ' phone-1 ',
            deviceName: ' Test Phone ',
            deviceFingerprint: ' fingerprint ',
          ),
        ),
        isFalse,
      );
    },
  );
}
