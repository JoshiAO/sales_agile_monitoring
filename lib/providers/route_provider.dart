import 'dart:math';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/routing_service.dart';
import 'package:latlong2/latlong.dart';

class RouteSegment {
  final List<LatLng> points;
  final bool isApproximate;
  RouteSegment({required this.points, this.isApproximate = false});
}

class RouteProvider extends ChangeNotifier {
  static final List<Color> _routeColorPalette = _buildRouteColorPalette();

  RouteProvider({
    FirestoreService? firestoreService,
    RoutingService? routingService,
  })  : _firestoreServiceOverride = firestoreService,
        _routingService = routingService ?? RoutingService();

  final FirestoreService? _firestoreServiceOverride;
  late final FirestoreService _firestoreService =
      _firestoreServiceOverride ?? FirestoreService();
  final RoutingService _routingService;

  List<SalesRoute> _routes = [];
  Map<String, List<RouteSegment>> _routePolylines = {};

  /// Route IDs whose polyline is approximate (road alignment failed overall).
  final Set<String> _approximatePolylines = {};
  final Map<String, Color> _salesmanRouteColors = {};
  bool _isLoading = false;
  bool _isAligningRoads = false;
  int _roadAlignGeneration = 0;
  String? _error;

  List<SalesRoute> get routes => _routes;
  Map<String, List<RouteSegment>> get routePolylines => _routePolylines;

  /// Returns true for a given routeId if road alignment failed overall and the
  /// displayed route is a straight-line fallback.
  bool isApproximate(String routeId) => _approximatePolylines.contains(routeId);

  @visibleForTesting
  void setRoutesForTesting(List<SalesRoute> routes) {
    _routes = List<SalesRoute>.from(routes);
    _assignDistinctSalesmanColors();
    _seedImmediatePolylines();
  }

  Color routeColorForSalesman(String salesmanId) {
    final existingColor = _salesmanRouteColors[salesmanId];
    if (existingColor != null) {
      return existingColor;
    }

    final usedColors = _salesmanRouteColors.values.toSet();
    for (final color in _routeColorPalette) {
      if (!usedColors.contains(color)) {
        _salesmanRouteColors[salesmanId] = color;
        return color;
      }
    }

    final overflowColor = _colorFromOverflowIndex(_salesmanRouteColors.length);
    _salesmanRouteColors[salesmanId] = overflowColor;
    return overflowColor;
  }

  bool get isLoading => _isLoading;
  bool get isAligningRoads => _isAligningRoads;
  String? get error => _error;

  Future<void> fetchRoutesByDate(
    String supervisorId,
    String date, {
    bool silent = false,
    Set<String>? allowedSalesmanIds,
  }) async {
    final gen = ++_roadAlignGeneration;
    if (!silent && _routes.isEmpty) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }

    try {
      final fetched = await _firestoreService.getRoutesByDate(
        supervisorId,
        date,
        salesmanIds: allowedSalesmanIds?.toList(),
      );
      _routes = allowedSalesmanIds == null
          ? fetched
          : fetched
              .where((r) => allowedSalesmanIds.contains(r.salesmanId))
              .toList();
      _assignDistinctSalesmanColors();
      _seedImmediatePolylines();
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    if (_error == null && _routes.isNotEmpty) {
      _alignPolylinesInBackground(generation: gen);
    }
  }

  Future<void> fetchAllRoutesByDate(
    String date, {
    bool silent = false,
    Set<String>? allowedSalesmanIds,
  }) async {
    final gen = ++_roadAlignGeneration;
    if (!silent && _routes.isEmpty) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }

    try {
      final fetched = await _firestoreService.getAllRoutesByDate(date);
      _routes = allowedSalesmanIds == null
          ? fetched
          : fetched
              .where((r) => allowedSalesmanIds.contains(r.salesmanId))
              .toList();
      _assignDistinctSalesmanColors();
      _seedImmediatePolylines();
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    if (_error == null && _routes.isNotEmpty) {
      _alignPolylinesInBackground(generation: gen);
    }
  }

  Future<void> fetchAllRoutesByDateAndCompany(
    String companyId,
    String date, {
    bool silent = false,
    Set<String>? allowedSalesmanIds,
  }) async {
    final gen = ++_roadAlignGeneration;
    if (!silent && _routes.isEmpty) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }

