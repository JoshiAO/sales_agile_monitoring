import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/services/transaction_storage_service.dart';

/// Durable local snapshot of a salesman's call session for a single date (`YYYY-MM-DD`).
/// Stored in `appDocs/offline_sync/sessions.json` under an exclusive OS file lock so
/// Main, Background, and PDF Overlay Flutter engines always see identical active-call state.
class OfflineSessionRecord {
  final String date;
  final String routeId;
  final String salesmanId;
  final bool hasFirstCall;
  final DateTime? firstCallAt;
  final double? firstLat;
  final double? firstLon;
  final String? firstImageUrl;
  final String? firstLocalImagePath;
  final bool firstCallSynced;
  final bool hasLastCall;
  final DateTime? lastCallAt;
  final double? lastLat;
  final double? lastLon;
  final String? lastImageUrl;
  final String? lastLocalImagePath;
  final bool lastCallSynced;
  final DateTime updatedAt;

  const OfflineSessionRecord({
    required this.date,
    required this.routeId,
    required this.salesmanId,
    required this.hasFirstCall,
    this.firstCallAt,
    this.firstLat,
    this.firstLon,
    this.firstImageUrl,
    this.firstLocalImagePath,
    this.firstCallSynced = false,
    this.hasLastCall = false,
    this.lastCallAt,
    this.lastLat,
    this.lastLon,
    this.lastImageUrl,
    this.lastLocalImagePath,
    this.lastCallSynced = false,
    required this.updatedAt,
  });

  /// Strict active-call rule: active ONLY after First Call (online or offline)
  /// and BEFORE Last Call (online or offline).
  bool get isActiveCall => hasFirstCall && !hasLastCall;

  RoutePoint? toFirstRoutePoint() {
    if (!hasFirstCall || firstCallAt == null) return null;
    return RoutePoint(
      lat: firstLat ?? 0.0,
      lon: firstLon ?? 0.0,
      imageUrl: firstImageUrl ?? '',
      timestamp: firstCallAt!,
    );
  }

  RoutePoint? toLastRoutePoint() {
    if (!hasLastCall || lastCallAt == null) return null;
    return RoutePoint(
      lat: lastLat ?? 0.0,
      lon: lastLon ?? 0.0,
      imageUrl: lastImageUrl ?? '',
      timestamp: lastCallAt!,
    );
  }

  OfflineSessionRecord copyWith({
    String? date,
    String? routeId,
    String? salesmanId,
    bool? hasFirstCall,
    DateTime? firstCallAt,
    double? firstLat,
    double? firstLon,
    String? firstImageUrl,
    String? firstLocalImagePath,
    bool? firstCallSynced,
    bool? hasLastCall,
    DateTime? lastCallAt,
    double? lastLat,
    double? lastLon,
    String? lastImageUrl,
    String? lastLocalImagePath,
    bool? lastCallSynced,
    DateTime? updatedAt,
  }) {
    return OfflineSessionRecord(
      date: date ?? this.date,
      routeId: routeId ?? this.routeId,
      salesmanId: salesmanId ?? this.salesmanId,
      hasFirstCall: hasFirstCall ?? this.hasFirstCall,
      firstCallAt: firstCallAt ?? this.firstCallAt,
      firstLat: firstLat ?? this.firstLat,
      firstLon: firstLon ?? this.firstLon,
      firstImageUrl: firstImageUrl ?? this.firstImageUrl,
      firstLocalImagePath: firstLocalImagePath ?? this.firstLocalImagePath,
      firstCallSynced: firstCallSynced ?? this.firstCallSynced,
      hasLastCall: hasLastCall ?? this.hasLastCall,
      lastCallAt: lastCallAt ?? this.lastCallAt,
      lastLat: lastLat ?? this.lastLat,
      lastLon: lastLon ?? this.lastLon,
      lastImageUrl: lastImageUrl ?? this.lastImageUrl,
      lastLocalImagePath: lastLocalImagePath ?? this.lastLocalImagePath,
      lastCallSynced: lastCallSynced ?? this.lastCallSynced,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'date': date,
    'routeId': routeId,
    'salesmanId': salesmanId,
    'hasFirstCall': hasFirstCall,
    'firstCallAtMs': firstCallAt?.millisecondsSinceEpoch,
    'firstLat': firstLat,
    'firstLon': firstLon,
    'firstImageUrl': firstImageUrl,
    'firstLocalImagePath': firstLocalImagePath,
    'firstCallSynced': firstCallSynced,
    'hasLastCall': hasLastCall,
    'lastCallAtMs': lastCallAt?.millisecondsSinceEpoch,
    'lastLat': lastLat,
    'lastLon': lastLon,
    'lastImageUrl': lastImageUrl,
    'lastLocalImagePath': lastLocalImagePath,
    'lastCallSynced': lastCallSynced,
    'updatedAtMs': updatedAt.millisecondsSinceEpoch,
  };

  factory OfflineSessionRecord.fromJson(Map<String, dynamic> json) {
    DateTime? parseMs(dynamic val) {
      if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
      if (val is String) return DateTime.tryParse(val);
      return null;
    }

    return OfflineSessionRecord(
      date: (json['date'] as String? ?? '').trim(),
      routeId: (json['routeId'] as String? ?? '').trim(),
      salesmanId: (json['salesmanId'] as String? ?? '').trim(),
      hasFirstCall: json['hasFirstCall'] == true,
      firstCallAt: parseMs(json['firstCallAtMs']),
      firstLat: (json['firstLat'] as num?)?.toDouble(),
      firstLon: (json['firstLon'] as num?)?.toDouble(),
      firstImageUrl: json['firstImageUrl'] as String?,
      firstLocalImagePath: json['firstLocalImagePath'] as String?,
      firstCallSynced: json['firstCallSynced'] == true,
      hasLastCall: json['hasLastCall'] == true,
      lastCallAt: parseMs(json['lastCallAtMs']),
      lastLat: (json['lastLat'] as num?)?.toDouble(),
      lastLon: (json['lastLon'] as num?)?.toDouble(),
      lastImageUrl: json['lastImageUrl'] as String?,
      lastLocalImagePath: json['lastLocalImagePath'] as String?,
      lastCallSynced: json['lastCallSynced'] == true,
      updatedAt: parseMs(json['updatedAtMs']) ?? DateTime.now(),
    );
  }
}

/// Durable queued First Call or Last Call waiting for internet upload.
class PendingOfflineCall {
  final String routeId;
  final String salesmanId;
  final String supervisorId;
  final String? companyId;
  final String date;
  final bool isFirst;
  final String? localImagePath;
  final String? stampedLocalImagePath;
  final String? uploadedImageUrl;
  final String timestamp;
  final int locationTimeMs;
  final double lat;
  final double lon;
  final String? productName;
  final String? modelName;
  final String? serialNumber;
  final String? uuid;
  final int? batteryLevel;
  final String? appVersion;
  final List<Map<String, dynamic>>? mobileDataUsage;
  final List<Map<String, dynamic>>? wifiDataUsage;
  final int attempts;
  final String? lastError;
  final int? lastAttemptAtMs;

