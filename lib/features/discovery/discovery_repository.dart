import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/cache/local_reference_cache.dart';
import '../../services/restaurants_service.dart';
import 'favorites_controller.dart';
import 'search_controller.dart';

class DiscoveryRepository implements FavoritesStore {
  DiscoveryRepository(this.client);
  final SupabaseClient client;
  final _cache = LocalReferenceCache('customer_discovery_v1');
  static const itemColumns =
      'id,restaurant_id,category_id,name,price,image_url,item_variants(id,item_id,name,price)';
  static String literalPattern(String query) =>
      '%${query.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';

  Future<SearchRows> search(String query, int page, SearchRows restaurants,
      {bool offline = false}) async {
    final local = page == 0
        ? restaurants
            .where((r) =>
                normalizeSearch(RestaurantsService.restaurantNameOf(r))
                    .contains(normalizeSearch(query)))
            .map((r) => {
                  ...r,
                  'kind': 'restaurant',
                  'id': RestaurantsService.restaurantIdOf(r)
                })
            .toList()
        : <Map<String, dynamic>>[];
    final ids = restaurants
        .map(RestaurantsService.restaurantIdOf)
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    if (ids.isEmpty) return local;
    final managers = restaurants
        .map(RestaurantsService.managerIdOf)
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final owner = client.auth.currentUser?.id ?? 'anonymous';
    final key = jsonEncode([ids, query, page]);
    final remote = await _cache.read(
        scope: owner,
        key: key,
        ttl: const Duration(minutes: 2),
        allowStaleOnError: true,
        isCurrent: () => (client.auth.currentUser?.id ?? 'anonymous') == owner,
        load: () async {
          if (offline) throw StateError('Offline');
          // Bound by the authorized nearby feed and by page size. Never scan or
          // download the entire menu merely to filter it in Flutter.
          final result = await Future.wait([
            client
                .from('items')
                .select(itemColumns)
                .inFilter('restaurant_id', ids)
                .ilike('name', literalPattern(query))
                .order('name')
                .order('id')
                .range(page * 20, page * 20 + 19),
            if (managers.isNotEmpty)
              client
                  .from('categories')
                  .select('id,name,manager_id')
                  .inFilter('manager_id', managers)
                  .ilike('name', literalPattern(query))
                  .order('name')
                  .order('id')
                  .range(page * 20, page * 20 + 19),
          ]);
          return [
            ...result.first.map((r) => {...r, 'kind': 'item'}),
            if (result.length > 1)
              ...result[1].map((r) => {
                    ...r,
                    'kind': 'category',
                    'restaurant_id': RestaurantsService.restaurantIdOf(
                        restaurants.firstWhere((x) =>
                            RestaurantsService.managerIdOf(x) ==
                            r['manager_id']))
                  }),
          ];
        });
    return [...local, ...remote];
  }

  @override
  Future<FavoriteRows> fetch(String userId) async {
    final rows = <Map<String, dynamic>>[];
    // Keyset pagination keeps the response bounded while retaining all saved IDs.
    for (final kind in ['restaurant', 'item']) {
      String? after;
      while (true) {
        if (client.auth.currentUser?.id != userId) {
          throw StateError('Account changed');
        }
        var q = client
            .from('customer_favorites')
            .select('kind,target_id,created_at')
            .eq('user_id', userId)
            .eq('kind', kind);
        if (after != null) q = q.gt('target_id', after);
        final page = await q.order('target_id').order('kind').limit(200);
        rows.addAll(page);
        if (page.length < 200) break;
        after = page.last['target_id'] as String;
      }
    }
    return rows;
  }

  @override
  Future<void> write(String userId, String kind, String id, bool saved) async {
    if (client.auth.currentUser?.id != userId) {
      throw StateError('Account changed');
    }
    if (saved) {
      final row = await client.from('customer_favorites').upsert(
          {'user_id': userId, 'kind': kind, 'target_id': id},
          onConflict: 'user_id,kind,target_id',
          ignoreDuplicates: true).select('target_id');
      if (client.auth.currentUser?.id != userId) {
        throw StateError('Account changed');
      }
      if (row.isEmpty) {
        final exists = await client
            .from('customer_favorites')
            .select('target_id')
            .eq('user_id', userId)
            .eq('kind', kind)
            .eq('target_id', id)
            .maybeSingle();
        if (exists == null) throw StateError('Favorite was not saved');
      }
    } else {
      await client
          .from('customer_favorites')
          .delete()
          .eq('user_id', userId)
          .eq('kind', kind)
          .eq('target_id', id);
    }
  }
}
