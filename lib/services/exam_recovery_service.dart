import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'exam_access_service.dart';

/// Encrypted, serialized student journal. Contains selections, never answer keys.
class ExamRecoveryService {
  ExamRecoveryService({
    Future<String?> Function(String)? read,
    Future<void> Function(String, String)? write,
    Future<void> Function(Map<String, dynamic>)? upload,
  }) : _read = read ?? ((key) => const FlutterSecureStorage().read(key: key)),
       _write =
           write ??
           ((key, value) =>
               const FlutterSecureStorage().write(key: key, value: value)),
       _upload = upload;
  static final instance = ExamRecoveryService();
  final Future<String?> Function(String) _read;
  final Future<void> Function(String, String) _write;
  final Future<void> Function(Map<String, dynamic>)? _upload;
  Future<void> _queue = Future.value();
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return next;
  }

  String _key(String student) => 'exam_recovery_v1_$student';
  Future<Map<String, dynamic>> _load(String student) async {
    final raw = await _read(_key(student));
    return raw == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  Future<Map<String, dynamic>> journal(String student) =>
      _serial(() => _load(student));
  Future<void> saveProgress(
    String student,
    String attempt,
    Map<String, String> answers,
    double offset, {
    String? sessionId,
    DateTime? deadline,
    String status = 'in_progress',
  }) => _serial(() async {
    final j = await _load(student);
    j[attempt] = {
      ...Map<String, dynamic>.from(j[attempt] as Map? ?? {}),
      'session_id': sessionId,
      'deadline': deadline?.toUtc().toIso8601String(),
      'status': status,
      'answers': Map.of(answers),
      'offset': offset,
      'saved_at': DateTime.now().toUtc().toIso8601String(),
    };
    await _write(_key(student), jsonEncode(j));
  });
  Future<void> acknowledgeAnswers(String student, String attempt) =>
      _serial(() async {
        final j = await _load(student);
        if (j[attempt] is! Map) return;
        j[attempt]['last_successful_sync_at'] = DateTime.now()
            .toUtc()
            .toIso8601String();
        await _write(_key(student), jsonEncode(j));
      });
  Future<void> clearProgress(String student, String attempt) =>
      _serial(() async {
        final j = await _load(student);
        j.remove(attempt);
        await _write(_key(student), jsonEncode(j));
      });
  Future<void> retainAttemptForRecovery(
    String student,
    String attempt, {
    required String status,
    required String sessionId,
    String? terminationReason,
  }) => _serial(() async {
    final j = await _load(student);
    final previous = Map<String, dynamic>.from(j[attempt] as Map? ?? {});
    previous['status'] = status;
    previous['session_id'] = sessionId;
    previous['saved_at'] = DateTime.now().toUtc().toIso8601String();
    if (terminationReason != null && terminationReason.trim().isNotEmpty) {
      previous['termination_reason'] = terminationReason.trim();
    }
    j[attempt] = previous;
    await _write(_key(student), jsonEncode(j));
  });

  String? mostRecentRecoverableAttemptId(Map<String, dynamic> journal) {
    final candidates = journal.entries.where((entry) {
      final progress = entry.value;
      return progress is Map &&
          progress['session_id'] is String &&
          const {
            'in_progress',
            'completed',
            'auto_ended',
            'flagged',
          }.contains(progress['status']);
    }).toList();
    candidates.sort((a, b) {
      final aTime = DateTime.tryParse(
        (a.value as Map)['saved_at'] as String? ?? '',
      );
      final bTime = DateTime.tryParse(
        (b.value as Map)['saved_at'] as String? ?? '',
      );
      return (bTime ?? DateTime.fromMillisecondsSinceEpoch(0)).compareTo(
        aTime ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
    });
    return candidates.isEmpty ? null : candidates.first.key;
  }

  Future<void> background(String student, String attempt) => _serial(() async {
    final j = await _load(student);
    final events = List<dynamic>.from(j['events'] as List? ?? []);
    if (events.any((e) => e['attempt'] == attempt && e['returned'] == null)) {
      return;
    }
    events.add({
      'id': const Uuid().v4(),
      'attempt': attempt,
      'observed': DateTime.now().toUtc().toIso8601String(),
      'returned': null,
    });
    j['events'] = events;
    await _write(_key(student), jsonEncode(j));
  });
  Future<void> foreground(String student) => _serial(() async {
    final j = await _load(student);
    for (final e in j['events'] as List? ?? []) {
      if (e['returned'] == null) {
        final observed = DateTime.parse(e['observed'] as String);
        final now = DateTime.now().toUtc();
        e['returned'] = (now.isBefore(observed) ? observed : now)
            .toIso8601String();
      }
    }
    await _write(_key(student), jsonEncode(j));
  });
  bool _syncing = false;
  Future<void> sync(String student) async {
    if (_syncing) return;
    _syncing = true;
    try {
      final j = await journal(student);
      for (final raw in j['events'] as List? ?? []) {
        final e = Map<String, dynamic>.from(raw as Map);
        final attemptProgress = j[e['attempt'] as String] as Map?;
        final savedAnswers = attemptProgress?['answers'];
        if (_upload != null) {
          await _upload(e);
        } else {
          await Supabase.instance.client
              .rpc(
                'exam_sync_interruption',
                params: {
                  'p_token': await ExamAccessService().requireToken(
                    role: 'student',
                    actorId: student,
                  ),
                  'p_attempt_id': e['attempt'],
                  'p_id': e['id'],
                  'p_observed_at': e['observed'],
                  'p_return_at': e['returned'],
                  'p_answers': savedAnswers is Map
                      ? Map<String, dynamic>.from(savedAnswers)
                      : null,
                },
              )
              .timeout(const Duration(seconds: 8));
        }
        // Network never holds the journal lock. A return recorded during upload
        // must remain queued for the next synchronization.
        if (e['returned'] != null) {
          await _serial(() async {
            final current = await _load(student);
            final events = List<dynamic>.from(current['events'] as List? ?? []);
            events.removeWhere(
              (x) => x['id'] == e['id'] && x['returned'] == e['returned'],
            );
            if (events.isEmpty) {
              current.remove('events');
            } else {
              current['events'] = events;
            }
            await _write(_key(student), jsonEncode(current));
          });
        }
      }
    } finally {
      _syncing = false;
    }
  }

  Future<Map<String, dynamic>?> recover({String? attemptId}) async {
    final raw = await Supabase.instance.client
        .rpc(
          'exam_recover_attempt',
          params: {
            'p_token': await ExamAccessService().requireToken(role: 'student'),
            'p_attempt_id': attemptId,
          },
        )
        .timeout(const Duration(seconds: 12));
    return raw == null ? null : Map<String, dynamic>.from(raw as Map);
  }

  Future<List<Map<String, dynamic>>> teacherIncidents(String session) async {
    final raw = await Supabase.instance.client
        .rpc(
          'exam_teacher_interruptions',
          params: {
            'p_token': await ExamAccessService().requireToken(role: 'teacher'),
            'p_session_id': session,
          },
        )
        .timeout(const Duration(seconds: 10));
    return (raw as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
  }
}

