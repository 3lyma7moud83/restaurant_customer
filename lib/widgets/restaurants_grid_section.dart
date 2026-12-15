import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../core/localization/app_localizations.dart';
import '../core/theme/app_theme.dart';
import '../core/ui/app_motion.dart';
import '../core/ui/app_components.dart';
import '../core/ui/app_loading.dart';
import '../services/restaurant_feed_utils.dart';
import '../services/restaurants_service.dart';
import 'restaurant_card_components.dart';
import '../features/discovery/favorite_button.dart';

typedef RestaurantContextAction = void Function(
  BuildContext context,
  Map<String, dynamic> restaurant,
);

class RestaurantsGridSection extends StatefulWidget {
  const RestaurantsGridSection({
    super.key,
    required this.loading,
    required this.hasError,
    required this.restaurants,
    required this.searchQueryListenable,
    required this.onRefresh,
    required this.emptyStateBuilder,
    required this.errorStateBuilder,
    required this.onRestaurantTap,
    this.customerLat,
    this.customerLng,
    this.onRestaurantInfoTap,
    this.loadingSkeletonKey = 'restaurants-loading',
    this.errorKey = 'restaurants-error',
    this.emptyKey = 'restaurants-empty',
    this.gridKey = 'restaurants-grid',
  });

  final bool loading;
  final bool hasError;
  final List<Map<String, dynamic>> restaurants;
  final ValueListenable<String> searchQueryListenable;
  final Future<void> Function() onRefresh;
  final WidgetBuilder emptyStateBuilder;
  final WidgetBuilder errorStateBuilder;
  final RestaurantContextAction onRestaurantTap;
  final double? customerLat;
  final double? customerLng;
  final RestaurantContextAction? onRestaurantInfoTap;
  final String loadingSkeletonKey;
  final String errorKey;
  final String emptyKey;
  final String gridKey;

  @override
  State<RestaurantsGridSection> createState() => _RestaurantsGridSectionState();

  Widget _build(BuildContext context, Set<String> enteredIds) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = RestaurantFeedUtils.calcGridCount(
          constraints.maxWidth,
        );
        final gridMetrics = _RestaurantGridMetrics.fromConstraints(
          constraints: constraints,
          crossAxisCount: crossAxisCount,
        );
        final childAspectRatio = RestaurantFeedUtils.cardAspectRatioFor(
          crossAxisCount: crossAxisCount,
          maxWidth: constraints.maxWidth,
        );
        final Widget content;
        if (loading && restaurants.isEmpty) {
          content = AppShimmer(
              child: RestaurantGridSkeleton(
            key: ValueKey(loadingSkeletonKey),
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: gridMetrics.mainAxisSpacing,
            crossAxisSpacing: gridMetrics.crossAxisSpacing,
            childAspectRatio: childAspectRatio,
            padding: EdgeInsets.only(bottom: gridMetrics.bottomPadding),
          ));
        } else if (hasError && restaurants.isEmpty) {
          content = KeyedSubtree(
            key: ValueKey(errorKey),
            child: errorStateBuilder(context),
          );
        } else {
          content = Column(children: [
            if (hasError)
              AppLoadError(
                  message: AppLoadError.messageFor(context),
                  onRetry: onRefresh),
            Expanded(
                key: const ValueKey('feed-content'),
                child: _SearchFilteredRestaurants(
                  enteredIds: enteredIds,
                  key: ValueKey(gridKey),
                  constraints: constraints,
                  crossAxisCount: crossAxisCount,
                  restaurants: restaurants,
                  searchQueryListenable: searchQueryListenable,
                  onRefresh: onRefresh,
                  gridMetrics: gridMetrics,
                  childAspectRatio: childAspectRatio,
                  customerLat: customerLat,
                  customerLng: customerLng,
                  emptyKey: emptyKey,
                  emptyStateBuilder: emptyStateBuilder,
                  onTap: onRestaurantTap,
                  onInfoTap: onRestaurantInfoTap,
                )),
          ]);
        }

        return AnimatedSwitcher(
          layoutBuilder: AppShimmer.switcherLayout,
          duration: AppMotion.duration(context, AppMotion.contentDuration),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeOutCubic,
          child: content,
        );
      },
    );
  }
}

/// Uses the exact same responsive card metrics as the real restaurant feed.
class RestaurantFeedLoading extends StatelessWidget {
  const RestaurantFeedLoading({super.key});
  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final count = RestaurantFeedUtils.calcGridCount(constraints.maxWidth);
        final metrics = _RestaurantGridMetrics.fromConstraints(
            constraints: constraints, crossAxisCount: count);
        return AppShimmer(
            child: RestaurantGridSkeleton(
          crossAxisCount: count,
          childAspectRatio: RestaurantFeedUtils.cardAspectRatioFor(
              crossAxisCount: count, maxWidth: constraints.maxWidth),
          mainAxisSpacing: metrics.mainAxisSpacing,
          crossAxisSpacing: metrics.crossAxisSpacing,
          padding: EdgeInsets.only(bottom: metrics.bottomPadding),
        ));
      });
}

