import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:restaurant_customer/core/errors/app_error.dart';
import 'package:restaurant_customer/core/errors/error_reporter.dart';
import 'package:restaurant_customer/core/errors/error_service.dart';
import 'package:restaurant_customer/core/errors/error_type.dart';
import 'package:restaurant_customer/core/errors/queue_store_contract.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const queueKey = 'error_reporter.queue.v1';

AppError makeError({
  String? owner = 'user-a',
  String fingerprint = 'error',
  ErrorSeverity severity = ErrorSeverity.critical,
  DateTime? createdAt,
}) =>
    AppError(
      code: 'ERR-001',
      type: ErrorType.network,
      severity: severity,
      message: 'local diagnostic',
      userMessage: 'message',
      rawError: 'private',
      stackTrace: StackTrace.empty,
      screen: 'orders',
      action: 'load',
      module: 'orders',
      appName: 'customer_app',
      userId: owner,
      restaurantId: null,
      driverId: null,
      deviceInfo: 'test',
      osInfo: 'test',
      appVersion: '1.0',
      internetStatus: 'offline',
      createdAt: createdAt ?? DateTime.utc(2026),
      fingerprint: fingerprint,
    );

class TestQueueStore implements QueueStore {
  String? data;
  int failures = 0;
  int attempts = 0;
  Completer<void>? holdTransaction;
  Completer<void>? transactionStarted;
  Future<void> _pending = Future<void>.value();

  @override
  Future<String?> read() async => data;

  @override
  Future<String> transact(String Function(String?) update) {
    final result = Completer<String>();
    _pending = _pending.then((_) async {
      attempts++;
      final barrier = holdTransaction;
      if (barrier != null) {
        holdTransaction = null;
        transactionStarted?.complete();
        await barrier.future;
      }
      if (failures > 0) {
        failures--;
        result.completeError(StateError('simulated storage failure'));
        return;
      }
      try {
        data = update(data);
        result.complete(data);
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }
}

/// Hold the first armed transaction after its underlying commit, so tests can
/// switch sessions between a durable claim and the caller observing it.
class _HoldAfterCommitStore implements QueueStore {
  _HoldAfterCommitStore(this.delegate);

  final TestQueueStore delegate;
  bool armed = false;
  final committed = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<String?> read() => delegate.read();

  @override
  Future<String> transact(String Function(String?) update) async {
    final result = await delegate.transact(update);
    if (armed) {
      armed = false;
      committed.complete();
      await resume.future;
    }
    return result;
  }
}

List<AppError> storedErrors(TestQueueStore store) {
  final raw = store.data;
  if (raw == null) return [];
  final state = jsonDecode(raw) as Map<String, dynamic>;
  return (state['records'] as List<dynamic>)
      .map((entry) => AppError.fromLocalJson(
          (entry as Map<String, dynamic>)['report'] as Map<String, dynamic>))
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestQueueStore store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = TestQueueStore();
  });

  test('capture snapshots owner before asynchronous initialization', () async {
    String? activeUser = 'user-a';
    final version = Completer<String>();
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
      send: (_) async => false,
    );
    final service = ErrorService.forTesting(
      reporter: reporter,
      currentUserId: () => activeUser,
      appVersion: () => version.future,
    );
    final capture =
        service.capture(error: Exception('offline'), module: 'orders');
    activeUser = 'user-b';
    version.complete('1.0');
    final result = await capture;
    expect(result.userId, 'user-a');
    final mismatch = await service.capture(
      error: Exception('mismatch'),
      module: 'orders',
      userId: 'user-a',
    );
    expect(mismatch.userId, isNull);
    await service.dispose();
  });

