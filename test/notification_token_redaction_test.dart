import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/stability/rpc_security_service.dart';
import 'package:restaurant_customer/core/stability/security_event_service.dart';
import 'package:restaurant_customer/services/notifications/app_notification_service.dart';

void main() {
  test('notification logs expose only token presence for all lengths', () {
    expect(notificationTokenLogValue(null), '<empty>');
    expect(notificationTokenLogValue(''), '<empty>');
    expect(notificationTokenLogValue('  '), '<empty>');
    expect(notificationTokenLogValue('x'), '<redacted>');
    expect(notificationTokenLogValue('x' * 12), '<redacted>');
    expect(notificationTokenLogValue('x' * 13), '<redacted>');
    expect(notificationTokenLogValue('x' * 200), '<redacted>');
  });

  test('replay dedupe stores and logs only a digest of the token', () {
    const token = 'synthetic-device-token-for-replay';
    String key({
      String operation = 'upsert_customer_device_token',
      String user = 'test-user',
      String value = token,
      String? reason,
    }) =>
        notificationTokenReplayKey(
          operation: operation,
          userId: user,
          token: value,
          reason: reason,
        );

    final original = key();
    expect(original.contains(token), isFalse);
    expect(key(), original);
    expect(key(user: 'other-user'), isNot(original));
    expect(key(value: 'different-synthetic-token'), isNot(original));
    expect(key(operation: 'deactivate_customer_device_token'), isNot(original));
    expect(key(reason: 'first'), isNot(key(reason: 'second')));

    final messages = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) messages.add(message);
    };
    try {
      expect(RpcSecurityService.instance.allowLocalAction(original), isTrue);
      expect(RpcSecurityService.instance.allowLocalAction(original), isFalse);
    } finally {
      debugPrint = previousDebugPrint;
    }
    final event = SecurityEventService.instance.recentEventsForTesting.last;
    expect(event.eventKey, 'rpc_local_replay_blocked');
    expect(event.payload['action_key'], original);
    expect(event.payload.toString().contains(token), isFalse);
    final buffered =
        SecurityEventService.instance.bufferedEventsForTesting.last;
    expect((buffered['event_payload'] as Map)['action_key'], original);
    expect(buffered.toString().contains(token), isFalse);
    expect(messages.join('\n').contains(token), isFalse);
  });
}
