import 'package:flutter/material.dart';

import '../services/exam_recovery_service.dart';
import '../services/exam_service.dart';
import '../services/supabase_service.dart';
import '../ui/teacher_attendance_ui.dart';

class TeacherExamHistoryDetailScreen extends StatefulWidget {
  const TeacherExamHistoryDetailScreen({super.key, required this.session});

  final TeacherExamHistoryItem session;

  @override
  State<TeacherExamHistoryDetailScreen> createState() =>
      _TeacherExamHistoryDetailScreenState();
}

class _TeacherExamHistoryDetailScreenState
    extends State<TeacherExamHistoryDetailScreen> {
  late Future<Map<String, dynamic>> _details;

  @override
  void initState() {
    super.initState();
    _details = _load();
  }

  Future<Map<String, dynamic>> _load() async {
    List<Map<String, dynamic>> interruptions = const [];
    List<ExamAlertItem> alerts = const [];
    List<ExamRankingRow> rankings = const [];
    try {
      interruptions = await ExamRecoveryService.instance.teacherIncidents(
        widget.session.sessionId,
      );
    } catch (_) {}
    try {
      alerts = await ExamService().fetchExamAlerts(widget.session.sessionId);
    } catch (_) {}
    try {
      rankings = await ExamService().getExamRankings(widget.session.sessionId);
    } catch (_) {}
    return {
      'interruptions': interruptions,
      'alerts': alerts,
      'rankings': rankings,
    };
  }

  String _duration(TeacherExamAttemptHistoryItem attempt) {
    final seconds =
        attempt.completionSeconds ??
        (attempt.finishedAt?.difference(attempt.startedAt).inSeconds);
    if (seconds == null || seconds < 0) return 'Time unavailable';
    final minutes = seconds ~/ 60;
    final remainder = seconds % 60;
    return minutes > 0 ? '${minutes}m ${remainder}s' : '${remainder}s';
  }

  bool _finishedAtInTime(DateTime? finished) {
    if (finished == null) return false;
    final deadline = widget.session.endsAt;
    return deadline == null || !finished.isAfter(deadline);
  }

  bool _finishedInTime(TeacherExamAttemptHistoryItem attempt) =>
      attempt.status == 'completed' && _finishedAtInTime(attempt.finishedAt);

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final fallbackRanked = session.attempts
        .where((a) => a.status == 'completed' && a.finishedAt != null)
        .take(5)
        .toList();
    final byStudent = <String, List<String>>{};

    return Scaffold(
      appBar: AppBar(title: const Text('Exam History')),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _details,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data ?? const <String, dynamic>{};
          final officialRankings =
              data['rankings'] as List<ExamRankingRow>? ?? const [];
          final List<_TopRank> ranked = officialRankings.isNotEmpty
              ? officialRankings
                    .take(5)
                    .map(
                      (r) => _TopRank(
                        studentName: r.studentName,
                        score: r.overallScore,
                        completionSeconds: r.completionSeconds,
                        finishedAt: r.finishedAt,
                      ),
                    )
                    .toList()
              : fallbackRanked
                    .map(
                      (r) => _TopRank(
                        studentName: r.studentName,
                        score: r.percentageScore,
                        completionSeconds: r.completionSeconds,
                        finishedAt: r.finishedAt,
                      ),
                    )
                    .toList();
          for (final raw in data['interruptions'] as List? ?? const []) {
            final event = Map<String, dynamic>.from(raw as Map);
            final id = '${event['student_id'] ?? ''}';
            if (id.isEmpty) continue;
            final at = event['observed_at']?.toString() ?? '';
            final returned = event['observed_return_at']?.toString();
            byStudent
                .putIfAbsent(id, () => [])
                .add(
                  returned == null
                      ? 'Left the app${at.isEmpty ? '' : ' at $at'}.'
                      : 'Left the app${at.isEmpty ? '' : ' at $at'} and returned.',
                );
          }
          for (final alert
              in data['alerts'] as List<ExamAlertItem>? ?? const []) {
            if (alert.alertType == 'returned_in_range' ||
                alert.alertType == 'app_background') {
              continue;
            }
            byStudent.putIfAbsent(alert.studentId, () => []).add(alert.message);
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
            children: [
              Text(
                session.examTitle,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${session.subjectCode} · ${session.subjectTitle} · ${session.section}',
                style: const TextStyle(
                  color: TeacherAttendanceUi.textSecondary,
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Top 5',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              if (ranked.isEmpty)
                const _HistoryPanel(
                  child: Text('No completed attempts to rank.'),
                )
              else
                _HistoryPanel(
                  child: Column(
                    children: [
                      for (var i = 0; i < ranked.length; i++)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: TeacherAttendanceUi.accentPurple
                                .withValues(alpha: .2),
                            child: Text('${i + 1}'),
                          ),
                          title: Text(ranked[i].studentName),
                          subtitle: Text(
                            '${ranked[i].score.toStringAsFixed(1)} · ${ranked[i].completionSeconds == null ? 'Time unavailable' : '${ranked[i].completionSeconds! ~/ 60}m ${ranked[i].completionSeconds! % 60}s'}',
                          ),
                          trailing: Text(
                            _finishedAtInTime(ranked[i].finishedAt)
                                ? 'On time'
                                : 'Finished',
                            style: const TextStyle(
                              color: TeacherAttendanceUi.presentGreen,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 22),
              Text(
                'All students (${session.attempts.length})',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              if (session.attempts.isEmpty)
                const _HistoryPanel(child: Text('No students took this exam.'))
              else
                for (final attempt in session.attempts)
                  _StudentAttemptTile(
                    attempt: attempt,
                    duration: _duration(attempt),
                    finishedInTime: _finishedInTime(attempt),
                    violations: byStudent[attempt.studentId] ?? const [],
                  ),
            ],
          );
        },
      ),
    );
  }
}

class _StudentAttemptTile extends StatelessWidget {
  const _StudentAttemptTile({
    required this.attempt,
    required this.duration,
    required this.finishedInTime,
    required this.violations,
  });

  final TeacherExamAttemptHistoryItem attempt;
  final String duration;
  final bool finishedInTime;
  final List<String> violations;

  @override
  Widget build(BuildContext context) {
    final hasViolations = attempt.violationCount > 0 || violations.isNotEmpty;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: TeacherAttendanceUi.surface,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        title: Text(attempt.studentName),
        subtitle: Text(
          '${attempt.percentageScore.toStringAsFixed(1)}% · $duration · ${attempt.isFinished ? (finishedInTime ? 'Finished in time' : 'Finished') : 'Did not finish'}',
        ),
        trailing: hasViolations
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: TeacherAttendanceUi.anomalyRed.withValues(alpha: .15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Violation${attempt.violationCount == 1 ? '' : 's'} ${attempt.violationCount > 0 ? attempt.violationCount : violations.length}',
                  style: const TextStyle(
                    color: TeacherAttendanceUi.anomalyRed,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              )
            : const Icon(Icons.expand_more),
        children: [
          if (hasViolations) ...[
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Violations',
                style: TextStyle(
                  color: TeacherAttendanceUi.anomalyRed,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final violation in violations)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '• $violation',
                    style: const TextStyle(
                      color: TeacherAttendanceUi.anomalyRed,
                    ),
                  ),
                ),
              ),
            if (violations.isEmpty)
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'The attempt recorded a violation. Event details are unavailable.',
                  style: TextStyle(color: TeacherAttendanceUi.anomalyRed),
                ),
              ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Status: ${attempt.status.replaceAll('_', ' ')}'),
            ),
        ],
      ),
    );
  }
}

class _TopRank {
  const _TopRank({
    required this.studentName,
    required this.score,
    required this.completionSeconds,
    required this.finishedAt,
  });

  final String studentName;
  final double score;
  final int? completionSeconds;
  final DateTime? finishedAt;
}

class _HistoryPanel extends StatelessWidget {
  const _HistoryPanel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    color: TeacherAttendanceUi.surface,
    child: Padding(padding: const EdgeInsets.all(12), child: child),
  );
}
