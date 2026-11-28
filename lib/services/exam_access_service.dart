import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Short-lived exam access. Student access survives restarts in secure storage;
/// teacher/admin access stays in memory. No password is retained.
class ExamAccessService {
  static final ExamAccessService _instance = ExamAccessService._();
  factory ExamAccessService() => _instance;
  ExamAccessService._();
  static const _storage = FlutterSecureStorage();
  Map<String, dynamic>? _access;
  bool _loaded = false;

  Future<String?> token({String? role, String? actorId}) async {
    if (!_loaded) {
      _loaded = true;
      try {
        final raw = await _storage.read(key: 'exam_access_v1');
        if (raw != null) {
          _access = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        }
      } catch (_) {
        /* Unavailable secure storage does not grant access. */
      }
    }
    final a = _access;
    if (a == null ||
        (role != null && a['role'] != role) ||
        (actorId != null && a['actor_id'] != actorId) ||
        !(DateTime.tryParse('${a['expires_at']}')?.isAfter(DateTime.now()) ??
            false)) {
      return null;
    }
    return a['token'] as String?;
  }

  Future<void> signIn({
    required String role,
    required String username,
    required String password,
    String? deviceUuid,
  }) async {
    final a = Map<String, dynamic>.from(
      await Supabase.instance.client.rpc(
            'exam_access_sign_in',
            params: {
              'p_role': role,
              'p_username': username,
              'p_password': password,
              'p_device_uuid': deviceUuid,
            },
          )
          as Map,
    );
    if (a['token'] is! String ||
        a['actor_id'] is! String ||
        a['role'] != role) {
      throw StateError('Exam setup is unavailable. Apply exam_library.sql.');
    }
    _access = a;
    _loaded = true;
    try {
      if (role == 'student') {
        await _storage.write(key: 'exam_access_v1', value: jsonEncode(a));
      } else {
        await _storage.delete(key: 'exam_access_v1');
      }
    } catch (_) {
      /* Memory access remains valid for this app session. */
    }
  }

  Future<String> requireToken({String? role, String? actorId}) async {
    final t = await token(role: role, actorId: actorId);
    if (t == null) throw StateError('Sign in to exams again to continue.');
    return t;
  }

  Future<void> clear() async {
    final oldToken = _access?['token'];
    _access = null;
    _loaded = true;
    if (oldToken is String) {
      try {
        await Supabase.instance.client
            .rpc('exam_access_sign_out', params: {'p_token': oldToken})
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    try {
      if (_access == null) await _storage.delete(key: 'exam_access_v1');
    } catch (_) {}
  }
}
