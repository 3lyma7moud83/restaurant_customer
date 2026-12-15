import 'package:flutter/foundation.dart';

import 'app_error.dart';
import 'error_type.dart';

/// Redacts credential-shaped text while preserving useful error context.
String redactErrorLog(String input) {
  var result = input.replaceAll(
    RegExp(r'\bBearer\s+[a-zA-Z0-9._~+/=-]+', caseSensitive: false),
    'Bearer <redacted>',
  );
  result = result.replaceAll(
    RegExp(r'eyJ[a-zA-Z0-9_-]*\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+'),
    '<redacted-jwt>',
  );
  result = result.replaceAll(
    RegExp(r'sb_secret_[a-zA-Z0-9_-]+', caseSensitive: false),
    '<redacted-secret>',
  );
  result = result.replaceAllMapped(
    RegExp(
      r'''((?:service[_-]?role(?:[_-]?key)?|(?:access|refresh|fcm|registration)[_-]?token)["']?\s*[:=]\s*["']?)([^"'\s,&}]+)''',
      caseSensitive: false,
    ),
    (match) => '${match.group(1)}<redacted>',
  );
  return result;
}

class ErrorLogFormatter {
  ErrorLogFormatter._();

  static void _log(String message) => debugPrint(redactErrorLog(message));

  static void log(AppError error) {
    final level = _levelTag(error);
    final category = _categoryTag(error.type);
    final timestamp = error.createdAt.toUtc().toIso8601String();

    _log(
      '[$level][$category][$timestamp] '
      'code=${error.code} module=${error.module} '
      'screen=${error.screen ?? '-'} action=${error.action ?? '-'} '
      'user=${error.userId ?? '-'} restaurant=${error.restaurantId ?? '-'} '
      'driver=${error.driverId ?? '-'} internet=${error.internetStatus}',
    );
    _log(
      '[$level][$category][$timestamp] message=${error.message}',
    );
    if (error.stackTraceText != null && error.stackTraceText!.isNotEmpty) {
      _log(
        '[$level][$category][$timestamp] stacktrace=${error.stackTraceText}',
      );
    }
  }

  static String _levelTag(AppError error) {
    switch (error.severity) {
      case ErrorSeverity.low:
        return 'WARNING';
      case ErrorSeverity.medium:
        return 'ERROR';
      case ErrorSeverity.high:
        return 'ERROR';
      case ErrorSeverity.critical:
        return 'CRITICAL';
    }
  }

  static String _categoryTag(ErrorType type) {
    switch (type) {
      case ErrorType.network:
      case ErrorType.timeout:
        return 'NETWORK';
      case ErrorType.realtime:
        return 'REALTIME';
      case ErrorType.auth:
        return 'AUTH';
      default:
        return 'ERROR';
    }
  }
}
