import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ble_attendance/services/exam_recovery_service.dart';

void main() {
  final disk = <String, String>{};
  bool offline = false;
  final uploads = <Map<String, dynamic>>[];
  ExamRecoveryService make() => ExamRecoveryService(
    read: (k) async => disk[k],
    write: (k, v) async {
      disk[k] = v;
    },
    upload: (e) async {
      if (offline) throw StateError('offline');
      uploads.add(Map.of(e));
    },
  );
  setUp(() {
    disk.clear();
    uploads.clear();
    offline = false;
  });
  test(
    'one incident for hidden/paused; return pairs with original ID',
    () async {
      final service = make();
      await Future.wait([
        service.background('s', 'a'),
        service.background('s', 'a'),
      ]);
      expect((await service.journal('s'))['events'], hasLength(1));
      await service.sync('s');
      final id = uploads.single['id'];
      await service.foreground('s');
      await service.foreground('s');
      await service.sync('s');
      expect(uploads.last['id'], id);
      expect(uploads.last['returned'], isNotNull);
      expect((await service.journal('s'))['events'] ?? [], isEmpty);
    },
  );
  test(
    'offline queue survives process reconstruction and syncs later',
    () async {
      await make().background('s', 'a');
      offline = true;
      await expectLater(make().sync('s'), throwsStateError);
      expect((await make().journal('s'))['events'], hasLength(1));
      offline = false;
      await make().foreground('s');
      await make().sync('s');
      expect(uploads, hasLength(1));
      expect((await make().journal('s'))['events'] ?? [], isEmpty);
    },
  );
  test(
    'answers and position survive restart and are isolated by student',
    () async {
      await make().saveProgress('s', 'a', {'q': 'choice'}, 250);
      final journal = await make().journal('s');
      expect(journal['a']['answers'], {'q': 'choice'});
      expect(journal['a']['offset'], 250);
      expect(await make().journal('other'), isEmpty);
      await make().clearProgress('s', 'a');
      expect(await make().journal('s'), isEmpty);
    },
  );
  test('retained terminal attempts stay available until session end', () async {
    final service = make();
    await service.saveProgress(
      's',
      'a',
      {'q': 'choice'},
      250,
      sessionId: 'session',
    );
    await service.retainAttemptForRecovery(
      's',
      'a',
      status: 'auto_ended',
      sessionId: 'session',
      terminationReason: 'Out-of-range grace period expired.',
    );
    final progress = (await service.journal('s'))['a'] as Map;
    expect(progress['status'], 'auto_ended');
    expect(progress['session_id'], 'session');
    expect(progress['answers'], {'q': 'choice'});
    expect(
      progress['termination_reason'],
      'Out-of-range grace period expired.',
    );
    expect(
      service.mostRecentRecoverableAttemptId(await service.journal('s')),
      'a',
    );
  });

  test(
    'most recent recovery selection includes submitted and terminated attempts',
    () async {
      final service = make();
      await service.saveProgress(
        's',
        'older',
        {'q1': 'a'},
        0,
        sessionId: 'session-1',
        status: 'completed',
      );
      await service.saveProgress(
        's',
        'current',
        {'q2': 'b'},
        0,
        sessionId: 'session-2',
        status: 'in_progress',
      );
      final journal = await service.journal('s');
      journal['events'] = [
        {'id': 'event', 'attempt': 'current'},
      ];
      expect(service.mostRecentRecoverableAttemptId(journal), 'current');
    },
  );

  test(
    'slow upload cannot block local progress or erase concurrent return',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      final service = ExamRecoveryService(
        read: (k) async => disk[k],
        write: (k, v) async {
          disk[k] = v;
        },
        upload: (_) async {
          started.complete();
          await release.future;
        },
      );
      await service.background('s', 'a');
      final sync = service.sync('s');
      await started.future;
      await service.saveProgress('s', 'a', {'q': 'c'}, 10);
      await service.foreground('s');
      release.complete();
      await sync;
      final j = await service.journal('s');
      expect(j['a']['answers'], {'q': 'c'});
      expect(j['events'].single['returned'], isNotNull);
    },
  );
}

