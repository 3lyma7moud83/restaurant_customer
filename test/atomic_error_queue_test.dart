import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/errors/atomic_error_queue.dart';
import 'package:restaurant_customer/core/errors/queue_store_contract.dart';
import 'package:restaurant_customer/core/errors/queue_store_io.dart';

Map<String, dynamic> _report(String fingerprint,
        {String severity = 'critical', DateTime? createdAt}) =>
    {
      'code': 'ERR-001',
      'fingerprint': fingerprint,
      'severity': severity,
      'createdAt': (createdAt ?? DateTime.utc(2026)).toIso8601String(),
      'type': 'network',
      'appName': 'customer_app',
      'userId': 'user-a',
    };

class _FailAfterCommit implements QueueStore {
  _FailAfterCommit(this.delegate);
  final QueueStore delegate;
  bool fail = false;

  @override
  Future<String?> read() => delegate.read();

  @override
  Future<String> transact(String Function(String?) update) async {
    final result = await delegate.transact(update);
    if (fail) {
      fail = false;
      throw StateError('simulated lost commit response');
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late QueueStore store;

  setUp(() async {
    final build = Directory('build');
    await build.create(recursive: true);
    directory = await build.createTemp('atomic_error_queue_test_');
    store = createQueueStoreForDirectory(directory.path);
  });
  tearDown(() async {
    if (!await directory.exists()) return;
    final root = await Directory('build').resolveSymbolicLinks();
    final resolved = await directory.resolveSymbolicLinks();
    final target = Directory(resolved);
    final name = target.uri.pathSegments.where((part) => part.isNotEmpty).last;
    if (await target.parent.resolveSymbolicLinks() != root ||
        !name.startsWith('atomic_error_queue_test_')) {
      throw StateError('Refusing to remove an unexpected test directory');
    }
    await target.delete(recursive: true);
  });

  test('concurrent migration is idempotent and keeps legacy source intact',
      () async {
    final legacy = [
      jsonEncode({..._report('legacy'), 'rawError': 'private stack'}),
      'opaque-broken-row',
    ];
    final original = List<String>.of(legacy);
    final a = AtomicErrorQueue(store);
    final b = AtomicErrorQueue(createQueueStoreForDirectory(directory.path));
    await Future.wait([a.initialize(legacy), b.initialize(legacy)]);
    final records = await a.read();
    expect(records, hasLength(1));
    expect(records.single.id, 'legacy:0');
    expect(records.single.report['fingerprint'], 'legacy');
    expect(records.single.report, isNot(contains('rawError')));
    expect(await store.read(), isNot(contains('private stack')));
    expect((jsonDecode((await store.read())!) as Map)['opaqueLegacyCount'], 1);
    expect(legacy, original);
  });

  test('interrupted migration retries without duplicate records', () async {
    final unreliable = _FailAfterCommit(store)..fail = true;
    final queue = AtomicErrorQueue(unreliable);
    final legacy = [jsonEncode(_report('legacy'))];
    await expectLater(queue.initialize(legacy), throwsStateError);
    await queue.initialize(legacy);
    expect((await queue.read()).map((item) => item.id), ['legacy:0']);
  });

  test('malformed destination is rejected without overwriting it', () async {
    const damaged = '{partially-written';
    await store.transact((_) => damaged);
    final queue = AtomicErrorQueue(store);
    await expectLater(queue.initialize([jsonEncode(_report('legacy'))]),
        throwsFormatException);
    expect(await store.read(), damaged);
  });

  test('retry after a committed add is idempotent', () async {
    final unreliable = _FailAfterCommit(store);
    final queue = AtomicErrorQueue(unreliable);
    await queue.initialize([]);
    unreliable.fail = true;
    await expectLater(
        queue.add('same-id', _report('report')), throwsStateError);
    await queue.add('same-id', _report('report'));
    final records = await queue.read();
    expect(records, hasLength(1));
    expect(records.single.id, 'new:same-id');
  });

  test('acknowledgment racing another insert preserves its record', () async {
    final queue = AtomicErrorQueue(store);
    final other =
        AtomicErrorQueue(createQueueStoreForDirectory(directory.path));
    await queue.initialize([]);
    await queue.add('old-id', _report('old'));
    final old = (await queue.read()).single;
    await Future.wait([
      queue.ack(old.id, old.version),
      other.add('new-id', _report('new')),
    ]);
    expect((await queue.read()).map((item) => item.report['fingerprint']),
        ['new']);
  });

  test('capacity retains critical entries before lower severity', () async {
    final legacy = <String>[
      jsonEncode(_report('critical', createdAt: DateTime.utc(2020))),
      for (var i = 0; i < 299; i++)
        jsonEncode(_report('low-$i',
            severity: 'low',
            createdAt: DateTime.utc(2021).add(Duration(seconds: i)))),
    ];
    final queue = AtomicErrorQueue(store);
    await queue.initialize(legacy);
    await queue.add('new-high', _report('new-high', severity: 'high'));
    final records = await queue.read();
    final fingerprints = records.map((entry) => entry.report['fingerprint']);
    expect(records, hasLength(300));
    expect(fingerprints, containsAll(['critical', 'new-high']));
    expect(fingerprints, isNot(contains('low-0')));
  });

  test('stale acknowledgment cannot erase an id reused after history expires',
      () async {
    final queue = AtomicErrorQueue(store);
    await queue.initialize([]);
    await queue.add('reused-id', _report('first'));
    final old = (await queue.read()).single;
    await queue.ack(old.id, old.version);
    for (var i = 0; i < AtomicErrorQueue.operationHistoryLimit; i++) {
      await queue.add('new-$i', _report('f-$i'));
    }
    await queue.add('reused-id', _report('later'));
    final newer = (await queue.read())
        .singleWhere((item) => item.report['fingerprint'] == 'later');
    expect(newer.id, old.id);
    expect(newer.version, greaterThan(old.version));
    await queue.ack(old.id, old.version);
    expect((await queue.read()).map((item) => item.report['fingerprint']),
        contains('later'));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