class _RestaurantsGridSectionState extends State<RestaurantsGridSection> {
  final _enteredIds = <String>{};

  @override
  Widget build(BuildContext context) => widget._build(context, _enteredIds);
}

class _SearchFilteredRestaurants extends StatelessWidget {
  const _SearchFilteredRestaurants({
    super.key,
    required this.constraints,
    required this.crossAxisCount,
    required this.restaurants,
    required this.searchQueryListenable,
    required this.onRefresh,
    required this.gridMetrics,
    required this.childAspectRatio,
    required this.customerLat,
    required this.customerLng,
    required this.emptyKey,
    required this.emptyStateBuilder,
    required this.onTap,
    required this.onInfoTap,
    required this.enteredIds,
  });

  final BoxConstraints constraints;
  final int crossAxisCount;
  final List<Map<String, dynamic>> restaurants;
  final ValueListenable<String> searchQueryListenable;
  final Future<void> Function() onRefresh;
  final _RestaurantGridMetrics gridMetrics;
  final double childAspectRatio;
  final double? customerLat;
  final double? customerLng;
  final String emptyKey;
  final WidgetBuilder emptyStateBuilder;
  final RestaurantContextAction onTap;
  final RestaurantContextAction? onInfoTap;
  final Set<String> enteredIds;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: searchQueryListenable,
      builder: (context, searchQuery, _) {
        final filtered = RestaurantFeedUtils.filterBySearch(
          restaurants,
          searchQuery,
        );
        if (filtered.isEmpty) {
          return KeyedSubtree(
            key: ValueKey(emptyKey),
            child: emptyStateBuilder(context),
          );
        }

        return RefreshIndicator(
          onRefresh: onRefresh,
          child: _RestaurantGrid(
            enteredIds: enteredIds,
            constraints: constraints,
            crossAxisCount: crossAxisCount,
            gridMetrics: gridMetrics,
            childAspectRatio: childAspectRatio,
            customerLat: customerLat,
            customerLng: customerLng,
            restaurants: filtered,
            onTap: onTap,
            onInfoTap: onInfoTap,
          ),
        );
      },
    );
  }
}

class _RestaurantGrid extends StatelessWidget {
  const _RestaurantGrid({
    required this.constraints,
    required this.crossAxisCount,
    required this.gridMetrics,
    required this.childAspectRatio,
    required this.customerLat,
    required this.customerLng,
    required this.restaurants,
    required this.onTap,
    required this.onInfoTap,
    required this.enteredIds,
  });

  final BoxConstraints constraints;
  final int crossAxisCount;
  final _RestaurantGridMetrics gridMetrics;
  final double childAspectRatio;
  final double? customerLat;
  final double? customerLng;
  final List<Map<String, dynamic>> restaurants;
  final RestaurantContextAction onTap;
  final RestaurantContextAction? onInfoTap;
  final Set<String> enteredIds;

  @override
  Widget build(BuildContext context) {
    final physics = AppTheme.bouncingScrollPhysics;
    final cacheExtent = constraints.maxHeight.clamp(520.0, 1200.0).toDouble();

    if (crossAxisCount == 1) {
      return ListView.separated(
        physics: physics,
        padding: EdgeInsets.only(bottom: gridMetrics.bottomPadding),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: ScrollCacheExtent.pixels(cacheExtent),
        itemCount: restaurants.length,
        separatorBuilder: (_, __) =>
            SizedBox(height: gridMetrics.mainAxisSpacing),
        itemBuilder: (context, index) => _buildAnimatedCard(context, index),
      );
    }

    return GridView.builder(
      physics: physics,
      padding: EdgeInsets.only(bottom: gridMetrics.bottomPadding),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      scrollCacheExtent: ScrollCacheExtent.pixels(cacheExtent),
      itemCount: restaurants.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        childAspectRatio: childAspectRatio,
        crossAxisSpacing: gridMetrics.crossAxisSpacing,
        mainAxisSpacing: gridMetrics.mainAxisSpacing,
      ),
      itemBuilder: (context, index) {
        return _buildAnimatedCard(context, index);
      },
    );
  }

  Widget _buildAnimatedCard(BuildContext context, int index) {
    final restaurant = restaurants[index];
    final restaurantId = RestaurantsService.restaurantIdOf(restaurant);
    final presentation = _RestaurantCardPresentation.fromRestaurant(
      context: context,
      restaurant: restaurant,
      customerLat: customerLat,
      customerLng: customerLng,
    );

    final card = RepaintBoundary(
      key: ValueKey(
        restaurantId.isEmpty ? 'restaurant-index-$index' : restaurantId,
      ),
      child: RestaurantListCard(
        favoriteAction:
            FavoriteButton(kind: 'restaurant', targetId: restaurantId),
        name: RestaurantsService.cardNameOf(restaurant),
        imageUrl: RestaurantsService.cardImageOf(restaurant),
        deliveryMinutes: presentation.deliveryMinutes,
        categoryLabel: presentation.categoryLabel,
        distanceLabel: presentation.distanceLabel,
        statusLabel: presentation.statusLabel,
        statusPositive: presentation.statusPositive,
        onInfoTap:
            onInfoTap == null ? null : () => onInfoTap!(context, restaurant),
        onTap: () => onTap(context, restaurant),
      ),
    );

    return AppEntryTransition(
      key: ValueKey(
          'restaurant-entry-${restaurantId.isEmpty ? index : restaurantId}'),
      animate:
          enteredIds.add(restaurantId.isEmpty ? 'index-$index' : restaurantId),
      index: index,
      child: card,
    );
  }
}

