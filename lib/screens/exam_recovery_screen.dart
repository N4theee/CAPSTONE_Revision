import 'package:flutter/material.dart';
import '../services/exam_recovery_service.dart';
import '../util/user_error_message.dart';
import '../services/supabase_service.dart';
import 'exam_access_dialog.dart';
import 'student_exam_monitoring_screen.dart';

/// This route remains visible until recovery is authoritatively resolved.
class ExamRecoveryScreen extends StatefulWidget {
  const ExamRecoveryScreen({super.key, required this.user});
  final AppUser user;
  @override
  State<ExamRecoveryScreen> createState() => _ExamRecoveryScreenState();
}

class _ExamRecoveryScreenState extends State<ExamRecoveryScreen> {
  String? _error;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _recover());
  }

  Future<void> _recover() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await ensureExamAccess(
        context,
        role: 'student',
        actorId: widget.user.linkedId,
      )) {
        throw StateError(
          'Sign in to exams to verify your unfinished examination.',
        );
      }
      final recovery = ExamRecoveryService.instance;
      await recovery.foreground(widget.user.linkedId);
      final journal = await recovery.journal(widget.user.linkedId);
      final retainedAttemptId = recovery.mostRecentRecoverableAttemptId(
        journal,
      );
      // Failed incident uploads must not prevent authoritative attempt recovery.
      try {
        await recovery.sync(widget.user.linkedId);
      } catch (_) {}
      var r = retainedAttemptId == null
          ? null
          : await recovery.recover(attemptId: retainedAttemptId);
      r ??= await recovery.recover();
      if (!mounted) return;
      if (r == null) {
        if (retainedAttemptId != null) {
          throw StateError(
            'Your active exam is saved on this device but could not be verified. Reconnect and retry; this screen will stay open.',
          );
        }
        Navigator.pop(context);
        return;
      }
      final a = r['attempt'] as Map;
      final s = r['session'] as Map;
      if (![
            'in_progress',
            'completed',
            'auto_ended',
            'flagged',
          ].contains(a['status']) ||
          s['status'] == 'ended' ||
          s['status'] == 'cancelled') {
        await recovery.clearProgress(widget.user.linkedId, a['id'] as String);
        if (mounted) Navigator.pop(context);
        return;
      }
      final exam = ExamService();
      final session = await exam.getExamSessionById(s['id'] as String);
      final attempt = await exam.getExamAttemptById(a['id'] as String);
      final offerings = await SupabaseService().getStudentOfferings(
        widget.user.linkedId,
      );
      final offering = offerings
          .where((o) => o.id == s['subject_offering_id'])
          .firstOrNull;
      if (session == null || attempt == null || offering == null) {
        throw StateError(
          'Your examination or enrollment could not be verified.',
        );
      }
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => StudentExamMonitoringScreen(
            studentId: widget.user.linkedId,
            studentName: widget.user.fullName,
            offering: offering,
            session: session,
            attempt: attempt,
            autoOpenExam: attempt.status == 'in_progress',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = userErrorMessage(
            e,
            fallback:
                'Recovery is pending. Reconnect to the internet and retry.',
          );
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Verify examination'),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _error == null
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _recover,
                      child: const Text('Retry verification'),
                    ),
                  ],
                ),
        ),
      ),
    ),
  );
}