    try {
      final fetched = await _firestoreService.getAllRoutesByDateAndCompany(
        companyId,
        date,
      );
      _routes = allowedSalesmanIds == null
          ? fetched
          : fetched
              .where((r) => allowedSalesmanIds.contains(r.salesmanId))
              .toList();
      _assignDistinctSalesmanColors();
      _seedImmediatePolylines();
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    if (_error == null && _routes.isNotEmpty) {
      _alignPolylinesInBackground(generation: gen);
    }
  }

  /// Re-aligns routes to roads after clearing the in-memory routing cache so
  /// fresh shortest road paths are fetched. When [routeId] is provided and
  /// matches a loaded route, only that focused route is re-aligned.
  Future<RouteRealignResult> realignRoutesToRoads({String? routeId}) async {
    final gen = ++_roadAlignGeneration;
    _isAligningRoads = true;
    _error = null;
    notifyListeners();

    try {
      _routingService.clearCache();

      final targetRoutes = (routeId != null && routeId.isNotEmpty)
          ? _routes.where((r) => r.routeId == routeId).toList()
          : List<SalesRoute>.from(_routes);

      final effectiveTargets = targetRoutes.isNotEmpty
          ? targetRoutes
          : List<SalesRoute>.from(_routes);
      final isFocusedSingle =
          routeId != null && routeId.isNotEmpty && targetRoutes.isNotEmpty;

      await _generatePolylines(
        generation: gen,
        targetRoutes: effectiveTargets,
      );

      final fallbackRoutes = effectiveTargets
          .where((r) => _approximatePolylines.contains(r.routeId))
          .length;

      return RouteRealignResult(
        totalRoutes: effectiveTargets.length,
        roadAlignedRoutes: effectiveTargets.length - fallbackRoutes,
        fallbackRoutes: fallbackRoutes,
        isSingleRoute: isFocusedSingle,
      );
    } catch (e) {
      _error = e.toString();
      rethrow;
    } finally {
      if (gen == _roadAlignGeneration) {
        _isAligningRoads = false;
      }
      notifyListeners();
    }
  }

  /// Extracts chronological route anchors (First Call → interleaved Checkpoints
  /// & GPS-captured Transactions → Last Call), preserving all protected stops
  /// (First Call, Transactions, Last Call) during jitter filtering and
  /// checkpoint downsampling.
  @visibleForTesting
  List<LatLng> extractFilteredAnchors(SalesRoute route) {
    final stops = route.buildChronologicalStops(maxCheckpoints: 200);
    if (stops.isEmpty) return const [];

    final jitterFiltered = _filterIndoorJitterStops(stops);
    final spikeFiltered = _filterTeleportSpikeStops(jitterFiltered);
    return spikeFiltered.map((s) => LatLng(s.lat, s.lon)).toList();
  }

  /// Smooth, monotonic upper bound for an acceptable road leg distance in
  /// meters given the straight-line distance between two consecutive stops.
  /// Any road leg exceeding this threshold is treated as a sharp detour (e.g.,
  /// forced one-way loop or broken OSM junction).
  @visibleForTesting
  static double maxAcceptableRoadMeters(double straightMeters) =>
      straightMeters * 2.5 + 150.0;

  @visibleForTesting
  static bool isSharpDetour(double roadMeters, double straightMeters) =>
      roadMeters > maxAcceptableRoadMeters(straightMeters);

  @visibleForTesting
  static bool shouldCheckShorterAlternative(
    double roadMeters,
    double straightMeters,
  ) =>
      straightMeters >= 30.0 &&
      roadMeters > straightMeters * 1.25 &&
      (roadMeters - straightMeters) > 80.0;

  /// Phase 1: Immediately populates [_routePolylines] from raw filtered GPS
  /// stops so the map, markers, and paths render without waiting on OSRM.
  void _seedImmediatePolylines() {
    _routePolylines.clear();
    _approximatePolylines.clear();

    for (final route in _routes) {
      final anchors = extractFilteredAnchors(route);
      _routePolylines[route.routeId] = [
        RouteSegment(points: anchors, isApproximate: true),
      ];
      _approximatePolylines.add(route.routeId);
    }
  }

  Future<void> _alignPolylinesInBackground({required int generation}) async {
    _isAligningRoads = true;
    notifyListeners();

    try {
      await _generatePolylines(generation: generation);
    } finally {
      if (generation == _roadAlignGeneration) {
        _isAligningRoads = false;
        notifyListeners();
      }
    }
  }

