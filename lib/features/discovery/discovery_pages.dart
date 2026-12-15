import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:url_launcher/link.dart';
import 'package:restaurant_customer/core/navigation/customer_web_router.dart';
import 'package:flutter/material.dart';
import '../../core/cache/local_reference_cache.dart';
import '../../core/theme/app_theme.dart';
import '../../core/ui/app_loading.dart';
import '../../pages/restaurant_menu_page.dart';
import '../../services/restaurants_service.dart';
import '../../widgets/restaurant_card_components.dart';
import 'discovery_scope.dart';
import 'discovery_repository.dart';
import 'favorite_button.dart';
import 'search_controller.dart';

Future<void> openDiscoveryMenu(
    BuildContext context, Map<String, dynamic> restaurant,
    {String? categoryId, String? itemId}) async {
  if (CustomerWebRouter.open(
      context,
      itemId != null
          ? CustomerRoute.product
          : categoryId != null
              ? CustomerRoute.category
              : CustomerRoute.menu,
      id: RestaurantsService.restaurantIdOf(restaurant),
      child: itemId ?? categoryId)) {
    return;
  }
  await Navigator.of(context).push(AppTheme.platformPageRoute(
      builder: (_) => RestaurantMenuPage(
          managerId: RestaurantsService.managerIdOf(restaurant),
          restaurantId: RestaurantsService.restaurantIdOf(restaurant),
          restaurantName: RestaurantsService.restaurantNameOf(restaurant),
          initialCategoryId: categoryId,
          initialItemId: itemId)));
}

class CatalogSearchPage extends StatefulWidget {
  const CatalogSearchPage({super.key});
  @override
  State<CatalogSearchPage> createState() => _CatalogSearchPageState();
}

