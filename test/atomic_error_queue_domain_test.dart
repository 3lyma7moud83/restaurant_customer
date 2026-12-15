import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/errors/atomic_error_queue.dart';
import 'package:restaurant_customer/core/errors/queue_store_contract.dart';

class _MemoryStore implements QueueStore {
  String? value;
  bool failAfterCommit = false;
  bool failBeforeCommit = false;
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
        if (failBeforeCommit) {
          failBeforeCommit = false;
          throw StateError('simulated write failure');
        }
        value = update(value);
        if (failAfterCommit) {
          failAfterCommit = false;
          throw StateError('simulated ambiguous commit');
        }
        result.complete(value);
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }
}

Map<String, dynamic> _report(String fingerprint,
        {String severity = 'low',
        String? userId = 'user-a',
        int seconds = 0}) =>
    <String, dynamic>{
      'code': 'ERR-001',
      'fingerprint': fingerprint,
      'severity': severity,
      'createdAt':
          DateTime.utc(2026).add(Duration(seconds: seconds)).toIso8601String(),
      'appName': 'customer_app',
      'userId': userId,
      'type': 'network',
      'occurrences': 1,
    };

void main() {
  test('concurrent writers retain separate records in atomic store', () async {
    final store = _MemoryStore();
    final first = AtomicErrorQueue(store);
    final second = AtomicErrorQueue(store);
    await Future.wait([first.initialize([]), second.initialize([])]);
    await Future.wait(List.generate(100,
        (i) => (i.isEven ? first : second).add('op-$i', _report('report-$i'))));
    expect((await first.read()).length, 100);
  });

  test('merge is owner scoped and old ack cannot erase the newer revision',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    await queue.initialize([]);
    await queue.add('first', _report('same', seconds: 10));
    final sent = (await queue.read()).single;
    await queue.add('second', _report('same', seconds: 1));
    await queue.ack(sent.id, sent.version);
    final merged = (await queue.read()).single;
    expect(merged.version, greaterThan(sent.version));
    expect(merged.report['occurrences'], 2);
    expect(
        merged.report['createdAt'], _report('same', seconds: 1)['createdAt']);
    await queue.add('anonymous', _report('same', userId: null));
    await queue.add('different-user', _report('same', userId: 'user-b'));
    expect((await queue.read()).length, 3);
    await queue.ack(merged.id, merged.version);
    expect((await queue.read()).length, 2);
  });

  test('retry after ambiguous commit does not duplicate or increment',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    await queue.initialize([]);
    store.failAfterCommit = true;
    await expectLater(queue.add('stable-id', _report('one')), throwsStateError);
    await queue.add('stable-id', _report('one'));
    final rows = await queue.read();
    expect(rows.length, 1);
    expect(rows.single.report['occurrences'], 1);
  });

  test('expired claim is reclaimed and stale acknowledgement cannot remove it',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    await queue.add('first', _report('same'));
    final row = (await queue.read()).single;
    Future<QueueRecord?> claim(String nonce, DateTime time) => queue.tryClaim(
          id: row.id,
          version: row.version,
          ownerId: 'user-a',
          nonce: nonce,
          now: time,
        );

    expect(await claim('first-claim', start), isNotNull);
    expect(await claim('second-claim', start.add(const Duration(seconds: 29))),
        isNull);
    expect(await claim('second-claim', start.add(const Duration(seconds: 31))),
        isNotNull);
    await queue.ackClaim(row.id, row.version, 'first-claim');
    expect((await queue.read()).single.lease!.nonce, 'second-claim');
    await queue.releaseClaim(row.id, row.version, 'first-claim');
    expect((await queue.read()).single.lease!.nonce, 'second-claim');
    await queue.ackClaim(row.id, row.version, 'second-claim');
    expect(await queue.read(), isEmpty);
  });

  test('a duplicate arriving during a claim survives its acknowledgement',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    await queue.initialize([]);
    await queue.add('first', _report('same'));
    final row = (await queue.read()).single;
    final claimed = await queue.tryClaim(
      id: row.id,
      version: row.version,
      ownerId: 'user-a',
      nonce: 'in-flight',
      now: DateTime.utc(2026),
    );
    expect(claimed, isNotNull);
    await queue.add('second', _report('same', seconds: 1));
    await queue.ackClaim(row.id, row.version, 'in-flight');
    final retained = (await queue.read()).single;
    expect(retained.version, greaterThan(row.version));
    expect(retained.report['occurrences'], 2);
    expect(retained.lease, isNull);
  });

  test('failed release retains claim until expiry, then permits recovery',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    await queue.add('first', _report('same'));
    final row = (await queue.read()).single;
    Future<QueueRecord?> claim(String nonce, DateTime time) => queue.tryClaim(
          id: row.id,
          version: row.version,
          ownerId: 'user-a',
          nonce: nonce,
          now: time,
        );

    expect(await claim('first-claim', start), isNotNull);
    store.failBeforeCommit = true;
    await expectLater(queue.releaseClaim(row.id, row.version, 'first-claim'),
        throwsStateError);
    expect((await queue.read()).single.lease!.nonce, 'first-claim');
    expect(await claim('next-claim', start.add(const Duration(seconds: 29))),
        isNull);
    expect(await claim('next-claim', start.add(const Duration(seconds: 31))),
        isNotNull);
    await queue.releaseClaim(row.id, row.version, 'next-claim');
    expect((await queue.read()).single.lease, isNull);
    expect(await claim('final-claim', start.add(const Duration(seconds: 32))),
        isNotNull);
    await queue.ackClaim(row.id, row.version, 'final-claim');
    expect(await queue.read(), isEmpty);
  });

  test('capacity eviction cannot allow a second claim for an in-flight report',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    await queue.add('original', _report('same', seconds: 0));
    for (var i = 0; i < 298; i++) {
      await queue.add('critical-$i',
          _report('critical-$i', severity: 'critical', seconds: 1));
    }
    await queue.add('other-low', _report('other-low', seconds: 1));
    final original = (await queue.read())
        .singleWhere((record) => record.report['fingerprint'] == 'same');
    expect(
        await queue.tryClaim(
          id: original.id,
          version: original.version,
          ownerId: 'user-a',
          nonce: 'first-claim',
          now: start,
        ),
        isNotNull);

    // The incoming critical report must survive. Another low report can be
    // evicted, while an active claim still prevents a duplicate in flight.
    await queue.add('new-critical',
        _report('new-critical', severity: 'critical', seconds: 2));
    await queue.add('duplicate', _report('same', seconds: 3));
    final rows = await queue.read();
    expect(rows, hasLength(300));
    expect(rows.where((record) => record.report['severity'] == 'critical'),
        hasLength(299));
    expect(rows.any((record) => record.report['fingerprint'] == 'new-critical'),
        isTrue);
    expect(rows.any((record) => record.report['fingerprint'] == 'other-low'),
        isFalse);
    final duplicate =
        rows.singleWhere((record) => record.report['fingerprint'] == 'same');
    expect(duplicate.id, original.id);
    expect(duplicate.lease!.nonce, 'first-claim');
    expect(duplicate.report['occurrences'], 2);
    expect(
        await queue.tryClaim(
          id: duplicate.id,
          version: duplicate.version,
          ownerId: 'user-a',
          nonce: 'second-claim',
          now: start.add(const Duration(seconds: 1)),
        ),
        isNull);
  });

  test('schema 1 record lease is preserved while upgrading the registry',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    await queue.add('old', _report('same'));
    final row = (await queue.read()).single;
    await queue.tryClaim(
      id: row.id,
      version: row.version,
      ownerId: 'user-a',
      nonce: 'old-claim',
      now: start,
    );
    // Construct exactly the previous representation: lease on the record,
    // no separate registry, schema 1.
    final oldState = jsonDecode(store.value!) as Map<String, dynamic>;
    oldState['schema'] = 1;
    oldState.remove('claims');
    store.value = jsonEncode(oldState);
    final restored = AtomicErrorQueue(store);
    expect((await restored.read()).single.lease!.nonce, 'old-claim');
    expect(
        await restored.tryClaim(
          id: row.id,
          version: row.version,
          ownerId: 'user-a',
          nonce: 'new-claim',
          now: start.add(const Duration(seconds: 1)),
        ),
        isNull);
    final migrated = jsonDecode(store.value!) as Map<String, dynamic>;
    expect(migrated['schema'], 2);
    expect(migrated['claims'], hasLength(1));
    await restored.ackClaim(row.id, row.version, 'old-claim');
    expect(await restored.read(), isEmpty);
  });

  test('legacy detached claim ack or release preserves a newer matching record',
      () async {
    for (final acknowledge in [true, false]) {
      final store = _MemoryStore();
      final queue = AtomicErrorQueue(store);
      final start = DateTime.utc(2026);
      await queue.initialize([]);
      await queue.add('original', _report('same', seconds: 0));
      for (var i = 0; i < 298; i++) {
        await queue.add('critical-$i',
            _report('critical-$i', severity: 'critical', seconds: 1));
      }
      await queue.add('other-low', _report('other-low', seconds: 1));
      final original = (await queue.read())
          .singleWhere((record) => record.report['fingerprint'] == 'same');
      expect(
          await queue.tryClaim(
            id: original.id,
            version: original.version,
            ownerId: 'user-a',
            nonce: 'old-claim',
            now: start,
          ),
          isNotNull);
      await queue.add('new-critical',
          _report('new-critical', severity: 'critical', seconds: 2));
      // A previous version could evict the record but retain its independent
      // claim. Keep checking compatibility with an existing detached claim.
      final legacyState = jsonDecode(store.value!) as Map<String, dynamic>;
      (legacyState['records'] as List)
          .removeWhere((entry) => entry['id'] == original.id);
      store.value = jsonEncode(legacyState);
      await queue.add('duplicate', _report('same', seconds: 3));
      final before = (await queue.read())
          .singleWhere((record) => record.report['fingerprint'] == 'same');
      expect(before.id, isNot(original.id));
      if (acknowledge) {
        await queue.ackClaim(original.id, original.version, 'old-claim');
      } else {
        await queue.releaseClaim(original.id, original.version, 'old-claim');
      }
      final after = (await queue.read())
          .singleWhere((record) => record.report['fingerprint'] == 'same');
      expect(after.id, before.id);
      expect(after.version, before.version);
      expect(
          await queue.tryClaim(
            id: after.id,
            version: after.version,
            ownerId: 'user-a',
            nonce: 'new-claim',
            now: start.add(const Duration(seconds: 1)),
          ),
          isNotNull);
    }
  });

  test('at capacity a claimed report survives failure and can be retried',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    await queue.add('claimed', _report('claimed'));
    for (var i = 0; i < 299; i++) {
      await queue.add('critical-$i',
          _report('critical-$i', severity: 'critical', seconds: 1));
    }
    final original =
        (await queue.read()).firstWhere((r) => r.id == 'new:claimed');
    await queue.tryClaim(
      id: original.id,
      version: original.version,
      ownerId: 'user-a',
      nonce: 'active',
      now: start,
    );
    await queue.add('incoming-critical',
        _report('incoming-critical', severity: 'critical', seconds: 2));
    var rows = await queue.read();
    expect(rows, hasLength(300));
    expect(rows.firstWhere((r) => r.id == original.id).lease!.nonce, 'active');
    expect(rows.any((r) => r.id == 'new:incoming-critical'), isTrue);
    store.failBeforeCommit = true;
    await expectLater(
        queue.releaseClaim(original.id, original.version, 'active'),
        throwsStateError);
    expect((await queue.read()).firstWhere((r) => r.id == original.id).lease,
        isNotNull);
    await queue.releaseClaim(original.id, original.version, 'active');
    rows = await queue.read();
    expect(rows.firstWhere((r) => r.id == original.id).lease, isNull);
    expect(
        await queue.tryClaim(
          id: original.id,
          version: original.version,
          ownerId: 'user-a',
          nonce: 'retry',
          now: start.add(const Duration(seconds: 1)),
        ),
        isNotNull);
  });

  test('a low severity incoming report does not displace critical reports',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    await queue.initialize([]);
    for (var i = 0; i < 300; i++) {
      await queue.add('critical-$i',
          _report('critical-$i', severity: 'critical', seconds: i));
    }
    await queue.add('low', _report('low', seconds: 400));
    final rows = await queue.read();
    expect(rows, hasLength(300));
    expect(rows.every((r) => r.report['severity'] == 'critical'), isTrue);
    expect(rows.any((r) => r.id == 'new:low'), isFalse);
  });

  test('when all 300 records are claimed the incoming report is evicted',
      () async {
    final queue = AtomicErrorQueue(_MemoryStore());
    final start = DateTime.utc(2026);
    await queue.initialize([]);
    for (var i = 0; i < 300; i++) {
      await queue.add('claimed-$i', _report('claimed-$i', seconds: i));
    }
    final original = await queue.read();
    for (var i = 0; i < original.length; i++) {
      final row = original[i];
      expect(
          await queue.tryClaim(
            id: row.id,
            version: row.version,
            ownerId: 'user-a',
            nonce: 'claim-$i',
            now: start,
          ),
          isNotNull);
    }
    await queue.add(
        'incoming', _report('incoming', severity: 'critical', seconds: 400));
    final rows = await queue.read();
    expect(rows, hasLength(300));
    expect(rows.every((r) => r.lease != null), isTrue);
    expect(rows.map((r) => r.id).toSet(), original.map((r) => r.id).toSet());
    expect(rows.any((r) => r.id == 'new:incoming'), isFalse);
  });

  test('corrupt claim registry is rejected without replacing the snapshot',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    await queue.initialize([]);
    await queue.add('one', _report('one'));
    final corrupt = jsonDecode(store.value!) as Map<String, dynamic>;
    corrupt['claims'] = [
      {'id': 'new:one', 'nonce': 'missing-fields'}
    ];
    final original = jsonEncode(corrupt);
    store.value = original;
    await expectLater(queue.read(), throwsFormatException);
    await expectLater(queue.add('two', _report('two')), throwsFormatException);
    expect(store.value, original);
  });

  test('migration preserves opaque legacy separately and is not replayed',
      () async {
    final store = _MemoryStore();
    final queue = AtomicErrorQueue(store);
    final legacy = <String>[
      jsonEncode(_report('ok')),
      'malformed-with-sb_secret_do_not_copy',
    ];
    await queue.initialize(legacy);
    expect(store.value, isNot(contains('sb_secret_')));
    expect((jsonDecode(store.value!) as Map)['opaqueLegacyCount'], 1);
    final item = (await queue.read()).single;
    await queue.ack(item.id, item.version);
    await queue.initialize(legacy);
    expect(await queue.read(), isEmpty);
    expect(legacy.length, 2);
  });
}
