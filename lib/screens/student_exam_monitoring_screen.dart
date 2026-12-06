import '../ui/adaptive_layout.dart';
import 'dart:async';
import '../services/exam_recovery_service.dart';

import 'package:flutter/material.dart';

import '../config.dart';
import '../services/ble_service.dart';
import '../services/supabase_service.dart';
import '../util/user_error_message.dart';
import '../ui/exam_ui.dart';
import '../ui/responsive.dart';
import '../ui/student_attendance_ui.dart';
import 'take_exam_screen.dart';

class StudentExamMonitoringScreen extends StatefulWidget {
  const StudentExamMonitoringScreen({
    super.key,
    required this.studentId,
    required this.studentName,
    required this.offering,
    required this.session,
    required this.attempt,
    this.autoOpenExam = false,
  });

  final String studentId;
  final String studentName;
  final SubjectOffering offering;
  final ExamSession session;
  final ExamAttempt attempt;
  final bool autoOpenExam;

  @override
  State<StudentExamMonitoringScreen> createState() =>
      _StudentExamMonitoringScreenState();
}

class _StudentExamMonitoringScreenState
    extends State<StudentExamMonitoringScreen>
    with WidgetsBindingObserver {
  final _exam = ExamService();
  final _ble = BleService();
  final _recovery = ExamRecoveryService.instance;
  bool _background = false, _resuming = false;
  bool _participationVerified = false;
  bool _polling = false;
  bool _bleRunning = false, _bleStarting = false;
  Future<String?>? _blePermissionCheck;
  void _stopBleMonitor() {
    _bleRunning = false;
    _ble.stopExamProximityMonitoring();
  }

  DateTime? _lastBackNotice;

  Future<void> _syncIncidents() async {
    try {
      await _recovery.sync(widget.studentId);
    } catch (e) {
      debugPrint("[exam] incident pending: $e");
    }
  }

  bool _inRange = false;
  int? _rssi;
  DateTime? _lastSeenInRangeAt;
  bool _monitoring = true;
  bool _ended = false;
  bool _sessionEnded = false;
  ExamSession? _liveSession;
  String _attemptStatus = 'in_progress';
  int _violationCount = 0;
  bool _submittedMcq = false;
  ExamAttempt? _submittedAttempt;
  int? _questionCount;
  String? _terminationMessage;
  bool _terminationDialogShown = false;
  bool _takeExamRouteOpen = false;

  Timer? _sessionPollTimer;
  bool _warningDialogOpen = false;
  bool _autoEndInProgress = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attemptStatus = widget.attempt.status;
    _violationCount = widget.attempt.violationCount;
    _submittedMcq = widget.attempt.status == 'completed';
    _liveSession = widget.session;
    unawaited(_rememberAttempt());
    unawaited(_loadQuestionCount());
    unawaited(
      _recovery
          .foreground(widget.studentId)
          .then((_) => _syncIncidents())
          .catchError((Object e) {
            debugPrint("[exam] local incident storage: $e");
          }),
    );
    unawaited(_initMonitoring());
  }

  Future<void> _rememberAttempt() async {
    try {
      final j = await _recovery.journal(widget.studentId);
      if (!j.containsKey(widget.attempt.id) && !widget.attempt.isTerminal) {
        await _recovery.saveProgress(
          widget.studentId,
          widget.attempt.id,
          {},
          0,
        );
      }
    } catch (e) {
      debugPrint('[exam] checkpoint failed: $e');
    }
  }

  String get _sessionStatus => _liveSession?.status ?? widget.session.status;

  String get _displayStatusLabel => ExamService.studentExamStatusLabel(
    attemptStatus: _attemptStatus,
    sessionStatus: _sessionStatus,
  );

  String get _appBarTitle {
    if (_sessionEnded || _liveSession?.isTerminal == true) {
      return 'Exam ended';
    }
    if (_attemptStatus == 'completed') return 'Exam submitted';
    return 'Exam in progress';
  }

  String _beaconAdvertisedName() {
    final configured = widget.offering.beaconName.trim();
    if (configured.isNotEmpty) return configured;
    final code = widget.offering.subjectCode.trim();
    if (code.isNotEmpty) return code;
    return AppConfig.defaultBeaconName;
  }

  String get _beaconUuid => ExamService.resolveBeaconUuid(
    session: widget.session,
    offeringBeaconUuid: widget.offering.beaconUuid,
  );

  int get _rssiThreshold => widget.session.rssiThreshold;

  Future<void> _initMonitoring() async {
    _sessionPollTimer?.cancel();
    _sessionPollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_checkSessionAndAttempt());
      unawaited(_syncIncidents());
    });

    if (widget.autoOpenExam &&
        mounted &&
        !_ended &&
        widget.attempt.status == 'in_progress' &&
        !widget.session.isTerminal) {
      // Restore the answer route before any BLE permission UI or poll can
      // leave the student looking at the waiting area after relaunch.
      _blePermissionCheck = _ble.examBlePermissionIssue();
      unawaited(
        _blePermissionCheck!
            .then((issue) {
              if (issue != null) _toast(issue);
            })
            .catchError((Object e) {
              debugPrint('[exam] BLE permission check during recovery: $e');
            }),
      );
      unawaited(
        _checkSessionAndAttempt().catchError((Object e) {
          debugPrint('[exam] recovery monitor check failed: $e');
        }),
      );
      unawaited(
        _startBleMonitor().catchError((Object e) {
          debugPrint('[exam] BLE monitor could not start during recovery: $e');
        }),
      );
      await _openTakeExam();
      return;
    }

    _blePermissionCheck ??= _ble.examBlePermissionIssue();
    final permissionIssue = await _blePermissionCheck!;
    if (permissionIssue != null && mounted) {
      _toast(permissionIssue);
    }
    await _checkSessionAndAttempt();
    if (_ended || !mounted) return;
    try {
      await _startBleMonitor();
    } catch (e) {
      debugPrint('[exam] BLE monitor could not start: $e');
    }
  }

  Future<void> _loadQuestionCount() async {
    try {
      final paper = await _exam.loadStudentPaper(widget.attempt.id);
      final n = (paper['questions'] as List).length;
      if (mounted) setState(() => _questionCount = n);
    } catch (_) {}
  }

  Future<void> _openTakeExam() async {
    if (_sessionEnded || _liveSession?.isTerminal == true) {
      _toast('This exam session has ended.');
      return;
    }
    if (_ended ||
        _terminationMessage != null ||
        _attemptStatus != 'in_progress') {
      return;
    }
    _takeExamRouteOpen = true;
    final submitted = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => TakeExamScreen(
          session: widget.session,
          attempt: widget.attempt,
          offering: widget.offering,
        ),
      ),
    );
    _takeExamRouteOpen = false;
    if (submitted == true && mounted) {
      try {
        final fresh = await _exam.getExamAttemptById(widget.attempt.id);
        if (!mounted) return;
        setState(() {
          _submittedMcq = true;
          if (fresh != null) {
            _attemptStatus = fresh.status;
            _submittedAttempt = fresh;
          }
        });
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              userErrorMessage(
                e,
                fallback: 'Could not refresh the exam result. Please retry.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _checkSessionAndAttempt() async {
    if (_ended || _polling) return;
    _polling = true;
    _participationVerified = false;

    try {
      final recovery = await _recovery.recover(attemptId: widget.attempt.id);
      if (recovery == null) return;
      final recoveredAttempt = recovery['attempt'] as Map;
      final recoveredSession = recovery['session'] as Map;
      final status = recoveredAttempt['status'] as String;
      _participationVerified =
          (status == 'in_progress' || status == 'completed') &&
          recoveredSession['status'] == 'active';
      if (status == 'completed') {
        final fresh = await _exam.getExamAttemptById(widget.attempt.id);
        if (mounted) {
          setState(() {
            _submittedMcq = true;
            _attemptStatus = 'completed';
            _submittedAttempt = fresh;
          });
        }
      } else if (status == 'auto_ended' || status == 'flagged') {
        final localProgress =
            (await _recovery.journal(widget.studentId))[widget.attempt.id]
                as Map?;
        await _markTerminated(
          status,
          (recovery['termination_reason'] as String?) ??
              (localProgress?['termination_reason'] as String?) ??
              'Your exam attempt was terminated. Please wait for your teacher.',
        );
      } else if (status != 'in_progress') {
        await _finishMonitoring(
          status: status,
          message: 'Your exam attempt has ended. You may leave this screen.',
        );
        return;
      }
      final sessionRow = await _exam.getExamSessionById(widget.session.id);
      if (sessionRow != null) {
        if (mounted) {
          setState(() => _liveSession = sessionRow);
        }
        if (sessionRow.isTerminal) {
          await _onSessionEnded(sessionRow);
          return;
        }
      }

      if (!_monitoring) return;

      final fresh = await _exam.getExamAttemptById(widget.attempt.id);
      if (fresh != null) {
        if (mounted) {
          setState(() {
            _attemptStatus = fresh.status;
            _violationCount = fresh.violationCount;
            if (fresh.status == 'completed') {
              _submittedMcq = true;
              _submittedAttempt = fresh;
            }
          });
        }
        if (fresh.status == 'auto_ended' || fresh.status == 'flagged') {
          await _markTerminated(
            fresh.status,
            _terminationMessage ??
                'Your exam attempt was terminated. Please wait for your teacher.',
          );
        }
      }
      if (_participationVerified &&
          _terminationMessage == null &&
          _monitoring &&
          !_background &&
          !_bleRunning) {
        if (widget.autoOpenExam) {
          unawaited(
            _startBleMonitor().catchError((Object e) {
              debugPrint(
                '[exam] BLE monitor could not start during recovery: $e',
              );
            }),
          );
        } else {
          await _startBleMonitor();
        }
      }
      if (!_participationVerified) _stopBleMonitor();
    } catch (e) {
      debugPrint('[exam] session/attempt poll: $e');
    } finally {
      _polling = false;
    }
  }

  Future<void> _onSessionEnded(ExamSession sessionRow) async {
    if (_ended) return;

    _monitoring = false;
    _sessionEnded = true;
    _sessionPollTimer?.cancel();
    _stopBleMonitor();

    try {
      final fresh = await _exam.getExamAttemptById(widget.attempt.id);
      if (fresh != null && mounted) {
        setState(() {
          _attemptStatus = fresh.status;
          _violationCount = fresh.violationCount;
          if (fresh.status == 'completed') {
            _submittedMcq = true;
            _submittedAttempt = fresh;
          }
        });
      }
    } catch (e) {
      debugPrint('[exam] refresh attempt on session end: $e');
    }
    try {
      await _recovery.clearProgress(widget.studentId, widget.attempt.id);
    } catch (e) {
      debugPrint('[exam] could not clear closed-session recovery state: $e');
    }

    if (!mounted) return;
    setState(() {});

    final endedLabel = sessionRow.status == 'cancelled'
        ? 'cancelled'
        : 'ended by your teacher';
    await _finishMonitoring(
      status: _attemptStatus,
      message: 'The exam session was $endedLabel. You can leave this screen.',
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _persistProximityLog({
    required int rssi,
    required bool isInRange,
  }) async {
    try {
      await _exam.saveProximityLog(
        examAttemptId: widget.attempt.id,
        studentId: widget.studentId,
        examSessionId: widget.session.id,
        isInRange: isInRange,
        rssi: isInRange ? rssi : null,
      );
    } catch (e) {
      debugPrint('[exam] proximity log error: $e');
    }
  }

  Future<void> _handleOutOfRange() async {
    if (_ended || _sessionEnded) return;
    _violationCount += 1;
    try {
      if (_attemptStatus == 'in_progress') {
        await _exam.updateExamAttemptStatus(
          attemptId: widget.attempt.id,
          status: 'in_progress',
          violationCount: _violationCount,
        );
      }
      await _exam.createExamAlert(
        examSessionId: widget.session.id,
        studentId: widget.studentId,
        examAttemptId: widget.attempt.id,
        alertType: 'out_of_range',
        message: ExamService.teacherAlertMessage(
          alertType: 'out_of_range',
          studentName: widget.studentName,
        ),
      );
    } catch (e) {
      debugPrint('[exam] out_of_range alert error: $e');
    }
    if (mounted) {
      setState(() {});
      await _showOutOfRangeWarning();
    }
  }

  Future<void> _handleReturnedInRange() async {
    if (_ended || _sessionEnded) return;
    try {
      await _exam.createExamAlert(
        examSessionId: widget.session.id,
        studentId: widget.studentId,
        examAttemptId: widget.attempt.id,
        alertType: 'returned_in_range',
        message: ExamService.teacherAlertMessage(
          alertType: 'returned_in_range',
          studentName: widget.studentName,
        ),
      );
    } catch (e) {
      debugPrint('[exam] returned_in_range alert error: $e');
    }
  }

  Future<void> _handleAutoEndRequired() async {
    if (_ended || _autoEndInProgress) return;
    _autoEndInProgress = true;
    try {
      final journal = await _recovery.journal(widget.studentId);
      final attemptProgress = journal[widget.attempt.id] as Map?;
      final rawAnswers = attemptProgress?['answers'];
      final answers = rawAnswers is Map
          ? Map<String, String>.from(rawAnswers)
          : <String, String>{};
      await _exam.autoEndExamAttempt(
        attemptId: widget.attempt.id,
        answersByQuestionId: answers,
        violationCount: _violationCount,
      );
    } catch (e) {
      debugPrint('[exam] auto_end error: $e');
      _autoEndInProgress = false;
      _toast(
        userErrorMessage(
          e,
          fallback:
              'The exam could not be finalized yet. Keep the app open and reconnect.',
        ),
      );
      return;
    }
    await _finishMonitoring(
      status: 'auto_ended',
      message:
          'Your exam was auto-ended because you were out of range for more than '
          '${widget.session.gracePeriodSeconds} seconds.',
    );
  }

  Future<void> _showOutOfRangeWarning() async {
    if (_warningDialogOpen || !mounted || _ended) return;
    _warningDialogOpen = true;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: StudentAttendanceUi.surfaceElevated,
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orangeAccent),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Out of range',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'You left the exam proximity zone. Return within '
          '${widget.session.gracePeriodSeconds} seconds or your attempt will end automatically.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    _warningDialogOpen = false;
  }

  Future<void> _finishMonitoring({
    required String status,
    required String message,
  }) async {
    if (status == 'auto_ended' || status == 'flagged') {
      await _markTerminated(status, message);
      return;
    }
    _monitoring = false;
    _ended = true;
    _attemptStatus = status;
    _sessionPollTimer?.cancel();
    _stopBleMonitor();
    if (!mounted) return;
    setState(() {});
    await _showInfoDialog('Exam ended', message);
    // Stay on this route: the answer route may currently be above it.
    // Its own authoritative check releases its guard.
  }

  Future<void> _markTerminated(String status, String message) async {
    _attemptStatus = status;
    _monitoring = false;
    _stopBleMonitor();
    try {
      await _recovery.retainAttemptForRecovery(
        widget.studentId,
        widget.attempt.id,
        status: status,
        sessionId: widget.session.id,
        terminationReason: message,
      );
    } catch (e) {
      debugPrint('[exam] could not retain terminated attempt: $e');
    }
    if (mounted) {
      setState(() => _terminationMessage = message);
    }
    if (_terminationDialogShown || !mounted) return;
    _terminationDialogShown = true;
    if (_takeExamRouteOpen && ModalRoute.of(context)?.isCurrent != true) {
      Navigator.of(context).pop(false);
    }
    await _showInfoDialog('Exam terminated', message);
  }

  Future<void> _showInfoDialog(String title, String body) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: StudentAttendanceUi.surfaceElevated,
        title: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(body, style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _startBleMonitor() async {
    if (!_participationVerified ||
        _background ||
        _ended ||
        _terminationMessage != null ||
        _bleRunning ||
        _bleStarting) {
      return;
    }
    _bleStarting = true;
    try {
      final permissionIssue = await (_blePermissionCheck ??= _ble
          .examBlePermissionIssue());
      if (permissionIssue != null) {
        _toast(permissionIssue);
        return;
      }
      await _ble.monitorExamProximity(
        expectedBleUuid: _beaconUuid,
        beaconName: _beaconAdvertisedName(),
        rssiThreshold: _rssiThreshold,
        gracePeriodSeconds: widget.session.gracePeriodSeconds,
        smoothingSeconds: AppConfig.examProximitySmoothingSeconds,
        onReading: (rssi, inRange) {
          if (!mounted || _ended || _background) return;
          setState(() {
            _inRange = inRange;
            _rssi = rssi;
            if (inRange) {
              _lastSeenInRangeAt = DateTime.now();
            }
          });
          unawaited(_persistProximityLog(rssi: rssi, isInRange: inRange));
        },
        onOutOfRange: () {
          if (!mounted || _ended || _background) return;
          unawaited(_handleOutOfRange());
        },
        onReturnedInRange: () {
          if (!mounted || _ended || _background) return;
          unawaited(_handleReturnedInRange());
        },
        onAutoEndRequired: () {
          if (!mounted ||
              _ended ||
              _background ||
              _attemptStatus == 'completed' ||
              _autoEndInProgress) {
            return;
          }
          unawaited(_handleAutoEndRequired());
        },
      );
      _bleRunning = true;
      if (_background || _ended || !mounted) _stopBleMonitor();
    } finally {
      _bleStarting = false;
    }
  }

  Future<void> _resumeExamBleMonitor() async {
    if (_ended || !_monitoring || _resuming) return;
    _resuming = true;
    try {
      await _checkSessionAndAttempt();
      if (!_ended && !_background) await _startBleMonitor();
    } finally {
      _resuming = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _background = false;
      unawaited(
        _recovery
            .foreground(widget.studentId)
            .then((_) => _syncIncidents())
            .catchError((Object e) {
              debugPrint('[exam] journal: $e');
            }),
      );
      if (!_ended) unawaited(_resumeExamBleMonitor());
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (_background || _ended) return;
      _background = true;
      _stopBleMonitor();
      if ((_attemptStatus == 'in_progress' || _attemptStatus == 'completed') &&
          _sessionStatus == 'active') {
        unawaited(
          _recovery
              .background(widget.studentId, widget.attempt.id)
              .then((_) => _syncIncidents())
              .catchError((Object e) {
                debugPrint('[exam] journal: $e');
              }),
        );
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionPollTimer?.cancel();
    _stopBleMonitor();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hPad = AppBreakpoints.horizontalPadding(context);
    final subjectLabel =
        '${widget.offering.subjectCode} - ${widget.offering.subjectTitle}';
    final statusLabel = _inRange ? 'In Range' : 'Out of Range';
    final statusColor = _inRange
        ? StudentAttendanceUi.success
        : Colors.orangeAccent;

    return PopScope(
      canPop: _sessionEnded,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        if (_lastBackNotice != null &&
            now.difference(_lastBackNotice!).inSeconds < 3) {
          return;
        }
        _lastBackNotice = now;
        _toast(
          'Examination in progress. You cannot leave until completed or released by your teacher.',
        );
      },
      child: Theme(
        data: ExamUi.studentThemeOverlay(Theme.of(context)),
        child: Builder(
          builder: (context) {
            return Scaffold(
              appBar: AppBar(
                automaticallyImplyLeading: _sessionEnded,
                title: Text(_appBarTitle),
              ),
              body: ResponsivePage(
                maxWidth: 1040,
                child: ListView(
                  padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 32),
                  children: [
                    Text(
                      widget.session.examTitle,
                      style: ExamUi.titleMedium(
                        context,
                      )?.copyWith(fontSize: 20),
                    ),
                    const SizedBox(height: 6),
                    Text(subjectLabel, style: ExamUi.bodySecondary(context)),
                    Text(
                      'Code ${widget.session.examCode}  Section ${widget.offering.section}',
                      style: ExamUi.bodySecondary(context),
                    ),
                    if (_terminationMessage != null) ...[
                      const SizedBox(height: 12),
                      Card(
                        color: Colors.redAccent.withValues(alpha: 0.12),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(
                                Icons.gpp_bad_rounded,
                                color: Colors.redAccent,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _terminationMessage!,
                                  style: ExamUi.body(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (_sessionEnded || _liveSession?.isTerminal == true) ...[
                      Card(
                        color: Colors.orangeAccent.withValues(alpha: 0.12),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.event_busy_rounded,
                                color: Colors.orangeAccent,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Session $_sessionStatus. '
                                  'Status: $_displayStatusLabel',
                                  style: ExamUi.body(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          children: [
                            Icon(
                              _sessionEnded
                                  ? Icons.event_busy_rounded
                                  : (_terminationMessage != null
                                        ? Icons.gpp_bad_rounded
                                        : (_inRange
                                              ? Icons.sensors_rounded
                                              : Icons.sensors_off_rounded)),
                              size: 48,
                              color:
                                  _sessionEnded || _terminationMessage != null
                                  ? Colors.orangeAccent
                                  : statusColor,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _sessionEnded
                                  ? _displayStatusLabel
                                  : (_terminationMessage != null
                                        ? 'Exam terminated'
                                        : statusLabel),
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                color:
                                    _sessionEnded || _terminationMessage != null
                                    ? Colors.orangeAccent
                                    : statusColor,
                              ),
                            ),
                            if (_rssi != null &&
                                !_sessionEnded &&
                                _terminationMessage == null) ...[
                              const SizedBox(height: 8),
                              Text(
                                'RSSI $_rssi (threshold $_rssiThreshold)',
                                style: ExamUi.bodySecondary(context),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Text(
                              'Exam: $_displayStatusLabel  Violations: $_violationCount',
                              style: ExamUi.bodySecondary(context),
                            ),
                            if (!_sessionEnded &&
                                _terminationMessage == null) ...[
                              const SizedBox(height: 4),
                              Text(
                                'Grace period: ${widget.session.gracePeriodSeconds}s out of range before auto-end',
                                textAlign: TextAlign.center,
                                style: ExamUi.bodySecondary(context),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_attemptStatus == 'in_progress' &&
                        !_sessionEnded &&
                        _terminationMessage == null) ...[
                      FilledButton.icon(
                        onPressed: _openTakeExam,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(
                          _questionCount == null
                              ? 'Resume exam'
                              : 'Resume exam ($_questionCount questions)',
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_questionCount != null && _questionCount! > 0) ...[
                      if (_submittedMcq)
                        Card(
                          color: StudentAttendanceUi.success.withValues(
                            alpha: 0.12,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  'Thank you for answering. Please wait for the other students to finish. This session is still being monitored, and you can return to your dashboard after your teacher ends it.',
                                  style: ExamUi.body(context),
                                ),
                                if (_submittedAttempt != null) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    'Score: ${_submittedAttempt!.percentageScore.toStringAsFixed(1)}%  '
                                    'Time: ${ExamService.formatCompletionTime(_submittedAttempt!.completionSeconds)}',
                                    style: ExamUi.bodySecondary(context),
                                  ),
                                  Text(
                                    'Submitted: ${ExamUi.formatExamDateTime(ExamService.resolveAttemptSubmittedAt(submittedAt: _submittedAttempt!.submittedAt, endedAt: _submittedAttempt!.endedAt))}',
                                    style: ExamUi.bodySecondary(context),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                    ] else if (_questionCount == 0 && !_sessionEnded)
                      Text(
                        'Waiting for exam questions from your teacher.',
                        textAlign: TextAlign.center,
                        style: ExamUi.bodySecondary(context),
                      ),
                    if (!_sessionEnded)
                      Text(
                        'Stay near the teacher device. Brief signal drops are ignored for '
                        '${AppConfig.examProximitySmoothingSeconds}s. '
                        'Grace period: ${widget.session.gracePeriodSeconds}s out of range before auto-end.',
                        textAlign: TextAlign.center,
                        style: ExamUi.bodySecondary(
                          context,
                        )?.copyWith(height: 1.35),
                      ),
                    if (AppConfig.showExamBleDebugPanel) ...[
                      const SizedBox(height: 16),
                      _examBleDebugPanel(context),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _examBleDebugPanel(BuildContext context) {
    final detectedRssi = _rssi;
    final threshold = _rssiThreshold;
    final inRangeNow = detectedRssi != null && detectedRssi >= threshold;
    final match = _ble.lastExamBeaconMatch;

    return Card(
      color: StudentAttendanceUi.surface.withValues(alpha: 0.6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'BLE debug (dev)',
              style: ExamUi.labelOnCard(
                context,
              )?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            _debugRow(context, 'Expected UUID', _beaconUuid),
            _debugRow(context, 'Expected beacon name', _beaconAdvertisedName()),
            _debugRow(context, 'Current threshold', '$threshold'),
            _debugRow(
              context,
              'Last detected RSSI',
              detectedRssi?.toString() ?? '-',
            ),
            _debugRow(
              context,
              'Found UUIDs',
              (match?.foundServiceUuids ?? const []).isEmpty
                  ? '-'
                  : match!.foundServiceUuids.join(', '),
            ),
            _debugRow(context, 'Found beacon name', match?.beaconName ?? '-'),
            _debugRow(
              context,
              'UUID matched',
              (match?.uuidMatched ?? false) ? 'true' : 'false',
            ),
            _debugRow(
              context,
              'Name matched',
              (match?.nameMatched ?? false) ? 'true' : 'false',
            ),
            _debugRow(context, 'Final inRange', _inRange ? 'true' : 'false'),
            _debugRow(
              context,
              'Signal inRange (RSSI)',
              inRangeNow ? 'true' : 'false',
            ),
            _debugRow(
              context,
              'Last seen',
              _lastSeenInRangeAt?.toIso8601String() ?? '-',
            ),
          ],
        ),
      ),
    );
  }

  Widget _debugRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: ExamUi.bodySecondary(context)?.copyWith(fontSize: 11),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: ExamUi.bodySecondary(
                context,
              )?.copyWith(fontSize: 11, fontFamily: 'monospace'),
            ),
          ),
        ],
      ),
    );
  }
}