  const PendingOfflineCall({
    required this.routeId,
    required this.salesmanId,
    required this.supervisorId,
    this.companyId,
    required this.date,
    required this.isFirst,
    this.localImagePath,
    this.stampedLocalImagePath,
    this.uploadedImageUrl,
    required this.timestamp,
    required this.locationTimeMs,
    required this.lat,
    required this.lon,
    this.productName,
    this.modelName,
    this.serialNumber,
    this.uuid,
    this.batteryLevel,
    this.appVersion,
    this.mobileDataUsage,
    this.wifiDataUsage,
    this.attempts = 0,
    this.lastError,
    this.lastAttemptAtMs,
  });

  String get queueKey => '${date}_${isFirst ? 'first' : 'last'}';

  DateTime get locationTime =>
      DateTime.fromMillisecondsSinceEpoch(locationTimeMs);

  RoutePoint toRoutePoint({String? overrideImageUrl}) {
    return RoutePoint(
      lat: lat,
      lon: lon,
      imageUrl: overrideImageUrl ?? uploadedImageUrl ?? '',
      timestamp: locationTime,
      productName: productName,
      modelName: modelName,
      serialNumber: serialNumber,
      uuid: uuid,
      batteryLevel: batteryLevel,
      appVersion: appVersion,
      mobileDataUsage: mobileDataUsage
          ?.map((e) => DataUsageEntry.fromMap(e))
          .toList(),
      wifiDataUsage: wifiDataUsage
          ?.map((e) => DataUsageEntry.fromMap(e))
          .toList(),
    );
  }

