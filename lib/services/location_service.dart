import 'package:geolocator/geolocator.dart';
import 'dart:developer' as developer;

class LocationService {
  static final LocationService _instance = LocationService._internal();

  factory LocationService() {
    return _instance;
  }

  LocationService._internal();

  static const Duration _maxLastKnownAge = Duration(minutes: 10);

  Future<bool> requestLocationPermission() async {
    final permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      final result = await Geolocator.requestPermission();
      return result == LocationPermission.whileInUse ||
          result == LocationPermission.always;
    }
    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }

  /// Tiered GPS acquisition resilient to offline/indoor/rural environments where
  /// A-GPS ephemeris data is unavailable:
  ///   1. `LocationAccuracy.high` (8s)
  ///   2. `LocationAccuracy.medium` (5s)
  ///   3. `LocationAccuracy.low` (4s)
  ///   4. `getLastKnownPosition()` (`< 10 min` old online; any age when
  ///      [allowStaleFallback] is `true` for offline captures)
  Future<Position?> getCurrentLocation({
    bool allowStaleFallback = false,
  }) async {
    try {
      final hasPermission = await requestLocationPermission();
      if (!hasPermission) {
        throw Exception('Location permission denied');
      }

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (allowStaleFallback) {
          try {
            return await Geolocator.getLastKnownPosition();
          } catch (_) {}
        }
        throw Exception('Location services are disabled');
      }

      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 8),
        );
      } catch (highErr) {
        developer.log(
          'High-accuracy GPS timed out ($highErr); falling back to medium accuracy.',
          name: 'LocationService',
        );
      }

      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.medium,
          timeLimit: const Duration(seconds: 5),
        );
      } catch (medErr) {
        developer.log(
          'Medium-accuracy GPS timed out ($medErr); falling back to low accuracy.',
          name: 'LocationService',
        );
      }

      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.low,
          timeLimit: const Duration(seconds: 4),
        );
      } catch (lowErr) {
        developer.log(
          'Low-accuracy GPS timed out ($lowErr); checking last known position.',
          name: 'LocationService',
        );
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        if (allowStaleFallback) {
          return lastKnown;
        }
        final age = DateTime.now().difference(lastKnown.timestamp);
        if (age <= _maxLastKnownAge) {
          return lastKnown;
        }
      }
      return null;
    } catch (e) {
      developer.log('Location error: $e', name: 'LocationService');
      if (allowStaleFallback) {
        try {
          return await Geolocator.getLastKnownPosition();
        } catch (_) {}
      }
      return null;
    }
  }
}
