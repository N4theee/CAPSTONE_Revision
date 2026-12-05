import 'package:flutter/material.dart';
import '../util/user_error_message.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/exam_access_service.dart';
import '../services/local_session_service.dart';

Future<bool> ensureExamAccess(
  BuildContext context, {
  required String role,
  String? actorId,
}) async {
  if (await ExamAccessService().token(role: role, actorId: actorId) != null) {
    return true;
  }
  if (!context.mounted) return false;
  return await showDialog<bool>(
        context: context,
        builder: (_) => _ExamAccessDialog(role: role, actorId: actorId),
      ) ??
      false;
}

class _ExamAccessDialog extends StatefulWidget {
  const _ExamAccessDialog({required this.role, this.actorId});
  final String role;
  final String? actorId;
  @override
  State<_ExamAccessDialog> createState() => _ExamAccessDialogState();
}

class _ExamAccessDialogState extends State<_ExamAccessDialog> {
  final _user = TextEditingController(), _pass = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await LocalSessionService().getSavedUserSession();
      await ExamAccessService().signIn(
        role: widget.role,
        username: _user.text.trim(),
        password: _pass.text,
        deviceUuid: widget.role == 'student' ? saved?.deviceUuid : null,
      );
      _pass.clear();
      if (await ExamAccessService().token(
            role: widget.role,
            actorId: widget.actorId,
          ) ==
          null) {
        await ExamAccessService().clear();
        throw StateError('Use the account assigned to this class.');
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _pass.clear();
          _error = e is PostgrestException && e.code == 'PGRST202'
              ? 'Exam library setup is missing. Apply exam_library.sql in Supabase.'
              : userErrorMessage(
                  e,
                  fallback: 'Could not verify exam access. Please retry.',
                );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Sign in to exams'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Confirm your account to access protected exam content. Your password will not be saved.',
              ),
              TextField(
                controller: _user,
                enabled: !_busy,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: 'Password'),
                onSubmitted: (_) => _signIn(),
              ),
              if (_error != null) Text(_error!),
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _signIn,
          child: const Text('Continue'),
        ),
      ],
    ),
  );
}
