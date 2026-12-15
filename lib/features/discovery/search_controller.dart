import 'dart:async';
import 'package:flutter/foundation.dart';

typedef SearchRows = List<Map<String, dynamic>>;
typedef SearchLoader = Future<SearchRows> Function(String query, int page);

String normalizeSearch(String value) => value
    .trim()
    .toLowerCase()
    .replaceAll(RegExp('[\u064B-\u065F\u0670\u0640]'), '')
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ى', 'ي');

/// Debounce is presentation-only. A generation also invalidates requests that
/// have already left the device, including when the field is cleared.
class CatalogSearchController extends ChangeNotifier {
  CatalogSearchController(this.load,
      {this.debounce = const Duration(milliseconds: 350), this.local});
  final SearchLoader load;
  final SearchRows Function(String query)? local;
  final Duration debounce;
  SearchRows rows = [];
  String query = '';
  bool loading = false, hasMore = false;
  Object? error;
  Timer? _timer;
  int _generation = 0, _page = 0;
  bool _disposed = false;

  void search(String text) {
    final next = text.trim().toLowerCase();
    if (next == query) return;
    query = next;
    _timer?.cancel();
    final generation = ++_generation;
    rows = next.isEmpty ? [] : local?.call(next) ?? [];
    error = null;
    hasMore = false;
    loading = next.isNotEmpty;
    notifyListeners();
    if (next.isNotEmpty) _timer = Timer(debounce, () => _fetch(generation, 0));
  }

  Future<void> retry() async {
    _timer?.cancel();
    if (query.isEmpty) return;
    await _fetch(++_generation, 0);
  }

  Future<void> more() async {
    if (loading || !hasMore) return;
    await _fetch(_generation, _page + 1);
  }

  Future<void> _fetch(int generation, int page) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      final result =
          await load(query, page).timeout(const Duration(seconds: 12));
      if (_disposed || generation != _generation) return;
      rows = page == 0 ? result : [...rows, ...result];
      _page = page;
      hasMore = result.where((r) => r['kind'] == 'item').length == 20 ||
          result.where((r) => r['kind'] == 'category').length == 20;
    } catch (e) {
      if (_disposed || generation != _generation) return;
      error = e;
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    super.dispose();
  }
}
