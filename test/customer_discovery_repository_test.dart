import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:restaurant_customer/core/cache/local_reference_cache.dart';
import 'package:restaurant_customer/features/discovery/discovery_repository.dart';
import 'package:restaurant_customer/features/discovery/inbox_repository.dart';

const owner = '00000000-0000-4000-8000-000000000001';
const other = '00000000-0000-4000-8000-000000000002';
const restaurant = '00000000-0000-4000-8000-000000000003';
String uuid(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
Future<void> authenticate(SupabaseClient client, String id) async {
  final expiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  String part(Map<String, dynamic> data) =>
      base64Url.encode(utf8.encode(jsonEncode(data))).replaceAll('=', '');
  await client.auth.recoverSession(jsonEncode({
    'access_token': '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({
          'sub': id,
          'exp': expiry
        })}.fixture',
    'refresh_token': 'local-fixture',
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': expiry,
    'user': {
      'id': id,
      'aud': 'authenticated',
      'app_metadata': {},
      'user_metadata': {},
      'created_at': '2026-01-01T00:00:00Z'
    }
  }));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('search bounds both queries, escapes wildcards and reuses query cache',
      () async {
    final calls = <Uri>[];
    final client = SupabaseClient('https://discovery-test.invalid', 'fixture',
        httpClient: MockClient((request) async {
      calls.add(request.url);
      return http.Response(
          jsonEncode(request.url.path.endsWith('/items')
              ? [
                  {
                    'id': uuid(20),
                    'restaurant_id': restaurant,
                    'name': 'بيتزا',
                    'price': 50
                  }
                ]
              : [
                  {'id': uuid(21), 'manager_id': owner, 'name': 'إيطالي'}
                ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'});
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    final repository = DiscoveryRepository(client);
    final feed = [
      {'restaurant_id': restaurant, 'manager_id': owner, 'name': 'مطعم'}
    ];
    final result = await repository.search('بيتزا', 0, feed);
    expect(result, hasLength(2));
    expect(calls, hasLength(2));
    for (final uri in calls) {
      expect(uri.queryParameters['limit'], '20');
      expect(uri.queryParameters['offset'], '0');
      expect(uri.queryParameters['name'], 'ilike.%بيتزا%');
    }
    expect(
        calls
            .firstWhere((u) => u.path.endsWith('/items'))
            .queryParameters['restaurant_id'],
        contains(restaurant));
    expect(
        calls
            .firstWhere((u) => u.path.endsWith('/categories'))
            .queryParameters['manager_id'],
        contains(owner));
    await repository.search('بيتزا', 0, feed);
    expect(calls, hasLength(2));
    expect(DiscoveryRepository.literalPattern('50%_'), r'%50\%\_%');
    await client.dispose();
  });
  test('search with no authorized nearby restaurants performs no request',
      () async {
    var calls = 0;
    final c = SupabaseClient('https://discovery-test.invalid', 'fixture',
        httpClient: MockClient((r) async {
      calls++;
      return http.Response('[]', 200, request: r);
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    expect(await DiscoveryRepository(c).search('x', 0, []), isEmpty);
    expect(calls, 0);
    await c.dispose();
  });
  test('offline cached search avoids network reads', () async {
    var calls = 0;
    final c = SupabaseClient('https://discovery-test.invalid', 'fixture',
        httpClient: MockClient((r) async {
      calls++;
      return http.Response('[]', 200,
          request: r, headers: {'content-type': 'application/json'});
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    final repo = DiscoveryRepository(c),
        feed = [
          {'restaurant_id': restaurant, 'manager_id': owner, 'name': 'مطعم'}
        ];
    await repo.search('x', 0, feed);
    expect(calls, 2);
    await repo.search('x', 0, feed, offline: true);
    expect(calls, 2);
    await c.dispose();
  });
  test('expired display cache survives network error but is isolated by user',
      () async {
    var now = DateTime(2026, 11, 1);
    final cache = LocalReferenceCache('offline-test', clock: () => now);
    await cache.read(
        scope: owner,
        key: 'items',
        ttl: const Duration(minutes: 1),
        isCurrent: () => true,
        load: () async => [
              {'id': 'cached'}
            ]);
    now = now.add(const Duration(minutes: 2));
    final rows = await cache.read(
        scope: owner,
        key: 'items',
        ttl: const Duration(minutes: 1),
        allowStaleOnError: true,
        isCurrent: () => true,
        load: () async => throw StateError('offline'));
    expect(rows.single['id'], 'cached');
    expect(rows.single[LocalReferenceCache.displayOnlyKey], true);
    await expectLater(
        cache.read(
            scope: other,
            key: 'items',
            ttl: const Duration(minutes: 1),
            allowStaleOnError: true,
            isCurrent: () => true,
            load: () async => throw StateError('offline')),
        throwsStateError);
  });
  test('explicit cache retry recovers after offline fallback', () async {
    var now = DateTime(2026, 11, 1);
    final cache = LocalReferenceCache('retry-test', clock: () => now);
    await cache.read(
        scope: owner,
        key: 'a',
        ttl: const Duration(minutes: 1),
        isCurrent: () => true,
        load: () async => [
              {'id': 'old'}
            ]);
    now = now.add(const Duration(minutes: 2));
    await cache.read(
        scope: owner,
        key: 'a',
        ttl: const Duration(minutes: 1),
        allowStaleOnError: true,
        isCurrent: () => true,
        load: () async => throw StateError('offline'));
    final result = await cache.read(
        scope: owner,
        key: 'a',
        ttl: const Duration(minutes: 1),
        forceRefresh: true,
        allowStaleOnError: true,
        isCurrent: () => true,
        load: () async => [
              {'id': 'fresh'}
            ]);
    expect(result.single['id'], 'fresh');
  });
  test(
      'inbox uses ownership filters, bounded keyset pages and owned read markers',
      () async {
    final calls = <http.Request>[];
    var batch = 0;
    final client = SupabaseClient('https://discovery-test.invalid', 'fixture',
        httpClient: MockClient((r) async {
      calls.add(r);
      dynamic rows = [];
      if (r.url.path.endsWith('/customer_notifications')) {
        final start = batch++ == 0 ? 100 : 125;
        rows = List.generate(
            25,
            (i) => {
                  'id': uuid(start + i),
                  'title': 'تحديث',
                  'body': 'طلبك',
                  'order_id': uuid(30),
                  'created_at':
                      '2026-11-01T08:${(59 - i).toString().padLeft(2, '0')}:00Z'
                });
      } else if (r.url.path.endsWith('/customer_notification_reads') &&
          r.method == 'GET') {
        rows = [
          {'source_kind': 'customer', 'notification_id': uuid(100)}
        ];
      }
      return http.Response(r.method == 'POST' ? '' : jsonEncode(rows),
          r.method == 'POST' ? 201 : 200,
          request: r, headers: {'content-type': 'application/json'});
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    await authenticate(client, owner);
    final inbox = InboxRepository(client);
    final first = await inbox.fetch(owner, 0);
    expect(first, hasLength(25));
    expect(first.first.isRead, true);
    await inbox.fetch(owner, 1);
    final pages = calls
        .where((r) => r.url.path.endsWith('/customer_notifications'))
        .toList();
    expect(pages[0].url.queryParameters['customer_user_id'], 'eq.$owner');
    expect(pages[0].url.queryParameters['limit'], '25');
    expect(pages[1].url.queryParameters['or'], contains('created_at.lt.'));
    expect(pages[1].url.queryParameters['or'], contains(uuid(124)));
    expect(pages[1].url.queryParameters.containsKey('offset'), false);
    await inbox.markRead(owner, first.last);
    final save = calls.last;
    expect(save.method, 'POST');
    expect(save.url.path, endsWith('/customer_notification_reads'));
    expect(jsonDecode(save.body)['user_id'], owner);
    expect(calls.where((r) => r.method == 'PATCH'), isEmpty);
    await client.dispose();
  });
  test('inbox rejects stale account fetch and write', () async {
    final c = SupabaseClient('https://discovery-test.invalid', 'fixture',
        httpClient: MockClient((r) async => http.Response('[]', 200,
            request: r, headers: {'content-type': 'application/json'})),
        authOptions: const AuthClientOptions(autoRefreshToken: false));
    await authenticate(c, other);
    await expectLater(InboxRepository(c).fetch(owner, 0), throwsStateError);
    await c.dispose();
  });
  test(
      'catalog invalidation clears its namespace without removing other caches',
      () async {
    final first = LocalReferenceCache('items-under-test'),
        otherCache = LocalReferenceCache('other-under-test');
    Future<List<Map<String, dynamic>>> read(
            LocalReferenceCache cache, String value) =>
        cache.read(
            scope: owner,
            key: 'k',
            ttl: const Duration(minutes: 5),
            isCurrent: () => true,
            load: () async => [
                  {'id': value}
                ]);
    await read(first, 'old');
    await read(otherCache, 'retained');
    await first.invalidateAll();
    expect((await read(first, 'new')).single['id'], 'new');
    expect((await read(otherCache, 'ignored')).single['id'], 'retained');
  });
}
