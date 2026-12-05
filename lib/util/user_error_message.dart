import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Converts service and database exceptions into short messages suitable for
/// dialogs and snack bars. Technical details should be logged separately.
String userErrorMessage(
  Object error, {
  String fallback = 'Something went wrong. Please try again.',
}) {
  if (error is AuthException) {
    final message = error.message.toLowerCase();
    if (message.contains('invalid login') ||
        message.contains('invalid credentials')) {
      return 'The email or password is incorrect.';
    }
    if (message.contains('already registered') ||
        message.contains('already exists')) {
      return 'An account with this email already exists.';
    }
    if (message.contains('password'))
      return 'Check the password and try again.';
    return 'Authentication could not be completed. Please try again.';
  }
  if (error is PostgrestException) {
    switch (error.code) {
      case '23505':
        return 'That email, student number, or subject code is already in use.';
      case '23503':
        return 'This record is still linked to other system data and cannot be removed yet.';
      case '23514':
      case '22P02':
        return 'Some information is invalid. Review the fields and try again.';
      case '42501':
      case 'PGRST301':
        return 'Your administrator password is incorrect or this action is not permitted.';
      case 'PGRST202':
      case 'PGRST205':
        return 'A required system update is missing. Ask the administrator to update the database setup.';
      case '57014':
        return 'The request took too long. Please retry.';
    }
    return fallback;
  }
  if (error is TimeoutException)
    return 'The request took too long. Please retry.';

  final message = error
      .toString()
      .replaceFirst(RegExp(r'^(Exception|StateError|Bad state):\s*'), '')
      .trim();
  final lower = message.toLowerCase();
  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('network is unreachable')) {
    return 'The server could not be reached. Check your internet connection and retry.';
  }
  if (message.isEmpty ||
      lower.contains('autherror') ||
      lower.contains('postgrest exception')) {
    return fallback;
  }
  return message;
}
