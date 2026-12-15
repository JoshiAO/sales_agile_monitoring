import 'dart:math' as math;
import 'dart:developer' as developer;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:compact_sales_monitoring/constants/app_constants.dart';

/// A single road-aligned leg between two consecutive route anchors.
class RoadLegResult {
  final List<LatLng> points;
  final double distanceMeters;

  const RoadLegResult({
    required this.points,
    required this.distanceMeters,
  });
}

class RoutingService {
  static final RoutingService _instance = RoutingService._internal();

  factory RoutingService() {
    return _instance;
  }

  RoutingService._internal() : _dio = _buildDefaultDio();

  @visibleForTesting
  RoutingService.forTesting({Dio? dio}) : _dio = dio ?? _buildDefaultDio();

  static Dio _buildDefaultDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 8),
      headers: const {
        'Accept': 'application/json',
        'User-Agent': 'compact_sales_monitoring/1.0',
      },
    ),
  );

  static const List<String> _drivingOsrmBackends = <String>[
    'https://router.project-osrm.org',
    'https://routing.openstreetmap.de/routed-car',
  ];

  // Non-car OSM road profiles used ONLY when a driving leg suffers a sharp
  // detour (e.g., OSM one-way trap or GPS drift onto the wrong side of a
  // divided road). Both still follow real OSM roads/streets.
  static const List<String> _recoveryOsrmBackends = <String>[
    'https://routing.openstreetmap.de/routed-bike',
    'https://routing.openstreetmap.de/routed-foot',
  ];

  final Dio _dio;

  // In-memory caches keyed on rounded lat/lon sequences.
  // Capped to bound memory usage in long dashboard sessions.
  final _segmentCache = <String, List<LatLng>>{};
  final _legCache = <String, RoadLegResult>{};
  final _fallbackLegCache = <String, RoadLegResult>{};
  final _batchLegsCache = <String, List<RoadLegResult>>{};
  static const _cacheMaxSize = 400;

  /// Clears all in-memory road-routing caches so a manual re-align genuinely
  /// re-fetches fresh road paths.
  void clearCache() {
    _segmentCache.clear();
    _legCache.clear();
    _fallbackLegCache.clear();
    _batchLegsCache.clear();
  }

  String _pairKey(LatLng start, LatLng end) {
    String fmt(double v) => v.toStringAsFixed(5);
    return '${fmt(start.latitude)},${fmt(start.longitude)}-${fmt(end.latitude)},${fmt(end.longitude)}';
  }

  String _waypointsCacheKey(List<LatLng> waypoints) {
    String fmt(double v) => v.toStringAsFixed(5);
    return waypoints
        .map((p) => '${fmt(p.latitude)},${fmt(p.longitude)}')
        .join(';');
  }

  void _putBounded<V>(Map<String, V> map, String key, V value) {
    if (map.length >= _cacheMaxSize && !map.containsKey(key)) {
      map.remove(map.keys.first);
    }
    map[key] = value;
  }

  /// Computes great-circle distance in meters between two coordinates.
  static double haversineMeters(LatLng start, LatLng end) {
    const double earthRadiusMeters = 6371000.0;
    final dLat = _toRadians(end.latitude - start.latitude);
    final dLon = _toRadians(end.longitude - start.longitude);
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRadians(start.latitude)) *
            math.cos(_toRadians(end.latitude)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusMeters * c;
  }

  /// Computes total Haversine length in meters along a polyline.
  static double computePolylineMeters(List<LatLng> points) {
    if (points.length < 2) return 0.0;
    var total = 0.0;
    for (var i = 0; i < points.length - 1; i++) {
      total += haversineMeters(points[i], points[i + 1]);
    }
    return total;
  }

  static double _toRadians(double degrees) =>
      degrees * 3.141592653589793 / 180.0;

  /// Fetches the shortest driving road path between two consecutive points
  /// using `continue_straight=false` and `alternatives=true` (picking the
  /// candidate route with the minimum distance in meters).
  Future<RoadLegResult> getShortestDrivingLeg(LatLng start, LatLng end) async {
    final key = _pairKey(start, end);
    final cached = _legCache[key];
    if (cached != null) return cached;

    final orsKey = AppConstants.openRouteServiceApiKey.trim();
    if (orsKey.isNotEmpty && orsKey != 'YOUR_ORS_API_KEY_HERE') {
      final orsPoints = await _tryFetchOrsRoute(
        orsKey: orsKey,
        waypoints: [start, end],
      );
      if (orsPoints != null && orsPoints.length >= 2) {
        final result = RoadLegResult(
          points: orsPoints,
          distanceMeters: computePolylineMeters(orsPoints),
        );
        _putBounded(_legCache, key, result);
        return result;
      }
    }

    for (final backend in _drivingOsrmBackends) {
      try {
        final leg = await _fetchShortestOsrmPairLeg(
          backendBaseUrl: backend,
          start: start,
          end: end,
        );
        if (leg != null && leg.points.length >= 2) {
          _putBounded(_legCache, key, leg);
          return leg;
        }
      } catch (e) {
        developer.log(
          'OSRM pair backend failed ($backend): $e',
          name: 'RoutingService',
        );
      }
    }

    throw Exception('Routing error: all road routing backends failed.');
  }

  /// Fetches per-leg driving road geometries for a batch of chronological
  /// waypoints in a single OSRM request with `continue_straight=false` and
  /// `steps=true` so every individual leg's distance and geometry can be
  /// inspected independently.
  Future<List<RoadLegResult>> getRouteLegsForWaypoints(
    List<LatLng> waypoints,
  ) async {
    if (waypoints.length < 2) return const [];

    if (waypoints.length == 2) {
      final leg = await getShortestDrivingLeg(waypoints[0], waypoints[1]);
      return [leg];
    }

    final key = _waypointsCacheKey(waypoints);
    final cached = _batchLegsCache[key];
    if (cached != null && cached.length == waypoints.length - 1) {
      return cached;
    }

    for (final backend in _drivingOsrmBackends) {
      try {
        final legs = await _fetchOsrmBatchLegs(
          backendBaseUrl: backend,
          waypoints: waypoints,
        );
        if (legs != null && legs.length == waypoints.length - 1) {
          _putBounded(_batchLegsCache, key, legs);
          return legs;
        }
      } catch (e) {
        developer.log(
          'OSRM batch legs failed ($backend): $e',
          name: 'RoutingService',
        );
      }
    }

    throw Exception('Routing error: all batched road routing backends failed.');
  }

  /// Smart non-one-way shortest road recovery for a single leg that produced a
  /// sharp detour on normal driving routing:
  /// 1. Tries reverse driving (`end -> start`, reversed back) to recover from
  ///    wrong-side-of-divided-road / one-way GPS snapping loops.
  /// 2. Tries OSM bicycle & foot road profiles (`routed-bike`, `routed-foot`)
  ///    which follow real OSM roads without car one-way loops.
  ///
  /// Returns the shortest road path found, or `null` if all recovery backends
  /// fail. If [maxAcceptableMeters] is provided, stops early once a clean
  /// candidate within that budget is found.
  Future<RoadLegResult?> getShortestFallbackRoadLeg(
    LatLng start,
    LatLng end, {
    double? maxAcceptableMeters,
  }) async {
    final key = _pairKey(start, end);
    final cached = _fallbackLegCache[key];
    if (cached != null) return cached;

    RoadLegResult? best;

    void consider(RoadLegResult? candidate) {
      if (candidate == null || candidate.points.length < 2) return;
      if (best == null || candidate.distanceMeters < best!.distanceMeters) {
        best = candidate;
      }
    }

    bool isSatisfied() =>
        best != null &&
        maxAcceptableMeters != null &&
        best!.distanceMeters <= maxAcceptableMeters;

    // 1. Reverse driving (end -> start, reversed back).
    try {
      final reversed = await getShortestDrivingLeg(end, start);
      if (reversed.points.length >= 2) {
        consider(
          RoadLegResult(
            points: reversed.points.reversed.toList(),
            distanceMeters: reversed.distanceMeters,
          ),
        );
      }
    } catch (e) {
      developer.log(
        'Reverse driving recovery failed: $e',
        name: 'RoutingService',
      );
    }

    if (isSatisfied()) {
      _putBounded(_fallbackLegCache, key, best!);
      return best;
    }

    // 2. Non-car OSM road profiles (bike, then foot) ignoring car one-way traps.
    for (final backend in _recoveryOsrmBackends) {
      try {
        final candidate = await _fetchShortestOsrmPairLeg(
          backendBaseUrl: backend,
          start: start,
          end: end,
        );
        consider(candidate);
        if (isSatisfied()) break;
      } catch (e) {
        developer.log(
          'OSRM recovery backend failed ($backend): $e',
          name: 'RoutingService',
        );
      }
    }

    if (best != null) {
      _putBounded(_fallbackLegCache, key, best!);
    }
    return best;
  }

  // Uses OpenRouteService when an API key is configured.
  // Falls back to OSRM for resilience.
  Future<List<LatLng>> getRoute(LatLng start, LatLng end) async {
    final key = _pairKey(start, end);
    if (_segmentCache.containsKey(key)) {
      return _segmentCache[key]!;
    }
    final leg = await getShortestDrivingLeg(start, end);
    _putBounded(_segmentCache, key, leg.points);
    return leg.points;
  }

  Future<List<LatLng>> getRouteForWaypoints(List<LatLng> waypoints) async {
    if (waypoints.length < 2) {
      return waypoints;
    }

    final dedupedWaypoints = <LatLng>[];
    for (final point in waypoints) {
      if (dedupedWaypoints.isEmpty) {
        dedupedWaypoints.add(point);
        continue;
      }

      final prev = dedupedWaypoints.last;
      final isSamePoint =
          (prev.latitude - point.latitude).abs() < 0.000001 &&
          (prev.longitude - point.longitude).abs() < 0.000001;
      if (!isSamePoint) {
        dedupedWaypoints.add(point);
      }
    }

    if (dedupedWaypoints.length < 2) {
      return dedupedWaypoints;
    }

    if (dedupedWaypoints.length == 2) {
      return getRoute(dedupedWaypoints[0], dedupedWaypoints[1]);
    }

    final cacheKey = _waypointsCacheKey(dedupedWaypoints);
    if (_segmentCache.containsKey(cacheKey)) {
      return _segmentCache[cacheKey]!;
    }

    final orsKey = AppConstants.openRouteServiceApiKey.trim();
    if (orsKey.isNotEmpty && orsKey != 'YOUR_ORS_API_KEY_HERE') {
      final orsPoints = await _tryFetchOrsRoute(
        orsKey: orsKey,
        waypoints: dedupedWaypoints,
      );
      if (orsPoints != null && orsPoints.isNotEmpty) {
        _putBounded(_segmentCache, cacheKey, orsPoints);
        return orsPoints;
      }
    }

    for (final backend in _drivingOsrmBackends) {
      try {
        final route = await _fetchOsrmLikeRoute(
          backendBaseUrl: backend,
          waypoints: dedupedWaypoints,
        );
        if (route.isNotEmpty) {
          _putBounded(_segmentCache, cacheKey, route);
          return route;
        }
      } catch (e) {
        developer.log(
          'OSRM backend failed ($backend): $e',
          name: 'RoutingService',
        );
      }
    }

    throw Exception('Routing error: all road routing backends failed.');
  }

  Future<List<LatLng>?> _tryFetchOrsRoute({
    required String orsKey,
    required List<LatLng> waypoints,
  }) async {
    try {
      final orsResponse = await _dio.post<Map<String, dynamic>>(
        '${AppConstants.openRouteServiceBaseUrl}/v2/directions/driving-car/geojson',
        options: Options(
          headers: {
            'Authorization': orsKey,
            'Content-Type': 'application/json',
          },
        ),
        data: {
          'coordinates': waypoints
              .map((point) => [point.longitude, point.latitude])
              .toList(),
          'preference': 'shortest',
        },
      );

      if (orsResponse.statusCode == 200 && orsResponse.data != null) {
        final features = orsResponse.data!['features'] as List?;
        if (features != null && features.isNotEmpty) {
          final geometry = features.first['geometry'] as Map<String, dynamic>?;
          final coordinates = geometry?['coordinates'] as List?;
          if (coordinates != null && coordinates.isNotEmpty) {
            return _parseGeoJsonCoordinates(coordinates);
          }
        }
      }
    } catch (e) {
      developer.log('OpenRouteService failed: $e', name: 'RoutingService');
    }
    return null;
  }

  Future<RoadLegResult?> _fetchShortestOsrmPairLeg({
    required String backendBaseUrl,
    required LatLng start,
    required LatLng end,
  }) async {
    final coordinatesParam =
        '${start.longitude},${start.latitude};${end.longitude},${end.latitude}';
    final url = '$backendBaseUrl/route/v1/driving/$coordinatesParam';

    final response = await _dio.get<Map<String, dynamic>>(
      url,
      queryParameters: {
        'overview': 'full',
        'geometries': 'geojson',
        'alternatives': 'true',
        'steps': 'false',
        'continue_straight': 'false',
      },
    );

    if (response.statusCode != 200 || response.data == null) {
      throw Exception('Failed to fetch route: ${response.statusCode}');
    }

    final data = response.data!;
    final code = data['code'] as String?;
    if (code != null && code != 'Ok') {
      return null;
    }

    final routes = data['routes'] as List?;
    if (routes == null || routes.isEmpty) {
      return null;
    }

    return selectShortestOsrmRoute(routes);
  }

  Future<List<RoadLegResult>?> _fetchOsrmBatchLegs({
    required String backendBaseUrl,
    required List<LatLng> waypoints,
  }) async {
    final coordinatesParam = waypoints
        .map((point) => '${point.longitude},${point.latitude}')
        .join(';');
    final url = '$backendBaseUrl/route/v1/driving/$coordinatesParam';

    final response = await _dio.get<Map<String, dynamic>>(
      url,
      queryParameters: {
        'overview': 'false',
        'geometries': 'geojson',
        'alternatives': 'false',
        'steps': 'true',
        'continue_straight': 'false',
      },
    );

    if (response.statusCode != 200 || response.data == null) {
      throw Exception('Failed to fetch batched legs: ${response.statusCode}');
    }

    final data = response.data!;
    final code = data['code'] as String?;
    if (code != null && code != 'Ok') {
      return null;
    }

    final routes = data['routes'] as List?;
    if (routes == null || routes.isEmpty) {
      return null;
    }

    return parseOsrmBatchLegs(
      routes.first as Map<String, dynamic>,
      waypoints: waypoints,
    );
  }

  Future<List<LatLng>> _fetchOsrmLikeRoute({
    required String backendBaseUrl,
    required List<LatLng> waypoints,
  }) async {
    final coordinatesParam = waypoints
        .map((point) => '${point.longitude},${point.latitude}')
        .join(';');
    final url = '$backendBaseUrl/route/v1/driving/$coordinatesParam';

    final response = await _dio.get<Map<String, dynamic>>(
      url,
      queryParameters: {
        'overview': 'full',
        'geometries': 'geojson',
        'alternatives': waypoints.length == 2 ? 'true' : 'false',
        'steps': 'false',
        'continue_straight': 'false',
      },
    );

    if (response.statusCode == 200 && response.data != null) {
      final data = response.data!;
      final code = data['code'] as String?;
      if (code != null && code != 'Ok') {
        return [];
      }

      final routes = data['routes'] as List?;
      if (routes == null || routes.isEmpty) {
        return [];
      }

      final shortest = selectShortestOsrmRoute(routes);
      return shortest?.points ?? [];
    }

    throw Exception('Failed to fetch route: ${response.statusCode}');
  }

  /// Selects the candidate route with the minimum distance in meters from an
  /// OSRM `routes` array (instead of blindly taking index 0, which OSRM orders
  /// by fastest driving duration).
  @visibleForTesting
  static RoadLegResult? selectShortestOsrmRoute(List<dynamic> routes) {
    RoadLegResult? shortest;

    for (final rawRoute in routes) {
      if (rawRoute is! Map<String, dynamic>) continue;
      final geometry = rawRoute['geometry'] as Map<String, dynamic>?;
      final coordinates = geometry?['coordinates'] as List?;
      if (coordinates == null || coordinates.isEmpty) continue;

      final points = _parseGeoJsonCoordinates(coordinates);
      if (points.length < 2) continue;

      final reportedDistance = (rawRoute['distance'] as num?)?.toDouble();
      final distanceMeters = (reportedDistance != null && reportedDistance > 0)
          ? reportedDistance
          : computePolylineMeters(points);

      if (shortest == null || distanceMeters < shortest.distanceMeters) {
        shortest = RoadLegResult(
          points: points,
          distanceMeters: distanceMeters,
        );
      }
    }

    return shortest;
  }

  /// Extracts per-leg road polylines and distances from an OSRM route object
  /// returned with `steps=true&geometries=geojson`.
  @visibleForTesting
  static List<RoadLegResult>? parseOsrmBatchLegs(
    Map<String, dynamic> routeObject, {
    required List<LatLng> waypoints,
  }) {
    final legs = routeObject['legs'] as List?;
    if (legs == null || legs.length != waypoints.length - 1) {
      return null;
    }

    final results = <RoadLegResult>[];
    for (var i = 0; i < legs.length; i++) {
      final rawLeg = legs[i];
      if (rawLeg is! Map<String, dynamic>) return null;

      final steps = rawLeg['steps'] as List?;
      final legPoints = <LatLng>[];

      if (steps != null) {
        for (final rawStep in steps) {
          if (rawStep is! Map<String, dynamic>) continue;
          final geometry = rawStep['geometry'] as Map<String, dynamic>?;
          final coords = geometry?['coordinates'] as List?;
          if (coords == null || coords.isEmpty) continue;

          for (final point in _parseGeoJsonCoordinates(coords)) {
            if (legPoints.isEmpty || !_isNearSameCoord(legPoints.last, point)) {
              legPoints.add(point);
            }
          }
        }
      }

      if (legPoints.length < 2) {
        final start = waypoints[i];
        final end = waypoints[i + 1];
        final fallbackPoints = [start, end];
        results.add(
          RoadLegResult(
            points: fallbackPoints,
            distanceMeters: haversineMeters(start, end),
          ),
        );
        continue;
      }

      final reportedDistance = (rawLeg['distance'] as num?)?.toDouble();
      final distanceMeters = (reportedDistance != null && reportedDistance > 0)
          ? reportedDistance
          : computePolylineMeters(legPoints);

      results.add(
        RoadLegResult(points: legPoints, distanceMeters: distanceMeters),
      );
    }

    return results;
  }

  static List<LatLng> _parseGeoJsonCoordinates(List<dynamic> coordinates) {
    return coordinates
        .whereType<List<dynamic>>()
        .where((coord) => coord.length >= 2)
        .map(
          (coord) => LatLng(
            (coord[1] as num).toDouble(),
            (coord[0] as num).toDouble(),
          ),
        )
        .toList();
  }

  static bool _isNearSameCoord(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 0.000001 &&
        (a.longitude - b.longitude).abs() < 0.000001;
  }

  Future<double> getDistance(LatLng start, LatLng end) async {
    try {
      final leg = await getShortestDrivingLeg(start, end);
      return leg.distanceMeters / 1000.0;
    } catch (e) {
      developer.log('Distance calculation error: $e', name: 'RoutingService');
      return 0.0;
    }
  }
}