  test('background-style capture waits for persistence but not delivery',
      () async {
    final deliveryStarted = Completer<void>();
    final deliveryResponse = Completer<bool>();
    var online = false;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: (_) {
        if (!deliveryStarted.isCompleted) deliveryStarted.complete();
        return deliveryResponse.future;
      },
    );
    final service = ErrorService.forTesting(
      reporter: reporter,
      currentUserId: () => 'user-a',
      appVersion: () async => '1.0',
    );
    await service.initialize();
    final transactionStarted = Completer<void>();
    final releaseTransaction = Completer<void>();
    store.transactionStarted = transactionStarted;
    store.holdTransaction = releaseTransaction;
    var captureFinished = false;
    final capture = service
        .capture(
      // The real background handler awaits ErrorLogger.logError, which
      // delegates to capture with this module. A high-severity error also
      // starts immediate network dispatch so we can hold it in flight.
      error:
          const PostgrestException(code: '42501', message: 'permission denied'),
      module: 'notification_service.background.display',
    )
        .then((value) {
      captureFinished = true;
      return value;
    });
    await transactionStarted.future.timeout(const Duration(seconds: 5));
    expect(captureFinished, isFalse);
    expect(storedErrors(store), isEmpty);
    online = true;
    releaseTransaction.complete();
    final captured = await capture.timeout(const Duration(seconds: 5));
    expect(captured.userId, 'user-a');
    expect(storedErrors(store), hasLength(1));
    await deliveryStarted.future.timeout(const Duration(seconds: 5));
    expect(deliveryResponse.isCompleted, isFalse);
    deliveryResponse.complete(true);
    await service.dispose();
  });

  test('a blocked connectivity check cannot make a later enqueue return early',
      () async {
    final connectivityStarted = Completer<void>();
    final releaseConnectivity = Completer<List<ConnectivityResult>>();
    var blockNextCheck = false;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () {
        if (blockNextCheck) {
          blockNextCheck = false;
          connectivityStarted.complete();
          return releaseConnectivity.future;
        }
        return Future.value([ConnectivityResult.none]);
      },
    );
    await reporter.initialize();
    blockNextCheck = true;
    final first = reporter.enqueue(makeError(fingerprint: 'first'));
    await connectivityStarted.future.timeout(const Duration(seconds: 5));
    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    store.transactionStarted = writeStarted;
    store.holdTransaction = releaseWrite;
    var secondFinished = false;
    final second = reporter.enqueue(makeError(fingerprint: 'second')).then((_) {
      secondFinished = true;
    });
    await writeStarted.future.timeout(const Duration(seconds: 5));
    expect(secondFinished, isFalse);
    expect(storedErrors(store), isEmpty);
    releaseWrite.complete();
    await second.timeout(const Duration(seconds: 5));
    expect(storedErrors(store).map((e) => e.fingerprint), ['second']);
    expect(reporter.hasPendingStorageWrite, isTrue);
    releaseConnectivity.complete([ConnectivityResult.none]);
    await first.timeout(const Duration(seconds: 5));
    expect(storedErrors(store).map((e) => e.fingerprint),
        unorderedEquals(['first', 'second']));
    await reporter.dispose();
  });

  test('anonymous and other owners stay quarantined across session changes',
      () async {
    String encode(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    String token(String id) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({
            'sub': id,
            'iat': now,
            'exp': now + 3600
          })}.ZmFrZQ';
    }

    final tokenA = token('user-a');
    final tokenB = token('user-b');
    final reports = <http.Request>[];
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/user') {
        final id = request.headers['authorization'] == 'Bearer $tokenA'
            ? 'user-a'
            : 'user-b';
        return http.Response(
            jsonEncode({
              'id': id,
              'aud': 'authenticated',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z'
            }),
            200,
            headers: {'content-type': 'application/json'});
      }
      reports.add(request);
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json'});
    }));
    var online = false;
    await client.auth.setSession('refresh-a', accessToken: tokenA);
    final reporter = ErrorReporter(
        store: store,
        client: client,
        connectivity: () async =>
            [online ? ConnectivityResult.wifi : ConnectivityResult.none]);
    await reporter.initialize();
    await reporter.report(makeError(owner: 'user-a', fingerprint: 'a'));
    await reporter.report(makeError(owner: null, fingerprint: 'anonymous'));
    await reporter.report(makeError(owner: 'user-b', fingerprint: 'b'));
    await client.auth.setSession('refresh-b', accessToken: tokenB);
    online = true;
    await reporter.flushQueue();
    expect(reports, hasLength(1));
    expect(jsonDecode(reports.single.body)['fingerprint'], 'b');
    expect(reports.single.headers['authorization'], 'Bearer $tokenB');
    expect(storedErrors(store).map((e) => e.fingerprint),
        unorderedEquals(['a', 'anonymous']));
    expect(store.data, isNot(contains(tokenA)));
    expect(store.data, isNot(contains(tokenB)));
    await client.auth.setSession('refresh-a', accessToken: tokenA);
    await reporter.flushQueue();
    expect(reports, hasLength(2));
    expect(jsonDecode(reports.last.body)['fingerprint'], 'a');
    expect(reports.last.headers['authorization'], 'Bearer $tokenA');
    expect(storedErrors(store).single.userId, isNull);
    await reporter.dispose();
    final restored = ErrorReporter(
        store: store,
        client: client,
        connectivity: () async => [ConnectivityResult.wifi]);
    await restored.initialize();
    await restored.flushQueue();
    expect(reports, hasLength(2));
    expect(storedErrors(store).single.fingerprint, 'anonymous');
    await restored.dispose();
    await client.dispose();
  });

  test('session change after claim cannot send under a different user',
      () async {
    String encode(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    String token(String id) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({
            'sub': id,
            'iat': now,
            'exp': now + 3600
          })}.ZmFrZQ';
    }

    final tokenA = token('user-a');
    final tokenB = token('user-b');
    final reports = <http.Request>[];
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/user') {
        final id = request.headers['authorization'] == 'Bearer $tokenA'
            ? 'user-a'
            : 'user-b';
        return http.Response(
            jsonEncode({
              'id': id,
              'aud': 'authenticated',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z'
            }),
            200,
            headers: {'content-type': 'application/json'});
      }
      reports.add(request);
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json'});
    }));
    await client.auth.setSession('refresh-a', accessToken: tokenA);
    var online = false;
    final heldStore = _HoldAfterCommitStore(store);
    final reporter = ErrorReporter(
      store: heldStore,
      client: client,
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
    );
    await reporter.initialize();
    await reporter.report(makeError(owner: 'user-a', fingerprint: 'a'));

    online = true;
    heldStore.armed = true;
    final flushing = reporter.flushQueue();
    await heldStore.committed.future.timeout(const Duration(seconds: 5));
    final state = jsonDecode(store.data!) as Map<String, dynamic>;
    final row = (state['records'] as List).single as Map<String, dynamic>;
    expect(row['lease'], isNotNull);
    await client.auth.setSession('refresh-b', accessToken: tokenB);
    heldStore.resume.complete();
    await flushing.timeout(const Duration(seconds: 5));
    expect(reports, isEmpty);
    expect(storedErrors(store).single.userId, 'user-a');

    await client.auth.setSession('refresh-a', accessToken: tokenA);
    await reporter.flushQueue();
    expect(reports, hasLength(1));
    expect(reports.single.headers['authorization'], 'Bearer $tokenA');
    expect(jsonDecode(reports.single.body)['fingerprint'], 'a');
    expect(storedErrors(store), isEmpty);
    await reporter.dispose();
    await client.dispose();
  });

  test(
      '300 item limit evicts lowest severity then oldest, including after restart',
      () async {
    final initial = <String>[
      makeError(
              owner: null,
              fingerprint: 'critical',
              createdAt: DateTime.utc(2020))
          .toJsonString(),
      for (var i = 0; i < 299; i++)
        makeError(
                fingerprint: 'low-$i',
                severity: ErrorSeverity.low,
                createdAt: DateTime.utc(2021).add(Duration(seconds: i)))
            .toJsonString(),
    ];
    SharedPreferences.setMockInitialValues({queueKey: initial});
    final reporter = ErrorReporter(
        store: store, connectivity: () async => [ConnectivityResult.none]);
    await reporter.initialize();
    await reporter.report(makeError(
        fingerprint: 'new-low',
        severity: ErrorSeverity.low,
        createdAt: DateTime.utc(2025)));
    var records = storedErrors(store);
    expect(records, hasLength(300));
    expect(records.map((e) => e.fingerprint), contains('critical'));
    expect(records.map((e) => e.fingerprint), isNot(contains('low-0')));
    await reporter.report(makeError(
        fingerprint: 'new-high',
        severity: ErrorSeverity.high,
        createdAt: DateTime.utc(2025)));
    records = storedErrors(store);
    expect(records, hasLength(300));
    expect(records.map((e) => e.fingerprint),
        containsAll(['critical', 'new-high']));
    expect(records.map((e) => e.fingerprint), isNot(contains('low-1')));
    await reporter.dispose();
    final restored = ErrorReporter(
        store: store, connectivity: () async => [ConnectivityResult.none]);
    await restored.initialize();
    expect(storedErrors(store), hasLength(300));
    expect(storedErrors(store).map((e) => e.fingerprint),
        containsAll(['critical', 'new-high']));
    await restored.dispose();
  });

  test('low priority cannot evict any of 300 critical reports', () async {
    SharedPreferences.setMockInitialValues({
      queueKey: [
        for (var i = 0; i < 300; i++)
          makeError(
                  fingerprint: 'critical-$i',
                  createdAt: DateTime.utc(2025).add(Duration(seconds: i)))
              .toJsonString(),
      ]
    });
    final reporter = ErrorReporter(
        store: store, connectivity: () async => [ConnectivityResult.none]);
    await reporter.initialize();
    await reporter.report(makeError(
        fingerprint: 'low',
        severity: ErrorSeverity.low,
        createdAt: DateTime.utc(2026)));
    final records = storedErrors(store);
    expect(records, hasLength(300));
    expect(records.every((e) => e.severity == ErrorSeverity.critical), isTrue);
    expect(records.map((e) => e.fingerprint), isNot(contains('low')));
    await reporter.report(makeError(
      fingerprint: 'new-critical',
      createdAt: DateTime.utc(2026),
    ));
    final latest = storedErrors(store);
    expect(latest, hasLength(300));
    expect(latest.map((e) => e.fingerprint), isNot(contains('critical-0')));
    expect(latest.map((e) => e.fingerprint), contains('new-critical'));
    await reporter.dispose();
  });

  test('unreadable legacy rows are preserved and never sent', () async {
    const legacy = 'legacy-malformed-report';
    const futureSeverity =
        '{"code":"ERR","fingerprint":"f","severity":"future","createdAt":"2026-01-01T00:00:00Z"}';
    SharedPreferences.setMockInitialValues({
      queueKey: [legacy, futureSeverity]
    });
    var calls = 0;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.wifi],
      send: (_) async {
        calls++;
        return true;
      },
    );
    await reporter.initialize();
    await reporter.report(makeError());
    final prefs = await SharedPreferences.getInstance();
    expect(calls, 1);
    expect(prefs.getStringList(queueKey), [legacy, futureSeverity]);
    await reporter.dispose();
  });

  test('credential-like strings are not stored or sent as ownership or labels',
      () async {
    const jwt =
        'eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoiYXV0aGVudGljYXRlZCJ9.signature';
    const secret = 'sb_secret_example_private';
    var calls = 0;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.wifi],
      send: (_) async {
        calls++;
        return true;
      },
    );
    await reporter.initialize();
    await reporter.report(makeError().copyWith(
      userId: jwt,
      module: jwt,
      screen: secret,
      rawError: secret,
    ));
    await reporter.flushQueue();
    final serialized = store.data!;
    expect(serialized, isNot(contains(jwt)));
    expect(serialized, isNot(contains(secret)));
    expect(storedErrors(store).single.userId, isNull);
    expect(calls, 0);
    await reporter.dispose();
  });

  test('opaque legacy credentials are not copied into a new storage write',
      () async {
    const oldRow = 'unreadable-sb_secret_existing';
    SharedPreferences.setMockInitialValues({
      queueKey: [oldRow]
    });
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
    );
    await reporter.initialize();
    await reporter.report(makeError());
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(queueKey), [oldRow]);
    expect(store.data, isNot(contains(oldRow)));
    expect(storedErrors(store).single.fingerprint, 'error');
    expect(reporter.hasPendingStorageWrite, isFalse);
    await reporter.dispose();
  });

  test('throwing persistence remains dirty and retries offline', () async {
    final reporter = ErrorReporter(
        store: store, connectivity: () async => [ConnectivityResult.none]);
    await reporter.initialize();
    store.failures = 2;
    await reporter.report(makeError());
    expect(reporter.hasPendingStorageWrite, isTrue);
    expect(storedErrors(store), isEmpty);
    await reporter.flushQueue();
    expect(reporter.hasPendingStorageWrite, isFalse);
    expect(storedErrors(store).single.fingerprint, 'error');
    await reporter.dispose();
    final restored = ErrorReporter(
        store: store, connectivity: () async => [ConnectivityResult.none]);
    await restored.initialize();
    expect(storedErrors(store).single.fingerprint, 'error');
    await restored.dispose();
  });

  test('initial storage read failure never overwrites existing reports',
      () async {
    SharedPreferences.setMockInitialValues({
      queueKey: [makeError(fingerprint: 'previous').toJsonString()],
    });
    final prefs = await SharedPreferences.getInstance();
    var reads = 0;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
      preferences: () async {
        reads++;
        if (reads <= 2) throw StateError('storage unavailable');
        return prefs;
      },
    );
    await reporter.initialize();
    await reporter.report(makeError(fingerprint: 'new'));
    expect(reads, 3);
    expect(storedErrors(store).map((e) => e.fingerprint),
        unorderedEquals(['previous', 'new']));
    expect(reporter.hasPendingStorageWrite, isFalse);
    await reporter.dispose();
  });

  test('failed removal persistence keeps confirmed report for safe retry',
      () async {
    var online = false;
    var sends = 0;
    var now = DateTime.utc(2026);
    final reporter = ErrorReporter(
      store: store,
      clock: () => now,
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: (_) async {
        sends++;
        // The claim has already committed; fail its subsequent acknowledgement.
        if (sends == 1) store.failures = 1;
        return true;
      },
    );
    await reporter.initialize();
    await reporter.report(makeError());
    online = true;
    await reporter.flushQueue();
    expect(sends, 1);
    expect(reporter.hasPendingStorageWrite, isTrue);
    expect(storedErrors(store), hasLength(1));
    // Simulate process death without disposing the first instance.
    final restored = ErrorReporter(
        store: store,
        clock: () => now,
        connectivity: () async => [ConnectivityResult.wifi],
        send: (_) async {
          sends++;
          return true;
        });
    await restored.initialize();
    await restored.flushQueue();
    expect(sends, 1);
    expect(storedErrors(store), hasLength(1));
    now = now.add(const Duration(seconds: 31));
    await restored.flushQueue();
    expect(sends, 2);
    expect(storedErrors(store), isEmpty);
    await restored.dispose();
    await reporter.dispose();
  });

  test('duplicate during in-flight send is retained until a later success',
      () async {
    var now = DateTime.utc(2026);
    final started = Completer<void>();
    final response = Completer<bool>();
    var sends = 0;
    final reporter = ErrorReporter(
        store: store,
        clock: () => now,
        connectivity: () async => [ConnectivityResult.wifi],
        send: (_) {
          sends++;
          if (sends == 1) {
            started.complete();
            return response.future;
          }
          return Future.value(true);
        });
    await reporter.initialize();
    final first = reporter.report(makeError());
    await started.future;
    await reporter.report(makeError());
    response.complete(true);
    await first;
    expect(storedErrors(store), hasLength(1));
    await reporter.flushQueue();
    expect(sends, 1);
    expect(storedErrors(store), hasLength(1));
    now = now.add(const Duration(seconds: 11));
    await reporter.flushQueue();
    expect(sends, 2);
    expect(storedErrors(store), isEmpty);
    await reporter.dispose();
  });
}
