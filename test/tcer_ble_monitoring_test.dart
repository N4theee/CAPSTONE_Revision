import 'dart:async';

import 'package:ble_attendance/services/ble_service.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';

const beacon = 'ce5f2aae-97cc-4ea1-9264-86c122662faf';
const otherBeacon = '2581d936-ba8a-47d4-bb79-7ed62c294226';

class SimulatedStudent {
  final scans = StreamController<List<ScanResult>>.broadcast(sync: true);
  final events = <String>[];
  final readings = <(int, bool)>[];
  final DateTime epoch = DateTime.utc(2026);
  late DateTime now = epoch;
  late final monitor = BleService.withExamScanResults(
    scans.stream,
    now: () => now,
  );

  static Future<SimulatedStudent> start({
    int threshold = -85,
    int smoothing = 3,
  }) async {
    final student = SimulatedStudent();
    addTearDown(() async {
      student.monitor.dispose();
      await student.scans.close();
    });
    await student.monitor.monitorExamProximity(
      expectedBleUuid: beacon,
      beaconName: 'exam-room-1',
      rssiThreshold: threshold,
      smoothingSeconds: smoothing,
      gracePeriodSeconds: 10,
      onReading: (rssi, inRange) => student.readings.add((rssi, inRange)),
      onOutOfRange: () => student.events.add('warning'),
      onReturnedInRange: () => student.events.add('returned'),
      onAutoEndRequired: () => student.events.add('auto-end'),
    );
    return student;
  }

  void tick(
    int milliseconds, {
    int? rssi,
    String uuid = beacon,
    String name = '',
  }) {
    now = epoch.add(Duration(milliseconds: milliseconds));
    scans.add([
      if (rssi != null)
        ScanResult(
          device: BluetoothDevice.fromId('00:00:00:00:00:01'),
          advertisementData: AdvertisementData(
            advName: name,
            txPowerLevel: null,
            appearance: null,
            connectable: false,
            manufacturerData: {},
            serviceData: {},
            serviceUuids: [Guid(uuid)],
          ),
          rssi: rssi,
          timeStamp: now,
        ),
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stable in-range observations never warn or end the exam', () async {
    final student = await SimulatedStudent.start();
    for (var t = 0; t <= 30000; t += 1000) {
      student.tick(t, rssi: -73);
    }
    expect(student.readings, everyElement((-73, true)));
    expect(student.events, isEmpty);
  });

  for (final threshold in [-85, -90]) {
    test('$threshold dBm accepts equality and rejects one dBm below', () async {
      final student = await SimulatedStudent.start(
        threshold: threshold,
        smoothing: 0,
      );
      student.tick(0, rssi: threshold - 1);
      student.tick(1000, rssi: threshold);
      student.tick(2000, rssi: threshold + 1);
      expect(student.readings, [
        (threshold - 1, false),
        (threshold, true),
        (threshold + 1, true),
      ]);
      expect(student.events, ['warning', 'returned']);
    });
  }

  test(
    'fluctuations and short signal loss are smoothed across a scan gap',
    () async {
      final student = await SimulatedStudent.start();
      student.tick(0, rssi: -84);
      student.tick(1000, rssi: -87);
      student.tick(2000);
      student.tick(2900, rssi: -85);
      student.tick(5800);
      expect(student.readings, [
        (-84, true),
        (-87, true),
        (-87, true),
        (-85, true),
        (-85, true),
      ]);
      expect(student.events, isEmpty);
    },
  );

  test(
    'prolonged signal loss warns at the smoothing boundary and ends at grace expiry',
    () async {
      final student = await SimulatedStudent.start();
      student.tick(0, rssi: -80);
      student.tick(2999);
      expect(student.events, isEmpty);
      student.tick(3000);
      student.tick(12999);
      expect(student.events, ['warning']);
      student.tick(13000);
      student.tick(23000);
      expect(student.events, ['warning', 'auto-end']);
    },
  );

  test(
    'stable weak signal warns once per incident and recovery resets grace',
    () async {
      final student = await SimulatedStudent.start(smoothing: 0);
      student.tick(0, rssi: -95);
      student.tick(1000, rssi: -95);
      student.tick(9000, rssi: -95);
      expect(student.events, ['warning']);
      student.tick(9999, rssi: -85);
      student.tick(10000, rssi: -95);
      student.tick(19999, rssi: -95);
      expect(student.events, ['warning', 'returned', 'warning']);
      student.tick(20000, rssi: -95);
      expect(student.events, ['warning', 'returned', 'warning', 'auto-end']);
    },
  );

  test('a strong beacon with the wrong UUID and name is ignored', () async {
    final student = await SimulatedStudent.start();
    student.tick(0, rssi: -30, uuid: otherBeacon, name: 'another room');
    expect(student.monitor.lastExamBeaconMatch, isNull);
    expect(student.readings, [(-86, false)]);
    expect(student.events, ['warning']);
    student.tick(1000, rssi: -70);
    expect(student.monitor.lastExamBeaconMatch?.uuidMatched, isTrue);
    expect(student.events, ['warning', 'returned']);
  });

  test(
    'two simulated students maintain independent grace and readings',
    () async {
      final alice = await SimulatedStudent.start();
      final bob = await SimulatedStudent.start(threshold: -90);
      alice.tick(0, rssi: -88);
      bob.tick(0, rssi: -88);
      alice.tick(10000);
      bob.tick(10000, rssi: -88);
      expect(alice.events, ['warning', 'auto-end']);
      expect(bob.events, isEmpty);
      expect(bob.readings, [(-88, true), (-88, true)]);
    },
  );
}
