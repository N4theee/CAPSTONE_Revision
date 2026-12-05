import 'dart:async';
import '../services/exam_recovery_service.dart';
import 'exam_access_dialog.dart';
import '../ui/adaptive_layout.dart';
import 'package:flutter/material.dart';

import '../services/supabase_service.dart';
import '../util/user_error_message.dart';
import '../ui/exam_ui.dart';
import '../ui/responsive.dart';
import '../ui/student_attendance_ui.dart';

/// Student MCQ exam — answer and submit (proximity monitoring runs on parent screen).
class TakeExamScreen extends StatefulWidget {
  const TakeExamScreen({
    super.key,
    required this.session,
    required this.attempt,
    required this.offering,
  });

  final ExamSession session;
  final ExamAttempt attempt;
  final SubjectOffering offering;

  @override
  State<TakeExamScreen> createState() => _TakeExamScreenState();
}

class _TakeExamScreenState extends State<TakeExamScreen>
    with WidgetsBindingObserver {
  final _recovery = ExamRecoveryService.instance;
  final _scroll = ScrollController();
  bool _released = false, _verified = false, _checking = false;
  DateTime? _serverDeadline;
  Duration _serverOffset = Duration.zero;
  Timer? _verifyTimer;
  DateTime? _lastBackNotice;

  Future<void> _saveLocal() async {
    if (_loading || _questions.isEmpty || _released) return;
    await _recovery.saveProgress(
      widget.attempt.studentId,
      widget.attempt.id,
      Map.of(_selectedByQuestion),
      _scroll.hasClients ? _scroll.offset : 0,
      sessionId: widget.session.id,
      deadline: _serverDeadline,
    );
  }

  Future<void>? _verificationFuture;
  Future<void> _verify() =>
      _verificationFuture ??= _performVerification().whenComplete(() {
        _verificationFuture = null;
      });
  Future<void> _performVerification() async {
    if (_checking || _released) return;
    _checking = true;
    try {
      final r = await _recovery.recover(attemptId: widget.attempt.id);
      if (!mounted || r == null) throw StateError("Attempt unavailable");
      _serverDeadline = DateTime.parse(r["deadline"] as String);
      _serverOffset = DateTime.parse(
        r["server_now"] as String,
      ).difference(DateTime.now());
      final a = r["attempt"] as Map;
      final session = r["session"] as Map;
      setState(() {
        _released =
            a["status"] != "in_progress" ||
            session["status"] == "ended" ||
            session["status"] == "cancelled";
        _verified = r["editable"] == true;
      });
      if (_released) {
        await _recovery.clearProgress(
          widget.attempt.studentId,
          widget.attempt.id,
        );
      }
    } catch (_) {
      if (mounted) setState(() => _verified = false);
    } finally {
      _checking = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_verify());
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      setState(() => _verified = false);
      unawaited(
        _saveLocal().catchError((Object e) {
          if (mounted) setState(() => _saveError = "Local save failed: $e");
        }),
      );
    }
  }

  final _exam = ExamService();
  bool _loading = true;
  String? _error;
  List<ExamQuestion> _questions = [];
  final Map<String, String> _selectedByQuestion = {};
  bool _submitting = false;
  Timer? _saveTimer, _clock;
  Future<void> _saveQueue = Future<void>.value();
  String? _saveError;
  bool _autoSubmitted = false;
  DateTime get _deadline {
    if (_serverDeadline != null) return _serverDeadline!;
    final own = widget.attempt.startedAt.add(
      Duration(minutes: widget.session.durationMinutes),
    );
    final end = widget.session.endsAt;
    return end != null && end.isBefore(own) ? end : own;
  }

  int get _secondsLeft => _deadline
      .difference(DateTime.now().add(_serverOffset))
      .inSeconds
      .clamp(0, 28800);
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _verifyTimer?.cancel();
    _scroll.dispose();
    _clock?.cancel();
    _saveTimer?.cancel();
    // Progress is persisted on each interaction, never rely on dispose.
    super.dispose();
  }

  Future<void> _persistAnswers() {
    final snapshot = Map<String, String>.from(_selectedByQuestion);
    _saveQueue = _saveQueue.then((_) async {
      try {
        await _verify();
        if (!_verified || _released) return;
        await _exam.saveStudentAnswers(widget.attempt.id, snapshot);
        await _recovery.acknowledgeAnswers(
          widget.attempt.studentId,
          widget.attempt.id,
        );
        if (mounted) setState(() => _saveError = null);
      } catch (_) {
        if (mounted) {
          setState(
            () => _saveError =
                'Answers are not saved yet. Keep this screen open and retry submission when connected.',
          );
        }
      }
    });
    return _saveQueue;
  }

  void _scheduleSave() {
    unawaited(
      _saveLocal().catchError((Object e) {
        if (mounted) setState(() => _saveError = "Local save failed: $e");
      }),
    );
    _saveTimer?.cancel();
    _saveTimer = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_persistAnswers()),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _verifyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(
        _verify().then((_) {
          if (_verified && !_loading && !_released) return _persistAnswers();
        }),
      );
    });
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await ensureExamAccess(
            context,
            role: 'student',
            actorId: widget.attempt.studentId,
          ) ||
          !mounted) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = "Exam verification required. Retry to continue.";
          });
        }
        return;
      }
      await _verify();
      if (!_verified) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = _released
                ? "Examination finalized. You may leave this screen."
                : "Awaiting server verification. Reconnect or wait for your teacher to resume, then retry.";
          });
        }
        return;
      }
      final sessionRow = await _exam.getExamSessionById(widget.session.id);
      if (sessionRow != null && sessionRow.isTerminal) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error =
              'This exam session has ended (${sessionRow.status}). '
              'You cannot submit answers anymore.';
        });
        return;
      }

      final fresh = await _exam.getExamAttemptById(widget.attempt.id);
      if (fresh != null && fresh.isTerminal) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error =
              'This exam was already submitted (${fresh.status}). Score: '
              '${fresh.percentageScore.toStringAsFixed(1)}%';
        });
        return;
      }

      // Resume legacy attempts through the same server assignment path too.
      await _exam.createExamAttempt(
        examSessionId: widget.session.id,
        studentId: widget.attempt.studentId,
      );
      final paper = await _exam.loadStudentPaper(widget.attempt.id);
      final questions = ExamService.paperQuestions(paper, widget.session.id);
      _selectedByQuestion.addAll(
        Map<String, String>.from(paper['answers'] as Map),
      );
      final journal = await _recovery.journal(widget.attempt.studentId);
      final local = journal[widget.attempt.id] as Map?;
      if (local != null) {
        _selectedByQuestion.addAll(
          Map<String, String>.from(local['answers'] as Map),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) {
            _scroll.jumpTo(
              (local['offset'] as num).toDouble().clamp(
                0,
                _scroll.position.maxScrollExtent,
              ),
            );
          }
        });
      }
      unawaited(_persistAnswers());
      _clock?.cancel();
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {});
        if (_secondsLeft == 0 && !_autoSubmitted && !_submitting) {
          _autoSubmitted = true;
          unawaited(_verify());
        }
      });
      if (!mounted) return;
      if (questions.isEmpty) {
        setState(() {
          _questions = [];
          _loading = false;
          _error =
              'No questions for this exam yet. Ask your teacher to add questions.';
        });
        return;
      }
      setState(() {
        _questions = questions;
        _loading = false;
      });
    } on ExamServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = userErrorMessage(
          e.message,
          fallback: 'Could not load the exam questions. Please retry.',
        );
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallback:
              'Your answer could not be saved yet. Check your connection and retry.',
        );
        _loading = false;
      });
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  int get _unansweredCount =>
      _questions.where((q) => !_selectedByQuestion.containsKey(q.id)).length;

  Future<void> _confirmSubmit() async {
    if (!widget.attempt.canSubmitMcq) {
      _toast('This attempt can no longer be submitted.');
      return;
    }

    final unanswered = _unansweredCount;
    if (unanswered > 0) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: StudentAttendanceUi.surfaceElevated,
          title: const Text(
            'Unanswered questions',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: Text(
            'You have $unanswered unanswered question(s). Submit anyway?',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Go back'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Submit anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: StudentAttendanceUi.surfaceElevated,
          title: const Text(
            'Submit exam?',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'You cannot change answers after submitting.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Submit'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    await _submit();
  }

  Future<void> _submit() async {
    if (_submitting || !_verified || _released) return;
    _saveTimer?.cancel();
    setState(() => _submitting = true);
    try {
      if (!await ensureExamAccess(
            context,
            role: 'student',
            actorId: widget.attempt.studentId,
          ) ||
          !mounted) {
        if (mounted) setState(() => _submitting = false);
        return;
      }
      await _verify();
      if (!_verified || _released) {
        if (mounted) setState(() => _submitting = false);
        return;
      }
      await _saveQueue;
      final result = await _exam.submitExamAttempt(
        attemptId: widget.attempt.id,
        answersByQuestionId: Map.from(_selectedByQuestion),
      );
      _clock?.cancel();
      _autoSubmitted = true;
      await _recovery.clearProgress(
        widget.attempt.studentId,
        widget.attempt.id,
      );
      if (mounted) setState(() => _released = true);
      if (!mounted) return;
      setState(() => _submitting = false);
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: StudentAttendanceUi.surfaceElevated,
          title: const Text(
            'Exam submitted',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: Text(
            'Score: ${result.rawScore}/${result.totalPoints} '
            '(${result.percentageScore.toStringAsFixed(1)}%)\n'
            'Time: ${ExamService.formatCompletionTime(result.completionSeconds)}\n'
            'Submitted: ${ExamUi.formatExamDateTime(result.submittedAt)}',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ExamServiceException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      _toast(
        userErrorMessage(
          e.message,
          fallback:
              'Could not submit your exam. Check your connection and retry.',
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      _toast(
        userErrorMessage(
          e,
          fallback:
              'Your exam could not be submitted. Check your connection and retry.',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hPad = AppBreakpoints.horizontalPadding(context);

    return PopScope(
      canPop: _released,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _released) return;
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
            final textTheme = Theme.of(context).textTheme;
            return Scaffold(
              appBar: AppBar(
                automaticallyImplyLeading: _released,
                title: const Text('Take exam'),
              ),
              body: ResponsivePage(
                maxWidth: 800,
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null && _questions.isEmpty
                    ? Center(
                        child: Padding(
                          padding: EdgeInsets.all(hPad),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.redAccent),
                              ),
                              TextButton(
                                onPressed: _load,
                                child: const Text("Retry verification"),
                              ),
                            ],
                          ),
                        ),
                      )
                    : Column(
                        children: [
                          if (!_verified || _released)
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                _released
                                    ? 'Examination finalized. You may leave.'
                                    : 'Answering paused: awaiting server verification or teacher resume.',
                              ),
                            ),
                          if (!_verified && !_released)
                            TextButton(
                              onPressed: _load,
                              child: const Text('Retry verification'),
                            ),
                          Expanded(
                            child: NotificationListener<ScrollEndNotification>(
                              onNotification: (_) {
                                _scheduleSave();
                                return false;
                              },
                              child: ListView.builder(
                                controller: _scroll,
                                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 16),
                                itemCount: _questions.length + 1,
                                itemBuilder: (context, itemIndex) {
                                  if (itemIndex == 0) {
                                    return Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        hPad,
                                        12,
                                        hPad,
                                        8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Text(
                                            widget.session.examTitle,
                                            style: textTheme.titleMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          Text(
                                            '${widget.session.examCode} • '
                                            '${_questions.length} question(s)',
                                            style: ExamUi.bodySecondary(
                                              context,
                                            ),
                                          ),
                                          if (widget.session.durationMinutes >
                                              0)
                                            Text(
                                              'Time remaining: ${_secondsLeft ~/ 60}:${(_secondsLeft % 60).toString().padLeft(2, '0')}',
                                              style: ExamUi.bodySecondary(
                                                context,
                                              ),
                                            ),
                                        ],
                                      ),
                                    );
                                  }
                                  final index = itemIndex - 1;
                                  final q = _questions[index];
                                  final selected = _selectedByQuestion[q.id];
                                  return Card(
                                    margin: const EdgeInsets.only(bottom: 12),
                                    child: Padding(
                                      padding: const EdgeInsets.all(14),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Q${index + 1} (${q.points} pt${q.points == 1 ? '' : 's'})',
                                            style: textTheme.labelLarge
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                  color:
                                                      StudentAttendanceUi.mint,
                                                ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            q.questionText,
                                            style: textTheme.titleSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                          const SizedBox(height: 10),
                                          ...q.choices.map((c) {
                                            final picked = selected == c.id;
                                            return ExamUi.mcqChoiceTile(
                                              context: context,
                                              letter:
                                                  ExamUi.choiceLetterForOrder(
                                                    c.choiceOrder,
                                                  ),
                                              choiceText: c.choiceText,
                                              selected: picked,
                                              enabled:
                                                  !_submitting &&
                                                  _verified &&
                                                  !_released &&
                                                  _secondsLeft > 0,
                                              onTap: () {
                                                if (!_verified ||
                                                    _released ||
                                                    _secondsLeft <= 0) {
                                                  return;
                                                }
                                                setState(() {
                                                  _selectedByQuestion[q.id] =
                                                      c.id;
                                                });
                                                _scheduleSave();
                                              },
                                            );
                                          }),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          SafeArea(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (_saveError != null)
                                    Text(
                                      _saveError!,
                                      style: const TextStyle(
                                        color: Colors.orangeAccent,
                                      ),
                                    ),
                                  if (_unansweredCount > 0)
                                    Text(
                                      '$_unansweredCount unanswered',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.orangeAccent,
                                        fontSize: 12,
                                      ),
                                    ),
                                  FilledButton(
                                    onPressed:
                                        _submitting ||
                                            !_verified ||
                                            _released ||
                                            _secondsLeft <= 0
                                        ? null
                                        : _confirmSubmit,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: _submitting
                                          ? const SizedBox(
                                              height: 20,
                                              width: 20,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Text('Submit exam'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }
}