  Future<void> _generatePolylines({
    int? generation,
    List<SalesRoute>? targetRoutes,
  }) async {
    final activeGen = generation ?? _roadAlignGeneration;
    final routesSnapshot = targetRoutes ?? List<SalesRoute>.from(_routes);
    const concurrency = 3;

    for (var i = 0; i < routesSnapshot.length; i += concurrency) {
      if (activeGen != _roadAlignGeneration) return;
      final batch = routesSnapshot.sublist(
        i,
        min(i + concurrency, routesSnapshot.length),
      );
      await Future.wait(
        batch.map((route) => _snapSingleRoute(route, activeGen)),
      );
      if (activeGen != _roadAlignGeneration) return;
      notifyListeners();
    }
  }

  Future<void> _snapSingleRoute(SalesRoute route, int activeGen) async {
    final anchors = extractFilteredAnchors(route);
    if (anchors.length < 2) {
      if (activeGen != _roadAlignGeneration) return;
      _routePolylines[route.routeId] = [
        RouteSegment(points: anchors, isApproximate: true),
      ];
      _approximatePolylines.add(route.routeId);
      return;
    }

    final segments = <RouteSegment>[];
    var roadAlignedLegs = 0;
    var fallbackLegs = 0;
    var routingErrorLegs = 0;

    void appendLeg(List<LatLng> legPoints, {required bool isApproximate}) {
      if (legPoints.isEmpty) return;

      if (segments.isEmpty) {
        segments.add(
          RouteSegment(
            points: List<LatLng>.from(legPoints),
            isApproximate: isApproximate,
          ),
        );
        return;
      }

      final prevSegment = segments.last;
      final seamPoint = prevSegment.points.last;

      if (prevSegment.isApproximate == isApproximate) {
        final startIdx = _isSameCoord(seamPoint, legPoints.first) ? 1 : 0;
        prevSegment.points.addAll(legPoints.skip(startIdx));
        return;
      }

      // Transitioning between solid and dotted segments: bridge seamlessly from
      // the previous segment's final coordinate so there is never a visual gap.
      final bridged = <LatLng>[];
      if (!_isSameCoord(seamPoint, legPoints.first)) {
        bridged.add(seamPoint);
      }
      bridged.addAll(legPoints);
      segments.add(
        RouteSegment(points: bridged, isApproximate: isApproximate),
      );
    }

    Future<void> resolveSingleLeg(
      LatLng start,
      LatLng end, {
      RoadLegResult? initialBatchLeg,
    }) async {
      final straightMeters = RoutingService.haversineMeters(start, end);

      // Very close consecutive stops (< 15m, e.g., checkpoint right at the same
      // storefront as a transaction) connect cleanly without OSRM snapping away.
      if (straightMeters < 15.0) {
        appendLeg([start, end], isApproximate: false);
        return;
      }

      RoadLegResult? bestDriving = initialBatchLeg;
      var drivingFailed = false;

      if (bestDriving == null) {
        try {
          bestDriving = await _routingService.getShortestDrivingLeg(start, end);
        } catch (_) {
          drivingFailed = true;
        }
      } else if (shouldCheckShorterAlternative(
        bestDriving.distanceMeters,
        straightMeters,
      )) {
        // Batched OSRM routes optimize for fastest driving duration; inspect
        // 2-point alternatives and switch whenever a shorter road exists.
        try {
          final shortestCandidate =
              await _routingService.getShortestDrivingLeg(start, end);
          if (shortestCandidate.points.length >= 2 &&
              shortestCandidate.distanceMeters < bestDriving.distanceMeters) {
            bestDriving = shortestCandidate;
          }
        } catch (_) {
          // Keep the batched leg if the refinement query fails.
        }
      }

      final acceptableLimit = maxAcceptableRoadMeters(straightMeters);

      if (bestDriving != null &&
          bestDriving.points.length >= 2 &&
          !isSharpDetour(bestDriving.distanceMeters, straightMeters)) {
        roadAlignedLegs++;
        appendLeg(bestDriving.points, isApproximate: false);
        return;
      }

      // Sharp detour (or driving lookup failed): attempt smart non-one-way
      // shortest road recovery (reverse driving, then OSM bike/foot roads).
      RoadLegResult? recovered;
      try {
        recovered = await _routingService.getShortestFallbackRoadLeg(
          start,
          end,
          maxAcceptableMeters: acceptableLimit,
        );
      } catch (_) {
        recovered = null;
      }

      if (recovered != null &&
          recovered.points.length >= 2 &&
          !isSharpDetour(recovered.distanceMeters, straightMeters)) {
        roadAlignedLegs++;
        appendLeg(recovered.points, isApproximate: false);
        return;
      }

      // No direct OSM road exists (e.g., private compound or unmapped alley) or
      // routing failed: emit a dotted straight-line fallback for ONLY this leg.
      fallbackLegs++;
      if (drivingFailed && recovered == null) {
        routingErrorLegs++;
      }
      appendLeg([start, end], isApproximate: true);
    }

    // Batch consecutive non-trivial anchors (up to 20 per OSRM request) to get
    // per-leg distances & geometries cleanly without hammering public OSRM.
    const maxBatchWaypoints = 20;
    var index = 0;

    while (index < anchors.length - 1) {
      if (activeGen != _roadAlignGeneration) return;

      final start = anchors[index];
      final next = anchors[index + 1];
      final firstStepMeters = RoutingService.haversineMeters(start, next);

      if (firstStepMeters < 15.0) {
        appendLeg([start, next], isApproximate: false);
        index++;
        continue;
      }

      final chunk = <LatLng>[start];
      var cursor = index;

      while (cursor < anchors.length - 1 && chunk.length < maxBatchWaypoints) {
        final a = anchors[cursor];
        final b = anchors[cursor + 1];
        final stepMeters = RoutingService.haversineMeters(a, b);
        if (stepMeters < 15.0 && chunk.length > 1) {
          break;
        }
        chunk.add(b);
        cursor++;
      }

      List<RoadLegResult>? batchLegs;
      if (chunk.length > 2) {
        try {
          batchLegs = await _routingService.getRouteLegsForWaypoints(chunk);
        } catch (e) {
          developer.log(
            '[RouteProvider] Batched leg lookup failed, falling back per-leg: $e',
            name: 'RouteProvider',
          );
          batchLegs = null;
        }
      }

      for (var legIdx = 0; legIdx < chunk.length - 1; legIdx++) {
        if (activeGen != _roadAlignGeneration) return;
        final initialLeg =
            (batchLegs != null && legIdx < batchLegs.length)
                ? batchLegs[legIdx]
                : null;
        await resolveSingleLeg(
          chunk[legIdx],
          chunk[legIdx + 1],
          initialBatchLeg: initialLeg,
        );
      }

      index = cursor;
    }

    if (activeGen != _roadAlignGeneration) return;

    final finalSegments = segments.isNotEmpty
        ? segments
        : [RouteSegment(points: anchors, isApproximate: true)];

    // Keep the Route Status badge as "Road" whenever road alignment succeeded
    // overall (even if 1-2 disconnected alley legs are dotted). Only flag the
    // route as "Approx" if road alignment failed overall.
    final routeIsApproximate = (roadAlignedLegs == 0 && fallbackLegs > 0) ||
        (routingErrorLegs > 0 && routingErrorLegs >= roadAlignedLegs);

    _routePolylines[route.routeId] = finalSegments;

    if (routeIsApproximate) {
      _approximatePolylines.add(route.routeId);
    } else {
      _approximatePolylines.remove(route.routeId);
    }
  }

