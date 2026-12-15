import 'package:flutter/foundation.dart';

typedef FavoriteRows = List<Map<String, dynamic>>;

abstract interface class FavoritesStore {
  Future<FavoriteRows> fetch(String userId);
  Future<void> write(String userId, String kind, String id, bool saved);
}

class FavoritesController extends ChangeNotifier {
  FavoritesController(this.store);
  final FavoritesStore store;
  String? userId;
  final Set<String> saved = {}, pending = {};
  bool loading = false;
  Object? error;
  int _epoch = 0;
  bool _disposed = false;
  Future<void>? _load;
  static String keyOf(String kind, String id) => '$kind:$id';
  bool contains(String kind, String id) => saved.contains(keyOf(kind, id));

  void bind(String? user) {
    if (userId == user) return;
    _epoch++;
    userId = user;
    saved.clear();
    pending.clear();
    error = null;
    loading = false;
    _load = null;
    notifyListeners();
    if (user != null) load();
  }

  Future<void> load() =>
      pending.isNotEmpty ? Future.value() : _load ??= _fetch();
  Future<void> _fetch() async {
    final user = userId;
    if (user == null) return;
    final epoch = _epoch;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final rows = await store.fetch(user).timeout(const Duration(seconds: 12));
      if (_disposed || epoch != _epoch) return;
      saved
        ..clear()
        ..addAll(rows.map((r) => keyOf('${r['kind']}', '${r['target_id']}')));
    } catch (e) {
      if (!_disposed && epoch == _epoch) error = e;
    } finally {
      if (!_disposed && epoch == _epoch) {
        loading = false;
        _load = null;
        notifyListeners();
      }
    }
  }

  Future<bool> toggle(String kind, String id) async {
    final user = userId;
    final key = keyOf(kind, id);
    if (user == null || pending.contains(key) || loading) return false;
    final epoch = _epoch;
    final wasSaved = saved.contains(key);
    pending.add(key);
    wasSaved ? saved.remove(key) : saved.add(key);
    notifyListeners();
    try {
      await store
          .write(user, kind, id, !wasSaved)
          .timeout(const Duration(seconds: 12));
      return !_disposed && epoch == _epoch;
    } catch (e) {
      if (!_disposed && epoch == _epoch) {
        wasSaved ? saved.add(key) : saved.remove(key);
        error = e;
      }
      return false;
    } finally {
      if (!_disposed && epoch == _epoch) {
        pending.remove(key);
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
