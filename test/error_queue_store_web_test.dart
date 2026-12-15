import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/browser_queue_store_stub.dart'
    if (dart.library.html) 'package:restaurant_customer/core/errors/queue_store_web.dart';

List<String> _decode(String? value) => value == null
    ? <String>[]
    : (jsonDecode(value) as List<dynamic>).cast<String>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String databaseName;
  setUp(() {
    databaseName = 'queue_test_${DateTime.now().microsecondsSinceEpoch}_'
        '${Random.secure().nextInt(0x7fffffff)}';
  });
  const webOnly = kIsWeb ? false : 'Requires an actual browser IndexedDB';

  test('IndexedDB serializes concurrent independent writers', () async {
    const writers = 8;
    const writes = 25;
    final stores = List.generate(
        writers, (_) => WebQueueStore(databaseName: databaseName));
    await Future.wait(List.generate(writers, (worker) async {
      for (var i = 0; i < writes; i++) {
        await stores[worker]
            .transact((value) => jsonEncode([..._decode(value), '$worker-$i']));
      }
    }));
    final rows = _decode(await stores.first.read());
    expect(rows, hasLength(writers * writes));
    expect(rows.toSet(), {
      for (var worker = 0; worker < writers; worker++)
        for (var i = 0; i < writes; i++) '$worker-$i',
    });
  }, skip: webOnly, timeout: const Timeout(Duration(minutes: 2)));

  test('IndexedDB acknowledgment cannot remove a concurrent insertion',
      () async {
    final first = WebQueueStore(databaseName: databaseName);
    final second = WebQueueStore(databaseName: databaseName);
    await first.transact((_) => jsonEncode(['old']));
    await Future.wait([
      first.transact((current) =>
          jsonEncode(_decode(current)..removeWhere((value) => value == 'old'))),
      second.transact((current) => jsonEncode([..._decode(current), 'new'])),
    ]);
    expect(_decode(await first.read()), ['new']);
  }, skip: webOnly);

  test('IndexedDB callback failure preserves the committed state', () async {
    final store = WebQueueStore(databaseName: databaseName);
    await store.transact((_) => jsonEncode(['committed']));
    await expectLater(
      store.transact((_) => throw StateError('simulated transaction failure')),
      throwsStateError,
    );
    final restored = WebQueueStore(databaseName: databaseName);
    expect(_decode(await restored.read()), ['committed']);
  }, skip: webOnly);
}
