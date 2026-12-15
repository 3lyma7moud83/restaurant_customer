import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:restaurant_customer/core/errors/app_error.dart';
import 'package:restaurant_customer/core/errors/error_reporter.dart';
import 'package:restaurant_customer/core/errors/error_type.dart';
import 'package:restaurant_customer/core/errors/queue_store_contract.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryQueueStore implements QueueStore {
  String? value;
  Future<void> _tail = Future<void>.value();

  @override
  Future<String?> read() async {
    await _tail;
    return value;
  }

  @override
  Future<String> transact(String Function(String?) update) {
    final result = Completer<String>();
    _tail = _tail.then((_) {
      try {
        value = update(value);
        result.complete(value);
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }
}

AppError error(
        {String fingerprint = 'fingerprint',
        String code = 'ERR-001',
        String? screen = 'orders',
        ErrorSeverity severity = ErrorSeverity.critical}) =>
    AppError(
      code: code,
      type: ErrorType.network,
      severity: severity,
      message: 'sensitive message',
      userMessage: 'message',
      rawError: 'secret',
      stackTrace: StackTrace.fromString('private stack'),
      screen: screen,
      action: 'load',
      module: 'orders',
      appName: 'customer_app',
      userId: 'user-a',
      restaurantId: 'private',
      driverId: null,
      deviceInfo: 'private',
      osInfo: 'test',
      appVersion: '1.2.3+4',
      internetStatus: 'wifi',
      createdAt: DateTime.utc(2026),
      fingerprint: fingerprint,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryQueueStore store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = _MemoryQueueStore();
  });

  test('sends only documented fields using POST and bearer JWT', () async {
    final requests = <http.Request>[];
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json'});
    }));
    expect(
        await sendErrorReport(
            client, 'user-jwt', error(screen: 'private data / token')),
        isTrue);
    expect(requests, hasLength(1));
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '/functions/v1/report-system-error');
    expect(request.headers['authorization'], 'Bearer user-jwt');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body, {
      'app_name': 'customer_app',
      'fingerprint': 'fingerprint',
      'error_code': 'ERR-001',
      'error_type': 'network',
      'severity': 'critical',
      'module': 'orders',
      'action': 'load',
      'app_version': '1.2.3+4',
      'internet_status': 'wifi',
    });
    await client.dispose();
  });

  test('network and non-success function responses fail safely', () async {
    var calls = 0;
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      calls++;
      if (calls == 1) return http.Response('failure', 503);
      throw Exception('offline');
    }));
    expect(await sendErrorReport(client, '', error()), isFalse);
    expect(calls, 0);
    expect(await sendErrorReport(client, 'jwt', error()), isFalse);
    expect(await sendErrorReport(client, 'jwt', error()), isFalse);
    await client.dispose();
  });

  test('invalid labels do not block later reports or expose input', () async {
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
    );
    await reporter.initialize();
    await reporter.report(error(
      fingerprint: 'private token in fingerprint',
      code: 'private code',
    ));
    await reporter.report(error(fingerprint: 'valid', code: 'ERR-002'));
    final records = await reporter.readStoredRecords();
    expect(records, hasLength(2));
    expect(records.any((record) => record.report['fingerprint'] == 'valid'),
        isTrue);
    expect(store.value, isNot(contains('private token in fingerprint')));
    expect(store.value, isNot(contains('private code')));
    await reporter.dispose();
  });

  test('missing session never sends a request and retains the report',
      () async {
    var calls = 0;
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      calls++;
      return http.Response('{}', 200);
    }));
    final reporter = ErrorReporter(
      store: store,
      client: client,
      connectivity: () async => [ConnectivityResult.wifi],
    );
    await reporter.initialize();
    await reporter.report(error());
    await Future<void>.delayed(Duration.zero);
    await reporter.flushQueue();
    expect(calls, 0);
    expect(await reporter.readStoredRecords(), hasLength(1));
    await reporter.dispose();
    await client.dispose();
  });

  test('reporter uses the current JWT and keeps another user report queued',
      () async {
    String encode(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final token = '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({
          'sub': 'user-a',
          'iat': now,
          'exp': now + 3600
        })}.ZmFrZQ';
    final reports = <http.Request>[];
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/user') {
        return http.Response(
            jsonEncode({
              'id': 'user-a',
              'aud': 'authenticated',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z',
            }),
            200,
            headers: {'content-type': 'application/json'});
      }
      reports.add(request);
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json'});
    }));
    await client.auth.setSession('refresh-token', accessToken: token);
    final reporter = ErrorReporter(
      store: store,
      client: client,
      connectivity: () async => [ConnectivityResult.wifi],
    );
    await reporter.initialize();
    await reporter.report(error());
    await reporter
        .report(error().copyWith(userId: 'user-b', fingerprint: 'other'));
    await Future<void>.delayed(Duration.zero);
    await reporter.flushQueue();
    expect(reports, hasLength(1));
    expect(reports.single.headers['authorization'], 'Bearer $token');
    expect(await reporter.readStoredRecords(), hasLength(1));
    await reporter.dispose();
    await client.dispose();
  });

  test('cooldown and concurrent dedup preserve different errors', () async {
    var now = DateTime.utc(2026);
    final sent = <AppError>[];
    final pending = Completer<bool>();
    final reporter = ErrorReporter(
      store: store,
      clock: () => now,
      connectivity: () async => [ConnectivityResult.wifi],
      send: (value) {
        sent.add(value);
        return sent.length == 1 ? pending.future : Future.value(true);
      },
    );
    await reporter.initialize();
    final first = reporter.report(error());
    await Future<void>.delayed(Duration.zero);
    final duplicate = reporter.report(error());
    await Future<void>.delayed(Duration.zero);
    expect(sent, hasLength(1));
    pending.complete(true);
    await Future.wait([first, duplicate]);
    await reporter.report(error());
    await reporter.report(error(fingerprint: 'different'));
    await reporter.report(error(code: 'ERR-002'));
    expect(sent, hasLength(3));
    now = now.add(const Duration(seconds: 11));
    await reporter.report(error());
    expect(sent, hasLength(4));
    await reporter.dispose();
  });

  test('offline and failed delivery are queued and can recover', () async {
    var online = false;
    var succeed = false;
    var calls = 0;
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: (_) async {
        calls++;
        return succeed;
      },
    );
    await reporter.initialize();
    await reporter.report(error());
    expect(calls, 0);
    await Future<void>.delayed(Duration.zero);
    online = true;
    await reporter.flushQueue();
    expect(calls, 1);
    succeed = true;
    await reporter.flushQueue();
    expect(calls, 2);
    await reporter.flushQueue();
    expect(calls, 2);
    await reporter.dispose();
  });

  test('low severity report is persisted before its batching timer', () async {
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
      send: (_) async => false,
    );
    await reporter.initialize();
    await reporter.report(error(severity: ErrorSeverity.low));
    final stored = await reporter.readStoredRecords();
    await reporter.dispose();
    expect(stored, hasLength(1));
    final persisted = stored.single.report;
    expect(persisted.keys, isNot(contains('rawError')));
    expect(persisted.keys, isNot(contains('stackTrace')));
    expect(persisted.keys, isNot(contains('message')));
    expect(persisted.keys, isNot(contains('restaurantId')));
    expect(persisted['userId'], 'user-a');
  });

  test('critical report is persisted while network request is in flight',
      () async {
    final pending = Completer<bool>();
    final started = Completer<void>();
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.wifi],
      send: (_) {
        if (!started.isCompleted) started.complete();
        return pending.future;
      },
    );
    await reporter.initialize();
    final delivery = reporter.report(error());
    await started.future;
    final stored = await reporter.readStoredRecords();
    pending.complete(true);
    await delivery;
    await reporter.dispose();
    expect(stored, hasLength(1));
  });

  test('persisted errors are restored and delivered after a restart', () async {
    final first = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
      send: (_) async => false,
    );
    await first.initialize();
    await first.report(error(severity: ErrorSeverity.low));
    await first.dispose();
    final sent = <AppError>[];
    final second = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.wifi],
      send: (value) async {
        sent.add(value);
        return true;
      },
    );
    await second.initialize();
    await second.flushQueue();
    expect(sent.map((value) => value.fingerprint), ['fingerprint']);
    expect(await second.readStoredRecords(), isEmpty);
    await second.dispose();
  });

  test('concurrent initialization keeps restored and new reports', () async {
    SharedPreferences.setMockInitialValues({
      'error_reporter.queue.v1': [
        error(fingerprint: 'restored').toJsonString()
      ],
    });
    final reporter = ErrorReporter(
      store: store,
      connectivity: () async => [ConnectivityResult.none],
      send: (_) async => false,
    );
    await Future.wait([
      reporter.initialize(),
      reporter.report(error(fingerprint: 'new')),
    ]);
    final stored = await reporter.readStoredRecords();
    for (final row in stored) {
      final value = row.report;
      expect(value.keys, isNot(contains('rawError')));
      expect(value.keys, isNot(contains('stackTrace')));
    }
    expect(
        stored
            .map((record) => AppError.fromLocalJson(record.report))
            .map((value) => value.fingerprint),
        unorderedEquals(['restored', 'new']));
    await reporter.dispose();
  });

  test('401 retains the report and a refreshed JWT retries it', () async {
    String encode(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    String token(String marker) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({
            'sub': 'user-a',
            'iat': now,
            'exp': now + 3600,
            'marker': marker
          })}.ZmFrZQ';
    }

    final oldToken = token('old');
    final newToken = token('new');
    final requests = <http.Request>[];
    final client =
        SupabaseClient('https://example.supabase.co', 'public-test-key',
            httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/user') {
        return http.Response(
            jsonEncode({
              'id': 'user-a',
              'aud': 'authenticated',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z',
            }),
            200,
            headers: {'content-type': 'application/json'});
      }
      requests.add(request);
      return http.Response('{}', requests.length == 1 ? 401 : 200,
          headers: {'content-type': 'application/json'});
    }));
    await client.auth.setSession('refresh-token', accessToken: oldToken);
    final reporter = ErrorReporter(
      store: store,
      client: client,
      connectivity: () async => [ConnectivityResult.wifi],
    );
    await reporter.initialize();
    await reporter.report(error());
    expect(await reporter.readStoredRecords(), hasLength(1));
    await client.auth.setSession('refresh-token', accessToken: newToken);
    await reporter.flushQueue();
    expect(requests.map((request) => request.headers['authorization']),
        ['Bearer $oldToken', 'Bearer $newToken']);
    expect(await reporter.readStoredRecords(), isEmpty);
    await reporter.dispose();
    await client.dispose();
  });
}
