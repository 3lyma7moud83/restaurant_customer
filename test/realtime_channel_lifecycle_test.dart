import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/realtime/realtime_channel_controller.dart';
import 'package:restaurant_customer/core/stability/realtime_presence_service.dart';
import 'package:restaurant_customer/core/stability/stability_metrics_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _StubChannel extends Fake implements RealtimeChannel {
  void Function(RealtimeSubscribeStatus, Object?)? onStatus;

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus, Object?)? callback,
    Duration? timeout,
  ]) {
    onStatus = callback;
    return this;
  }

  void emit(RealtimeSubscribeStatus status, [Object? error]) {
    onStatus?.call(status, error);
  }
}

class _Harness {
  _Harness(this.client, this.controller, this.channels, this.removed);
  final SupabaseClient client;
  final RealtimeChannelController controller;
  final List<_StubChannel> channels;
  final List<_StubChannel> removed;
  bool _closed = false;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await controller.dispose();
  }
}

Future<_Harness> _start(WidgetTester tester, String topic) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final client = SupabaseClient('http://127.0.0.1:54321', 'local-anon-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false));
  final expiry =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
          1000;
  String part(Map<String, Object> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final token = '${part({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${part({'sub': 'local-qa', 'role': 'authenticated', 'exp': expiry})}.'
      'local-signature';
  final user = User(
    id: 'local-qa',
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: DateTime.now().toUtc().toIso8601String(),
  );
  final session = Session(
    accessToken: token,
    tokenType: 'bearer',
    user: user,
    refreshToken: 'local-refresh-token',
  );
  await client.auth.recoverSession(jsonEncode(session.toJson()));
  final channels = <_StubChannel>[], removed = <_StubChannel>[];
  final controller = RealtimeChannelController(
    client: client,
    topicPrefix: topic,
    validateSession: () async => client.auth.currentSession,
    removeChannel: (channel) async {
      removed.add(channel as _StubChannel);
      return 'ok';
    },
  );
  controller.subscribe((_, __) {
    final channel = _StubChannel();
    channels.add(channel);
    return channel;
  });
  await tester.pump();
  return _Harness(client, controller, channels, removed);
}

void main() {
  testWidgets('one Inbox channel; pause cancels retry; one resume; dispose',
      (tester) async {
    final h = await _start(tester, 'customer-inbox-local-qa');
    addTearDown(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    expect(h.channels, hasLength(1));
    h.controller.subscribe((_, __) => _StubChannel());
    await tester.pump();
    expect(h.channels, hasLength(1));
    h.channels.single.emit(RealtimeSubscribeStatus.subscribed);
    h.channels.single.emit(
      RealtimeSubscribeStatus.channelError,
      Exception('temporary network error'),
    );
    expect(h.controller.debugConsecutiveFailures, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(h.controller.debugForeground, isFalse);
    await tester.pump(const Duration(seconds: 3));
    expect(h.channels, hasLength(1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.channels, hasLength(2));
    expect(h.removed, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.channels, hasLength(2));
    await tester.runAsync(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    await tester.pump();
    expect(h.removed, hasLength(2));
  });

  testWidgets('configuration rejection stops Home retries even after resume',
      (tester) async {
    final h = await _start(tester, 'home-restaurants-local');
    addTearDown(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    expect(h.channels, hasLength(1));
    h.channels.single.emit(RealtimeSubscribeStatus.subscribed);
    h.channels.single.emit(
      RealtimeSubscribeStatus.channelError,
      Exception('Unable to subscribe to changes with given parameters: '
          '[event: DELETE, schema: public, table: restaurant_locations]'),
    );
    await tester.pump();
    expect(h.controller.debugConfigurationBlocked, isTrue);
    expect(h.removed, hasLength(1));
    await tester.pump(const Duration(seconds: 3));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.channels, hasLength(1));
    await tester.runAsync(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
  });

  testWidgets('quick join acknowledgements do not reset exponential backoff',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final h = await _start(tester, 'retry-local');
    addTearDown(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    for (final (index, wait) in [
      const Duration(seconds: 2),
      const Duration(seconds: 3),
      const Duration(seconds: 6),
      const Duration(seconds: 11),
    ].indexed) {
      h.channels.last.emit(RealtimeSubscribeStatus.subscribed);
      h.channels.last.emit(
        RealtimeSubscribeStatus.channelError,
        Exception('temporary network error'),
      );
      expect(h.controller.debugConsecutiveFailures, index + 1);
      await tester.pump(wait);
      expect(h.channels, hasLength(index + 2));
    }
    h.channels.last.emit(RealtimeSubscribeStatus.subscribed);
    h.channels.last.emit(
      RealtimeSubscribeStatus.channelError,
      Exception('temporary network error'),
    );
    expect(h.controller.debugConsecutiveFailures, 5);
    await tester.pump(const Duration(seconds: 35));
    expect(h.channels, hasLength(5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.channels, hasLength(6));
    expect(h.removed, hasLength(5));
    await tester.runAsync(() async {
      await h.close();
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
  });
}
