import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:restaurant_customer/core/location/delivery_gps_service.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1);
  Position position({double accuracy = 8, Duration age = Duration.zero}) =>
      Position(
        latitude: 30.123456,
        longitude: 31.123456,
        timestamp: now.subtract(age),
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      );

  DeliveryGpsService service({
    bool enabled = true,
    LocationPermission permission = LocationPermission.whileInUse,
    LocationPermission requested = LocationPermission.whileInUse,
    Future<Position> Function()? fix,
  }) =>
      DeliveryGpsService(
        serviceEnabled: () async => enabled,
        checkPermission: () async => permission,
        requestPermission: () async => requested,
        currentPosition: fix ?? () async => position(),
        now: () => now,
      );

  test('returns the measured fix after permission is granted', () async {
    final result =
        await service(permission: LocationPermission.denied).acquire();
    expect(result.position?.latitude, 30.123456);
    expect(result.position?.accuracy, 8);
  });

  test('distinguishes denied and permanently denied', () async {
    for (final permission in [
      LocationPermission.denied,
      LocationPermission.deniedForever
    ]) {
      final result = await service(
              permission: LocationPermission.denied, requested: permission)
          .acquire();
      expect(
          result.failure,
          permission == LocationPermission.denied
              ? DeliveryGpsFailure.denied
              : DeliveryGpsFailure.deniedForever);
    }
  });

  test('reports disabled GPS', () async {
    expect((await service(enabled: false).acquire()).failure,
        DeliveryGpsFailure.serviceDisabled);
  });

  test('rejects inaccurate and stale fixes', () async {
    for (final fix in [
      position(accuracy: 151),
      position(accuracy: 0),
      position(age: const Duration(minutes: 4))
    ]) {
      expect((await service(fix: () async => fix).acquire()).failure,
          DeliveryGpsFailure.inaccurate);
    }
    final poor =
        await service(fix: () async => position(accuracy: 151)).acquire();
    expect(poor.rejectedAccuracy, 151);
  });

  test('reports GPS timeout', () async {
    final result =
        await service(fix: () async => throw TimeoutException('timeout'))
            .acquire();
    expect(result.failure, DeliveryGpsFailure.timeout);
  });
}
