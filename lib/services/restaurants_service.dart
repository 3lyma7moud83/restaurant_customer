import 'dart:math' as math;
import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/services/error_logger.dart';
import '../core/cache/local_reference_cache.dart';
import '../core/time/restaurant_clock.dart';
import 'session_manager.dart';

class RestaurantsService {
  RestaurantsService._();

  static final SupabaseClient _client = Supabase.instance.client;
  static final Map<String, _RestaurantCacheEntry> _restaurantCache = {};
  static const Duration _listCacheTtl = Duration(minutes: 2);
  static const Duration _restaurantCacheTtl = Duration(minutes: 10);
  static final _listCache = LocalReferenceCache('customer_restaurants');
  static final _nearbyDisplayCache =
      LocalReferenceCache('customer_nearby_display_v1');
  static final Map<String, _RestaurantListCacheEntry> _nearbyCache = {};
  static int _nearbyGeneration = 0;

  static const int _orderScope = 2;
  static const int _detailsScope = 3;
  static const double _cityMotorcycleSpeedKmPerHour = 35;

  static void invalidateListCaches() {
    unawaited(_listCache.invalidate(
        _client.auth.currentUser?.id ?? 'anonymous', 'all'));
    _nearbyGeneration++;
    _nearbyCache.clear();
    unawaited(_nearbyDisplayCache.invalidateAll());
  }

  static void invalidateRestaurantCacheById(String identifier) {
    final id = identifier.trim();
    if (id.isEmpty) {
      return;
    }
    _restaurantCache.remove(_scopedKey(id));
  }

  static const String _listSelect = '''
      
      user_id,
      restaurant_id,
      name,
      is_paused,
      image_url,
      restaurant_type,
      phone,
      address,
      full_address,
      location_address,
      street_address,
      service_radius_meters,
      open_time,
      close_time,
      lat,
      lng
    ''';

  static const String _orderInfoSelect = '''
      
      user_id,
      restaurant_id,
      name,
      is_paused,
      image_url,
      restaurant_type,
      phone,
      address,
      full_address,
      location_address,
      street_address,
      service_radius_meters,
      street,
      district,
      city,
      area,
      governorate
    ''';
  static const String _detailsSelect = '''
      user_id,
      restaurant_id,
      name,
      is_paused,
      image_url,
      restaurant_type,
      phone,
      address,
      full_address,
      location_address,
      street_address,
      service_radius_meters,
      open_time,
      close_time,
      lat,
      lng
    ''';
  static const String _locationSelect = '''
      restaurant_id,
      lat,
      lng,
      updated_at
    ''';

  /* ===================== ALL ===================== */

  static Future<List<Map<String, dynamic>>> getAllActive({
    bool forceRefresh = false,
  }) async {
    final user = _client.auth.currentUser?.id ?? 'anonymous';
    return _listCache.read(
        scope: user,
        key: 'all',
        ttl: _listCacheTtl,
        forceRefresh: forceRefresh,
        isCurrent: () => (_client.auth.currentUser?.id ?? 'anonymous') == user,
        load: _loadAllActive);
  }