  static bool _isSameCoord(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 0.000001 &&
        (a.longitude - b.longitude).abs() < 0.000001;
  }

  void _assignDistinctSalesmanColors() {
    _salesmanRouteColors.clear();

    final salesmanIds = _routes
        .map((route) => route.salesmanId)
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (salesmanIds.isEmpty) {
      return;
    }

    salesmanIds.sort();
    final selectedColors = _pickMostDistinctColors(salesmanIds.length);

    for (var i = 0; i < salesmanIds.length; i++) {
      final salesmanId = salesmanIds[i];
      if (i < selectedColors.length) {
        _salesmanRouteColors[salesmanId] = selectedColors[i];
      } else {
        _salesmanRouteColors[salesmanId] = _colorFromOverflowIndex(i);
      }
    }
  }

  List<Color> _pickMostDistinctColors(int count) {
    if (count <= 0) {
      return const [];
    }

    final available = List<Color>.from(_routeColorPalette)..shuffle(Random());
    if (available.isEmpty) {
      return const [];
    }

    final selected = <Color>[available.removeLast()];

    while (selected.length < count && available.isNotEmpty) {
      var bestIndex = 0;
      var bestScore = -1.0;

      for (var i = 0; i < available.length; i++) {
        final candidate = available[i];
        final score = _minRgbDistanceSquared(candidate, selected);
        if (score > bestScore) {
          bestScore = score;
          bestIndex = i;
        }
      }

      selected.add(available.removeAt(bestIndex));
    }

    while (selected.length < count) {
      selected.add(_colorFromOverflowIndex(selected.length));
    }

    return selected;
  }

