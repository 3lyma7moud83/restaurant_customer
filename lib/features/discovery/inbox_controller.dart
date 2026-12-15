import 'dart:async';
import 'package:flutter/foundation.dart';

class InboxEntry {
  InboxEntry(
      {required this.id,
      required this.source,
      required this.title,
      required this.body,
      required this.createdAt,
      this.orderId,
      this.isRead = false});
  final String id, source, title, body;
  final DateTime createdAt;
  final String? orderId;
  bool isRead;
  String get key => '$source:$id';
}

abstract interface class InboxStore {
  Future<List<InboxEntry>> fetch(String userId, int page);
  Future<void> markRead(String userId, InboxEntry entry);
}

class InboxController extends ChangeNotifier {
  InboxController(this.store);
  final InboxStore store;
  String? userId;
  List<InboxEntry> entries = [];
  bool loading = false, hasMore = true;
  Object? error;
  int _epoch = 0, _page = 0;
  bool _disposed = false;
  Future<void>? _pending;
  bool _refreshQueued = false;
  final Set<String> _marking = {};
  DateTime? _loadedAt;
  int get unreadCount => entries.where((r) => !r.isRead).length;
  void bind(String? user) {
    if (userId == user) return;
    _epoch++;
    userId = user;
    entries = [];
    error = null;
    loading = false;
    hasMore = true;
    _pending = null;
    _refreshQueued = false;
    _page = 0;
    _loadedAt = null;
    _marking.clear();
    notifyListeners();
  }

  Future<void> load({bool more = false, bool force = false}) {
    if (_pending != null) {
      if (force && !more) _refreshQueued = true;
      return _pending!;
    }
    if (userId == null || (more && !hasMore)) return Future.value();
    if (!more &&
        !force &&
        _loadedAt != null &&
        DateTime.now().difference(_loadedAt!) < const Duration(minutes: 2)) {
      return Future.value();
    }
    return _pending = _fetch(more);
  }

  Future<void> _fetch(bool more) async {
    final user = userId!, epoch = _epoch, page = more ? _page + 1 : 0;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final rows =
          await store.fetch(user, page).timeout(const Duration(seconds: 12));
      if (_disposed || epoch != _epoch) return;
      final byId = <String, InboxEntry>{
        if (more)
          for (final e in entries) e.key: e
      };
      for (final row in rows) {
        // A delayed read must not undo a local read completed in the meantime.
        row.isRead =
            row.isRead || entries.any((e) => e.key == row.key && e.isRead);
        byId[row.key] = row;
      }
      entries = byId.values.toList()
        ..sort((a, b) {
          final date = b.createdAt.compareTo(a.createdAt);
          return date == 0 ? b.key.compareTo(a.key) : date;
        });
      _page = page;
      hasMore = rows.where((e) => e.source == 'customer').length == 25 ||
          rows.where((e) => e.source == 'generic').length == 25;
      _loadedAt = DateTime.now();
    } catch (e) {
      if (!_disposed && epoch == _epoch) error = e;
    } finally {
      if (!_disposed && epoch == _epoch) {
        loading = false;
        _pending = null;
        notifyListeners();
        if (_refreshQueued) {
          _refreshQueued = false;
          unawaited(load(force: true));
        }
      }
    }
  }

  Future<bool> markRead(InboxEntry entry) async {
    final user = userId, epoch = _epoch;
    if (user == null || _marking.contains(entry.key)) return false;
    if (entry.isRead) return true;
    _marking.add(entry.key);
    entry.isRead = true;
    notifyListeners();
    try {
      await store.markRead(user, entry).timeout(const Duration(seconds: 12));
      return !_disposed && epoch == _epoch;
    } catch (e) {
      if (!_disposed && epoch == _epoch) {
        entry.isRead = false;
        for (final row in entries.where((r) => r.key == entry.key)) {
          row.isRead = false;
        }
        error = e;
      }
      return false;
    } finally {
      if (!_disposed && epoch == _epoch) {
        _marking.remove(entry.key);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    super.dispose();
  }
}
