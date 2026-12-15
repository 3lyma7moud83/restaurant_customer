import 'dart:async';

import 'package:geolocator/geolocator.dart';

enum DeliveryGpsFailure {
  serviceDisabled,
  denied,
  deniedForever,
  timeout,
  inaccurate,
  unavailable
}

class DeliveryGpsResult {
  const DeliveryGpsResult.success(this.position)
      : failure = null,
        rejectedAccuracy = null;
  const DeliveryGpsResult.failed(this.failure, {this.rejectedAccuracy})
      : position = null;

  final Position? position;
  final DeliveryGpsFailure? failure;
  final double? rejectedAccuracy;
}

/// A single bounded fix; the reported accuracy is supplied by the OS.
class DeliveryGpsService {
  DeliveryGpsService({
    Future<bool> Function()? serviceEnabled,
    Future<LocationPermission> Function()? checkPermission,
    Future<LocationPermission> Function()? requestPermission,
    Future<Position> Function()? currentPosition,
    DateTime Function()? now,
  })  : _serviceEnabled = serviceEnabled ?? Geolocator.isLocationServiceEnabled,
        _checkPermission = checkPermission ?? Geolocator.checkPermission,
        _requestPermission = requestPermission ?? Geolocator.requestPermission,
        _currentPosition = currentPosition ?? _getPosition,
        _now = now ?? DateTime.now;

  final Future<bool> Function() _serviceEnabled;
  final Future<LocationPermission> Function() _checkPermission;
  final Future<LocationPermission> Function() _requestPermission;
  final Future<Position> Function() _currentPosition;
  final DateTime Function() _now;

  static Future<Position> _getPosition() => Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.best,
        timeLimit: const Duration(seconds: 15),
      );

  Future<DeliveryGpsResult> acquire() async {
    try {
      if (!await _serviceEnabled()) {
        return const DeliveryGpsResult.failed(
            DeliveryGpsFailure.serviceDisabled);
      }
      var permission = await _checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await _requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        return const DeliveryGpsResult.failed(DeliveryGpsFailure.deniedForever);
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        return const DeliveryGpsResult.failed(DeliveryGpsFailure.denied);
      }
      final position =
          await _currentPosition().timeout(const Duration(seconds: 16));
      final age = _now().difference(position.timestamp);
      if (!position.latitude.isFinite ||
          !position.longitude.isFinite ||
          position.latitude.abs() > 90 ||
          position.longitude.abs() > 180 ||
          !position.accuracy.isFinite ||
          position.accuracy <= 0 ||
          position.accuracy > 150 ||
          age > const Duration(minutes: 3) ||
          age < const Duration(seconds: -30)) {
        return DeliveryGpsResult.failed(
          DeliveryGpsFailure.inaccurate,
          rejectedAccuracy: position.accuracy.isFinite && position.accuracy > 0
              ? position.accuracy
              : null,
        );
      }
      return DeliveryGpsResult.success(position);
    } on TimeoutException {
      return const DeliveryGpsResult.failed(DeliveryGpsFailure.timeout);
    } catch (_) {
      return const DeliveryGpsResult.failed(DeliveryGpsFailure.unavailable);
    }
  }
}
