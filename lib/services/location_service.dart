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
  ///   1. `LocationAccuracy.high` (10s)
  ///   2. `LocationAccuracy.medium` (6s)
  ///   3. Recent `getLastKnownPosition()` (`< 10 min` old)
  Future<Position?> getCurrentLocation() async {
    try {
      final hasPermission = await requestLocationPermission();
      if (!hasPermission) {
        throw Exception('Location permission denied');
      }

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        throw Exception('Location services are disabled');
      }

      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 10),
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
          timeLimit: const Duration(seconds: 6),
        );
      } catch (medErr) {
        developer.log(
          'Medium-accuracy GPS timed out ($medErr); checking last known position.',
          name: 'LocationService',
        );
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        final age = DateTime.now().difference(lastKnown.timestamp);
        if (age <= _maxLastKnownAge) {
          return lastKnown;
        }
      }
      return null;
    } catch (e) {
      developer.log('Location error: $e', name: 'LocationService');
      return null;
    }
  }
}