class _CatalogSearchPageState extends State<CatalogSearchPage> {
  CatalogSearchController? _search;
  final _text = TextEditingController();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = DiscoveryScope.maybeOf(context)!;
    final repository = DiscoveryRepository(session.client);
    _search ??= CatalogSearchController(
        (query, page) => repository.search(query, page, session.feed,
            offline: session.network.offline),
        local: (query) => session.feed
            .where((r) =>
                normalizeSearch(RestaurantsService.restaurantNameOf(r))
                    .contains(normalizeSearch(query)))
            .map((r) => {
                  ...r,
                  'kind': 'restaurant',
                  'id': RestaurantsService.restaurantIdOf(r)
                })
            .toList());
  }

  @override
  void dispose() {
    _search?.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _search!, session = DiscoveryScope.maybeOf(context)!;
    return Scaffold(
        appBar: AppBar(title: const Text('البحث')),
        body: Column(children: [
          Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                  key: const Key('catalog-search-field'),
                  controller: _text,
                  autofocus: true,
                  onChanged: controller.search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                      hintText: 'مطعم، صنف أو تصنيف',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: IconButton(
                          tooltip: 'مسح البحث',
                          onPressed: () {
                            _text.clear();
                            controller.search('');
                          },
                          icon: const Icon(Icons.close_rounded))))),
          Expanded(
              child: AnimatedBuilder(
                  animation: controller,
                  builder: (context, _) {
                    if (controller.query.isEmpty) {
                      return const DiscoveryEmpty(
                          icon: Icons.search_rounded,
                          text: 'ابحث في المطاعم المتاحة للتوصيل إلى موقعك');
                    }
                    if (controller.loading && controller.rows.isEmpty) {
                      return const AppPageSkeleton(
                          layout: AppSkeletonLayout.orders);
                    }
                    return Column(children: [
                      if (controller.error != null)
                        AppLoadError(
                            message:
                                'تعذر إكمال البحث. النتائج المحفوظة متاحة إن وجدت.',
                            onRetry: controller.retry),
                      if (session.feed.isEmpty)
                        const Padding(
                            padding: EdgeInsets.all(16),
                            child: Text(
                                'حدد موقعك من الرئيسية لعرض المطاعم المتاحة.')),
                      Expanded(
                          child: controller.rows.isEmpty
                              ? const DiscoveryEmpty(
                                  icon: Icons.search_off_rounded,
                                  text: 'لا توجد نتائج')
                              : ListView.builder(
                                  itemCount: controller.rows.length +
                                      (controller.hasMore ? 1 : 0),
                                  itemBuilder: (context, index) {
                                    if (index == controller.rows.length) {
                                      return TextButton(
                                          onPressed: controller.loading
                                              ? null
                                              : controller.more,
                                          child: Text(controller.loading
                                              ? 'جارٍ التحميل…'
                                              : 'عرض المزيد'));
                                    }
                                    final row = controller.rows[index],
                                        kind = '${row['kind']}';
                                    final id = kind == 'restaurant'
                                        ? '${row['id']}'
                                        : '${row['restaurant_id']}';
                                    final restaurants = session.feed.where(
                                        (r) =>
                                            RestaurantsService.restaurantIdOf(
                                                r) ==
                                            id);
                                    final restaurant = restaurants.isEmpty
                                        ? null
                                        : restaurants.first;
                                    Widget title = Text(kind == 'restaurant'
                                        ? RestaurantsService.restaurantNameOf(
                                            row)
                                        : '${row['name']}');
                                    if (kIsWeb && restaurant != null) {
                                      final location = customerLocation(
                                        switch (kind) {
                                          'item' => CustomerRoute.product,
                                          'category' => CustomerRoute.category,
                                          _ => CustomerRoute.menu,
                                        },
                                        id: id,
                                        child: kind == 'restaurant'
                                            ? null
                                            : row['id']?.toString(),
                                      );
                                      final uri = Uri(path: location.path);
                                      final label = title;
                                      if (CustomerRouteParser.match(uri) ==
                                          location) {
                                        title = Link(
                                            uri: uri,
                                            builder: (context, follow) =>
                                                InkWell(
                                                    onTap: () =>
                                                        CustomerWebRouter.open(
                                                            context,
                                                            location.route,
                                                            id: location.id,
                                                            child:
                                                                location.child),
                                                    child: label));
                                      }
                                    }
                                    return ListTile(
                                        leading: Icon(kind == 'restaurant'
                                            ? Icons.storefront_rounded
                                            : kind == 'category'
                                                ? Icons.category_outlined
                                                : Icons
                                                    .restaurant_menu_rounded),
                                        title: title,
                                        subtitle: Text([
                                          if (kind == 'item')
                                            '${row['price']} ج.م',
                                          if (restaurant != null &&
                                              kind != 'restaurant')
                                            RestaurantsService.restaurantNameOf(
                                                restaurant)
                                        ].join(' • ')),
                                        trailing: kind == 'category'
                                            ? null
                                            : FavoriteButton(
                                                kind: kind,
                                                targetId: '${row['id']}'),
                                        onTap: restaurant == null
                                            ? null
                                            : () => openDiscoveryMenu(
                                                context, restaurant,
                                                categoryId: kind == 'category'
                                                    ? '${row['id']}'
                                                    : row['category_id']
                                                        ?.toString(),
                                                itemId: kind == 'item'
                                                    ? '${row['id']}'
                                                    : null));
                                  })),
                    ]);
                  })),
        ]));
  }
}

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key});
  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  final Map<String, Map<String, dynamic>> _items = {};
  final _cache = LocalReferenceCache('customer_favorite_items_v1');
  int _limit = 25, _request = 0;
  String? _owner;
  String _loadedKey = '';
  bool _loading = false;
  Object? _error;
  Future<void> _loadItems(List<String> ids, {bool force = false}) async {
    final session = DiscoveryScope.maybeOf(context)!,
        user = session.favorites.userId;
    final key = '$user:${ids.join(',')}';
    if (user == null || (!force && _loadedKey == key)) return;
    _loadedKey = key;
    final request = ++_request;
    _loading = true;
    try {
      final rows = ids.isEmpty
          ? <Map<String, dynamic>>[]
          : await _cache.read(
              scope: user,
              key: ids.join(','),
              ttl: const Duration(minutes: 2),
              forceRefresh: force,
              allowStaleOnError: true,
              isCurrent: () => session.favorites.userId == user,
              load: () => session.client
                  .from('items')
                  .select(DiscoveryRepository.itemColumns)
                  .inFilter('id', ids));
      if (!mounted || request != _request || session.favorites.userId != user) {
        return;
      }
      setState(() {
        _items
          ..clear()
          ..addEntries(rows.map((r) => MapEntry('${r['id']}', r)));
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  @override
  void dispose() {
    _request++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = DiscoveryScope.maybeOf(context)!,
        controller = session.favorites;
    return DefaultTabController(
        length: 2,
        child: Scaffold(
            appBar: AppBar(
                title: const Text('المفضلة'),
                bottom: const TabBar(
                    tabs: [Tab(text: 'المطاعم'), Tab(text: 'الأصناف')])),
            body: AnimatedBuilder(
                animation: controller,
                builder: (context, _) {
                  if (_owner != controller.userId) {
                    _owner = controller.userId;
                    _items.clear();
                    _loadedKey = '';
                    _request++;
                    _limit = 25;
                  }
                  if (controller.userId == null) {
                    return const DiscoveryEmpty(
                        icon: Icons.person_outline,
                        text: 'سجّل الدخول لحفظ مفضلتك');
                  }
                  final ids = controller.saved
                      .where((k) => k.startsWith('item:'))
                      .map((k) => k.substring(5))
                      .take(_limit)
                      .toList();
                  final scheduledOwner = controller.userId;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && session.favorites.userId == scheduledOwner) {
                      _loadItems(ids);
                    }
                  });
                  if (controller.loading && controller.saved.isEmpty) {
                    return const AppPageSkeleton(
                        layout: AppSkeletonLayout.orders);
                  }
                  return Column(children: [
                    if (controller.error != null || _error != null)
                      AppLoadError(
                          message: 'تعذر تحديث المفضلة. أعد المحاولة.',
                          onRetry: () {
                            controller.load();
                            _loadItems(ids, force: true);
                          }),
                    Expanded(
                        child: TabBarView(children: [
                      for (final kind in ['restaurant', 'item'])
                        Builder(builder: (context) {
                          final keys = controller.saved
                              .where((k) => k.startsWith('$kind:'))
                              .toList();
                          if (keys.isEmpty) {
                            return const DiscoveryEmpty(
                                icon: Icons.favorite_border_rounded,
                                text: 'احفظ ما تحب ليظهر هنا');
                          }
                          return ListView.builder(
                              itemCount: keys.take(_limit).length +
                                  (keys.length > _limit ? 1 : 0),
                              itemBuilder: (context, index) {
                                if (index == _limit) {
                                  return TextButton(
                                      onPressed: () =>
                                          setState(() => _limit += 25),
                                      child: const Text('عرض المزيد'));
                                }
                                final id =
                                    keys[index].substring(kind.length + 1);
                                final item = _items[id];
                                final restaurantId = kind == 'restaurant'
                                    ? id
                                    : item?['restaurant_id']?.toString();
                                final matches = session.feed.where((r) =>
                                    RestaurantsService.restaurantIdOf(r) ==
                                    restaurantId);
                                final restaurant =
                                    matches.isEmpty ? null : matches.first;
                                final title = kind == 'restaurant'
                                    ? (restaurant == null
                                        ? 'مطعم غير متاح حاليًا'
                                        : RestaurantsService.restaurantNameOf(
                                            restaurant))
                                    : item?['name']?.toString() ??
                                        (_loading
                                            ? 'جارٍ تحميل الصنف…'
                                            : 'صنف غير متاح حاليًا');
                                return ListTile(
                                    leading: SizedBox(
                                        width: 48,
                                        height: 48,
                                        child: AppCachedImage(
                                            imageUrl: kind == 'restaurant'
                                                ? (restaurant == null
                                                    ? null
                                                    : RestaurantsService
                                                        .restaurantImageOf(
                                                            restaurant))
                                                : item?['image_url']
                                                    ?.toString())),
                                    title: Text(title),
                                    subtitle: Text(restaurant == null
                                        ? 'غير متاح للتوصيل إلى موقعك الآن'
                                        : kind == 'item'
                                            ? '${item?['price']} ج.م • ${RestaurantsService.restaurantNameOf(restaurant)}'
                                            : 'افتح القائمة'),
                                    trailing: FavoriteButton(
                                        kind: kind, targetId: id),
                                    onTap: restaurant == null ||
                                            (kind == 'item' && item == null)
                                        ? null
                                        : () => openDiscoveryMenu(
                                            context, restaurant,
                                            categoryId: item?['category_id']
                                                ?.toString(),
                                            itemId:
                                                kind == 'item' ? id : null));
                              });
                        })
                    ])),
                  ]);
                })));
  }
}

class DiscoveryEmpty extends StatelessWidget {
  const DiscoveryEmpty({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 56, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
          ])));
}
