import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:math' as math;
import 'package:compact_sales_monitoring/models/transaction_model.dart';

class DataUsageEntry {
  final String appName;
  final double usageMB;
  final double percentage;

  DataUsageEntry({
    required this.appName,
    required this.usageMB,
    required this.percentage,
  });

  factory DataUsageEntry.fromMap(Map<String, dynamic> data) {
    return DataUsageEntry(
      appName: data['appName'] as String? ?? 'Unknown',
      usageMB: (data['usageMB'] as num?)?.toDouble() ?? 0.0,
      percentage: (data['index'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'appName': appName,
      'usageMB': usageMB,
      'index': percentage,
    };
  }
}

class RoutePoint {
  final double lat;
  final double lon;
  final String imageUrl;
  final DateTime timestamp;
  
  // Telemetry & Data Usage
  final String? productName;
  final String? modelName;
  final String? serialNumber;
  final String? uuid;
  final int? batteryLevel;
  final String? appVersion;
  final List<DataUsageEntry>? mobileDataUsage;
  final List<DataUsageEntry>? wifiDataUsage;

  RoutePoint({
    required this.lat,
    required this.lon,
    required this.imageUrl,
    required this.timestamp,
    this.productName,
    this.modelName,
    this.serialNumber,
    this.uuid,
    this.batteryLevel,
    this.appVersion,
    this.mobileDataUsage,
    this.wifiDataUsage,
  });

  factory RoutePoint.fromMap(Map<String, dynamic> data) {
    return RoutePoint(
      lat: (data['lat'] as num?)?.toDouble() ?? 0.0,
      lon: (data['lon'] as num?)?.toDouble() ?? 0.0,
      imageUrl: data['imageUrl'] as String? ?? '',
      timestamp: (data['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now(),
      productName: data['productName'] as String?,
      modelName: data['modelName'] as String?,
      serialNumber: data['serialNumber'] as String?,
      uuid: data['uuid'] as String?,
      batteryLevel: data['batteryLevel'] as int?,
      appVersion: data['appVersion'] as String?,
      mobileDataUsage: (data['mobileDataUsage'] as List<dynamic>?)
          ?.map((e) => DataUsageEntry.fromMap(e as Map<String, dynamic>))
          .toList(),
      wifiDataUsage: (data['wifiDataUsage'] as List<dynamic>?)
          ?.map((e) => DataUsageEntry.fromMap(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'lat': lat,
      'lon': lon,
      'imageUrl': imageUrl,
      'timestamp': timestamp,
      if (productName != null) 'productName': productName,
      if (modelName != null) 'modelName': modelName,
      if (serialNumber != null) 'serialNumber': serialNumber,
      if (uuid != null) 'uuid': uuid,
      if (batteryLevel != null) 'batteryLevel': batteryLevel,
      if (appVersion != null) 'appVersion': appVersion,
      if (mobileDataUsage != null)
        'mobileDataUsage': mobileDataUsage!.map((e) => e.toMap()).toList(),
      if (wifiDataUsage != null)
        'wifiDataUsage': wifiDataUsage!.map((e) => e.toMap()).toList(),
    };
  }
}

class RouteCheckpoint {
  final double lat;
  final double lon;
  final DateTime timestamp;
  final int? batteryLevel;
  final bool? isMobileDataOn;
  final bool? isWifiOn;

  RouteCheckpoint({
    required this.lat,
    required this.lon,
    required this.timestamp,
    this.batteryLevel,
    this.isMobileDataOn,
    this.isWifiOn,
  });

  factory RouteCheckpoint.fromMap(Map<String, dynamic> data) {
    return RouteCheckpoint(
      lat: (data['lat'] as num?)?.toDouble() ?? 0.0,
      lon: (data['lon'] as num?)?.toDouble() ?? 0.0,
      timestamp: (data['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now(),
      batteryLevel: data['batteryLevel'] as int?,
      isMobileDataOn: data['isMobileDataOn'] as bool?,
      isWifiOn: data['isWifiOn'] as bool?,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'lat': lat, 
      'lon': lon, 
      'timestamp': timestamp,
      if (batteryLevel != null) 'batteryLevel': batteryLevel,
      if (isMobileDataOn != null) 'isMobileDataOn': isMobileDataOn,
      if (isWifiOn != null) 'isWifiOn': isWifiOn,
    };
  }
}

class CachedPolylinePoint {
  final double lat;
  final double lon;
  final DateTime? timestamp;

  const CachedPolylinePoint({
    required this.lat,
    required this.lon,
    this.timestamp,
  });

  factory CachedPolylinePoint.fromMap(Map<String, dynamic> data) {
    return CachedPolylinePoint(
      lat: (data['lat'] as num?)?.toDouble() ?? 0.0,
      lon: (data['lon'] as num?)?.toDouble() ?? 0.0,
      timestamp: (data['timestamp'] as Timestamp?)?.toDate(),
    );
  }

  Map<String, dynamic> toMap() => {
    'lat': lat,
    'lon': lon,
    if (timestamp != null) 'timestamp': timestamp,
  };
}

enum RouteStopKind { firstCall, checkpoint, transaction, lastCall }

/// A single chronological GPS stop along a [SalesRoute] (First Call, Checkpoint,
/// GPS-captured Transaction, or Last Call).
class RouteStopAnchor {
  final double lat;
  final double lon;
  final DateTime timestamp;
  final RouteStopKind kind;

  const RouteStopAnchor({
    required this.lat,
    required this.lon,
    required this.timestamp,
    required this.kind,
  });

  /// First Call, GPS-captured Transactions, and Last Call are protected stops
  /// that must never be dropped by indoor jitter filtering or checkpoint
  /// downsampling.
  bool get isProtected => kind != RouteStopKind.checkpoint;
}

class SalesRoute {
  final String routeId;
  final String salesmanId;
  final String supervisorId;
  final String date; // YYYY-MM-DD format
  final RoutePoint first;
  final RoutePoint last;
  final bool hasFirstCall;
  final bool hasLastCall;
  final List<RouteCheckpoint> checkpoints;
  final List<RouteTransaction> transactions;
  /// Number of duplicate entries collapsed when parsing `transactions` from
  /// Firestore (0 when the underlying route document is clean).
  final int rawDuplicateTransactionCount;
  final List<CachedPolylinePoint> cachedPolyline;
  final bool cachedPolylineApproximate;
  final bool hasCachedPolylineApproximateFlag;
  final double? distance;
  final bool firstRetakeRequested;
  final bool firstRetakeApproved;
  final bool lastRetakeRequested;
  final bool lastRetakeApproved;

  SalesRoute({
    required this.routeId,
    required this.salesmanId,
    required this.supervisorId,
    required this.date,
    required this.first,
    required this.last,
    this.hasFirstCall = true,
    this.hasLastCall = true,
    this.checkpoints = const [],
    this.transactions = const [],
    this.rawDuplicateTransactionCount = 0,
    this.cachedPolyline = const [],
    this.cachedPolylineApproximate = false,
    this.hasCachedPolylineApproximateFlag = false,
    this.distance,
    this.firstRetakeRequested = false,
    this.firstRetakeApproved = false,
    this.lastRetakeRequested = false,
    this.lastRetakeApproved = false,
  });

  factory SalesRoute.fromMap(
    Map<String, dynamic> data, {
    required String routeId,
  }) {
    final routeDate = data['date'] as String? ?? '';
    final parsedTransactions = ((data['transactions'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(RouteTransaction.fromMap)
        .where((tx) {
          if (routeDate.isEmpty || tx.routeDate.isEmpty) return true;
          return tx.routeDate == routeDate;
        })
        .toList();
    final dedupedTransactions = RouteTransaction.deduplicate(parsedTransactions)
      ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
    final duplicateCount =
        (parsedTransactions.length - dedupedTransactions.length).clamp(0, 999999);

    return SalesRoute(
      routeId: routeId,
      salesmanId: data['salesmanId'] as String? ?? '',
      supervisorId: data['supervisorId'] as String? ?? '',
      date: routeDate,
      first: RoutePoint.fromMap(data['first'] as Map<String, dynamic>? ?? {}),
      last: RoutePoint.fromMap(data['last'] as Map<String, dynamic>? ?? {}),
      hasFirstCall: data['hasFirstCall'] as bool? ?? true,
      hasLastCall: data['hasLastCall'] as bool? ?? true,
      checkpoints:
          ((data['checkpoints'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(RouteCheckpoint.fromMap)
              .where((cp) {
                if (routeDate.isEmpty) return true;
                final cpDateStr =
                    "${cp.timestamp.year.toString().padLeft(4, '0')}-${cp.timestamp.month.toString().padLeft(2, '0')}-${cp.timestamp.day.toString().padLeft(2, '0')}";
                return cpDateStr == routeDate;
              })
              .toList()
            ..sort((a, b) => a.timestamp.compareTo(b.timestamp)),
      transactions: dedupedTransactions,
      rawDuplicateTransactionCount: duplicateCount,
      cachedPolyline: ((data['cachedPolyline'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(CachedPolylinePoint.fromMap)
          .toList(),
      cachedPolylineApproximate:
          data['cachedPolylineApproximate'] as bool? ?? false,
      hasCachedPolylineApproximateFlag: data.containsKey(
        'cachedPolylineApproximate',
      ),
      distance: (data['distance'] as num?)?.toDouble(),
      firstRetakeRequested: data['firstRetakeRequested'] as bool? ?? false,
      firstRetakeApproved: data['firstRetakeApproved'] as bool? ?? false,
      lastRetakeRequested: data['lastRetakeRequested'] as bool? ?? false,
      lastRetakeApproved: data['lastRetakeApproved'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'salesmanId': salesmanId,
      'supervisorId': supervisorId,
      'date': date,
      'first': first.toMap(),
      'last': last.toMap(),
      'hasFirstCall': hasFirstCall,
      'hasLastCall': hasLastCall,
      'checkpoints': checkpoints
          .map((checkpoint) => checkpoint.toMap())
          .toList(),
      'transactions': transactions
          .map((tx) => tx.toFirestoreMap())
          .toList(),
      'cachedPolyline': cachedPolyline.map((p) => p.toMap()).toList(),
      'cachedPolylineApproximate': cachedPolylineApproximate,
      'distance': distance,
      'firstRetakeRequested': firstRetakeRequested,
      'firstRetakeApproved': firstRetakeApproved,
      'lastRetakeRequested': lastRetakeRequested,
      'lastRetakeApproved': lastRetakeApproved,
    };
  }

  late final List<RouteCheckpoint> sortedCheckpoints = _computeSortedCheckpoints();

  late final List<RouteTransaction> sortedTransactions = _computeSortedTransactions();

  List<RouteTransaction> _computeSortedTransactions() {
    final ordered = transactions.where((tx) {
      if (date.isEmpty || tx.routeDate.isEmpty) return true;
      return tx.routeDate == date;
    }).toList();
    ordered.sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
    return List.unmodifiable(ordered);
  }

  List<RouteCheckpoint> _computeSortedCheckpoints() {
    final ordered = checkpoints.where((cp) {
      if (date.isEmpty) return true;
      final cpDateStr =
          "${cp.timestamp.year.toString().padLeft(4, '0')}-${cp.timestamp.month.toString().padLeft(2, '0')}-${cp.timestamp.day.toString().padLeft(2, '0')}";
      return cpDateStr == date;
    }).toList();
    ordered.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return List.unmodifiable(ordered);
  }

  /// Builds the chronological sequence of GPS stops along this route:
  /// `First Call` → interleaved `Checkpoints` + GPS-captured `Transactions`
  /// (strictly sorted by timestamp) → `Last Call`.
  ///
  /// Manual/imported transactions and stops without valid GPS coordinates
  /// `(0.0, 0.0)` are excluded. When [maxCheckpoints] is provided, only
  /// checkpoints are evenly downsampled — transactions are never dropped.
  List<RouteStopAnchor> buildChronologicalStops({int? maxCheckpoints}) {
    bool hasCoords(double lat, double lon) => lat != 0.0 || lon != 0.0;

    final stops = <RouteStopAnchor>[];

    if (hasFirstCall && hasCoords(first.lat, first.lon)) {
      stops.add(
        RouteStopAnchor(
          lat: first.lat,
          lon: first.lon,
          timestamp: first.timestamp,
          kind: RouteStopKind.firstCall,
        ),
      );
    }

    final validCheckpoints = sortedCheckpoints
        .where((cp) => hasCoords(cp.lat, cp.lon))
        .toList();

    final List<RouteCheckpoint> effectiveCheckpoints;
    if (maxCheckpoints != null &&
        maxCheckpoints > 0 &&
        validCheckpoints.length > maxCheckpoints) {
      final step = (validCheckpoints.length / maxCheckpoints).ceil();
      effectiveCheckpoints = <RouteCheckpoint>[];
      for (var i = 0; i < validCheckpoints.length; i += step) {
        effectiveCheckpoints.add(validCheckpoints[i]);
      }
      if (effectiveCheckpoints.last != validCheckpoints.last) {
        effectiveCheckpoints.add(validCheckpoints.last);
      }
    } else {
      effectiveCheckpoints = validCheckpoints;
    }

    final middleStops = <({RouteStopAnchor anchor, int order})>[];
    var orderCounter = 0;

    for (final cp in effectiveCheckpoints) {
      middleStops.add((
        anchor: RouteStopAnchor(
          lat: cp.lat,
          lon: cp.lon,
          timestamp: cp.timestamp,
          kind: RouteStopKind.checkpoint,
        ),
        order: orderCounter++,
      ));
    }

    for (final tx in sortedTransactions) {
      if (tx.isManual || tx.isImported || !tx.hasValidLocation) {
        continue;
      }
      middleStops.add((
        anchor: RouteStopAnchor(
          lat: tx.lat,
          lon: tx.lon,
          timestamp: tx.capturedAt,
          kind: RouteStopKind.transaction,
        ),
        order: orderCounter++,
      ));
    }

    middleStops.sort((a, b) {
      final cmp = a.anchor.timestamp.compareTo(b.anchor.timestamp);
      if (cmp != 0) return cmp;
      return a.order.compareTo(b.order);
    });

    for (final entry in middleStops) {
      stops.add(entry.anchor);
    }

    if (hasLastCall && hasCoords(last.lat, last.lon)) {
      stops.add(
        RouteStopAnchor(
          lat: last.lat,
          lon: last.lon,
          timestamp: last.timestamp,
          kind: RouteStopKind.lastCall,
        ),
      );
    }

    return stops;
  }

  // Point-to-point great-circle distance sum across chronological stops
  // (First Call, interleaved Checkpoints & GPS Transactions, and Last Call).
  double get estimatedDistanceKm {
    if (!hasFirstCall) return 0.0;

    final stops = buildChronologicalStops();
    if (stops.length < 2) return 0.0;

    double totalDistance = 0.0;
    for (int i = 0; i < stops.length - 1; i++) {
      totalDistance += _haversineKm(
        stops[i].lat,
        stops[i].lon,
        stops[i + 1].lat,
        stops[i + 1].lon,
      );
    }

    return totalDistance;
  }

  // Prefer stored distance when available, otherwise use computed estimate.
  double get distanceKm => distance ?? estimatedDistanceKm;

  // Downsample checkpoints for map marker rendering when route has thousands of points
  late final List<RouteCheckpoint> downsampledMapCheckpoints =
      _computeDownsampledMapCheckpoints();

  List<RouteCheckpoint> _computeDownsampledMapCheckpoints() {
    final sorted = sortedCheckpoints;
    if (sorted.length <= 150) return sorted;
    final step = (sorted.length / 150).ceil();
    final result = <RouteCheckpoint>[];
    for (var i = 0; i < sorted.length; i += step) {
      result.add(sorted[i]);
    }
    if (sorted.isNotEmpty && result.last != sorted.last) {
      result.add(sorted.last);
    }
    return List.unmodifiable(result);
  }

  static double _haversineKm(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const earthRadiusKm = 6371.0;
    final dLat = _toRadians(lat2 - lat1);
    final dLon = _toRadians(lon2 - lon1);

    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRadians(lat1)) *
            math.cos(_toRadians(lat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));

    return earthRadiusKm * c;
  }

  static double _toRadians(double degrees) => degrees * (math.pi / 180);
}