  double _minRgbDistanceSquared(Color color, List<Color> selected) {
    var minDistance = double.infinity;

    for (final existing in selected) {
      final dr = color.red - existing.red;
      final dg = color.green - existing.green;
      final db = color.blue - existing.blue;
      final distance = (dr * dr + dg * dg + db * db).toDouble();
      if (distance < minDistance) {
        minDistance = distance;
      }
    }

    return minDistance;
  }

  static List<Color> _buildRouteColorPalette() {
    const colorCount = 40;
    const hueStep = 360.0 / colorCount;
    const leap = 7; // Coprime with 40 to maximize hue separation early on.

    final colors = <Color>[];
    for (var i = 0; i < colorCount; i++) {
      final wheelIndex = (i * leap) % colorCount;
      final hue = wheelIndex * hueStep;
      const saturation = 0.82;
      final lightness = i.isEven ? 0.48 : 0.56;
      colors.add(HSLColor.fromAHSL(1.0, hue, saturation, lightness).toColor());
    }
    return colors;
  }

  Color _colorFromOverflowIndex(int index) {
    final hue = (index * 137.508) % 360;
    final saturation = index.isEven ? 0.72 : 0.64;
    final lightness = index % 3 == 0 ? 0.47 : 0.52;
    final hsl = HSLColor.fromAHSL(1.0, hue, saturation, lightness);
    return hsl.toColor();
  }

  List<RouteStopAnchor> _filterIndoorJitterStops(List<RouteStopAnchor> stops) {
    if (stops.length <= 2) return stops;

    final filtered = <RouteStopAnchor>[stops.first];

    for (var i = 1; i < stops.length; i++) {
      final prev = filtered.last;
      final current = stops[i];
      final prevPoint = LatLng(prev.lat, prev.lon);
      final currentPoint = LatLng(current.lat, current.lon);

      // Deduplicate exact identical coordinates even for protected stops.
      if (_isSameCoord(prevPoint, currentPoint)) {
        continue;
      }

      // Never drop protected stops (First Call, GPS Transactions, Last Call)
      // to indoor jitter filtering.
      if (current.isProtected || i == stops.length - 1) {
        filtered.add(current);
        continue;
      }

      final dist = RoutingService.haversineMeters(prevPoint, currentPoint);
      // Suppress indoor micro-bouncing (< 50m) for non-protected checkpoints.
      if (dist < 50.0) {
        continue;
      }

      filtered.add(current);
    }

    return filtered;
  }

  List<RouteStopAnchor> _filterTeleportSpikeStops(List<RouteStopAnchor> stops) {
    if (stops.length <= 2) return stops;

    final result = <RouteStopAnchor>[stops.first];

    for (var i = 1; i < stops.length - 1; i++) {
      final prev = result.last;
      final current = stops[i];
      final next = stops[i + 1];

      final prevPoint = LatLng(prev.lat, prev.lon);
      final currentPoint = LatLng(current.lat, current.lon);
      final nextPoint = LatLng(next.lat, next.lon);

      final distPrevCurrent =
          RoutingService.haversineMeters(prevPoint, currentPoint);
      final distCurrentNext =
          RoutingService.haversineMeters(currentPoint, nextPoint);
      final distPrevNext =
          RoutingService.haversineMeters(prevPoint, nextPoint);

      // If current point is >25km away from both prev and next, but prev and
      // next are <15km apart, it's an isolated V-shaped teleport spike.
      if (distPrevCurrent > 25000 &&
          distCurrentNext > 25000 &&
          distPrevNext < 15000) {
        developer.log(
          '[RouteProvider] Filtered V-shaped teleport spike stop at ($currentPoint)',
        );
        continue;
      }

      result.add(current);
    }

    result.add(stops.last);
    return result;
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void clear() {
    _routes = [];
    _routePolylines = {};
    _approximatePolylines.clear();
    _salesmanRouteColors.clear();
    notifyListeners();
  }
}

class RouteRealignResult {
  final int totalRoutes;
  final int roadAlignedRoutes;
  final int fallbackRoutes;
  final bool isSingleRoute;

  const RouteRealignResult({
    required this.totalRoutes,
    required this.roadAlignedRoutes,
    required this.fallbackRoutes,
    this.isSingleRoute = false,
  });
}