class _RestaurantGridMetrics {
  const _RestaurantGridMetrics({
    required this.crossAxisSpacing,
    required this.mainAxisSpacing,
    required this.bottomPadding,
  });

  factory _RestaurantGridMetrics.fromConstraints({
    required BoxConstraints constraints,
    required int crossAxisCount,
  }) {
    final width = constraints.maxWidth;
    final compact = width < 420;
    final spacing = switch (crossAxisCount) {
      1 => compact ? 10.0 : 12.0,
      2 => 14.0,
      3 => 15.0,
      _ => 16.0,
    };
    return _RestaurantGridMetrics(
      crossAxisSpacing: spacing,
      mainAxisSpacing: spacing,
      bottomPadding: (spacing + 10).clamp(16.0, 30.0).toDouble(),
    );
  }

  final double crossAxisSpacing;
  final double mainAxisSpacing;
  final double bottomPadding;
}

class _RestaurantCardPresentation {
  const _RestaurantCardPresentation({
    required this.deliveryMinutes,
    required this.categoryLabel,
    required this.distanceLabel,
    required this.statusLabel,
    required this.statusPositive,
  });

  factory _RestaurantCardPresentation.fromRestaurant({
    required BuildContext context,
    required Map<String, dynamic> restaurant,
    required double? customerLat,
    required double? customerLng,
  }) {
    final distanceKm = RestaurantsService.distanceKmToCustomer(
      restaurant: restaurant,
      customerLat: customerLat,
      customerLng: customerLng,
    );
    final deliveryMinutes = RestaurantsService.cardDeliveryMinutesOf(
      restaurant,
      customerLat: customerLat,
      customerLng: customerLng,
      distanceKm: distanceKm,
    );
    final categoryLabel = _categoryLabelOf(
      restaurant: restaurant,
    );
    final distanceLabel = _distanceLabelOf(
      context: context,
      distanceKm: distanceKm,
    );
    final status = _openStatusOf(context, restaurant);

    return _RestaurantCardPresentation(
      deliveryMinutes: deliveryMinutes,
      categoryLabel: categoryLabel,
      distanceLabel: distanceLabel,
      statusLabel: status.label,
      statusPositive: status.isOpen,
    );
  }

  final int? deliveryMinutes;
  final String? categoryLabel;
  final String? distanceLabel;
  final String statusLabel;
  final bool statusPositive;

  static String? _categoryLabelOf({
    required Map<String, dynamic> restaurant,
  }) {
    final label = RestaurantsService.cardTypeOf(restaurant);
    return label?.trim().isNotEmpty == true ? label!.trim() : null;
  }

  static String? _distanceLabelOf({
    required BuildContext context,
    required double? distanceKm,
  }) {
    final km = distanceKm;
    if (km == null || !km.isFinite || km < 0) {
      return null;
    }

    final precision = km >= 10 ? 0 : 1;
    final value = km.toStringAsFixed(precision);
    final unit = context.tr('common.km_unit');
    return '$value $unit';
  }

  static _OpenStatus _openStatusOf(
    BuildContext context,
    Map<String, dynamic> restaurant,
  ) {
    final isOpen = RestaurantsService.isWithinOperatingHours(restaurant);
    return _OpenStatus(
      isOpen: isOpen,
      label: context.tr(isOpen ? 'common.open_now' : 'common.closed_now'),
    );
  }
}

class _OpenStatus {
  const _OpenStatus({
    required this.isOpen,
    required this.label,
  });

  final bool isOpen;
  final String label;
}
