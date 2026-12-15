import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/errors/app_error.dart';
import 'package:restaurant_customer/core/errors/error_logger.dart';
import 'package:restaurant_customer/core/errors/error_type.dart';

void main() {
  test('redacts credential-shaped values and keeps useful critical context',
      () {
    const fakeJwt = 'eyJfakeHeader.fakePayload.fakeSignature';
    const fakeBearer = 'fake_bearer_value';
    const fakeSecret = 'sb_secret_example_not_real';
    const fakeRole = 'fake_role_value';
    const fakeAccess = 'fake_access_value';
    final messages = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) messages.add(message);
    };
    try {
      ErrorLogFormatter.log(AppError(
        code: 'ERR-CRITICAL-1',
        type: ErrorType.unknown,
        severity: ErrorSeverity.critical,
        message: 'failure Bearer $fakeBearer access_token=$fakeAccess',
        userMessage: '',
        rawError: '',
        stackTrace: StackTrace.fromString(
          'frame 1: $fakeJwt service_role_key=$fakeRole\nframe 2',
        ),
        screen: null,
        action: null,
        module: fakeSecret,
        appName: 'customer_app',
        userId: null,
        restaurantId: null,
        driverId: null,
        deviceInfo: '',
        osInfo: '',
        appVersion: '',
        internetStatus: 'offline',
        createdAt: DateTime.utc(2026),
        fingerprint: 'fingerprint',
      ));
    } finally {
      debugPrint = previousDebugPrint;
    }
    final output = messages.join('\n');
    for (final value in [
      fakeJwt,
      fakeBearer,
      fakeSecret,
      fakeRole,
      fakeAccess
    ]) {
      expect(output, isNot(contains(value)));
    }
    expect(output, contains('[CRITICAL]'));
    expect(output, contains('ERR-CRITICAL-1'));
    expect(output, contains('frame 2'));
    expect(output, contains('<redacted'));
  });

  test('redacts quoted structured fields in fallback messages', () {
    const input = 'capture failed: {"access_token":"fake_token", '
        '"service_role":"fake_role"} Bearer fake_bearer';
    final output = redactErrorLog(input);
    expect(output, isNot(contains('fake_token')));
    expect(output, isNot(contains('fake_role')));
    expect(output, isNot(contains('fake_bearer')));
    expect(output, contains('capture failed'));
  });

  test('redacts FCM, registration and refresh tokens in log fields', () {
    const fakeToken = 'synthetic_token_value_for_redaction';
    for (final field in [
      'fcm_token',
      'fcmToken',
      'registration_token',
      'registrationToken',
      'refresh_token',
      'refreshToken',
    ]) {
      final output =
          redactErrorLog('notification error: {"$field":"$fakeToken"}');
      expect(output, isNot(contains(fakeToken)), reason: field);
      expect(output, contains('notification error'));
      expect(output, contains('<redacted>'));
    }
  });
}
