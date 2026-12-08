import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/services/checkpoint_queue_service.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/firebase_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_sync_service.dart';
import 'package:compact_sales_monitoring/services/storage_service.dart';
import 'package:compact_sales_monitoring/services/transaction_sync_service.dart';

@pragma('vm:entry-point')
class BackgroundLocationService {
  static const int _checkpointMinIntervalMinutes = 1; // Strict 1-minute local checkpoints
  static const int _batchUploadIntervalMinutes = 20; // Free-tier optimized: upload batch every 20 minutes
  static const int _resumeFlushMinIntervalMinutes = 15; // Minimum elapsed time before an app-resume triggers a flush
  static const double _maxCheckpointAccuracyMeters = 250.0;

  static const String _batchPrefsKey = 'batched_checkpoints_v2';
  static const String _flushLockKey = 'flush_lock_timestamp_ms';
  static const String _lastFlushFailedKey = 'last_flush_failed';

  // In-isolate mutex to prevent overlapping flushes in the same Dart isolate.
  static bool _isFlushing = false;

  static Future<void> initializeService() async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();

    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onStart,
        autoStart: false,
        autoStartOnBoot: false,
        isForegroundMode: true,
        initialNotificationTitle: '📍 Route Tracker Active',
        initialNotificationContent:
            'Live tracking was on after first call, ended after last call.',
        foregroundServiceNotificationId: 888,
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: onStart,
        onBackground: onIosBackground,
      ),
    );
  }

  static Future<void> startTracking(String routeId, RoutePoint firstPoint) async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();
    final prefs = await SharedPreferences.getInstance();

    // Unconditionally ensure any leftover end time is wiped when tracking starts/resumes
    await prefs.remove('route_end_time');

    final previousRouteId = prefs.getString('active_route_id');
    final previousFirstPointTime = prefs.getString('first_point_time');
    final currentFirstPointTime = firstPoint.timestamp.toIso8601String();
    final todayDateStr = DateFormat('yyyy-MM-dd').format(firstPoint.timestamp);

    final lastCpTimeStr = prefs.getString('last_checkpoint_time');
    bool isNewDay = false;
    if (lastCpTimeStr != null) {
      try {
        final lastCpTime = DateTime.parse(lastCpTimeStr);
        final lastCpDateStr = DateFormat('yyyy-MM-dd').format(lastCpTime);
        if (lastCpDateStr != todayDateStr) {
          isNewDay = true;
        }
      } catch (_) {}
    }

    if (previousRouteId != routeId ||
        previousFirstPointTime != currentFirstPointTime ||
        isNewDay) {
      await prefs.setString('active_route_id', routeId);
      await prefs.setString('first_point_time', currentFirstPointTime);
      await prefs.setDouble('first_point_lat', firstPoint.lat);
      await prefs.setDouble('first_point_lon', firstPoint.lon);
      await prefs.remove('last_point_time');
      await prefs.remove('last_point_lat');
      await prefs.remove('last_point_lon');

      // Set initial checkpoint base
      await prefs.setString('route_start_time', currentFirstPointTime);

      await prefs.setString('last_checkpoint_time', currentFirstPointTime);
      await prefs.setDouble('last_checkpoint_lat', firstPoint.lat);
      await prefs.setDouble('last_checkpoint_lon', firstPoint.lon);
      await prefs.setInt('checkpoint_count', 0);
      await prefs.remove('session_checkpoints_history');

      // Purge any corrupted or expired (>7d) local batch checkpoints
      await purgeStaleLocalCheckpoints(prefs, todayDateStr);
    } else {
      // Ensure First Call coordinates are always persisted for Live Tracker Dashboard
      await prefs.setDouble('first_point_lat', firstPoint.lat);
      await prefs.setDouble('first_point_lon', firstPoint.lon);
    }

    await service.startService();
  }

  static Future<void> stopTracking() async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (isRunning) {
      service.invoke('stopService');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('route_end_time', DateTime.now().toIso8601String());
    await prefs.remove('active_route_id');
  }

  @pragma('vm:entry-point')
  static void notificationTapBackground(
    NotificationResponse notificationResponse,
  ) {
    if (notificationResponse.actionId == 'manual_checkpoint') {
      FlutterBackgroundService().invoke('manual_checkpoint');
    }
  }

  @pragma('vm:entry-point')
  static Future<bool> onIosBackground(ServiceInstance service) async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    return true;
  }

  @pragma('vm:entry-point')
  static void onStart(ServiceInstance service) async {
    DartPluginRegistrant.ensureInitialized();
    WidgetsFlutterBinding.ensureInitialized();

    await FirebaseService.initializeApp();
    final firestoreService = FirestoreService();
    final prefs = await SharedPreferences.getInstance();

    final activeRouteId = prefs.getString('active_route_id');
    if (activeRouteId == null) {
      service.stopSelf();
      return;
    }

    // DATE GUARD: Self-terminate if the active route belongs to a previous day.
    // First attempt to flush any pending batch for that prior-day route so data
    // is not lost before stopping the service.
    final routeStartStr = prefs.getString('route_start_time');
    if (routeStartStr != null) {
      try {
        final routeStartDate = DateTime.parse(routeStartStr);
        final startDateStr = DateFormat('yyyy-MM-dd').format(routeStartDate);
        final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
        if (startDateStr != todayStr) {
          debugPrint(
            '[BackgroundLocationService] Stale route from $startDateStr detected on $todayStr. Flushing & self-terminating.',
          );
          await flushPendingBatch(prefs, firestoreService);
          await prefs.remove('active_route_id');
          service.stopSelf();
          return;
        }
      } catch (_) {
        debugPrint(
          '[BackgroundLocationService] Unparseable route_start_time. Self-terminating.',
        );
        await prefs.remove('active_route_id');
        service.stopSelf();
        return;
      }
    }

    StreamSubscription<geo.Position>? locationSubscription;
    StreamSubscription<List<ConnectivityResult>>? connectivitySubscription;
    Timer? connectivityDebounceTimer;
    Timer? streamWatchdog;
    Timer? periodicFlushTimer;
    Timer? initialCheckTimer;
    bool isStopped = false;
    bool isProcessingLocation = false;

    void shutdownService() {
      if (isStopped) return;
      isStopped = true;
      locationSubscription?.cancel();
      connectivitySubscription?.cancel();
      connectivityDebounceTimer?.cancel();
      streamWatchdog?.cancel();
      periodicFlushTimer?.cancel();
      initialCheckTimer?.cancel();
      WakelockPlus.disable();
      service.stopSelf();
    }

    service.on('stopService').listen((event) {
      shutdownService();
    });

    // Auto-rescue whenever cellular data or Wi-Fi reconnects (debounced 3s).
    connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      if (isStopped) return;
      final hasRadio = results.any((r) => r != ConnectivityResult.none);
      if (!hasRadio) return;
      connectivityDebounceTimer?.cancel();
      connectivityDebounceTimer = Timer(const Duration(seconds: 3), () async {
        if (isStopped) return;
        try {
          final summary =
              await OfflineRescueStorageService().getPendingSummary();
          if (summary.hasAnythingPending) {
            await OfflineRescueSyncService().runRescue();
          }
        } catch (_) {}
      });
    });

    // GUARANTEE CPU DOES NOT SLEEP
    WakelockPlus.enable();

    // INITIALIZE HIGH-PRIORITY ALARMS
    final flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);
    await flutterLocalNotificationsPlugin.initialize(
      settings: initSettings,
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    await flutterLocalNotificationsPlugin.show(
      id: 888,
      title: '📍 Route Tracker Active',
      body: 'Live tracking was on after first call, ended after last call.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'compact_sales_tracker_channel',
          'Live Tracking Service',
          ongoing: true,
          importance: Importance.low,
          priority: Priority.low,
          actions: [
            AndroidNotificationAction(
              'manual_checkpoint',
              'Capture Checkpoint',
              showsUserInterface: false,
            ),
          ],
        ),
      ),
    );

    final stream = geo.Geolocator.getPositionStream(
      locationSettings: geo.AndroidSettings(
        accuracy: geo.LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: const Duration(seconds: 20),
        forceLocationManager: false,
      ),
    );

    int processLocationCount = 0;
    int periodicTickCount = 0;

    late Future<void> Function(geo.Position, [bool isManual]) processLocation;
    late void Function() subscribeToLocation;

    Future<geo.Position?> getBestAvailablePosition() async {
      try {
        return await geo.Geolocator.getCurrentPosition(
          desiredAccuracy: geo.LocationAccuracy.high,
          timeLimit: const Duration(seconds: 15),
        );
      } catch (_) {
        debugPrint(
          '[BackgroundLocationService] GPS timeout. Falling back to last known position...',
        );
        try {
          return await geo.Geolocator.getLastKnownPosition();
        } catch (_) {
          return null;
        }
      }
    }

    void resetWatchdog() {
      if (isStopped) return;
      streamWatchdog?.cancel();
      streamWatchdog = Timer(const Duration(minutes: 2), () async {
        if (isStopped) return;
        debugPrint(
          '[BackgroundLocationService] GPS stream silent for 2 mins. Re-subscribing stream...',
        );
        final pos = await getBestAvailablePosition();
        if (isStopped) return;
        if (pos != null) {
          await processLocation(pos);
        } else {
          // Cleanly re-subscribe the GPS stream without calling onStart() recursively
          subscribeToLocation();
          resetWatchdog();
        }
      });
    }

    processLocation = (geo.Position position, [bool isManual = false]) async {
      if (isStopped || isProcessingLocation) return;
      isProcessingLocation = true;
      try {
        resetWatchdog();
        processLocationCount++;

        if (processLocationCount == 1 || processLocationCount % 5 == 0) {
          await prefs.reload();
        }
        final routeId = prefs.getString('active_route_id');
        if (routeId == null) {
          shutdownService();
          return;
        }

        final now = DateTime.now();
        final lastTimeStr = prefs.getString('last_checkpoint_time');
        final lastTime = lastTimeStr != null ? DateTime.tryParse(lastTimeStr) : null;

        final timeSinceLast = lastTime == null
            ? const Duration(minutes: _checkpointMinIntervalMinutes)
            : now.difference(lastTime);

        final timeThresholdMet = timeSinceLast.inSeconds >= 60;

        // Strict 1-minute interval requirement unless triggered manually
        if (!timeThresholdMet && !isManual) return;

        if (!isManual && position.accuracy > _maxCheckpointAccuracyMeters) {
          return;
        }

        // Update base
        await prefs.setString('last_checkpoint_time', now.toIso8601String());
        await prefs.setDouble('last_checkpoint_lat', position.latitude);
        await prefs.setDouble('last_checkpoint_lon', position.longitude);

        final currentCount = prefs.getInt('checkpoint_count') ?? 0;
        await prefs.setInt('checkpoint_count', currentCount + 1);

        int? batteryLevel;
        bool? isMobileDataOn;
        bool? isWifiOn;

        try {
          batteryLevel = await Battery().batteryLevel;
        } catch (_) {}

        try {
          final connectivityResult = await Connectivity().checkConnectivity();
          isMobileDataOn = connectivityResult.contains(ConnectivityResult.mobile);
          isWifiOn = connectivityResult.contains(ConnectivityResult.wifi);
        } catch (_) {}

        final checkpoint = RouteCheckpoint(
          lat: position.latitude,
          lon: position.longitude,
          timestamp: now,
          batteryLevel: batteryLevel,
          isMobileDataOn: isMobileDataOn,
          isWifiOn: isWifiOn,
        );

        // OFFLINE FIRST: Accumulate locally every 1 minute (0 Firebase writes).
        await _persistToLocalBatch(prefs, routeId, checkpoint);

        // Upload only on manual trigger or when the 20-minute batch window is reached.
        final lastFlushStr = prefs.getString('last_flush_time');
        final lastFlush = lastFlushStr != null ? DateTime.tryParse(lastFlushStr) : null;
        if (isManual ||
            lastFlush == null ||
            now.difference(lastFlush).inMinutes >= _batchUploadIntervalMinutes) {
          await flushPendingBatch(prefs, firestoreService);
        }
      } finally {
        isProcessingLocation = false;
      }
    };

    subscribeToLocation = () {
      if (isStopped) return;
      locationSubscription?.cancel();
      locationSubscription = stream.listen(
        (pos) => processLocation(pos),
        onError: (Object e) {
          debugPrint('[BackgroundLocationService] Stream error: $e');
          Future.delayed(const Duration(seconds: 10), () {
            if (!isStopped) subscribeToLocation();
          });
        },
        onDone: () {
          debugPrint(
            '[BackgroundLocationService] Stream done. Re-subscribing...',
          );
          Future.delayed(const Duration(seconds: 5), () {
            if (!isStopped) subscribeToLocation();
          });
        },
      );
    };

    subscribeToLocation();
    resetWatchdog();

    // 1.5. Initial 3-minute check to guarantee an early checkpoint
    initialCheckTimer = Timer(const Duration(minutes: 3), () async {
      if (isStopped) return;
      final pos = await getBestAvailablePosition();
      if (!isStopped && pos != null) await processLocation(pos);
    });

    // 2. Force a location check every 1 minute for stationary users & handle
    //    20-minute batch uploads + connectivity-gated retries.
    periodicFlushTimer = Timer.periodic(const Duration(minutes: 1), (timer) async {
      if (isStopped) {
        timer.cancel();
        return;
      }
      periodicTickCount++;
      await prefs.reload();
      if (prefs.getString('active_route_id') == null) {
        shutdownService();
        return;
      }

      // Date rollover safety check inside periodic loop
      final startStr = prefs.getString('route_start_time');
      if (startStr != null) {
        final parsedStart = DateTime.tryParse(startStr);
        if (parsedStart != null) {
          final startDay = DateFormat('yyyy-MM-dd').format(parsedStart);
          final todayDay = DateFormat('yyyy-MM-dd').format(DateTime.now());
          if (startDay != todayDay) {
            await flushPendingBatch(prefs, firestoreService);
            await prefs.remove('active_route_id');
            shutdownService();
            return;
          }
        }
      }

      final pos = await getBestAvailablePosition();
      if (!isStopped && pos != null) await processLocation(pos);

      final now = DateTime.now();
      final lastFlushStr = prefs.getString('last_flush_time');
      final lastFlush = lastFlushStr != null ? DateTime.tryParse(lastFlushStr) : null;
      final isBatchDue =
          lastFlush == null ||
          now.difference(lastFlush).inMinutes >= _batchUploadIntervalMinutes;

      final rescueStorage = OfflineRescueStorageService();
      final pendingSummary = await rescueStorage.getPendingSummary();
      final hasUrgentPending = pendingSummary.totalPendingFirstCalls > 0 ||
          pendingSummary.totalPendingLastCalls > 0 ||
          pendingSummary.totalPendingTransactions > 0;
      final lastFlushFailed = prefs.getBool(_lastFlushFailedKey) ?? false;

      if (isBatchDue && pendingSummary.hasAnythingPending) {
        await OfflineRescueSyncService().runRescue();
      } else if (hasUrgentPending && periodicTickCount % 3 == 0) {
        // Pending First/Last Call or Transactions waiting: check free HTTP 204 every 3 mins.
        if (await ConnectivityCheckService.hasInternetConnection()) {
          await OfflineRescueSyncService().runRescue();
        }
      } else if (lastFlushFailed &&
          pendingSummary.hasAnythingPending &&
          periodicTickCount % 5 == 0) {
        // Previous 20-min batch missed its window while offline: check free
        // HTTP 204 every 5 mins and rescue once back online.
        if (await ConnectivityCheckService.hasInternetConnection()) {
          await OfflineRescueSyncService().runRescue();
        }
      }
    });

    service.on('manual_checkpoint').listen((_) async {
      debugPrint('[BackgroundLocationService] Manual checkpoint triggered!');
      final pos = await getBestAvailablePosition();
      if (pos != null) {
        await processLocation(pos, true);
      }
      await flushPendingBatch(prefs, firestoreService);
    });
  }

  /// Purges corrupted checkpoints or checkpoints older than 7 days, or whose
  /// timestamp date does not match their own recorded `routeDate`.
  ///
  /// Prior-day checkpoints from recent days (<= 7 days) that still need to be
  /// uploaded to their own historical `routeId` are preserved until
  /// [flushPendingBatch] uploads them.
  static Future<void> purgeStaleLocalCheckpoints([
    SharedPreferences? providedPrefs,
    String? targetDate,
  ]) async {
    final prefs = providedPrefs ?? await SharedPreferences.getInstance();
    final rescueStorage = OfflineRescueStorageService();
    await rescueStorage.migrateLegacySharedPreferences(prefs);
    await rescueStorage.purgeExpiredData();
  }

  static Future<void> _persistToLocalBatch(
    SharedPreferences prefs,
    String routeId,
    RouteCheckpoint cp,
  ) async {
    await prefs.reload();

    // Tag with the active route's start date when available so midnight edge
    // cases never mismatch the route document's date.
    String routeDateStr = DateFormat('yyyy-MM-dd').format(cp.timestamp);
    final routeStartStr = prefs.getString('route_start_time');
    if (routeStartStr != null) {
      try {
        routeDateStr =
            DateFormat('yyyy-MM-dd').format(DateTime.parse(routeStartStr));
      } catch (_) {}
    }

    final queued = QueuedOfflineCheckpoint(
      routeId: routeId,
      routeDate: routeDateStr,
      lat: cp.lat,
      lon: cp.lon,
      timestampMs: cp.timestamp.millisecondsSinceEpoch,
      batteryLevel: cp.batteryLevel,
      isMobileDataOn: cp.isMobileDataOn,
      isWifiOn: cp.isWifiOn,
    );

    // Durable file-locked offline queue (survives Clear Cache & cross-isolate safe).
    await OfflineRescueStorageService().enqueueCheckpoint(queued);

    // Mirror lightweight history for Live Tracker Dashboard (capped at 720 entries
    // so SharedPreferences XML never bloats).
    final history = prefs.getStringList('session_checkpoints_history') ?? [];
    history.add(jsonEncode(queued.toJson()));
    if (history.length > 720) {
      history.removeRange(0, history.length - 720);
    }
    await prefs.setStringList('session_checkpoints_history', history);
  }

  static Future<bool> flushPendingFirstCall([
    SharedPreferences? providedPrefs,
    FirestoreService? providedFs,
    StorageService? providedStorage,
  ]) async {
    final result = await OfflineRescueSyncService().runRescue();
    return result.uploadedFirstCalls > 0 || result.remainingFirstCalls == 0;
  }

  /// Throttled rescue flush for UI lifecycle resumes (`didChangeAppLifecycleState`).
  ///
  /// Avoids burning Firebase Free Tier writes every time the salesman unlocks
  /// their screen. Flushes on resume if:
  ///   - Any First Call, Last Call, or Transaction is pending, OR
  ///   - The last scheduled flush failed (`last_flush_failed == true`), OR
  ///   - There are prior-day checkpoints waiting to upload, OR
  ///   - At least [_resumeFlushMinIntervalMinutes] (15m) have elapsed since `last_flush_time`.
  static Future<void> flushPendingBatchIfDue([
    SharedPreferences? providedPrefs,
    FirestoreService? providedFs,
  ]) async {
    final prefs = providedPrefs ?? await SharedPreferences.getInstance();
    await prefs.reload();

    final summary = await OfflineRescueStorageService().getPendingSummary();
    if (!summary.hasAnythingPending) return;

    if (summary.totalPendingFirstCalls > 0 ||
        summary.totalPendingLastCalls > 0 ||
        summary.totalPendingTransactions > 0) {
      await OfflineRescueSyncService().runRescue();
      return;
    }

    final lastFlushFailed = prefs.getBool(_lastFlushFailedKey) ?? false;
    if (lastFlushFailed) {
      await OfflineRescueSyncService().runRescue();
      return;
    }

    final todayDateStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final hasPriorDayPending = summary.days.any((d) => d.date != todayDateStr);
    if (hasPriorDayPending) {
      await OfflineRescueSyncService().runRescue();
      return;
    }

    final lastFlushStr = prefs.getString('last_flush_time');
    if (lastFlushStr == null) {
      await OfflineRescueSyncService().runRescue();
      return;
    }

    try {
      final lastFlush = DateTime.parse(lastFlushStr);
      if (DateTime.now().difference(lastFlush).inMinutes >=
          _resumeFlushMinIntervalMinutes) {
        await OfflineRescueSyncService().runRescue();
      }
    } catch (_) {
      await OfflineRescueSyncService().runRescue();
    }
  }

  /// Flushes all pending offline captures (First Call → Checkpoints → Transactions
  /// → Last Call) safely via [OfflineRescueSyncService].
  static Future<void> flushPendingBatch([
    SharedPreferences? providedPrefs,
    FirestoreService? providedFs,
    bool forceReleaseLock = false,
  ]) async {
    if (_isFlushing && !forceReleaseLock) return;
    _isFlushing = true;
    try {
      await OfflineRescueSyncService().runRescue(
        forceReleaseLock: forceReleaseLock,
      );
    } finally {
      _isFlushing = false;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Session & Data Cleanup + Non-Destructive Rescue Repair
  // ─────────────────────────────────────────────────────────────────────────

  /// Cleans transient tracking keys from a previous or stale session AFTER
  /// attempting to rescue any unuploaded calls/checkpoints/transactions from
  /// that session.
  ///
  /// NEVER wipes an active today session, unsynced offline data, auth,
  /// activation, company branding, or migration flags.
  static Future<void> cleanupStaleSession(String todayDate) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final rescueStorage = OfflineRescueStorageService();
    await rescueStorage.migrateLegacySharedPreferences(prefs);

    // First attempt to rescue any pending prior-day calls/checkpoints/transactions.
    try {
      await OfflineRescueSyncService().runRescue();
    } catch (_) {}

    await prefs.reload();

    // Never wipe transient tracking keys if today currently has an active call!
    final todaySession = await rescueStorage.getSessionForDate(todayDate);
    final hasActiveTodaySession = todaySession?.isActiveCall == true;

    if (!hasActiveTodaySession) {
      const trackingKeys = [
        'active_route_id',
        'last_checkpoint_time',
        'last_checkpoint_lat',
        'last_checkpoint_lon',
        'checkpoint_count',
        'session_checkpoints_history',
        'route_start_time',
        'route_end_time',
        'first_point_time',
        'first_point_lat',
        'first_point_lon',
        'last_point_time',
        'last_point_lat',
        'last_point_lon',
        'last_flush_time',
        _lastFlushFailedKey,
        _flushLockKey,
      ];
      for (final key in trackingKeys) {
        await prefs.remove(key);
      }
    } else {
      // Only clear stale locks while keeping today's live session intact.
      await prefs.remove(_flushLockKey);
    }

    // Purge only expired (>7d) or date-mismatched items while preserving all
    // recent unuploaded offline captures.
    await rescueStorage.purgeExpiredData();

    // Clean up old cached image files (> 7 days) from app-private storage.
    await _cleanupOldCallImages();

    debugPrint(
      '[BackgroundLocationService] cleanupStaleSession complete for $todayDate (activeToday=$hasActiveTodaySession).',
    );
  }

  /// Clears transient app data (tracking state, old image cache) WITHOUT
  /// touching auth credentials, company activation state, or branding cache.
  ///
  /// Called once automatically after each app version upgrade via
  /// `_runPostUpdateCleanup()` in `main.dart`.
  static Future<void> cleanupAllTransientData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    // First migrate any legacy queues and check whether today has an active
    // session so we never wipe live tracking or offline queues across an update.
    final rescueStorage = OfflineRescueStorageService();
    await rescueStorage.migrateLegacySharedPreferences(prefs);
    final todayDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final hasActiveTodaySession =
        await rescueStorage.hasActiveCallForDate(todayDate);

    // Best-effort quick rescue before cleaning transient keys.
    try {
      await flushPendingBatch(prefs).timeout(const Duration(seconds: 8));
    } catch (_) {}

    await prefs.reload();

    // Keys to ALWAYS preserve — never delete these.
    // Includes ActivationService, AuthProvider, CompanyBrandingProvider,
    // ItemMasterdataService, OfflineRescue, and TelemetryService keys.
    final preserveKeys = <String>{
      'cached_app_user',
      'cached_user_company_id_v1',
      'company_code_activated',
      'company_code_activation_lease_key',
      'company_code_activation_checked_at_ms',
      'company_branding_last',
      'device_uuid',
      'is_activated',
      'activation_code',
      'activation_device_id',
      'has_migrated_v216',
      'has_migrated_v219',
      'last_app_version',
      // Preserve offline rescue & transaction metadata across updates
      'pending_first_call_v2',
      'active_first_call_cache_v1',
      _batchPrefsKey,
      'batch_pending_count',
      'pending_transactions_count_v1',
      'virtual_printer_enabled_v1',
      if (hasActiveTodaySession) ...[
        'active_route_id',
        'route_start_time',
        'first_point_time',
        'first_point_lat',
        'first_point_lon',
        'last_checkpoint_time',
        'last_checkpoint_lat',
        'last_checkpoint_lon',
        'checkpoint_count',
        'session_checkpoints_history',
      ],
    };

    final allKeys = prefs.getKeys().toList();
    int removedCount = 0;
    for (final key in allKeys) {
      if (preserveKeys.contains(key)) continue;
      if (key.startsWith('flutter.')) continue;
      if (key.startsWith('company_branding_')) continue;
      if (key.startsWith('item_masterdata_last_sync_v1_')) continue;
      if (key.startsWith('offline_rescue_')) continue;
      await prefs.remove(key);
      removedCount++;
    }
    debugPrint(
      '[BackgroundLocationService] cleanupAllTransientData: cleared $removedCount transient prefs keys.',
    );

    // Clean old call images (> 7 days) instead of wiping today's active images.
    await _cleanupOldCallImages(retentionDays: 7);

    debugPrint('[BackgroundLocationService] cleanupAllTransientData complete.');
  }

  /// Non-destructive "Rescue & Sync Offline Data" action that replaces the
  /// manual Android "Clear Data & Cache" workaround.
  ///
  /// 1. Releases any stuck sync/flush locks without deleting any pending data.
  /// 2. Runs the full chunked rescue pipeline (First Call → Checkpoints →
  ///    Transactions → Last Call) when real internet is available.
  /// 3. Cleans ONLY stale prior-day tracking keys — NEVER wipes an active today
  ///    call or unsynced offline data, and preserves Auth & Activation.
  static Future<Map<String, dynamic>> repairAndSyncAppState() async {
    await OfflineRescueSyncService.releaseStuckSyncLock();
    _isFlushing = false;

    final rescueResult = await OfflineRescueSyncService().runRescue(
      forceReleaseLock: true,
    );

    if (rescueResult.online) {
      try {
        final fs = FirestoreService();
        await CheckpointQueueService().flush(fs.appendRouteCheckpoint);
      } catch (_) {}
      try {
        await TransactionSyncService().flushPendingTransactions();
      } catch (_) {}
    }

    final todayDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final todaySession =
        await OfflineRescueStorageService().getSessionForDate(todayDate);

    // Only stop & clean stale prior-day background tracking when today does NOT
    // have an active call!
    if (todaySession?.isActiveCall != true) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final startStr = prefs.getString('route_start_time');
        final parsedStart = startStr != null ? DateTime.tryParse(startStr) : null;
        final isStalePriorDay = parsedStart != null &&
            DateFormat('yyyy-MM-dd').format(parsedStart) != todayDate;
        if (isStalePriorDay) {
          await stopTracking();
          await cleanupStaleSession(todayDate);
        }
      } catch (_) {}
    }

    final summary = await OfflineRescueStorageService().getPendingSummary();

    return <String, dynamic>{
      'online': rescueResult.online,
      'flushedFirstCall': rescueResult.uploadedFirstCalls > 0,
      'uploadedFirstCalls': rescueResult.uploadedFirstCalls,
      'uploadedCheckpoints': rescueResult.uploadedCheckpoints,
      'uploadedTransactions': rescueResult.uploadedTransactions,
      'uploadedLastCalls': rescueResult.uploadedLastCalls,
      'remainingCheckpoints': summary.totalPendingCheckpoints,
      'remainingTransactions': summary.totalPendingTransactions,
      'hasPendingFirstCall': summary.totalPendingFirstCalls > 0,
      'hasPendingLastCall': summary.totalPendingLastCalls > 0,
      'totalRemaining': summary.totalPendingItems,
      'errors': rescueResult.errors,
      'warnings': rescueResult.warnings,
    };
  }

  /// Deletes call image files older than [retentionDays] from the app-private
  /// `call_images/` cache. Gallery copies and Firebase Storage are never touched.
  static Future<void> _cleanupOldCallImages({int retentionDays = 7}) async {
    if (kIsWeb) return;
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final callImagesDir = Directory('${appDir.path}/call_images');
      if (!await callImagesDir.exists()) return;

      final cutoff = DateTime.now().subtract(Duration(days: retentionDays));
      int deleted = 0;

      // Never delete any image file still referenced by a pending offline call.
      final protectedPaths = <String>{};
      try {
        final pendingCalls =
            await OfflineRescueStorageService().getPendingCalls();
        for (final call in pendingCalls) {
          if (call.localImagePath != null && call.localImagePath!.isNotEmpty) {
            protectedPaths.add(call.localImagePath!);
          }
          if (call.stampedLocalImagePath != null &&
              call.stampedLocalImagePath!.isNotEmpty) {
            protectedPaths.add(call.stampedLocalImagePath!);
          }
        }
      } catch (_) {}

      await for (final entity in callImagesDir.list()) {
        if (entity is File) {
          if (protectedPaths.contains(entity.path)) continue;
          try {
            final stat = await entity.stat();
            if (stat.modified.isBefore(cutoff)) {
              await entity.delete();
              deleted++;
            }
          } catch (_) {}
        }
      }

      if (deleted > 0) {
        debugPrint(
          '[BackgroundLocationService] _cleanupOldCallImages: deleted $deleted file(s) older than ${retentionDays}d.',
        );
      }
    } catch (e) {
      debugPrint(
        '[BackgroundLocationService] _cleanupOldCallImages error (non-fatal): $e',
      );
    }
  }
}
