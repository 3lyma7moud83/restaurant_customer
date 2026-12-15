import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/cache/local_reference_cache.dart';
import 'inbox_controller.dart';

class InboxRepository implements InboxStore {
  InboxRepository(this.client, {bool Function()? offline})
      : offline = offline ?? (() => false);
  final SupabaseClient client;
  final bool Function() offline;
  final _cache = LocalReferenceCache('customer_inbox_v1');
  final Map<String, List<Map<String, dynamic>>> _cursors = {};
  String? _owner;
  @override
  Future<List<InboxEntry>> fetch(String userId, int page) async {
    bool current() => client.auth.currentUser?.id == userId;
    if (_owner != userId) {
      _owner = userId;
      _cursors.clear();
    }
    final cursors = page == 0 ? <Map<String, dynamic>>[] : _cursors['$page'];
    if (page > 0 && cursors == null) return [];
    Future<List<Map<String, dynamic>>> source(String kind) async {
      final isCustomer = kind == 'customer';
      var q = client
          .from(isCustomer ? 'customer_notifications' : 'notifications')
          .select(isCustomer
              ? 'id,title,body,order_id,created_at'
              : 'id,title,body,order_id,payload,data,created_at,is_read');
      if (isCustomer) q = q.eq('customer_user_id', userId);
      final ownership = 'user_id.eq.$userId,recipient_user_id.eq.$userId';
      if (page > 0) {
        final cursor = cursors!.where((r) => r['source_kind'] == kind).toList();
        if (cursor.isEmpty) return [];
        final r = cursor.single;
        final cursorFilter =
            'created_at.lt.${r['created_at']},and(created_at.eq.${r['created_at']},id.lt.${r['id']})';
        q = q.or(isCustomer
            ? cursorFilter
            : 'and(or($ownership),or($cursorFilter))');
      } else if (!isCustomer) {
        q = q.or(ownership);
      }
      return q
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(25);
    }

    final rows = await _cache.read(
        scope: userId,
        key: page == 0 ? 'first' : jsonEncode(cursors),
        ttl: Duration.zero,
        allowStaleOnError: true,
        isCurrent: current,
        load: () async {
          if (offline()) throw StateError('Offline');
          final sources = await Future.wait([
            source('customer'),
            source('generic'),
          ]);
          final result = <Map<String, dynamic>>[
            ...sources[0].map((r) => {...r, 'source_kind': 'customer'}),
            ...sources[1].map((r) => {...r, 'source_kind': 'generic'}),
          ];
          if (result.isNotEmpty) {
            final read = await client
                .from('customer_notification_reads')
                .select('source_kind,notification_id')
                .eq('user_id', userId)
                .inFilter(
                    'notification_id', result.map((r) => r['id']).toList());
            final keys = read
                .map((r) => '${r['source_kind']}:${r['notification_id']}')
                .toSet();
            for (final r in result) {
              r['is_read'] = r['is_read'] == true ||
                  keys.contains('${r['source_kind']}:${r['id']}');
            }
          }
          return result;
        });
    if (!current()) throw StateError('Account changed');
    final next = <Map<String, dynamic>>[];
    for (final kind in ['customer', 'generic']) {
      final group = rows.where((r) => r['source_kind'] == kind).toList();
      if (group.length == 25) {
        next.add({
          'source_kind': kind,
          'created_at': group.last['created_at'],
          'id': group.last['id']
        });
      }
    }
    if (page == 0) _cursors.clear();
    _cursors['${page + 1}'] = next;
    return rows.map((r) {
      final payload = r['payload'] is Map ? r['payload'] as Map : const {};
      final data = r['data'] is Map ? r['data'] as Map : const {};
      final order =
          '${r['order_id'] ?? data['order_id'] ?? payload['order_id'] ?? ''}';
      return InboxEntry(
          id: '${r['id']}',
          source: '${r['source_kind']}',
          title: '${r['title'] ?? ''}',
          body: '${r['body'] ?? ''}',
          createdAt: DateTime.tryParse('${r['created_at']}') ??
              DateTime.fromMillisecondsSinceEpoch(0),
          orderId: RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(order) ? order : null,
          isRead: r['is_read'] == true);
    }).toList();
  }

  @override
  Future<void> markRead(String userId, InboxEntry entry) async {
    if (client.auth.currentUser?.id != userId) {
      throw StateError('Account changed');
    }
    await client.from('customer_notification_reads').upsert({
      'user_id': userId,
      'source_kind': entry.source,
      'notification_id': entry.id
    },
        onConflict: 'user_id,source_kind,notification_id',
        ignoreDuplicates: true);
    // No delivery/FCM row is mutated by marking an inbox entry as read.
  }
}
