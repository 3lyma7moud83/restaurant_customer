import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/features/discovery/search_controller.dart';
import 'package:restaurant_customer/features/discovery/favorites_controller.dart';
import 'package:restaurant_customer/features/discovery/inbox_controller.dart';
import 'package:restaurant_customer/features/discovery/reorder_service.dart';

class FavoriteFake implements FavoritesStore {
  Future<FavoriteRows> Function(String) read = (_) async => [];
  Future<void> Function() save = () async {};
  int writes = 0;
  @override
  Future<FavoriteRows> fetch(String userId) => read(userId);
  @override
  Future<void> write(String userId, String kind, String id, bool saved) {
    writes++;
    return save();
  }
}

class InboxFake implements InboxStore {
  Future<List<InboxEntry>> Function(String, int) read = (_, __) async => [];
  Future<void> Function() save = () async {};
  int reads = 0, writes = 0;
  @override
  Future<List<InboxEntry>> fetch(String user, int page) {
    reads++;
    return read(user, page);
  }

  @override
  Future<void> markRead(String user, InboxEntry entry) {
    writes++;
    return save();
  }
}

InboxEntry entry(String id, {bool read = false}) => InboxEntry(
    id: id,
    source: 'customer',
    title: 'تحديث',
    body: 'طلبك',
    createdAt: DateTime(2026, 11, 1),
    isRead: read);

