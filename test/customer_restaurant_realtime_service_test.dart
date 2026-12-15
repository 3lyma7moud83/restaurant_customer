import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/realtime/realtime_channel_controller.dart';
import 'package:restaurant_customer/core/stability/realtime_presence_service.dart';
import 'package:restaurant_customer/core/stability/stability_metrics_service.dart';
import 'package:restaurant_customer/services/customer_restaurant_realtime_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Channel extends Fake implements RealtimeChannel {
  void Function(RealtimeSubscribeStatus, Object?)? status;

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus, Object?)? callback,
    Duration? timeout,
  ]) {
    status = callback;
    return this;
  }

  void emit(RealtimeSubscribeStatus value) => status?.call(value, null);
}

void main() {
  testWidgets('guest browsing does not open a restaurant feed channel',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final client = SupabaseClient('http://127.0.0.1:54321', 'local-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
    final channels = <_Channel>[];
    final service = CustomerRestaurantRealtimeService(
      client: client,
      invalidateCache: () {},
      controllerFactory: (client, onSubscribed) => RealtimeChannelController(
        client: client,
        topicPrefix: 'customer-restaurant-feed-guest-test',
        closeOnBackground: true,
        onSubscribed: onSubscribed,
        validateSession: () async => null,
      ),
      channelFactory: (_, __, ___) {
        final channel = _Channel();
        channels.add(channel);
        return channel;
      },
    );
    void listener() {}
    service.addListener(listener);
    await tester.pump();
    expect(channels, isEmpty);
    await tester.runAsync(() => service.removeListener(listener));
    await tester.pump();
    expect(channels, isEmpty);
    await tester.runAsync(() async {
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
  });

  testWidgets('shared feed has one channel, one binding and lifecycle cleanup',
      (tester) async {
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
    await client.auth.recoverSession(jsonEncode(Session(
      accessToken: token,
      tokenType: 'bearer',
      user: user,
      refreshToken: 'local-refresh-token',
    ).toJson()));

    final channels = <_Channel>[];
    final removed = <RealtimeChannel>[];
    final callbacks = <void Function(PostgresChangePayload)>[];
    final service = CustomerRestaurantRealtimeService(
      client: client,
      invalidateCache: () {},
      controllerFactory: (client, onSubscribed) => RealtimeChannelController(
        client: client,
        topicPrefix: 'customer-restaurant-feed-test',
        closeOnBackground: true,
        onSubscribed: onSubscribed,
        validateSession: () async => client.auth.currentSession,
        removeChannel: (channel) async {
          removed.add(channel);
          return 'ok';
        },
      ),
      channelFactory: (_, __, onChange) {
        callbacks.add(onChange);
        final channel = _Channel();
        channels.add(channel);
        return channel;
      },
    );
    addTearDown(() async {
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    var homeRefreshes = 0, restaurantRefreshes = 0;
    void home() => homeRefreshes++;
    void restaurants() => restaurantRefreshes++;

    service.addListener(home);
    service.addListener(restaurants);
    service.addListener(home);
    await tester.pump();
    expect(service.debugListenerCount, 2);
    expect(channels, hasLength(1));
    expect(callbacks, hasLength(1));
    channels.single.emit(RealtimeSubscribeStatus.subscribed);

    PostgresChangePayload update(int revision) => PostgresChangePayload(
          schema: 'public',
          table: 'customer_restaurant_feed_revision',
          commitTimestamp: DateTime.now(),
          eventType: PostgresChangeEvent.update,
          newRecord: {'id': 1, 'revision': revision},
          oldRecord: const {},
          errors: null,
        );
    callbacks.single(update(1));
    callbacks.single(update(1));
    expect(homeRefreshes, 1);
    expect(restaurantRefreshes, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 3));
    expect(channels, hasLength(1));
    expect(removed, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(channels, hasLength(2));
    expect(removed, hasLength(1));
    channels.last.emit(RealtimeSubscribeStatus.subscribed);
    await tester.pump();
    expect(homeRefreshes, 2);
    expect(restaurantRefreshes, 2);
    callbacks.last(update(2));
    expect(homeRefreshes, 3);
    expect(restaurantRefreshes, 3);

    await service.removeListener(home);
    expect(service.debugListenerCount, 1);
    await tester.runAsync(() async {
      final pendingRemoval = service.removeListener(restaurants);
      service.addListener(home);
      expect(channels, hasLength(2));
      await pendingRemoval;
    });
    await tester.pump();
    expect(service.debugListenerCount, 1);
    expect(removed, hasLength(2));
    expect(channels, hasLength(3));
    await tester.runAsync(() => service.removeListener(home));
    await tester.pump();
    expect(service.debugListenerCount, 0);
    expect(removed, hasLength(3));
    await tester.runAsync(() async {
      await RealtimePresenceService.instance.dispose();
      await StabilityMetricsService.instance.dispose();
    });
    await tester.pump();
  });
}