  PendingOfflineCall copyWith({
    String? routeId,
    String? uploadedImageUrl,
    int? attempts,
    String? lastError,
    int? lastAttemptAtMs,
  }) {
    return PendingOfflineCall(
      routeId: routeId ?? this.routeId,
      salesmanId: salesmanId,
      supervisorId: supervisorId,
      companyId: companyId,
      date: date,
      isFirst: isFirst,
      localImagePath: localImagePath,
      stampedLocalImagePath: stampedLocalImagePath,
      uploadedImageUrl: uploadedImageUrl ?? this.uploadedImageUrl,
      timestamp: timestamp,
      locationTimeMs: locationTimeMs,
      lat: lat,
      lon: lon,
      productName: productName,
      modelName: modelName,
      serialNumber: serialNumber,
      uuid: uuid,
      batteryLevel: batteryLevel,
      appVersion: appVersion,
      mobileDataUsage: mobileDataUsage,
      wifiDataUsage: wifiDataUsage,
      attempts: attempts ?? this.attempts,
      lastError: lastError ?? this.lastError,
      lastAttemptAtMs: lastAttemptAtMs ?? this.lastAttemptAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'routeId': routeId,
    'salesmanId': salesmanId,
    'supervisorId': supervisorId,
    if (companyId != null) 'companyId': companyId,
    'date': date,
    'isFirst': isFirst,
    if (localImagePath != null) 'localImagePath': localImagePath,
    if (stampedLocalImagePath != null)
      'stampedLocalImagePath': stampedLocalImagePath,
    if (uploadedImageUrl != null && uploadedImageUrl!.isNotEmpty)
      'uploadedImageUrl': uploadedImageUrl,
    'timestamp': timestamp,
    'locationTime': locationTimeMs,
    'lat': lat,
    'lon': lon,
    if (productName != null) 'productName': productName,
    if (modelName != null) 'modelName': modelName,
    if (serialNumber != null) 'serialNumber': serialNumber,
    if (uuid != null) 'uuid': uuid,
    if (batteryLevel != null) 'batteryLevel': batteryLevel,
    if (appVersion != null) 'appVersion': appVersion,
    if (mobileDataUsage != null) 'mobileDataUsage': mobileDataUsage,
    if (wifiDataUsage != null) 'wifiDataUsage': wifiDataUsage,
    'attempts': attempts,
    if (lastError != null) 'lastError': lastError,
    if (lastAttemptAtMs != null) 'lastAttemptAtMs': lastAttemptAtMs,
  };

  factory PendingOfflineCall.fromJson(
    Map<String, dynamic> json, {
    bool defaultIsFirst = true,
  }) {
    List<Map<String, dynamic>>? parseUsage(dynamic raw) {
      if (raw is! List) return null;
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    final locMs = (json['locationTime'] as num?)?.toInt() ??
        (json['locationTimeMs'] as num?)?.toInt() ??
        DateTime.tryParse(json['timestamp'] as String? ?? '')
            ?.millisecondsSinceEpoch ??
        DateTime.now().millisecondsSinceEpoch;

    return PendingOfflineCall(
      routeId: (json['routeId'] as String? ?? '').trim(),
      salesmanId: (json['salesmanId'] as String? ?? '').trim(),
      supervisorId: (json['supervisorId'] as String? ?? '').trim(),
      companyId: json['companyId'] as String?,
      date: (json['date'] as String? ?? '').trim(),
      isFirst: json['isFirst'] is bool
          ? json['isFirst'] as bool
          : defaultIsFirst,
      localImagePath: json['localImagePath'] as String?,
      stampedLocalImagePath: json['stampedLocalImagePath'] as String?,
      uploadedImageUrl: json['uploadedImageUrl'] as String?,
      timestamp: (json['timestamp'] as String?) ??
          DateTime.fromMillisecondsSinceEpoch(locMs).toIso8601String(),
      locationTimeMs: locMs,
      lat: (json['lat'] as num?)?.toDouble() ?? 0.0,
      lon: (json['lon'] as num?)?.toDouble() ?? 0.0,
      productName: json['productName'] as String?,
      modelName: json['modelName'] as String?,
      serialNumber: json['serialNumber'] as String?,
      uuid: json['uuid'] as String?,
      batteryLevel: (json['batteryLevel'] as num?)?.toInt(),
      appVersion: json['appVersion'] as String?,
      mobileDataUsage: parseUsage(json['mobileDataUsage']),
      wifiDataUsage: parseUsage(json['wifiDataUsage']),
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      lastError: json['lastError'] as String?,
      lastAttemptAtMs: (json['lastAttemptAtMs'] as num?)?.toInt(),
    );
  }
}

/// Durable queued GPS checkpoint waiting for chunked upload.
class QueuedOfflineCheckpoint {
  final String routeId;
  final String routeDate;
  final double lat;
  final double lon;
  final int timestampMs;
  final int? batteryLevel;
  final bool? isMobileDataOn;
  final bool? isWifiOn;

  const QueuedOfflineCheckpoint({
    required this.routeId,
    required this.routeDate,
    required this.lat,
    required this.lon,
    required this.timestampMs,
    this.batteryLevel,
    this.isMobileDataOn,
    this.isWifiOn,
  });

  DateTime get timestamp => DateTime.fromMillisecondsSinceEpoch(timestampMs);

  RouteCheckpoint toRouteCheckpoint() => RouteCheckpoint(
    lat: lat,
    lon: lon,
    timestamp: timestamp,
    batteryLevel: batteryLevel,
    isMobileDataOn: isMobileDataOn,
    isWifiOn: isWifiOn,
  );

  QueuedOfflineCheckpoint copyWith({String? routeId}) =>
      QueuedOfflineCheckpoint(
        routeId: routeId ?? this.routeId,
        routeDate: routeDate,
        lat: lat,
        lon: lon,
        timestampMs: timestampMs,
        batteryLevel: batteryLevel,
        isMobileDataOn: isMobileDataOn,
        isWifiOn: isWifiOn,
      );

  Map<String, dynamic> toJson() => {
    'routeId': routeId,
    'routeDate': routeDate,
    'lat': lat,
    'lon': lon,
    'timestamp': timestampMs,
    if (batteryLevel != null) 'batteryLevel': batteryLevel,
    if (isMobileDataOn != null) 'isMobileDataOn': isMobileDataOn,
    if (isWifiOn != null) 'isWifiOn': isWifiOn,
  };

  factory QueuedOfflineCheckpoint.fromJson(Map<String, dynamic> json) {
    final tsMs = (json['timestamp'] as num).toInt();
    final cpDate = DateFormat('yyyy-MM-dd').format(
      DateTime.fromMillisecondsSinceEpoch(tsMs),
    );
    return QueuedOfflineCheckpoint(
      routeId: (json['routeId'] as String? ?? '').trim(),
      routeDate: (json['routeDate'] as String?)?.trim().isNotEmpty == true
          ? (json['routeDate'] as String).trim()
          : cpDate,
      lat: (json['lat'] as num).toDouble(),
      lon: (json['lon'] as num).toDouble(),
      timestampMs: tsMs,
      batteryLevel: (json['batteryLevel'] as num?)?.toInt(),
      isMobileDataOn: json['isMobileDataOn'] as bool?,
      isWifiOn: json['isWifiOn'] as bool?,
    );
  }
}

/// Summary of pending offline captures for a single calendar date (`YYYY-MM-DD`).
class OfflineDayPendingSummary {
  final String date;
  final String? routeId;
  final bool hasPendingFirstCall;
  final bool hasPendingLastCall;
  final int pendingCheckpointsCount;
  final int pendingTransactionsCount;
  final String? lastError;

  const OfflineDayPendingSummary({
    required this.date,
    this.routeId,
    required this.hasPendingFirstCall,
    required this.hasPendingLastCall,
    required this.pendingCheckpointsCount,
    required this.pendingTransactionsCount,
    this.lastError,
  });

  int get totalPendingItems =>
      (hasPendingFirstCall ? 1 : 0) +
      pendingCheckpointsCount +
      pendingTransactionsCount +
      (hasPendingLastCall ? 1 : 0);

  bool get hasAnythingPending => totalPendingItems > 0;
}

/// Aggregate snapshot of all pending offline captures across dates.
class OfflineRescueSummary {
  final List<OfflineDayPendingSummary> days;
  final DateTime? lastSyncAt;
  final String? lastSyncError;

  const OfflineRescueSummary({
    required this.days,
    this.lastSyncAt,
    this.lastSyncError,
  });

  int get totalPendingFirstCalls =>
      days.where((d) => d.hasPendingFirstCall).length;

  int get totalPendingLastCalls =>
      days.where((d) => d.hasPendingLastCall).length;

  int get totalPendingCheckpoints =>
      days.fold(0, (sum, d) => sum + d.pendingCheckpointsCount);

  int get totalPendingTransactions =>
      days.fold(0, (sum, d) => sum + d.pendingTransactionsCount);

  int get totalPendingItems =>
      days.fold(0, (sum, d) => sum + d.totalPendingItems);

  bool get hasAnythingPending => totalPendingItems > 0;
}

/// Durable, OS-file-locked local store for offline sessions, pending First/Last
/// Calls, and queued GPS checkpoints in `appDocs/offline_sync/`.
///
/// Survives Android "Clear Cache" and is strictly consistent across all three
/// Android Flutter engines (Main UI, Background Service, and PDF Overlay).
class OfflineRescueStorageService {
  static const String _legacyBatchPrefsKey = 'batched_checkpoints_v2';
  static const String _legacyQueuePrefsKey = 'pending_checkpoints_v1';
  static const String _legacyPendingFirstCallKey = 'pending_first_call_v2';
  static const String _metaLastSyncAtKey = 'offline_rescue_last_sync_at';
  static const String _metaLastSyncErrorKey = 'offline_rescue_last_sync_error';

  // In-isolate async mutex chain: guarantees concurrent async calls within the
  // same Flutter engine serialize cleanly before acquiring the OS file lock
  // (preventing POSIX per-process fcntl unlock hazards on Android).
  static Future<void> _isolateLockChain = Future<void>.value();

  final Future<Directory?> Function()? _baseDirProvider;
  final TransactionStorageService _transactionStorage;

  OfflineRescueStorageService({
    Future<Directory?> Function()? baseDirProvider,
    TransactionStorageService? transactionStorage,
  }) : _baseDirProvider = baseDirProvider,
       _transactionStorage = transactionStorage ?? TransactionStorageService();

  Future<Directory?> _storageDir() async {
    if (kIsWeb) return null;
    final baseDir = _baseDirProvider != null
        ? await _baseDirProvider()
        : await getApplicationDocumentsDirectory();
    if (baseDir == null) return null;
    final dir = Directory('${baseDir.path}/offline_sync');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Serializes read-modify-write cycles both within the current Dart isolate
  /// (via [_isolateLockChain]) and across Main, Background, and PDF Overlay
  /// isolates (via a non-truncating OS file lock with safe fallback).
  Future<T> _withFileLock<T>(Future<T> Function() action) async {
    if (kIsWeb) return action();

    final previous = _isolateLockChain;
    final gate = Completer<void>();
    _isolateLockChain = gate.future;
    await previous.catchError((_) {});

    try {
      final dir = await _storageDir();
      if (dir == null) return await action();

      RandomAccessFile? raf;
      var osLocked = false;
      try {
        final lockFile = File('${dir.path}/.rescue.lock');
        raf = await lockFile.open(mode: FileMode.append);
        await raf.lock(FileLock.blockingExclusive);
        osLocked = true;
      } catch (e) {
        // On some Android filesystems/emulators fcntl locking may fail; the
        // in-isolate mutex + atomic temp-file rename still protect writes safely.
        debugPrint('[OfflineRescueStorage] OS file lock fallback: $e');
      }

      try {
        return await action();
      } finally {
        if (raf != null) {
          if (osLocked) {
            try {
              await raf.unlock();
            } catch (_) {}
          }
          try {
            await raf.close();
          } catch (_) {}
        }
      }
    } finally {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  Future<void> _atomicWriteJson(File file, Object data) async {
    final encoded = jsonEncode(data);
    final uniqueId = DateTime.now().microsecondsSinceEpoch;
    final tmpFile = File('${file.path}.$uniqueId.tmp');
    await tmpFile.writeAsString(encoded, flush: true);
    await tmpFile.rename(file.path);
  }

  Future<Map<String, OfflineSessionRecord>> _readSessionsUnlocked() async {
    final dir = await _storageDir();
    if (dir == null) return <String, OfflineSessionRecord>{};
    final file = File('${dir.path}/sessions.json');
    if (!await file.exists()) return <String, OfflineSessionRecord>{};
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <String, OfflineSessionRecord>{};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, OfflineSessionRecord>{};
      final result = <String, OfflineSessionRecord>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          final rec = OfflineSessionRecord.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          if (rec.date.isNotEmpty) {
            result[rec.date] = rec;
          }
        }
      }
      return result;
    } catch (e) {
      debugPrint('[OfflineRescueStorage] Failed reading sessions.json: $e');
      return <String, OfflineSessionRecord>{};
    }
  }

  Future<void> _writeSessionsUnlocked(
    Map<String, OfflineSessionRecord> sessions,
  ) async {
    final dir = await _storageDir();
    if (dir == null) return;
    final file = File('${dir.path}/sessions.json');
    final payload = <String, dynamic>{
      for (final entry in sessions.entries) entry.key: entry.value.toJson(),
    };
    await _atomicWriteJson(file, payload);
  }

  Future<Map<String, PendingOfflineCall>> _readPendingCallsUnlocked() async {
    final dir = await _storageDir();
    if (dir == null) return <String, PendingOfflineCall>{};
    final file = File('${dir.path}/pending_calls.json');
    if (!await file.exists()) return <String, PendingOfflineCall>{};
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <String, PendingOfflineCall>{};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, PendingOfflineCall>{};
      final result = <String, PendingOfflineCall>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          final call = PendingOfflineCall.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          if (call.date.isNotEmpty && call.routeId.isNotEmpty) {
            result[call.queueKey] = call;
          }
        }
      }
      return result;
    } catch (e) {
      debugPrint('[OfflineRescueStorage] Failed reading pending_calls.json: $e');
      return <String, PendingOfflineCall>{};
    }
  }