void main() {
  testWidgets('search debounces rapid Arabic typing and returns results',
      (tester) async {
    final calls = <String>[];
    final c = CatalogSearchController((q, p) async {
      calls.add(q);
      return [
        {'kind': 'item', 'id': '1', 'name': 'بيتزا'}
      ];
    });
    c.search('ب');
    await tester.pump(const Duration(milliseconds: 200));
    c.search('بيتزا');
    await tester.pump(const Duration(milliseconds: 349));
    expect(calls, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, ['بيتزا']);
    expect(c.rows.single['name'], 'بيتزا');
    expect(c.loading, false);
    c.dispose();
  });
  testWidgets(
      'search shows local matches immediately and retains them on remote error',
      (tester) async {
    final c =
        CatalogSearchController((q, p) async => throw StateError('offline'),
            local: (q) => [
                  {'kind': 'restaurant', 'id': 'local'}
                ]);
    c.search('مطعم');
    expect(c.rows.single['id'], 'local');
    await tester.pump(const Duration(milliseconds: 350));
    expect(c.error, isNotNull);
    expect(c.loading, false);
    expect(c.rows.single['id'], 'local');
    c.dispose();
  });
  testWidgets('old search response cannot replace a newer query',
      (tester) async {
    final first = Completer<SearchRows>(), second = Completer<SearchRows>();
    final c = CatalogSearchController(
        (q, p) => q == 'a' ? first.future : second.future);
    c.search('a');
    await tester.pump(const Duration(milliseconds: 350));
    c.search('b');
    await tester.pump(const Duration(milliseconds: 350));
    second.complete([
      {'id': 'new'}
    ]);
    await tester.pump();
    first.complete([
      {'id': 'old'}
    ]);
    await tester.pump();
    expect(c.rows.single['id'], 'new');
    c.dispose();
  });
  testWidgets('clear invalidates an in-flight search', (tester) async {
    final response = Completer<SearchRows>();
    final c = CatalogSearchController((q, p) => response.future);
    c.search('abc');
    await tester.pump(const Duration(milliseconds: 350));
    c.search('');
    response.complete([
      {'id': 'late'}
    ]);
    await tester.pump();
    expect(c.rows, isEmpty);
    expect(c.loading, false);
    c.dispose();
  });
  testWidgets('no-results and retry after failure are distinct states',
      (tester) async {
    var fail = true;
    final c = CatalogSearchController((q, p) async {
      if (fail) throw StateError('network');
      return [];
    });
    c.search('x');
    await tester.pump(const Duration(milliseconds: 350));
    expect(c.error, isNotNull);
    fail = false;
    await c.retry();
    expect(c.error, isNull);
    expect(c.rows, isEmpty);
    expect(c.loading, false);
    c.dispose();
  });
  test('Arabic local normalization handles vowels and alef variants',
      () => expect(normalizeSearch(' إِيطاليـ '), 'ايطالي'));
  testWidgets('weak-network timeout stops the search loader', (tester) async {
    final c = CatalogSearchController((q, p) => Completer<SearchRows>().future);
    c.search('slow');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(seconds: 12));
    expect(c.loading, false);
    expect(c.error, isNotNull);
    c.dispose();
  });
  test('favorites add/remove and prevent a rapid duplicate write', () async {
    final store = FavoriteFake(), c = FavoritesController(FavoriteFake());
    c.dispose();
    final f = FavoritesController(store)..bind('a');
    await f.load();
    final write = Completer<void>();
    store.save = () => write.future;
    final pending = f.toggle('item', '1');
    expect(f.contains('item', '1'), true);
    expect(await f.toggle('item', '1'), false);
    expect(store.writes, 1);
    write.complete();
    expect(await pending, true);
    store.save = () async {};
    await f.toggle('item', '1');
    expect(f.saved, isEmpty);
    f.dispose();
  });
  test('favorite failed add and failed delete roll back', () async {
    final store = FavoriteFake(), c = FavoritesController(FavoriteFake());
    c.dispose();
    final f = FavoritesController(store)..bind('a');
    await f.load();
    store.save = () async => throw StateError('offline');
    expect(await f.toggle('restaurant', '1'), false);
    expect(f.saved, isEmpty);
    f.saved.add('restaurant:1');
    expect(await f.toggle('restaurant', '1'), false);
    expect(f.contains('restaurant', '1'), true);
    f.dispose();
  });
  test('account switch clears favorites and discards previous account response',
      () async {
    final old = Completer<FavoriteRows>(), store = FavoriteFake();
    store.read = (u) => u == 'a' ? old.future : Future.value([]);
    final c = FavoritesController(store)..bind('a');
    c.bind('b');
    await c.load();
    old.complete([
      {'kind': 'item', 'target_id': 'private'}
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(c.userId, 'b');
    expect(c.saved, isEmpty);
    c.bind(null);
    expect(await c.toggle('item', '1'), false);
    c.dispose();
  });
  test('favorite pending failure cannot restore another account data',
      () async {
    final store = FavoriteFake(), write = Completer<void>();
    final c = FavoritesController(store)..bind('a');
    await c.load();
    store.save = () => write.future;
    final toggle = c.toggle('item', 'private');
    c.bind('b');
    await c.load();
    write.completeError(StateError('failed'));
    expect(await toggle, false);
    expect(c.saved, isEmpty);
    c.dispose();
  });
  test('inbox coalesces requests and does not refetch on every page visit',
      () async {
    final store = InboxFake(), response = Completer<List<InboxEntry>>();
    store.read = (_, __) => response.future;
    final c = InboxController(store)..bind('a');
    final a = c.load(), b = c.load();
    expect(identical(a, b), true);
    expect(store.reads, 1);
    response.complete([entry('1')]);
    await a;
    await c.load();
    expect(store.reads, 1);
    expect(c.unreadCount, 1);
    c.dispose();
  });
  test('inbox read status is idempotent and failed save rolls back', () async {
    final store = InboxFake();
    store.read = (_, __) async => [entry('1')];
    final c = InboxController(store)..bind('a');
    await c.load();
    store.save = () async => throw StateError('fail');
    expect(await c.markRead(c.entries.single), false);
    expect(c.unreadCount, 1);
    store.save = () async {};
    expect(await c.markRead(c.entries.single), true);
    await c.markRead(c.entries.single);
    expect(store.writes, 2);
    expect(c.unreadCount, 0);
    c.dispose();
  });
  test('inbox refresh error retains populated rows and stops loading',
      () async {
    final store = InboxFake()..read = (_, __) async => [entry('1')];
    final c = InboxController(store)..bind('a');
    await c.load();
    store.read = (_, __) async => throw StateError('offline');
    await c.load(force: true);
    expect(c.entries.single.id, '1');
    expect(c.loading, false);
    expect(c.error, isNotNull);
    c.dispose();
  });
  test('inbox cannot publish old account rows after switch', () async {
    final store = InboxFake(), old = Completer<List<InboxEntry>>();
    store.read = (u, p) => u == 'a' ? old.future : Future.value([entry('b')]);
    final c = InboxController(store)..bind('a');
    final first = c.load();
    c.bind('b');
    await c.load();
    old.complete([entry('a')]);
    await first;
    expect(c.entries.single.id, 'b');
    c.bind(null);
    expect(c.entries, isEmpty);
    c.dispose();
  });
  test('read save failure rolls back a row replaced by concurrent refresh',
      () async {
    final store = InboxFake()..read = (_, __) async => [entry('1')];
    final c = InboxController(store)..bind('a');
    await c.load();
    final save = Completer<void>();
    store.save = () => save.future;
    final pending = c.markRead(c.entries.single);
    await c.load(force: true);
    save.completeError(StateError('offline'));
    await pending;
    expect(c.entries.single.isRead, false);
    c.dispose();
  });

  final item = {
    'id': 'item',
    'restaurant_id': 'r',
    'name': 'بيتزا',
    'price': 75,
    'image_url': '',
    'item_variants': <Map<String, dynamic>>[]
  };
  test('reorder validates IDs and uses the current price', () {
    final plan = reconcileReorder('r', [
      {'item_id': 'item', 'item_name': 'بيتزا', 'price': 50, 'qty': 2}
    ], [
      item
    ]);
    expect(plan.lines.single.price, 75);
    expect(plan.total, 150);
    expect(plan.changes, hasLength(1));
  });
  test('reorder omits deleted items and does not match names without IDs', () {
    final plan = reconcileReorder('r', [
      {'item_id': 'deleted', 'name': 'بيتزا'},
      {'name': 'بيتزا'}
    ], [
      item
    ]);
    expect(plan.lines, isEmpty);
    expect(plan.changes, hasLength(2));
  });
  test(
      'reorder rejects another restaurant item',
      () => expect(
          reconcileReorder('other', [
            {'item_id': 'item'}
          ], [
            item
          ]).lines,
          isEmpty));
  test('reorder omits deleted variant and options that need re-selection', () {
    final plan = reconcileReorder('r', [
      {'item_id': 'item', 'variant_id': 'gone'},
      {
        'item_id': 'item',
        'modifiers': ['old-extra']
      }
    ], [
      item
    ]);
    expect(plan.lines, isEmpty);
    expect(plan.changes, hasLength(2));
  });
  test('reorder retains validated current variant price and old quantity', () {
    final plan = reconcileReorder('r', [
      {'item_id': 'item', 'variant_id': 'v', 'price': 80, 'qty': 3}
    ], [
      {
        ...item,
        'item_variants': [
          {'id': 'v', 'name': 'كبير', 'price': 95}
        ]
      }
    ]);
    expect(plan.lines.single.variantName, 'كبير');
    expect(plan.total, 285);
  });
  test(
      'reorder does not guess a missing variant selection',
      () => expect(
          reconcileReorder('r', [
            {'item_id': 'item'}
          ], [
            {
              ...item,
              'item_variants': [
                {'id': 'v', 'price': 90}
              ]
            }
          ]).lines,
          isEmpty));
  test('reorder rejects malformed quantities and non-finite current prices',
      () {
    expect(
        reconcileReorder('r', [
          {'item_id': 'item', 'qty': 1000}
        ], [
          item
        ]).lines,
        isEmpty);
    expect(
        reconcileReorder('r', [
          {'item_id': 'item'}
        ], [
          {...item, 'price': double.nan}
        ]).lines,
        isEmpty);
  });
  test(
      'legacy reorder proposes only a unique exact restaurant match with a warning',
      () {
    final plan = reconcileReorder(
        'r',
        [
          {'name': 'بيتزا', 'qty': 2, 'price': 50}
        ],
        [item],
        allowLegacyCandidates: true);
    expect(plan.lines.single.itemId, 'item');
    expect(plan.lines.single.price, 75);
    expect(plan.changes.any((s) => s.contains('بالاسم فقط')), true);
  });
  test('legacy reorder refuses ambiguous names and inferred variants', () {
    expect(
        reconcileReorder(
                'r',
                [
                  {'name': 'بيتزا'}
                ],
                [
                  item,
                  {...item, 'id': 'second'}
                ],
                allowLegacyCandidates: true)
            .lines,
        isEmpty);
    expect(
        reconcileReorder(
                'r',
                [
                  {'name': 'بيتزا'}
                ],
                [
                  {
                    ...item,
                    'item_variants': [
                      {'id': 'v', 'price': 90}
                    ]
                  }
                ],
                allowLegacyCandidates: true)
            .lines,
        isEmpty);
  });
}
