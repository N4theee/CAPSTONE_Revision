import 'dart:async';
import '../services/exam_access_service.dart';
import '../services/exam_recovery_service.dart';
import 'exam_recovery_screen.dart';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/device_identity_service.dart';
import '../services/local_session_service.dart';
import '../services/supabase_service.dart';
import '../util/user_error_message.dart';
import '../services/section_enrollment_service.dart';
import '../ui/responsive.dart';
import '../ui/adaptive_layout.dart';
import '../ui/student_attendance_ui.dart';
import '../widgets/course_dashboard_card.dart';
import '../widgets/proxamity_mark.dart';
import 'home_screen.dart';
import 'student_subject_details_screen.dart';

class StudentDashboardScreen extends StatefulWidget {
  const StudentDashboardScreen({super.key, required this.user});

  final AppUser user;

  @override
  State<StudentDashboardScreen> createState() => _StudentDashboardScreenState();
}

class _StudentDashboardScreenState extends State<StudentDashboardScreen>
    with WidgetsBindingObserver {
  final _db = SupabaseService();
  final _identity = DeviceIdentityService();
  final _local = LocalSessionService();
  bool _loading = true;
  bool _loadFailed = false;
  Map<String, dynamic> _placementInfo = {};
  bool _placementFailed = false;
  List<SubjectOffering> _offerings = [];
  Map<String, int> _enrollmentByOffering = {};
  StreamSubscription<List<SessionNotificationItem>>? _notificationSub;
  final List<SessionNotificationItem> _notifications = [];
  late String _displayName;
  StudentActiveSessionStatus? _sessionGate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _displayName = widget.user.fullName;
    _load();
    _listenForRealtimeNotifications();
    _refreshSessionGate();
    WidgetsBinding.instance.addPostFrameCallback((_) => _recoverExam());
  }

  Future<void> _recoverExam() async {
    final token = await ExamAccessService().token(
      role: 'student',
      actorId: widget.user.linkedId,
    );
    Map<String, dynamic> journal = {};
    try {
      journal = await ExamRecoveryService.instance.journal(
        widget.user.linkedId,
      );
    } catch (e) {
      debugPrint('[exam] local recovery unavailable: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Local exam recovery is unavailable. Rejoin using your exam code to verify your attempt.',
            ),
          ),
        );
      }
    }
    if (!mounted || (token == null && journal.isEmpty)) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ExamRecoveryScreen(user: widget.user)),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshSessionGate());
    }
  }

  Future<void> _refreshSessionGate() async {
    try {
      final s = await _db.getStudentActiveSessionStatus(widget.user.linkedId);
      if (mounted) setState(() => _sessionGate = s);
    } catch (_) {
      if (mounted) setState(() => _sessionGate = null);
    }
  }

  bool get _logoutBlocked => _sessionGate?.hasActiveSession == true;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      Map<String, dynamic> placement = {};
      bool placementFailed = false;
      try {
        placement = await SectionEnrollmentService().studentPlacement(
          widget.user.linkedId,
        );
      } catch (_) {
        placementFailed = true;
      }
      final rows = await _db.getStudentOfferings(widget.user.linkedId);
      final counts = await _db.getEnrollmentCountsForOfferings(
        rows.map((e) => e.id).toList(),
      );
      if (mounted) {
        setState(() {
          _placementInfo = placement;
          _placementFailed = placementFailed;
          _offerings = rows;
          _enrollmentByOffering = counts;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
    }
  }

  void _listenForRealtimeNotifications() {
    _notificationSub = _db
        .watchStudentSessionNotifications(widget.user.linkedId)
        .listen((items) {
          if (!mounted || items.isEmpty) return;

          final existingIds = _notifications.map((n) => n.sessionId).toSet();
          final newlyAdded = <SessionNotificationItem>[];

          for (final item in items) {
            if (existingIds.contains(item.sessionId)) continue;
            _notifications.insert(0, item);
            newlyAdded.add(item);
          }

          if (newlyAdded.isEmpty || !mounted) return;

          setState(() {});

          // Show a lightweight in-app popup for the most recent new session.
          final latest = newlyAdded.first;
          final subjectLabel =
              '${latest.subjectCode} - ${latest.subjectTitle} (Section ${latest.section})';

          // Delay slightly to avoid ScaffoldMessenger lookup issues during build.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  behavior: SnackBarBehavior.floating,
                  backgroundColor: const Color(0xFF0F766E),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'New attendance session started',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subjectLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Teacher ${latest.teacherName}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                  duration: const Duration(seconds: 6),
                  action: SnackBarAction(
                    label: 'VIEW',
                    textColor: Colors.white,
                    onPressed: _openNotifications,
                  ),
                ),
              );
          });
        });
  }

  void _openNotifications() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        if (_notifications.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: SizedBox(
              height: 80,
              child: Center(child: Text('No notifications yet.')),
            ),
          );
        }
        final h = MediaQuery.sizeOf(ctx).height * 0.55;
        return SizedBox(
          height: h,
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemBuilder: (_, i) {
              final n = _notifications[i];
              final hh = n.startedAt.hour.toString().padLeft(2, '0');
              final mm = n.startedAt.minute.toString().padLeft(2, '0');
              return ListTile(
                leading: const Icon(Icons.campaign_outlined),
                title: Text('${n.subjectCode} - ${n.subjectTitle}'),
                subtitle: Text('Section ${n.section} • ${n.teacherName}'),
                trailing: Text('$hh:$mm'),
              );
            },
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemCount: _notifications.length,
          ),
        );
      },
    );
  }

  Future<void> _editName() async {
    final ctrl = TextEditingController(text: _displayName);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Student Name'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'Full Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty || value == _displayName) return;
    await _db.updateDisplayName(
      role: 'student',
      linkedId: widget.user.linkedId,
      fullName: value,
    );
    if (!mounted) return;
    setState(() => _displayName = value);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Name updated.')));
  }

  Future<void> _signOut() async {
    if (_logoutBlocked) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Session is active, cannot logout.')),
      );
      return;
    }

    try {
      final identity = await _identity.getDeviceIdentity();
      await _db.signOutStudentDevice(
        studentId: widget.user.linkedId,
        identity: identity,
      );
    } on PostgrestException catch (e) {
      if (!mounted) return;
      if (e.message.contains('Session is active')) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Session is active, cannot logout.')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              userErrorMessage(
                e,
                fallback: 'Could not sign out. Please retry.',
              ),
            ),
          ),
        );
      }
      return;
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            userErrorMessage(e, fallback: 'Could not sign out. Please retry.'),
          ),
        ),
      );
      return;
    }

    await _local.clearUserSession();
    _identity.clearCache();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const HomeScreen()),
      (_) => false,
    );
  }

  Widget _sectionBanner(double padding) {
    final placement = _placementInfo['placement'] as Map?;
    final section = placement?['school_sections'] as Map?;
    final request = _placementInfo['request'] as Map?;
    final title = _placementFailed
        ? 'Section details could not be loaded. Pull down to refresh.'
        : section != null
        ? '${(section['sections'] as Map?)?['section_name'] ?? 'Assigned section'}'
        : _offerings.isNotEmpty
        ? 'Existing subject enrollments · Section placement awaits administrator review'
        : 'Awaiting section assignment';
    final detail = section != null
        ? 'Grade ${section['grade']} · ${section['program']} · ${placement!['school_year']}'
        : request != null
        ? 'Requested Grade ${request['requested_grade']} · ${request['requested_program']} · Pending administrator approval'
        : 'Your administrator assigns your section and its subjects.';
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: padding, vertical: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(detail),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final iconColor = Colors.white.withValues(alpha: 0.95);
    final compact = AppBreakpoints.useCompactDashboardActions(context);

    final brand = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.wifi_tethering, color: iconColor, size: 26),
        const SizedBox(width: 8),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: const Text(
              'Proxamity',
              maxLines: 1,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 20,
                letterSpacing: -0.5,
              ),
            ),
          ),
        ),
      ],
    );

    if (compact) {
      return Row(
        children: [
          Expanded(child: brand),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, color: iconColor),
            color: const Color.fromARGB(255, 82, 189, 182),
            onSelected: (v) {
              if (v == 'notifications') {
                _openNotifications();
              } else if (v == 'edit') {
                _editName();
              } else if (v == 'refresh' && !_loading) {
                _load();
              } else if (v == 'logout') {
                if (_logoutBlocked) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Session is active, cannot logout.'),
                    ),
                  );
                } else {
                  _signOut();
                }
              }
            },
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: 'notifications',
                child: Text(
                  _notifications.isEmpty
                      ? 'Notifications'
                      : 'Notifications (${_notifications.length})',
                ),
              ),
              const PopupMenuItem(value: 'edit', child: Text('Edit name')),
              PopupMenuItem(
                value: 'refresh',
                enabled: !_loading,
                child: const Text('Refresh'),
              ),
              PopupMenuItem(
                value: 'logout',
                child: Text(
                  _logoutBlocked ? 'Sign out (session active)' : 'Sign out',
                ),
              ),
            ],
          ),
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: brand),
        IconButton(
          tooltip: 'Notifications',
          onPressed: _openNotifications,
          icon: Badge(
            isLabelVisible: _notifications.isNotEmpty,
            label: Text('${_notifications.length}'),
            child: Icon(Icons.notifications_none_rounded, color: iconColor),
          ),
        ),
        IconButton(
          tooltip: 'Edit Name',
          onPressed: _editName,
          icon: Icon(Icons.edit_outlined, color: iconColor),
        ),
        IconButton(
          tooltip: 'Refresh',
          onPressed: _loading ? null : _load,
          icon: Icon(Icons.refresh_rounded, color: iconColor),
        ),
        IconButton(
          tooltip: 'Sign out',
          onPressed: _logoutBlocked
              ? () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Session is active, cannot logout.'),
                    ),
                  );
                }
              : _signOut,
          icon: Icon(
            Icons.logout_rounded,
            color: _logoutBlocked ? Colors.white38 : iconColor,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = AppBreakpoints.horizontalPadding(context);
    final w = AppBreakpoints.width(context);
    final markSize = (w * 0.28).clamp(72.0, 120.0);

    return Scaffold(
      body: ResponsivePage(
        maxWidth: 1200,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                StudentAttendanceUi.dashboardGradientTop,
                StudentAttendanceUi.dashboardGradientBottom,
              ],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: -20,
                  child: IgnorePointer(
                    child: Center(
                      child: ProxamityMark(
                        width: markSize * 2,
                        color: Colors.white.withValues(alpha: 0.07),
                      ),
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: pad,
                        vertical: 8,
                      ),
                      child: _buildHeader(),
                    ),
                    if (!_loading) _sectionBanner(pad),
                    Expanded(
                      child: _loading
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: StudentAttendanceUi.mint,
                              ),
                            )
                          : RefreshIndicator(
                              color: StudentAttendanceUi.dashboardGradientTop,
                              onRefresh: _load,
                              child: _loadFailed
                                  ? LoadError(
                                      message: 'Could not load your courses.',
                                      onRetry: _load,
                                    )
                                  : _offerings.isEmpty
                                  ? ListView(
                                      physics:
                                          const AlwaysScrollableScrollPhysics(),
                                      children: [
                                        const SizedBox(height: 120),
                                        Center(
                                          child: Text(
                                            _placementInfo['placement'] != null
                                                ? 'Awaiting subject enrollment for your assigned section. Contact the administrator.'
                                                : 'Awaiting section assignment. Your subjects will appear after administrator enrollment.',
                                            style: TextStyle(
                                              color: Colors.white70,
                                              fontSize: 16,
                                            ),
                                          ),
                                        ),
                                      ],
                                    )
                                  : ResponsiveCourseGrid(
                                      padding: EdgeInsets.fromLTRB(
                                        pad,
                                        8,
                                        pad,
                                        32,
                                      ),
                                      physics:
                                          const AlwaysScrollableScrollPhysics(),
                                      itemCount: _offerings.length,
                                      itemBuilder: (_, i) {
                                        final o = _offerings[i];
                                        final n =
                                            _enrollmentByOffering[o.id] ?? 0;
                                        return CourseDashboardCard(
                                          title:
                                              '${o.subjectCode} - ${o.subjectTitle}',
                                          sectionLine: 'Section ${o.section}',
                                          footerLine:
                                              '${o.teacherName} · $n ${n == 1 ? 'student' : 'students'}',
                                          cardTop: StudentAttendanceUi
                                              .dashboardCardTop,
                                          cardTopBorder: StudentAttendanceUi
                                              .dashboardCardBorder,
                                          footerBar: StudentAttendanceUi
                                              .dashboardFooterBar,
                                          footerText: Colors.white,
                                          chevron: Colors.white,
                                          onTap: () async {
                                            await Navigator.push<void>(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    StudentSubjectDetailsScreen(
                                                      studentId:
                                                          widget.user.linkedId,
                                                      studentName: _displayName,
                                                      offering: o,
                                                    ),
                                              ),
                                            );
                                            if (mounted) {
                                              await _refreshSessionGate();
                                            }
                                          },
                                        );
                                      },
                                    ),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notificationSub?.cancel();
    super.dispose();
  }
}