  Future<void> _writePendingCallsUnlocked(
    Map<String, PendingOfflineCall> calls,
  ) async {
    final dir = await _storageDir();
    if (dir == null) return;
    final file = File('${dir.path}/pending_calls.json');
    final payload = <String, dynamic>{
      for (final entry in calls.entries) entry.key: entry.value.toJson(),
    };
    await _atomicWriteJson(file, payload);
  }

  Future<List<QueuedOfflineCheckpoint>> _readCheckpointsUnlocked() async {
    final dir = await _storageDir();
    if (dir == null) return <QueuedOfflineCheckpoint>[];
    final file = File('${dir.path}/pending_checkpoints.json');
    if (!await file.exists()) return <QueuedOfflineCheckpoint>[];
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <QueuedOfflineCheckpoint>[];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <QueuedOfflineCheckpoint>[];
      final list = <QueuedOfflineCheckpoint>[];
      for (final item in decoded) {
        if (item is Map) {
          try {
            list.add(
              QueuedOfflineCheckpoint.fromJson(Map<String, dynamic>.from(item)),
            );
          } catch (_) {}
        }
      }
      list.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
      return list;
    } catch (e) {
      debugPrint(
        '[OfflineRescueStorage] Failed reading pending_checkpoints.json: $e',
      );
      return <QueuedOfflineCheckpoint>[];
    }
  }

  Future<void> _writeCheckpointsUnlocked(
    List<QueuedOfflineCheckpoint> items,
  ) async {
    final dir = await _storageDir();
    if (dir == null) return;
    final file = File('${dir.path}/pending_checkpoints.json');
    await _atomicWriteJson(file, items.map((e) => e.toJson()).toList());
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Legacy SharedPreferences Migration
  // ─────────────────────────────────────────────────────────────────────────

  /// Seamlessly imports any legacy `SharedPreferences` pending First Call or
  /// queued checkpoints into the durable file-locked store so existing devices
  /// with stuck offline data are rescued immediately on upgrade.
  Future<void> migrateLegacySharedPreferences([
    SharedPreferences? providedPrefs,
  ]) async {
    if (kIsWeb) return;
    final prefs = providedPrefs ?? await SharedPreferences.getInstance();
    await prefs.reload();

    final legacyFirstRaw = prefs.getString(_legacyPendingFirstCallKey);
    final legacyBatch = prefs.getStringList(_legacyBatchPrefsKey) ?? const [];
    final legacyQueue = prefs.getStringList(_legacyQueuePrefsKey) ?? const [];
    final activeRouteId = prefs.getString('active_route_id');
    final routeStartStr = prefs.getString('route_start_time');
    final routeEndStr = prefs.getString('route_end_time');
    final firstLat = prefs.getDouble('first_point_lat');
    final firstLon = prefs.getDouble('first_point_lon');

    final hasAnythingLegacy =
        (legacyFirstRaw != null && legacyFirstRaw.isNotEmpty) ||
        legacyBatch.isNotEmpty ||
        legacyQueue.isNotEmpty ||
        (activeRouteId != null && activeRouteId.isNotEmpty && routeStartStr != null);

    if (!hasAnythingLegacy) return;

    await _withFileLock(() async {
      var sessionsChanged = false;
      var callsChanged = false;
      var cpsChanged = false;

      final sessions = await _readSessionsUnlocked();
      final calls = await _readPendingCallsUnlocked();
      final cps = await _readCheckpointsUnlocked();
      final existingCpKeys = <String>{
        for (final cp in cps) '${cp.routeDate}_${cp.timestampMs}',
      };

      // 1. Migrate legacy pending_first_call_v2
      if (legacyFirstRaw != null && legacyFirstRaw.isNotEmpty) {
        try {
          final map = jsonDecode(legacyFirstRaw) as Map<String, dynamic>;
          final call = PendingOfflineCall.fromJson(map, defaultIsFirst: true);
          if (call.date.isNotEmpty && call.routeId.isNotEmpty) {
            if (!calls.containsKey(call.queueKey)) {
              calls[call.queueKey] = call;
              callsChanged = true;
            }
            if (!sessions.containsKey(call.date)) {
              sessions[call.date] = OfflineSessionRecord(
                date: call.date,
                routeId: call.routeId,
                salesmanId: call.salesmanId,
                hasFirstCall: true,
                firstCallAt: call.locationTime,
                firstLat: call.lat,
                firstLon: call.lon,
                firstImageUrl: call.uploadedImageUrl,
                firstLocalImagePath:
                    call.stampedLocalImagePath ?? call.localImagePath,
                firstCallSynced: false,
                hasLastCall: false,
                updatedAt: DateTime.now(),
              );
              sessionsChanged = true;
            }
          }
        } catch (e) {
          debugPrint('[OfflineRescueStorage] Legacy first call migration error: $e');
        }
      }

      // 2. Ensure active session in SharedPreferences is mirrored in sessions.json
      if (activeRouteId != null &&
          activeRouteId.trim().isNotEmpty &&
          routeStartStr != null &&
          routeStartStr.trim().isNotEmpty) {
        final parsedStart = DateTime.tryParse(routeStartStr);
        if (parsedStart != null) {
          final startDate = DateFormat('yyyy-MM-dd').format(parsedStart);
          if (!sessions.containsKey(startDate)) {
            final parsedEnd =
                routeEndStr != null ? DateTime.tryParse(routeEndStr) : null;
            final endedSameDay = parsedEnd != null &&
                DateFormat('yyyy-MM-dd').format(parsedEnd) == startDate;
            sessions[startDate] = OfflineSessionRecord(
              date: startDate,
              routeId: activeRouteId.trim(),
              salesmanId: '',
              hasFirstCall: true,
              firstCallAt: parsedStart,
              firstLat: firstLat,
              firstLon: firstLon,
              firstCallSynced: !calls.containsKey('${startDate}_first'),
              hasLastCall: endedSameDay,
              lastCallAt: endedSameDay ? parsedEnd : null,
              lastCallSynced: endedSameDay && !calls.containsKey('${startDate}_last'),
              updatedAt: DateTime.now(),
            );
            sessionsChanged = true;
          }
        }
      }

      // 3. Migrate legacy batched_checkpoints_v2 and pending_checkpoints_v1
      for (final rawStr in [...legacyBatch, ...legacyQueue]) {
        try {
          final map = jsonDecode(rawStr) as Map<String, dynamic>;
          final cp = QueuedOfflineCheckpoint.fromJson(map);
          if (cp.routeId.isEmpty) continue;
          final cpDate = DateFormat('yyyy-MM-dd').format(cp.timestamp);
          if (cpDate != cp.routeDate) continue;
          final key = '${cp.routeDate}_${cp.timestampMs}';
          if (existingCpKeys.add(key)) {
            cps.add(cp);
            cpsChanged = true;
          }
        } catch (_) {}
      }

      if (sessionsChanged) {
        await _writeSessionsUnlocked(sessions);
      }
      if (callsChanged) {
        await _writePendingCallsUnlocked(calls);
      }
      if (cpsChanged) {
        cps.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
        await _writeCheckpointsUnlocked(cps);
      }
    });

    // Clear legacy SharedPreferences checkpoint lists once safely persisted to
    // disk so dual-write/duplicate replays cannot happen. Keep pending_first_call_v2
    // mirrored only while pending so legacy code reading prefs still sees it.
    if (legacyBatch.isNotEmpty) {
      await prefs.remove(_legacyBatchPrefsKey);
    }
    if (legacyQueue.isNotEmpty) {
      await prefs.remove(_legacyQueuePrefsKey);
    }
    await _syncLegacyPrefsPendingCount(prefs);
  }

  Future<void> _syncLegacyPrefsPendingCount([
    SharedPreferences? providedPrefs,
  ]) async {
    if (kIsWeb) return;
    try {
      final cps = await getPendingCheckpoints();
      final prefs = providedPrefs ?? await SharedPreferences.getInstance();
      await prefs.setInt('batch_pending_count', cps.length);
    } catch (_) {}
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Durable Active-Call Session State
  // ─────────────────────────────────────────────────────────────────────────

  Future<OfflineSessionRecord?> getSessionForDate(String date) async {
    if (kIsWeb) return null;
    return _withFileLock(() async {
      final sessions = await _readSessionsUnlocked();
      return sessions[date];
    });
  }

  Future<Map<String, OfflineSessionRecord>> getAllSessions() async {
    if (kIsWeb) return const {};
    return _withFileLock(() => _readSessionsUnlocked());
  }

  /// Records First Call in the durable cross-isolate session store immediately
  /// (before any permission dialogs or background service start).
  Future<OfflineSessionRecord> recordSessionFirstCall({
    required String date,
    required String routeId,
    required String salesmanId,
    required RoutePoint firstPoint,
    String? localImagePath,
    required bool synced,
  }) async {
    final record = await _withFileLock(() async {
      final sessions = await _readSessionsUnlocked();
      final existing = sessions[date];
      final updated = OfflineSessionRecord(
        date: date,
        routeId: routeId,
        salesmanId: salesmanId.isNotEmpty
            ? salesmanId
            : (existing?.salesmanId ?? ''),
        hasFirstCall: true,
        firstCallAt: firstPoint.timestamp,
        firstLat: firstPoint.lat,
        firstLon: firstPoint.lon,
        firstImageUrl: firstPoint.imageUrl.isNotEmpty
            ? firstPoint.imageUrl
            : existing?.firstImageUrl,
        firstLocalImagePath: localImagePath ?? existing?.firstLocalImagePath,
        firstCallSynced: synced,
        hasLastCall: existing?.hasLastCall ?? false,
        lastCallAt: existing?.lastCallAt,
        lastLat: existing?.lastLat,
        lastLon: existing?.lastLon,
        lastImageUrl: existing?.lastImageUrl,
        lastLocalImagePath: existing?.lastLocalImagePath,
        lastCallSynced: existing?.lastCallSynced ?? false,
        updatedAt: DateTime.now(),
      );
      sessions[date] = updated;
      await _writeSessionsUnlocked(sessions);
      return updated;
    });

    // Mirror active call keys in SharedPreferences synchronously so any legacy
    // readers (including BackgroundLocationService & Debug Dashboard) agree.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('active_route_id', routeId);
      final iso = firstPoint.timestamp.toIso8601String();
      await prefs.setString('route_start_time', iso);
      await prefs.setString('first_point_time', iso);
      await prefs.setDouble('first_point_lat', firstPoint.lat);
      await prefs.setDouble('first_point_lon', firstPoint.lon);
      if (!record.hasLastCall) {
        await prefs.remove('route_end_time');
      }
    } catch (_) {}

    return record;
  }

  /// Records Last Call in the durable cross-isolate session store (both online
  /// and offline Last Call). Immediately marks the call as no longer active.
  Future<OfflineSessionRecord> recordSessionLastCall({
    required String date,
    required String routeId,
    required String salesmanId,
    required RoutePoint lastPoint,
    RoutePoint? fallbackFirstPoint,
    String? localImagePath,
    required bool synced,
  }) async {
    final record = await _withFileLock(() async {
      final sessions = await _readSessionsUnlocked();
      final existing = sessions[date];
      final updated = OfflineSessionRecord(
        date: date,
        routeId: routeId,
        salesmanId: salesmanId.isNotEmpty
            ? salesmanId
            : (existing?.salesmanId ?? ''),
        hasFirstCall: existing?.hasFirstCall ?? (fallbackFirstPoint != null),
        firstCallAt: existing?.firstCallAt ?? fallbackFirstPoint?.timestamp,
        firstLat: existing?.firstLat ?? fallbackFirstPoint?.lat,
        firstLon: existing?.firstLon ?? fallbackFirstPoint?.lon,
        firstImageUrl: existing?.firstImageUrl ?? fallbackFirstPoint?.imageUrl,
        firstLocalImagePath: existing?.firstLocalImagePath,
        firstCallSynced: existing?.firstCallSynced ?? synced,
        hasLastCall: true,
        lastCallAt: lastPoint.timestamp,
        lastLat: lastPoint.lat,
        lastLon: lastPoint.lon,
        lastImageUrl: lastPoint.imageUrl.isNotEmpty
            ? lastPoint.imageUrl
            : existing?.lastImageUrl,
        lastLocalImagePath: localImagePath ?? existing?.lastLocalImagePath,
        lastCallSynced: synced,
        updatedAt: DateTime.now(),
      );
      sessions[date] = updated;
      await _writeSessionsUnlocked(sessions);
      return updated;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      final iso = lastPoint.timestamp.toIso8601String();
      await prefs.setString('last_point_time', iso);
      await prefs.setDouble('last_point_lat', lastPoint.lat);
      await prefs.setDouble('last_point_lon', lastPoint.lon);
      await prefs.setString('route_end_time', iso);
      await prefs.remove('active_route_id');
    } catch (_) {}

    return record;
  }

  /// Marks First or Last Call as synced and reconciles [routeId] across session,
  /// pending calls, and queued checkpoints for [date].
  Future<void> markCallSyncedAndReconcileRouteId({
    required String date,
    required String routeId,
    required bool isFirst,
    String? uploadedImageUrl,
  }) async {
    if (kIsWeb) return;
    await _withFileLock(() async {
      final sessions = await _readSessionsUnlocked();
      final existing = sessions[date];
      if (existing != null) {
        sessions[date] = existing.copyWith(
          routeId: routeId,
          firstCallSynced: isFirst ? true : existing.firstCallSynced,
          firstImageUrl: isFirst &&
                  uploadedImageUrl != null &&
                  uploadedImageUrl.isNotEmpty
              ? uploadedImageUrl
              : existing.firstImageUrl,
          lastCallSynced: !isFirst ? true : existing.lastCallSynced,
          lastImageUrl: !isFirst &&
                  uploadedImageUrl != null &&
                  uploadedImageUrl.isNotEmpty
              ? uploadedImageUrl
              : existing.lastImageUrl,
          updatedAt: DateTime.now(),
        );
        await _writeSessionsUnlocked(sessions);
      }

      // Reconcile routeId on any remaining pending calls for the same date
      final calls = await _readPendingCallsUnlocked();
      var callsChanged = false;
      calls.remove('${date}_${isFirst ? 'first' : 'last'}');
      callsChanged = true;
      for (final key in calls.keys.toList()) {
        final c = calls[key]!;
        if (c.date == date && c.routeId != routeId) {
          calls[key] = c.copyWith(routeId: routeId);
        }
      }
      if (callsChanged) {
        await _writePendingCallsUnlocked(calls);
      }

      // Reconcile routeId on queued checkpoints for the same date
      final cps = await _readCheckpointsUnlocked();
      var cpsChanged = false;
      final remapped = cps.map((cp) {
        if (cp.routeDate == date && cp.routeId != routeId) {
          cpsChanged = true;
          return cp.copyWith(routeId: routeId);
        }
        return cp;
      }).toList();
      if (cpsChanged) {
        await _writeCheckpointsUnlocked(remapped);
      }
    });

    // Keep SharedPreferences in sync when active routeId changes or first call clears.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (isFirst) {
        final rawLegacy = prefs.getString(_legacyPendingFirstCallKey);
        if (rawLegacy != null && rawLegacy.isNotEmpty) {
          try {
            final map = jsonDecode(rawLegacy) as Map<String, dynamic>;
            if (map['date'] == date) {
              await prefs.remove(_legacyPendingFirstCallKey);
            }
          } catch (_) {
            await prefs.remove(_legacyPendingFirstCallKey);
          }
        }
        final activeId = prefs.getString('active_route_id');
        final routeStartStr = prefs.getString('route_start_time');
        if (routeStartStr != null) {
          final parsed = DateTime.tryParse(routeStartStr);
          if (parsed != null &&
              DateFormat('yyyy-MM-dd').format(parsed) == date &&
              activeId != null &&
              activeId != routeId) {
            await prefs.setString('active_route_id', routeId);
          }
        }
      }
    } catch (_) {}
  }

  /// Strict cross-isolate active-call check used by Transaction Capture & Overlay.
  ///
  /// Returns `true` iff First Call has been recorded for [routeDate] (online OR
  /// offline) AND Last Call has NOT been recorded for [routeDate] (online OR offline).
  Future<bool> hasActiveCallForDate(
    String routeDate, {
    SharedPreferences? providedPrefs,
  }) async {
    if (kIsWeb) return false;

    bool? fileCheck;
    try {
      fileCheck = await _withFileLock(() async {
        final sessions = await _readSessionsUnlocked();
        final calls = await _readPendingCallsUnlocked();
        final session = sessions[routeDate];
        final hasPendingLast = calls.containsKey('${routeDate}_last');
        final hasPendingFirst = calls.containsKey('${routeDate}_first');

        if (hasPendingLast) return false;
        if (session != null) {
          return session.hasFirstCall && !session.hasLastCall;
        }
        if (hasPendingFirst) return true;
        return null;
      });
    } catch (e) {
      debugPrint(
        '[OfflineRescueStorage] File check unavailable, falling back to SharedPreferences: $e',
      );
    }

    if (fileCheck != null) return fileCheck;

    // Fallback to legacy SharedPreferences keys if sessions.json doesn't yet
    // have an entry (e.g. immediately before migration runs in another isolate).
    try {
      final prefs = providedPrefs ?? await SharedPreferences.getInstance();
      await prefs.reload();

      final routeEndStr = prefs.getString('route_end_time');
      if (routeEndStr != null && routeEndStr.trim().isNotEmpty) {
        final parsedEnd = DateTime.tryParse(routeEndStr);
        if (parsedEnd != null &&
            DateFormat('yyyy-MM-dd').format(parsedEnd) == routeDate) {
          return false;
        }
      }

      final activeRouteId = prefs.getString('active_route_id');
      final routeStartStr = prefs.getString('route_start_time');
      if (activeRouteId != null &&
          activeRouteId.trim().isNotEmpty &&
          routeStartStr != null &&
          routeStartStr.trim().isNotEmpty) {
        final parsedStart = DateTime.tryParse(routeStartStr);
        if (parsedStart != null &&
            DateFormat('yyyy-MM-dd').format(parsedStart) == routeDate) {
          return true;
        }
      }

      final pendingFirstRaw = prefs.getString(_legacyPendingFirstCallKey) ?? '';
      if (pendingFirstRaw.isNotEmpty) {
        try {
          final map = jsonDecode(pendingFirstRaw) as Map<String, dynamic>;
          if ((map['date'] as String?)?.trim() == routeDate) {
            return true;
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[OfflineRescueStorage] hasActiveCallForDate fallback error: $e');
    }

    return false;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Pending Calls Queue (First Call & Last Call)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> savePendingCall(PendingOfflineCall call) async {
    if (kIsWeb) return;
    await _withFileLock(() async {
      final calls = await _readPendingCallsUnlocked();
      calls[call.queueKey] = call;
      await _writePendingCallsUnlocked(calls);
    });

    // Mirror pending First Call into legacy SharedPreferences key for backwards
    // compatibility with screens checking pending_first_call_v2.
    if (call.isFirst) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _legacyPendingFirstCallKey,
          jsonEncode(call.toJson()),
        );
      } catch (_) {}
    }
  }

  Future<void> updatePendingCall(PendingOfflineCall call) async {
    await savePendingCall(call);
  }

  Future<PendingOfflineCall?> getPendingCall(
    String date, {
    required bool isFirst,
  }) async {
    if (kIsWeb) return null;
    return _withFileLock(() async {
      final calls = await _readPendingCallsUnlocked();
      return calls['${date}_${isFirst ? 'first' : 'last'}'];
    });
  }

  Future<List<PendingOfflineCall>> getPendingCalls() async {
    if (kIsWeb) return const [];
    return _withFileLock(() async {
      final calls = await _readPendingCallsUnlocked();
      final list = calls.values.toList()
        ..sort((a, b) {
          final dateCmp = a.date.compareTo(b.date);
          if (dateCmp != 0) return dateCmp;
          if (a.isFirst == b.isFirst) return 0;
          return a.isFirst ? -1 : 1;
        });
      return list;
    });
  }

  Future<void> removePendingCall(String date, {required bool isFirst}) async {
    if (kIsWeb) return;
    await _withFileLock(() async {
      final calls = await _readPendingCallsUnlocked();
      if (calls.remove('${date}_${isFirst ? 'first' : 'last'}') != null) {
        await _writePendingCallsUnlocked(calls);
      }
    });
    if (isFirst) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final raw = prefs.getString(_legacyPendingFirstCallKey);
        if (raw != null && raw.isNotEmpty) {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          if (map['date'] == date) {
            await prefs.remove(_legacyPendingFirstCallKey);
          }
        }
      } catch (_) {}
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Pending Checkpoints Queue
  // ─────────────────────────────────────────────────────────────────────────

  Future<int> enqueueCheckpoint(QueuedOfflineCheckpoint cp) async {
    if (kIsWeb) return 0;
    final count = await _withFileLock(() async {
      final cps = await _readCheckpointsUnlocked();
      final exists = cps.any(
        (e) => e.routeDate == cp.routeDate && e.timestampMs == cp.timestampMs,
      );
      if (!exists) {
        cps.add(cp);
        cps.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
        await _writeCheckpointsUnlocked(cps);
      }
      return cps.length;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('batch_pending_count', count);
    } catch (_) {}

    return count;
  }

  Future<List<QueuedOfflineCheckpoint>> getPendingCheckpoints({
    String? routeDate,
  }) async {
    if (kIsWeb) return const [];
    return _withFileLock(() async {
      final cps = await _readCheckpointsUnlocked();
      if (routeDate == null) return cps;
      return cps.where((e) => e.routeDate == routeDate).toList();
    });
  }

  /// Atomically removes checkpoints whose timestamps were uploaded (or collapsed
  /// as redundant stationary points during a committed chunk upload) while
  /// preserving any brand-new checkpoints appended concurrently by GPS tracking.
  Future<int> removeCheckpointsForDate({
    required String routeDate,
    required Set<int> timestampMsSet,
  }) async {
    if (kIsWeb || timestampMsSet.isEmpty) {
      final current = await getPendingCheckpoints();
      return current.length;
    }

    final remainingCount = await _withFileLock(() async {
      final cps = await _readCheckpointsUnlocked();
      final remaining = cps.where((cp) {
        if (cp.routeDate != routeDate) return true;
        return !timestampMsSet.contains(cp.timestampMs);
      }).toList();

      if (remaining.length != cps.length) {
        await _writeCheckpointsUnlocked(remaining);
      }
      return remaining.length;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('batch_pending_count', remainingCount);
    } catch (_) {}

    return remainingCount;
  }

  /// Updates `routeId` across session, pending calls, and queued checkpoints for [date].
  Future<void> remapRouteIdForDate({
    required String date,
    required String newRouteId,
  }) async {
    if (kIsWeb || newRouteId.trim().isEmpty) return;
    await _withFileLock(() async {
      final sessions = await _readSessionsUnlocked();
      final existing = sessions[date];
      if (existing != null && existing.routeId != newRouteId) {
        sessions[date] = existing.copyWith(
          routeId: newRouteId,
          updatedAt: DateTime.now(),
        );
        await _writeSessionsUnlocked(sessions);
      }

      final calls = await _readPendingCallsUnlocked();
      var callsChanged = false;
      for (final key in calls.keys.toList()) {
        final call = calls[key]!;
        if (call.date == date && call.routeId != newRouteId) {
          calls[key] = call.copyWith(routeId: newRouteId);
          callsChanged = true;
        }
      }
      if (callsChanged) {
        await _writePendingCallsUnlocked(calls);
      }

      final cps = await _readCheckpointsUnlocked();
      var cpsChanged = false;
      final updatedCps = cps.map((cp) {
        if (cp.routeDate == date && cp.routeId != newRouteId) {
          cpsChanged = true;
          return cp.copyWith(routeId: newRouteId);
        }
        return cp;
      }).toList();
      if (cpsChanged) {
        await _writeCheckpointsUnlocked(updatedCps);
      }
    });
  }

  /// Purges expired checkpoints/calls (> [retentionDays] old) or mismatched dates,
  /// plus old session metadata (> 14 days), without touching recent unsynced data.
  Future<void> purgeExpiredData({int retentionDays = 7}) async {
    if (kIsWeb) return;
    final now = DateTime.now();
    await _withFileLock(() async {
      final cps = await _readCheckpointsUnlocked();
      final validCps = cps.where((cp) {
        if (cp.routeId.isEmpty) return false;
        final cpDate = DateFormat('yyyy-MM-dd').format(cp.timestamp);
        if (cpDate != cp.routeDate) return false;
        return now.difference(cp.timestamp).inDays <= retentionDays;
      }).toList();
      if (validCps.length != cps.length) {
        await _writeCheckpointsUnlocked(validCps);
      }

      final calls = await _readPendingCallsUnlocked();
      var callsChanged = false;
      for (final key in calls.keys.toList()) {
        final call = calls[key]!;
        final parsed = DateTime.tryParse(call.date);
        if (parsed == null || now.difference(parsed).inDays > retentionDays) {
          calls.remove(key);
          callsChanged = true;
        }
      }
      if (callsChanged) {
        await _writePendingCallsUnlocked(calls);
      }

      final sessions = await _readSessionsUnlocked();
      var sessionsChanged = false;
      for (final dateKey in sessions.keys.toList()) {
        final parsed = DateTime.tryParse(dateKey);
        if (parsed == null || now.difference(parsed).inDays > 14) {
          sessions.remove(dateKey);
          sessionsChanged = true;
        }
      }
      if (sessionsChanged) {
        await _writeSessionsUnlocked(sessions);
      }
    });

    await _syncLegacyPrefsPendingCount();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Sync Status Metadata, Summary & Diagnostic Backup Export
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> recordSyncOutcome({
    required bool success,
    String? errorMessage,
  }) async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (success) {
        await prefs.setString(
          _metaLastSyncAtKey,
          DateTime.now().toIso8601String(),
        );
        await prefs.remove(_metaLastSyncErrorKey);
      } else if (errorMessage != null && errorMessage.isNotEmpty) {
        await prefs.setString(_metaLastSyncErrorKey, errorMessage);
      }
    } catch (_) {}
  }

  Future<OfflineRescueSummary> getPendingSummary() async {
    if (kIsWeb) {
      return const OfflineRescueSummary(days: []);
    }

    await migrateLegacySharedPreferences();

    final calls = await getPendingCalls();
    final cps = await getPendingCheckpoints();
    final pendingTxs = await _transactionStorage.getAllPendingTransactions();
    final dirtyTxs = await _transactionStorage.getTransactionsNeedingRemoteUpdate();
    final sessions = await getAllSessions();

    final allDates = <String>{
      ...calls.map((c) => c.date),
      ...cps.map((c) => c.routeDate),
      ...pendingTxs.map((t) => t.routeDate),
      ...dirtyTxs.map((t) => t.routeDate),
    }.toList()
      ..sort();

    final daySummaries = <OfflineDayPendingSummary>[];
    for (final date in allDates) {
      final firstCall = calls.cast<PendingOfflineCall?>().firstWhere(
        (c) => c != null && c.date == date && c.isFirst,
        orElse: () => null,
      );
      final lastCall = calls.cast<PendingOfflineCall?>().firstWhere(
        (c) => c != null && c.date == date && !c.isFirst,
        orElse: () => null,
      );
      final cpCount = cps.where((c) => c.routeDate == date).length;
      final txCount = pendingTxs.where((t) => t.routeDate == date).length +
          dirtyTxs.where((t) => t.routeDate == date).length;

      final routeId = firstCall?.routeId ??
          lastCall?.routeId ??
          sessions[date]?.routeId ??
          cps
              .cast<QueuedOfflineCheckpoint?>()
              .firstWhere((c) => c?.routeDate == date, orElse: () => null)
              ?.routeId;

      final summary = OfflineDayPendingSummary(
        date: date,
        routeId: routeId,
        hasPendingFirstCall: firstCall != null,
        hasPendingLastCall: lastCall != null,
        pendingCheckpointsCount: cpCount,
        pendingTransactionsCount: txCount,
        lastError: firstCall?.lastError ?? lastCall?.lastError,
      );
      if (summary.hasAnythingPending) {
        daySummaries.add(summary);
      }
    }

    DateTime? lastSyncAt;
    String? lastSyncError;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final lastStr = prefs.getString(_metaLastSyncAtKey) ??
          prefs.getString('last_flush_time');
      if (lastStr != null) lastSyncAt = DateTime.tryParse(lastStr);
      lastSyncError = prefs.getString(_metaLastSyncErrorKey);
    } catch (_) {}

    return OfflineRescueSummary(
      days: daySummaries,
      lastSyncAt: lastSyncAt,
      lastSyncError: lastSyncError,
    );
  }

  /// Builds a complete JSON snapshot of all pending offline captures & sessions
  /// for field-support backup/export from the Debug Dashboard.
  Future<String> buildOfflineBackupJson() async {
    await migrateLegacySharedPreferences();
    final sessions = await getAllSessions();
    final calls = await getPendingCalls();
    final cps = await getPendingCheckpoints();
    final pendingTxs = await _transactionStorage.getAllPendingTransactions();
    final dirtyTxs = await _transactionStorage.getTransactionsNeedingRemoteUpdate();

    final payload = <String, dynamic>{
      'exportedAt': DateTime.now().toIso8601String(),
      'sessions': {
        for (final entry in sessions.entries) entry.key: entry.value.toJson(),
      },
      'pendingCalls': calls.map((c) => c.toJson()).toList(),
      'pendingCheckpoints': cps.map((c) => c.toJson()).toList(),
      'pendingTransactions': pendingTxs.map((t) => t.toLocalJson()).toList(),
      'dirtyTransactions': dirtyTxs.map((t) => t.toLocalJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }
}