  static Future<List<Map<String, dynamic>>> _loadAllActive() async {
    try {
      final res =
          await SessionManager.instance.runWithValidSession<List<dynamic>>(
        () => _client.from('managers').select(_listSelect),
      );

      if (res == null) throw StateError('Restaurant read unavailable');

      final managerRows = res
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList(growable: false);
      final locationByRestaurantId = await _loadLatestLocationsByRestaurantIds(
        managerRows
            .map(
              (row) =>
                  _stringValue(row['restaurant_id']) ??
                  _stringValue(row['user_id']) ??
                  '',
            )
            .where((id) => id.isNotEmpty),
      );
      final restaurants = managerRows
          .map(
            (row) {
              final restaurantId = _stringValue(row['restaurant_id']) ??
                  _stringValue(row['user_id']) ??
                  '';
              return _normalizeManagerRestaurant(
                row,
                location: locationByRestaurantId[restaurantId],
              );
            },
          )
          .where(isVisibilityAllowed)
          .toList(growable: false);
      return restaurants;
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'restaurants_service.getAllActive',
        error: error,
        stack: stack,
      );
      throw Exception(ErrorLogger.userMessage);
    }
  }

  /* ===================== NEARBY ===================== */

  static Future<List<Map<String, dynamic>>> getNearby({
    required double latitude,
    required double longitude,
    bool forceRefresh = false,
  }) async {
    try {
      final user = _client.auth.currentUser?.id ?? 'anonymous';
      final generation = _nearbyGeneration;
      final cacheKey = '$user:'
          '${_nearbyCacheKey(
        latitude: latitude,
        longitude: longitude,
      )}';
      final cachedNearby = forceRefresh ? null : _nearbyCache[cacheKey];
      if (cachedNearby != null && !cachedNearby.isExpired) {
        final visibleNearby = cachedNearby.value
            .where(isVisibilityAllowed)
            .toList(growable: false);
        if (visibleNearby.length != cachedNearby.value.length) {
          _nearbyCache[cacheKey] = _RestaurantListCacheEntry(
            value: visibleNearby,
            cachedAt: DateTime.now(),
          );
        }
        return visibleNearby;
      }

      Future<List<Map<String, dynamic>>> loadRpc() async {
        final rows = await SessionManager.instance
            .runWithValidSession<List<dynamic>>(
              () => _client.rpc(
                'get_nearby_restaurants',
                params: {
                  'user_lat': latitude,
                  'user_lng': longitude,
                },
              ),
            )
            .timeout(const Duration(seconds: 12));
        if (rows == null) {
          throw StateError('Nearby restaurants unavailable');
        }
        return rows
            .whereType<Map>()
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
      }

      // Explicit refresh is authoritative and starts immediately. Persistence
      // must never delay that RPC or make a cache failure block validation.
      if (forceRefresh) {
        _nearbyDisplayCache.invalidate(user, cacheKey);
      }
      final rpcRows = forceRefresh
          ? await loadRpc()
          : await _nearbyDisplayCache.read(
              scope: user,
              key: cacheKey,
              ttl: _listCacheTtl,
              allowStaleOnError: true,
              isCurrent: () =>
                  generation == _nearbyGeneration &&
                  (_client.auth.currentUser?.id ?? 'anonymous') == user,
              load: loadRpc);

      if (generation != _nearbyGeneration ||
          (_client.auth.currentUser?.id ?? 'anonymous') != user) {
        throw StateError('Nearby restaurants read superseded');
      }

      // The RPC is the authorization and visibility authority for the nearby
      // feed. Do not re-query managers here: that could apply a different RLS
      // context and make a valid RPC result disappear.
      final nearbyRestaurants = rpcRows
          .whereType<Map>()
          .map((row) =>
              _normalizeManagerRestaurant(Map<String, dynamic>.from(row)))
          .where((restaurant) => restaurantIdOf(restaurant).isNotEmpty)
          .toList(growable: false);
      for (final restaurant in nearbyRestaurants) {
        _cacheRestaurant(restaurant, _orderScope);
      }
      _nearbyCache[cacheKey] = _RestaurantListCacheEntry(
        value: nearbyRestaurants,
        cachedAt: DateTime.now(),
      );
      if (_nearbyCache.length > 40) {
        _nearbyCache.remove(_nearbyCache.keys.first);
      }
      return nearbyRestaurants;
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'restaurants_service.getNearby',
        error: error,
        stack: stack,
      );
      throw Exception(ErrorLogger.userMessage);
    }
  }

  /* ===================== CURRENT ===================== */

  static Future<Map<String, dynamic>?> getCurrentManagerRestaurant() async {
    final session = await SessionManager.instance.ensureValidSession();
    final user = session?.user;

    if (user == null) return null;

    final data = await SessionManager.instance
        .runWithValidSession<Map<String, dynamic>?>(() async {
      final row = await _client
          .from('managers')
          .select(_detailsSelect)
          .eq('user_id', user.id)
          .maybeSingle();

      if (row == null) return null;

      final managerRow = Map<String, dynamic>.from(row);
      final restaurantId = _stringValue(managerRow['restaurant_id']) ??
          _stringValue(managerRow['user_id']) ??
          '';
      final locationByRestaurantId = await _loadLatestLocationsByRestaurantIds(
        [restaurantId],
      );
      final restaurant = _normalizeManagerRestaurant(
        managerRow,
        location: locationByRestaurantId[restaurantId],
      );
      _cacheRestaurant(restaurant, _detailsScope);
      return restaurant;
    }, requireSession: true);

    return data;
  }

  /* ===================== HELPERS ===================== */

  static String managerIdOf(Map<String, dynamic> restaurant) {
    return _stringValue(restaurant['manager_id']) ??
        _stringValue(restaurant['user_id']) ??
        _stringValue(restaurant['id']) ??
        '';
  }

  static String restaurantIdOf(Map<String, dynamic> restaurant) {
    return _stringValue(restaurant['restaurant_id']) ??
        _stringValue(restaurant['id']) ??
        _stringValue(restaurant['manager_id']) ??
        '';
  }

  static String restaurantNameOf(Map<String, dynamic> restaurant) {
    return _stringValue(restaurant['restaurant_name']) ??
        _stringValue(restaurant['name']) ??
        'مطعم';
  }

  static String? restaurantImageOf(Map<String, dynamic> restaurant) {
    return _stringValue(restaurant['image_url']) ??
        _stringValue(restaurant['restaurant_image_url']);
  }

  static String? restaurantPhoneOf(Map<String, dynamic> restaurant) {
    return _stringValue(restaurant['phone']) ??
        _stringValue(restaurant['restaurant_phone']);
  }

  static String cardNameOf(Map<String, dynamic> restaurant) {
    return restaurantNameOf(restaurant);
  }

  static String? cardImageOf(Map<String, dynamic> restaurant) {
    return restaurantImageOf(restaurant);
  }

  static String? cardTypeOf(Map<String, dynamic> restaurant) {
    final type = _stringValue(restaurant['restaurant_type']);
    if (type != null && type.isNotEmpty) {
      return type;
    }
    return null;
  }

  static double cardRatingOf(Map<String, dynamic> restaurant) {
    final rating = _toDouble(restaurant['rating']) ??
        _toDouble(restaurant['avg_rating']) ??
        _toDouble(restaurant['stars']) ??
        _toDouble(restaurant['review_score']);
    final normalized = rating == null ? 4.5 : rating.clamp(0, 5).toDouble();
    return normalized;
  }

  static int? cardDeliveryMinutesOf(
    Map<String, dynamic> restaurant, {
    double? customerLat,
    double? customerLng,
    double? distanceKm,
  }) {
    final resolvedDistanceKm = distanceKm ??
        distanceKmToCustomer(
          restaurant: restaurant,
          customerLat: customerLat,
          customerLng: customerLng,
        );
    final estimated = estimateDeliveryMinutesFromDistanceKm(resolvedDistanceKm);
    if (estimated != null) {
      return estimated;
    }

    final minutes = (_toDouble(restaurant['delivery_time_min']) ??
            _toDouble(restaurant['delivery_minutes']) ??
            _toDouble(restaurant['eta_minutes']) ??
            _toDouble(restaurant['eta_min']) ??
            _toDouble(restaurant['prep_time_minutes']))
        ?.round();
    if (minutes == null || minutes <= 0) {
      return null;
    }
    return minutes.clamp(1, 300);
  }

  static int? estimateDeliveryMinutesFromDistanceKm(double? distanceKm) {
    if (distanceKm == null || !distanceKm.isFinite || distanceKm < 0) {
      return null;
    }
    final minutes = ((distanceKm / _cityMotorcycleSpeedKmPerHour) * 60).round();
    return minutes.clamp(1, 300);
  }

  static double? distanceKmToCustomer({
    required Map<String, dynamic> restaurant,
    required double? customerLat,
    required double? customerLng,
  }) {
    if (customerLat == null || customerLng == null) {
      return null;
    }
    final lat = restaurantLatOf(restaurant);
    final lng = restaurantLngOf(restaurant);
    if (lat == null || lng == null) {
      return null;
    }

    final distanceKm = haversineDistanceMeters(
          fromLat: customerLat,
          fromLng: customerLng,
          toLat: lat,
          toLng: lng,
        ) /
        1000;
    if (!distanceKm.isFinite || distanceKm < 0) {
      return null;
    }
    return distanceKm;
  }

  static double cardDeliveryFeeOf(Map<String, dynamic> restaurant) {
    final fee = _toDouble(restaurant['delivery_fee']) ??
        _toDouble(restaurant['delivery_cost']) ??
        _toDouble(restaurant['fee']);
    if (fee == null || !fee.isFinite || fee < 0) {
      return 0;
    }
    return fee;
  }

  static String restaurantAddressOf(
    Map<String, dynamic> restaurant, {
    String fallback = 'العنوان غير متوفر',
  }) {
    return _stringValue(restaurant['address']) ??
        _stringValue(restaurant['full_address']) ??
        _stringValue(restaurant['location_address']) ??
        _stringValue(restaurant['street_address']) ??
        _stringValue(restaurant['delivery_address']) ??
        _composeAddressFromParts(restaurant) ??
        fallback;
  }

  static double? restaurantLatOf(Map<String, dynamic> restaurant) {
    return _toDouble(restaurant['lat']);
  }

  static double? restaurantLngOf(Map<String, dynamic> restaurant) {
    return _toDouble(restaurant['lng']);
  }

  static double? serviceRadiusMetersOf(Map<String, dynamic> restaurant) {
    return _toDouble(restaurant['service_radius_meters']) ??
        _toDouble(restaurant['service_radius']) ??
        _toDouble(restaurant['radius_meters']);
  }

  static Map<String, dynamic>? normalizeRealtimeManagerRow(
    Map<dynamic, dynamic> row,
  ) {
    final normalized =
        _normalizeManagerRestaurant(Map<String, dynamic>.from(row));
    if (!isVisibilityAllowed(normalized)) {
      return null;
    }
    final restaurantId = restaurantIdOf(normalized);
    if (restaurantId.isEmpty) {
      return null;
    }
    _cacheRestaurant(normalized, _orderScope);
    return normalized;
  }

  static bool isWithinDeliveryRange({
    required Map<String, dynamic> restaurant,
    required double? customerLat,
    required double? customerLng,
  }) {
    if (customerLat == null || customerLng == null) {
      return true;
    }
    final lat = restaurantLatOf(restaurant);
    final lng = restaurantLngOf(restaurant);
    final radius = serviceRadiusMetersOf(restaurant);

    if (lat == null || lng == null) {
      return false;
    }

    if (radius == null || radius <= 0) {
      return true;
    }

    final distance = haversineDistanceMeters(
      fromLat: customerLat,
      fromLng: customerLng,
      toLat: lat,
      toLng: lng,
    );
    return distance <= radius;
  }

  static bool isVisibilityAllowed(Map<String, dynamic> restaurant) {
    if (_toBool(restaurant['is_paused']) == true) {
      return false;
    }

    return isWithinOperatingHours(restaurant);
  }

  static bool isWithinOperatingHours(
    Map<String, dynamic> restaurant, {
    DateTime? now,
  }) {
    final openingTime = _clockMicrosecondsOf(
      restaurant['open_time'] ??
          restaurant['opening_time'] ??
          restaurant['opens_at'] ??
          restaurant['start_time'],
    );
    final closingTime = _clockMicrosecondsOf(
      restaurant['close_time'] ??
          restaurant['closing_time'] ??
          restaurant['closes_at'] ??
          restaurant['end_time'],
    );
    if (openingTime == null || closingTime == null) {
      return false;
    }

    final current = RestaurantClock.cairoAt(now ?? DateTime.now());
    final currentTime = _timeMicroseconds(current);
    return _isWithinOperatingWindow(
      currentTime: currentTime,
      openingTime: openingTime,
      closingTime: closingTime,
    );
  }

  static int _timeMicroseconds(DateTime value) =>
      ((value.hour * 60 + value.minute) * 60 + value.second) * 1000000 +
      value.millisecond * 1000 +
      value.microsecond;

  static int? _clockMicrosecondsOf(dynamic value) {
    final raw = _stringValue(value);
    if (raw == null) {
      return null;
    }

    final parsedDate = DateTime.tryParse(raw);
    if (parsedDate != null) {
      return _timeMicroseconds(RestaurantClock.cairoAt(parsedDate));
    }

    final normalized = raw.contains(':') ? raw : raw.replaceAll('.', ':');

    final amPmMatch = RegExp(
      r'^(\d{1,2}):(\d{2})(?::(\d{2})(?:\.(\d{1,6}))?)?\s*([aApP][mM])$',
    ).firstMatch(normalized);
    if (amPmMatch != null) {
      final hour = int.tryParse(amPmMatch.group(1) ?? '');
      final minute = int.tryParse(amPmMatch.group(2) ?? '');
      final second = int.parse(amPmMatch.group(3) ?? '0');
      final fraction = int.parse((amPmMatch.group(4) ?? '').padRight(6, '0'));
      final meridiem = (amPmMatch.group(5) ?? '').toLowerCase();
      if (hour == null ||
          minute == null ||
          hour < 1 ||
          hour > 12 ||
          minute < 0 ||
          minute > 59 ||
          second > 59) {
        return null;
      }
      final hour24 = (hour % 12) + (meridiem == 'pm' ? 12 : 0);
      return ((hour24 * 60 + minute) * 60 + second) * 1000000 + fraction;
    }

    final hhmmMatch = RegExp(
      r'^(\d{1,2}):(\d{2})(?::(\d{2})(?:\.(\d{1,6}))?)?(?:\s*(?:z|[+-]\d{2}(?::?\d{2})?))?$',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (hhmmMatch == null) {
      return null;
    }

    final hour = int.tryParse(hhmmMatch.group(1) ?? '');
    final minute = int.tryParse(hhmmMatch.group(2) ?? '');
    final second = int.parse(hhmmMatch.group(3) ?? '0');
    final fraction = int.parse((hhmmMatch.group(4) ?? '').padRight(6, '0'));
    if (hour == null ||
        minute == null ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second > 59) {
      return null;
    }

    return ((hour * 60 + minute) * 60 + second) * 1000000 + fraction;
  }

  static bool _isWithinOperatingWindow({
    required int currentTime,
    required int openingTime,
    required int closingTime,
  }) {
    if (openingTime == closingTime) {
      return false;
    }
    if (openingTime < closingTime) {
      return currentTime >= openingTime && currentTime <= closingTime;
    }
    return currentTime >= openingTime || currentTime <= closingTime;
  }

  static double haversineDistanceMeters({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
  }) {
    const earthRadius = 6371000.0;
    final dLat = _degToRad(toLat - fromLat);
    final dLng = _degToRad(toLng - fromLng);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_degToRad(fromLat)) *
            math.cos(_degToRad(toLat)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadius * c;
  }

  static String openingTimeOf(
    Map<String, dynamic> restaurant, {
    String fallback = 'غير محدد',
  }) {
    return _formatTimeValue(
          _stringValue(restaurant['open_time']) ??
              _stringValue(restaurant['opening_time']) ??
              _stringValue(restaurant['opens_at']) ??
              _stringValue(restaurant['start_time']),
        ) ??
        fallback;
  }

  static String closingTimeOf(
    Map<String, dynamic> restaurant, {
    String fallback = 'غير محدد',
  }) {
    return _formatTimeValue(
          _stringValue(restaurant['close_time']) ??
              _stringValue(restaurant['closing_time']) ??
              _stringValue(restaurant['closes_at']) ??
              _stringValue(restaurant['end_time']),
        ) ??
        fallback;
  }

  static Future<Map<String, dynamic>?> getManagerDetailsByRestaurantId(
    String restaurantId, {
    bool forceRefresh = false,
  }) async {
    final normalizedRestaurantId = restaurantId.trim();
    if (normalizedRestaurantId.isEmpty) {
      return null;
    }

    try {
      if (!forceRefresh) {
        final cached = _cachedRestaurant(normalizedRestaurantId, _detailsScope);
        if (cached != null) {
          return Map<String, dynamic>.from(cached);
        }
      }

      final loaded = await _loadManagersByColumn(
        column: 'restaurant_id',
        values: [normalizedRestaurantId],
        select: _detailsSelect,
        requiredScope: _detailsScope,
      );
      final details = loaded[normalizedRestaurantId];
      if (details == null) {
        return null;
      }

      final merged = _mergeRestaurantData(
        restaurantId: normalizedRestaurantId,
        primary: details,
      );
      _cacheRestaurant(merged, _detailsScope);
      return merged;
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'restaurants_service.getManagerDetailsByRestaurantId',
        error: error,
        stack: stack,
      );
      throw Exception(ErrorLogger.userMessage);
    }
  }

  /// Resolves a shared catalog link through the same public visibility
  /// contract used by the nearby feed. The guest role cannot read managers.
  static Future<Map<String, dynamic>?> getPublicRestaurantForLink(
    String restaurantId,
  ) async {
    final location = await _client
        .from('restaurant_locations')
        .select('lat,lng')
        .eq('restaurant_id', restaurantId)
        .maybeSingle();
    final latitude = location?['lat'];
    final longitude = location?['lng'];
    if (latitude is! num || longitude is! num) return null;

    final restaurants = await getNearby(
      latitude: latitude.toDouble(),
      longitude: longitude.toDouble(),
    );
    for (final restaurant in restaurants) {
      if (restaurantIdOf(restaurant) == restaurantId) return restaurant;
    }
    return null;
  }

  static Future<Map<String, dynamic>> getRestaurantDetails(
    String restaurantId, {
    Map<String, dynamic>? fallbackData,
    bool forceRefresh = false,
  }) async {
    try {
      final fallback = fallbackData == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(fallbackData);

      if (!forceRefresh) {
        final cached = _cachedRestaurant(restaurantId, _detailsScope);
        if (cached != null) {
          return _mergeRestaurantData(
            restaurantId: restaurantId,
            primary: cached,
            fallback: fallback,
          );
        }
      }

      final loadedRestaurants = await _loadRestaurantsByIdentifiers(
        [restaurantId],
        select: _detailsSelect,
        requiredScope: _detailsScope,
        forceRefresh: forceRefresh,
      );
      final restaurantRow = loadedRestaurants[restaurantId];

      final merged = _mergeRestaurantData(
        restaurantId: restaurantId,
        primary: restaurantRow,
        fallback: fallback,
      );
      _cacheRestaurant(merged, _detailsScope);
      return merged;
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'restaurants_service.getRestaurantDetails',
        error: error,
        stack: stack,
      );
      throw Exception(ErrorLogger.userMessage);
    }
  }

  static Future<Map<String, Map<String, dynamic>>> getOrderRestaurantsByIds(
    Iterable<String> restaurantIds,
  ) {
    return _loadRestaurantsByIdentifiers(
      restaurantIds,
      select: _orderInfoSelect,
      requiredScope: _orderScope,
    );
  }

  static Future<void> submitComplaint({
    required String restaurantId,
    required String customerId,
    required String message,
    String? title,
    String? customerName,
    String? customerPhone,
  }) async {
    try {
      await SessionManager.instance.runWithValidSession<void>(
        () async {
          await _client.from('restaurant_complaints').insert({
            'restaurant_id': restaurantId.trim(),
            'customer_id': customerId,
            'order_id': null,
            'title': (title ?? '').trim().isEmpty ? 'شكوى عامة' : title!.trim(),
            'message': message.trim(),
            'status': 'pending',
            'user_id': customerId,
            'created_at': DateTime.now().toUtc().toIso8601String(),
          });
        },
        requireSession: true,
      );
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'restaurants_service.submitComplaint',
        error: error,
        stack: stack,
      );
      throw Exception(ErrorLogger.userMessage);
    }
  }

  /* ===================== MAP ===================== */
  static Map<String, dynamic> _normalizeManagerRestaurant(
    Map<String, dynamic> row, {
    Map<String, dynamic>? location,
  }) {
    final managerId = _stringValue(row['user_id']) ??
        _stringValue(row['manager_id']) ??
        _stringValue(row['id']) ??
        '';
    final restaurantId = _stringValue(row['restaurant_id']) ?? managerId;

    final normalized = <String, dynamic>{
      ...row,

      // ids
      'id': restaurantId,
      'restaurant_id': restaurantId,
      'manager_id': managerId,
      'user_id': managerId,
      'is_paused': _toBool(row['is_paused']),

      // basic info
      'restaurant_name':
          _stringValue(row['restaurant_name']) ?? _stringValue(row['name']),
      'name': _stringValue(row['name']) ??
          _stringValue(row['restaurant_name']) ??
          'مطعم',
      'image_url': _stringValue(row['image_url']),
      'restaurant_type': cardTypeOf(row),
      'phone': restaurantPhoneOf(row),

      // address
      'address': _stringValue(row['address']),
      'full_address': _stringValue(row['full_address']),
      'location_address': _stringValue(row['location_address']),
      'street_address': _stringValue(row['street_address']),
      'street': _stringValue(row['street']),
      'district': _stringValue(row['district']),
      'city': _stringValue(row['city']),
      'area': _stringValue(row['area']),
      'governorate': _stringValue(row['governorate']),

      // location
      'lat': _toDouble(location?['lat']) ?? _toDouble(row['lat']),
      'lng': _toDouble(location?['lng']) ?? _toDouble(row['lng']),
      'location_updated_at': _stringValue(location?['updated_at']) ??
          _stringValue(row['updated_at']),
      'service_radius_meters': _toDouble(row['service_radius_meters']),

      // times
      'opening_time':
          _stringValue(row['opening_time']) ?? _stringValue(row['open_time']),
      'closing_time':
          _stringValue(row['closing_time']) ?? _stringValue(row['close_time']),
      'open_time': _stringValue(row['open_time']),
      'close_time': _stringValue(row['close_time']),

      // UI card metadata (optional from backend, with runtime defaults)
      'rating': cardRatingOf(row),
      'delivery_time_min': cardDeliveryMinutesOf(row),
      'delivery_fee': cardDeliveryFeeOf(row),
    };

    return normalized;
  }

  static Map<String, dynamic> _mergeRestaurantData({
    required String restaurantId,
    Map<String, dynamic>? primary,
    Map<String, dynamic>? fallback,
  }) {
    final merged = <String, dynamic>{
      ...?fallback,
      ...?primary,
    };

    merged['id'] = _stringValue(merged['id']) ??
        _stringValue(merged['restaurant_id']) ??
        restaurantId;
    merged['restaurant_id'] = _stringValue(merged['restaurant_id']) ??
        _stringValue(merged['id']) ??
        restaurantId;
    merged['restaurant_name'] =
        _stringValue(merged['restaurant_name']) ?? _stringValue(merged['name']);
    merged['name'] = restaurantNameOf(merged);
    merged['image_url'] = restaurantImageOf(merged);
    merged['restaurant_type'] = cardTypeOf(merged);
    merged['phone'] = restaurantPhoneOf(merged);
    merged['is_paused'] = _toBool(merged['is_paused']);
    merged['opening_time'] = _stringValue(merged['opening_time']) ??
        _stringValue(merged['open_time']);
    merged['closing_time'] = _stringValue(merged['closing_time']) ??
        _stringValue(merged['close_time']);

    return merged;
  }

  static Future<Map<String, Map<String, dynamic>>>
      _loadRestaurantsByIdentifiers(
    Iterable<String> identifiers, {
    required String select,
    required int requiredScope,
    bool forceRefresh = false,
  }) async {
    final requestedIds = identifiers
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);

    if (requestedIds.isEmpty) {
      return const <String, Map<String, dynamic>>{};
    }

    final result = <String, Map<String, dynamic>>{};
    final unresolved = <String>[];

    for (final id in requestedIds) {
      final cached = forceRefresh ? null : _cachedRestaurant(id, requiredScope);
      if (cached != null) {
        result[id] = cached;
      } else {
        unresolved.add(id);
      }
    }

    if (unresolved.isEmpty) {
      return result;
    }

    final normalizedByIdentifier = <String, Map<String, dynamic>>{};
    final loadedByRestaurantId = await _loadManagersByColumn(
      column: 'restaurant_id',
      values: unresolved,
      select: select,
      requiredScope: requiredScope,
    );
    normalizedByIdentifier.addAll(loadedByRestaurantId);

    final stillMissing = unresolved
        .where((id) => !normalizedByIdentifier.containsKey(id))
        .toList(growable: false);
    if (stillMissing.isNotEmpty) {
      final loadedByManagerId = await _loadManagersByColumn(
        column: 'user_id',
        values: stillMissing,
        select: select,
        requiredScope: requiredScope,
      );
      normalizedByIdentifier.addAll(loadedByManagerId);
    }

    for (final id in requestedIds) {
      final cached =
          normalizedByIdentifier[id] ?? _cachedRestaurant(id, requiredScope);
      if (cached != null) {
        result[id] = cached;
      }
    }

    return result;
  }

  static Future<Map<String, Map<String, dynamic>>> _loadManagersByColumn({
    required String column,
    required List<String> values,
    required String select,
    required int requiredScope,
  }) async {
    if (values.isEmpty) {
      return const <String, Map<String, dynamic>>{};
    }

    final rows =
        await SessionManager.instance.runWithValidSession<List<dynamic>>(
      () {
        final query = _client.from('managers').select(select);

        if (values.length == 1) {
          return query.eq(column, values.first);
        } else {
          return query.inFilter(column, values);
        }
      },
    );
    if (rows == null) {
      return const <String, Map<String, dynamic>>{};
    }

    final managerRows = rows
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList(growable: false);
    final locationByRestaurantId = await _loadLatestLocationsByRestaurantIds(
      managerRows
          .map(
            (row) =>
                _stringValue(row['restaurant_id']) ??
                _stringValue(row['user_id']) ??
                '',
          )
          .where((id) => id.isNotEmpty),
    );

    final byIdentifier = <String, Map<String, dynamic>>{};
    for (final row in managerRows) {
      final restaurantId = _stringValue(row['restaurant_id']) ??
          _stringValue(row['user_id']) ??
          '';
      final restaurant = _normalizeManagerRestaurant(
        row,
        location: locationByRestaurantId[restaurantId],
      );
      _cacheRestaurant(restaurant, requiredScope);

      final normalizedRestaurantId = restaurantIdOf(restaurant);
      final managerId = managerIdOf(restaurant);
      if (normalizedRestaurantId.isNotEmpty) {
        byIdentifier[normalizedRestaurantId] = restaurant;
      }
      if (managerId.isNotEmpty) {
        byIdentifier[managerId] = restaurant;
      }
    }
    return byIdentifier;
  }

  static Map<String, dynamic>? _cachedRestaurant(
      String identifier, int minScope) {
    final key = _scopedKey(identifier);
    final entry = _restaurantCache[key];
    if (entry == null) {
      return null;
    }

    if (entry.isExpired) {
      _restaurantCache.remove(key);
      return null;
    }

    if (entry.scope < minScope) {
      return null;
    }

    return Map<String, dynamic>.from(entry.value);
  }

  static String _scopedKey(String identifier) =>
      '${_client.auth.currentUser?.id ?? 'anonymous'}::$identifier';

  static void _cacheRestaurant(Map<String, dynamic> restaurant, int scope) {
    final restaurantId = restaurantIdOf(restaurant);
    final managerId = managerIdOf(restaurant);
    final now = DateTime.now();

    void cacheKey(String key) {
      if (key.isEmpty) {
        return;
      }

      final scopedKey = _scopedKey(key);
      final previousEntry = _restaurantCache[scopedKey];
      final previous = previousEntry == null || previousEntry.isExpired
          ? null
          : previousEntry.value;
      final merged = previous == null
          ? Map<String, dynamic>.from(restaurant)
          : <String, dynamic>{...previous, ...restaurant};
      final previousScope = previousEntry?.scope ?? 0;
      _restaurantCache[scopedKey] = _RestaurantCacheEntry(
        value: merged,
        scope: previousScope > scope ? previousScope : scope,
        cachedAt: now,
      );
    }

    cacheKey(restaurantId);
    cacheKey(managerId);
  }

  static Future<Map<String, Map<String, dynamic>>>
      _loadLatestLocationsByRestaurantIds(
          Iterable<String> restaurantIds) async {
    final requestedIds = restaurantIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (requestedIds.isEmpty) {
      return const <String, Map<String, dynamic>>{};
    }

    final rows =
        await SessionManager.instance.runWithValidSession<List<dynamic>>(
      () {
        final query =
            _client.from('restaurant_locations').select(_locationSelect);
        if (requestedIds.length == 1) {
          return query
              .eq('restaurant_id', requestedIds.first)
              .order('updated_at', ascending: false);
        }
        return query
            .inFilter('restaurant_id', requestedIds)
            .order('updated_at', ascending: false);
      },
    );
    if (rows == null) {
      return const <String, Map<String, dynamic>>{};
    }

    final latestByRestaurantId = <String, Map<String, dynamic>>{};
    for (final rawRow in rows.whereType<Map>()) {
      final row = Map<String, dynamic>.from(rawRow);
      final restaurantId = _stringValue(row['restaurant_id']);
      if (restaurantId == null || restaurantId.isEmpty) {
        continue;
      }
      latestByRestaurantId.putIfAbsent(restaurantId, () => row);
    }
    return latestByRestaurantId;
  }

  static String? _composeAddressFromParts(Map<String, dynamic> restaurant) {
    final parts = [
      _stringValue(restaurant['street']),
      _stringValue(restaurant['district']),
      _stringValue(restaurant['city']),
      _stringValue(restaurant['area']),
      _stringValue(restaurant['governorate']),
    ].whereType<String>().toList(growable: false);

    if (parts.isEmpty) {
      return null;
    }

    return parts.join(' - ');
  }

  static String? _formatTimeValue(dynamic value) {
    final text = _stringValue(value);
    if (text == null) {
      return null;
    }

    final parsedDate = DateTime.tryParse(text);
    if (parsedDate != null) {
      final local = RestaurantClock.cairoAt(parsedDate);
      final hour = local.hour.toString().padLeft(2, '0');
      final minute = local.minute.toString().padLeft(2, '0');
      return '$hour:$minute';
    }

    final normalized = text.contains(':') ? text : text.replaceAll('.', ':');
    final match =
        RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d{1,6})?)?$').firstMatch(
      normalized,
    );
    if (match != null) {
      final hour =
          (int.tryParse(match.group(1) ?? '') ?? 0).toString().padLeft(2, '0');
      final minute = match.group(2) ?? '00';
      return '$hour:$minute';
    }

    return text;
  }

  static String? _stringValue(dynamic value) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty || text == 'null') {
      return null;
    }
    return text;
  }

  static double? _toDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }

  static bool? _toBool(dynamic value) {
    if (value is bool) {
      return value;
    }
    if (value is num) {
      if (value == 1) {
        return true;
      }
      if (value == 0) {
        return false;
      }
      return null;
    }
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (normalized == 'true' || normalized == 't' || normalized == '1') {
        return true;
      }
      if (normalized == 'false' || normalized == 'f' || normalized == '0') {
        return false;
      }
    }
    return null;
  }

  static double _degToRad(double degree) {
    return degree * (math.pi / 180.0);
  }

  static String _nearbyCacheKey({
    required double latitude,
    required double longitude,
  }) {
    return '${latitude.toStringAsFixed(3)}:${longitude.toStringAsFixed(3)}';
  }
}

class _RestaurantListCacheEntry {
  const _RestaurantListCacheEntry({
    required this.value,
    required this.cachedAt,
  });

  final List<Map<String, dynamic>> value;
  final DateTime cachedAt;

  bool get isExpired =>
      DateTime.now().difference(cachedAt) > RestaurantsService._listCacheTtl;
}

class _RestaurantCacheEntry {
  const _RestaurantCacheEntry({
    required this.value,
    required this.scope,
    required this.cachedAt,
  });

  final Map<String, dynamic> value;
  final int scope;
  final DateTime cachedAt;

  bool get isExpired =>
      DateTime.now().difference(cachedAt) >
      RestaurantsService._restaurantCacheTtl;
}
