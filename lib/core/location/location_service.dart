import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../services/error_logger.dart';

class LocationAddressDetails {
  const LocationAddressDetails({
    required this.address,
    this.houseNumber,
  });

  final String address;
  final String? houseNumber;
}

class LocationService {
  static const Duration _addressCacheTtl = Duration(minutes: 8);
  static const int _addressCacheMaxEntries = 80;
  static final Map<String, _AddressCacheEntry> _addressCache =
      <String, _AddressCacheEntry>{};
  static final Map<String, Future<LocationAddressDetails?>> _addressRequests =
      <String, Future<LocationAddressDetails?>>{};

  static Future<LocationAddressDetails?> getAddressDetails({
    required double lat,
    required double lng,
    required String token,
    http.Client? client,
  }) async {
    final timer = Stopwatch()..start();
    final cacheKey = _cacheKey(lat, lng);
    final now = DateTime.now();
    final cached = _addressCache[cacheKey];
    if (cached != null && now.difference(cached.savedAt) <= _addressCacheTtl) {
      debugPrint(
        '[LocationService] phase=get_address_details.cache_hit '
        'elapsed_ms=${timer.elapsedMilliseconds} key=$cacheKey',
      );
      return cached.details;
    }

    final pending = _addressRequests[cacheKey];
    if (pending != null) return pending;
    final request = _fetchAddressDetails(
      lat: lat,
      lng: lng,
      token: token,
      client: client,
      cacheKey: cacheKey,
      now: now,
      timer: timer,
    );
    _addressRequests[cacheKey] = request;
    try {
      return await request;
    } finally {
      if (identical(_addressRequests[cacheKey], request)) {
        _addressRequests.remove(cacheKey);
      }
    }
  }

  static Future<LocationAddressDetails?> _fetchAddressDetails({
    required double lat,
    required double lng,
    required String token,
    required http.Client? client,
    required String cacheKey,
    required DateTime now,
    required Stopwatch timer,
  }) async {
    try {
      final url =
          "https://api.mapbox.com/geocoding/v5/mapbox.places/$lng,$lat.json"
          "?language=ar"
          "&types=address,neighborhood,locality,place"
          "&access_token=$token";

      final uri = Uri.parse(url);
      final res = await (client == null ? http.get(uri) : client.get(uri))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        debugPrint(
          '[LocationService] phase=get_address_details.http_error '
          'elapsed_ms=${timer.elapsedMilliseconds} '
          'status=${res.statusCode} key=$cacheKey',
        );
        return null;
      }

      final data = jsonDecode(res.body);
      final List features = data['features'] ?? const [];
      if (features.isEmpty) {
        return null;
      }

      final place = features.firstWhere(
        (feature) {
          final types = (feature['place_type'] as List?) ?? const [];
          return types.contains('address') ||
              types.contains('neighborhood') ||
              types.contains('locality');
        },
        orElse: () => features[0],
      );

      final placeTypes = (place['place_type'] as List?) ?? const [];
      final placeText =
          _stringValue(place['text_ar']) ?? _stringValue(place['text']) ?? '';
      final street = placeTypes.contains('address') ? placeText : '';
      final houseNumber = _stringValue(place['address']) ??
          _stringValue(_propertyValue(place, 'address'));

      var district = placeTypes.contains('neighborhood') ? placeText : '';
      var locality = placeTypes.contains('locality') ? placeText : '';
      var city = placeTypes.contains('place') ? placeText : '';
      var governorate = '';

      final context = place['context'] ?? const [];
      for (final item in context) {
        final id = _stringValue(item['id']) ?? '';
        final text =
            _stringValue(item['text_ar']) ?? _stringValue(item['text']) ?? '';

        if (text.isEmpty) {
          continue;
        }

        if (id.startsWith('neighborhood.')) {
          district = text;
        } else if (id.startsWith('locality.')) {
          locality = text;
        } else if (id.startsWith('place.')) {
          city = text;
        } else if (id.startsWith('region.')) {
          governorate = text;
        }
      }

      final parts = [street, district, locality, city, governorate]
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
      final fallbackAddress = _stringValue(place['place_name_ar']) ??
          _stringValue(place['place_name']);
      final address = parts.isEmpty ? fallbackAddress : parts.join(' - ');
      if (address == null || address.isEmpty) {
        debugPrint(
          '[LocationService] phase=get_address_details.empty_address '
          'elapsed_ms=${timer.elapsedMilliseconds} key=$cacheKey',
        );
        return null;
      }

      final details = LocationAddressDetails(
        address: address,
        houseNumber: houseNumber,
      );
      _addressCache[cacheKey] = _AddressCacheEntry(
        details: details,
        savedAt: now,
      );
      if (_addressCache.length > _addressCacheMaxEntries) {
        _addressCache.remove(_addressCache.keys.first);
      }
      debugPrint(
        '[LocationService] phase=get_address_details.success '
        'elapsed_ms=${timer.elapsedMilliseconds} key=$cacheKey',
      );
      return details;
    } catch (error, stack) {
      await ErrorLogger.logError(
        module: 'location_service.getAddressDetails',
        error: error,
        stack: stack,
      );
      debugPrint(
        '[LocationService] phase=get_address_details.failed '
        'elapsed_ms=${timer.elapsedMilliseconds} key=$cacheKey',
      );
      return null;
    }
  }

  static Future<String?> getAddress({
    required double lat,
    required double lng,
    required String token,
  }) async {
    final details = await getAddressDetails(
      lat: lat,
      lng: lng,
      token: token,
    );
    return details?.address;
  }

  static dynamic _propertyValue(Map<dynamic, dynamic> data, String key) {
    final properties = data['properties'];
    if (properties is Map) {
      return properties[key];
    }
    return null;
  }

  static String? _stringValue(dynamic value) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty || text == 'null') {
      return null;
    }
    return text;
  }

  static String _cacheKey(double lat, double lng) {
    return '${lat.toStringAsFixed(5)},${lng.toStringAsFixed(5)}';
  }
}

class _AddressCacheEntry {
  const _AddressCacheEntry({
    required this.details,
    required this.savedAt,
  });

  final LocationAddressDetails details;
  final DateTime savedAt;
}
