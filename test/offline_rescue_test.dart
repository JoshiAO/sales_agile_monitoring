import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/providers/version_provider.dart';
import 'package:compact_sales_monitoring/services/activation_service.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_sync_service.dart';
import 'package:compact_sales_monitoring/services/transaction_sync_service.dart';

class _FakeRemoteAdapter implements OfflineRescueRemoteAdapter {
  bool online = true;
  String? uid = 'salesman_1';
  int? maxAcceptedChunkSize;
  int? failAfterCheckpointChunks;
  bool failCheckpointsWithDocLimit = false;
  final List<String> callLog = [];
  final Map<String, SalesRoute> serverRoutesById = {};
  final List<int> uploadedChunkSizes = [];
  final List<String> checkpointRouteIds = [];
  final List<String> txRouteIds = [];
  int _checkpointChunkCount = 0;

  @override
  Future<bool> hasInternetConnection() async => online;

  @override
  Future<String?> ensureAuthenticatedUid() async => uid;

  @override
  Future<List<SalesRoute>> getRoutesBySalesmanFromServer(
    String salesmanId,
    String date,
  ) async {
    return serverRoutesById.values
        .where((r) => r.salesmanId == salesmanId && r.date == date)
        .toList();
  }

  @override
  Future<String> uploadCallImage(
    File file,
    String salesmanId,
    String timestamp,
  ) async {
    callLog.add('uploadImage:$timestamp');
    return 'https://example.test/$salesmanId/$timestamp.jpg';
  }

  @override
  Future<String> createRoute({
    required String salesmanId,
    required String supervisorId,
    required String date,
    required RoutePoint first,
    required RoutePoint last,
    required bool hasFirstCall,
    required bool hasLastCall,
    String? companyId,
    required String customRouteId,
  }) async {
    callLog.add('createRoute:$customRouteId:first=$hasFirstCall:last=$hasLastCall');
    serverRoutesById[customRouteId] = SalesRoute(
      routeId: customRouteId,
      salesmanId: salesmanId,
      supervisorId: supervisorId,
      date: date,
      first: first,
      last: last,
      hasFirstCall: hasFirstCall,
      hasLastCall: hasLastCall,
    );
    return customRouteId;
  }

  @override
  Future<void> updateRoute(String routeId, Map<String, dynamic> data) async {
    callLog.add(
      'updateRoute:$routeId:hasFirst=${data['hasFirstCall']}:hasLast=${data['hasLastCall']}',
    );
    final existing = serverRoutesById[routeId];
    if (existing != null) {
      serverRoutesById[routeId] = SalesRoute(
        routeId: routeId,
        salesmanId: existing.salesmanId,
        supervisorId: existing.supervisorId,
        date: existing.date,
        first: existing.first,
        last: existing.last,
        hasFirstCall: (data['hasFirstCall'] as bool?) ?? existing.hasFirstCall,
        hasLastCall: (data['hasLastCall'] as bool?) ?? existing.hasLastCall,
      );
    }
  }

  @override
  Future<void> appendCheckpointsChunk({
    required String routeId,
    required List<RouteCheckpoint> chunk,
    required String expectedRouteDate,
  }) async {
    if (failCheckpointsWithDocLimit) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'resource-exhausted',
        message: 'Document exceeds maximum size of 1 MiB',
      );
    }
    if (failAfterCheckpointChunks != null &&
        _checkpointChunkCount >= failAfterCheckpointChunks!) {
      online = false;
      throw TimeoutException('Simulated connection drop');
    }
    if (maxAcceptedChunkSize != null && chunk.length > maxAcceptedChunkSize!) {
      throw TimeoutException(
        'Simulated timeout for chunk size ${chunk.length}',
      );
    }
    _checkpointChunkCount++;
    uploadedChunkSizes.add(chunk.length);
    checkpointRouteIds.add(routeId);
    callLog.add('checkpoints:$routeId:${chunk.length}');
  }

  @override
  Future<Set<String>> flushTransactionsForRoute({
    required String routeId,
    required String routeDate,
  }) async {
    txRouteIds.add(routeId);
    callLog.add('transactions:$routeId');
    return {'${routeDate}_INV001'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late OfflineRescueStorageService storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('offline_rescue_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    storage = OfflineRescueStorageService(
      baseDirProvider: () async => tempDir,
    );
    await OfflineRescueSyncService.releaseStuckSyncLock();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Offline active-call recognition', () {
    test(
      'recognizes offline First Call immediately, stays active after sync, and blocks after offline Last Call',
      () async {
        final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

        expect(
          await TransactionSyncService.hasActiveCallForDate(
            today,
            rescueStorage: storage,
          ),
          isFalse,
        );

        final firstPoint = RoutePoint(
          lat: 14.5995,
          lon: 120.9842,
          imageUrl: '',
          timestamp: DateTime.now(),
        );
        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-route-1',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: true,
            timestamp: firstPoint.timestamp.toIso8601String(),
            locationTimeMs: firstPoint.timestamp.millisecondsSinceEpoch,
            lat: firstPoint.lat,
            lon: firstPoint.lon,
          ),
        );
        await storage.recordSessionFirstCall(
          date: today,
          routeId: 'offline-route-1',
          salesmanId: 'salesman_1',
          firstPoint: firstPoint,
          synced: false,
        );

        // Active immediately while First Call is offline!
        expect(
          await TransactionSyncService.hasActiveCallForDate(
            today,
            rescueStorage: storage,
          ),
          isTrue,
        );

        // Still active after First Call syncs & removes pending call!
        await storage.markCallSyncedAndReconcileRouteId(
          date: today,
          routeId: 'offline-route-1',
          isFirst: true,
          uploadedImageUrl: 'https://example.test/first.jpg',
        );
        expect(
          await TransactionSyncService.hasActiveCallForDate(
            today,
            rescueStorage: storage,
          ),
          isTrue,
        );

        // Immediately blocked once offline Last Call is recorded!
        final lastPoint = RoutePoint(
          lat: 14.6100,
          lon: 120.9900,
          imageUrl: '',
          timestamp: DateTime.now().add(const Duration(hours: 6)),
        );
        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-route-1',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: false,
            timestamp: lastPoint.timestamp.toIso8601String(),
            locationTimeMs: lastPoint.timestamp.millisecondsSinceEpoch,
            lat: lastPoint.lat,
            lon: lastPoint.lon,
          ),
        );
        await storage.recordSessionLastCall(
          date: today,
          routeId: 'offline-route-1',
          salesmanId: 'salesman_1',
          lastPoint: lastPoint,
          fallbackFirstPoint: firstPoint,
          synced: false,
        );

        expect(
          await TransactionSyncService.hasActiveCallForDate(
            today,
            rescueStorage: storage,
          ),
          isFalse,
        );
      },
    );

    test(
      'migrates legacy SharedPreferences pending_first_call_v2 and batched_checkpoints_v2',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        SharedPreferences.setMockInitialValues({
          'pending_first_call_v2': jsonEncode({
            'routeId': 'legacy-route-1',
            'salesmanId': 'salesman_1',
            'supervisorId': 'sup_1',
            'date': today,
            'timestamp': now.toIso8601String(),
            'locationTime': now.millisecondsSinceEpoch,
            'lat': 14.55,
            'lon': 121.02,
          }),
          'batched_checkpoints_v2': [
            jsonEncode({
              'routeId': 'legacy-route-1',
              'routeDate': today,
              'lat': 14.56,
              'lon': 121.03,
              'timestamp': now.add(const Duration(minutes: 2)).millisecondsSinceEpoch,
            }),
          ],
        });

        await storage.migrateLegacySharedPreferences();

        expect(await storage.hasActiveCallForDate(today), isTrue);
        final pendingCalls = await storage.getPendingCalls();
        final pendingCps = await storage.getPendingCheckpoints();
        expect(pendingCalls.length, 1);
        expect(pendingCalls.first.routeId, 'legacy-route-1');
        expect(pendingCps.length, 1);
      },
    );
  });

  group('Smart stationary compaction', () {
    test(
      'collapses repeated <15m stationary points while preserving arrival & departure timestamps',
      () {
        final base = DateTime(2026, 12, 8, 8, 0);
        final raw = <QueuedOfflineCheckpoint>[];

        // 20 stationary minutes at Stop A (within 2 meters)
        for (var i = 0; i < 20; i++) {
          raw.add(
            QueuedOfflineCheckpoint(
              routeId: 'r1',
              routeDate: '2026-12-08',
              lat: 14.600000 + (i * 0.0000005),
              lon: 121.000000,
              timestampMs: base.add(Duration(minutes: i)).millisecondsSinceEpoch,
            ),
          );
        }

        // Moving 5 points (each ~111m apart)
        for (var i = 1; i <= 5; i++) {
          raw.add(
            QueuedOfflineCheckpoint(
              routeId: 'r1',
              routeDate: '2026-12-08',
              lat: 14.600000 + (i * 0.001),
              lon: 121.000000,
              timestampMs:
                  base.add(Duration(minutes: 20 + i)).millisecondsSinceEpoch,
            ),
          );
        }

        final plan = OfflineRescueSyncService.compactCheckpoints(raw);

        // 20 stationary points -> 2 (arrival + departure), plus 5 moving points = 7
        expect(plan.pointsToUpload.length, 7);
        expect(plan.collapsedCount, 18);
        expect(plan.pointsToUpload.first.timestampMs, raw.first.timestampMs);
        expect(plan.pointsToUpload[1].timestampMs, raw[19].timestampMs);

        // Every raw timestamp must be covered by the plan
        final allCovered = plan.coveredTimestampsByAnchor.values
            .expand((s) => s)
            .toSet();
        expect(allCovered.length, raw.length);
      },
    );
  });

  group('OfflineRescueSyncService pipeline', () {
    test(
      'uploads in strict order (First Call -> Checkpoints -> Last Call) with chunking & adaptive halving',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        final remote = _FakeRemoteAdapter()
          ..maxAcceptedChunkSize = 10; // Forces 35 -> 15 -> 5 halving

        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-r1',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: true,
            timestamp: now.toIso8601String(),
            locationTimeMs: now.millisecondsSinceEpoch,
            lat: 14.50,
            lon: 121.00,
          ),
        );

        // Enqueue 42 distinct moving checkpoints (each ~111m apart so none collapse)
        for (var i = 1; i <= 42; i++) {
          await storage.enqueueCheckpoint(
            QueuedOfflineCheckpoint(
              routeId: 'offline-r1',
              routeDate: today,
              lat: 14.50 + (i * 0.001),
              lon: 121.00,
              timestampMs: now.add(Duration(seconds: i * 10)).millisecondsSinceEpoch,
            ),
          );
        }

        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-r1',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: false,
            timestamp: now.add(const Duration(minutes: 30)).toIso8601String(),
            locationTimeMs:
                now.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
            lat: 14.55,
            lon: 121.05,
          ),
        );

        final sync = OfflineRescueSyncService(
          storage: storage,
          remote: remote,
        );
        final result = await sync.runRescue(forceReleaseLock: true);

        expect(result.online, isTrue);
        expect(result.allSynced, isTrue);
        expect(result.uploadedFirstCalls, 1);
        expect(result.uploadedCheckpoints, 42);
        expect(result.uploadedLastCalls, 1);
        expect(result.totalRemaining, 0);

        // Missing photo fallback warned instead of deleting the calls!
        expect(result.warnings.length, greaterThanOrEqualTo(2));

        // Verify strict ordering: createRoute (First) -> checkpoints -> updateRoute (Last)
        expect(remote.callLog.first, startsWith('createRoute:offline-r1'));
        expect(remote.callLog.last, startsWith('updateRoute:offline-r1:hasFirst=null:hasLast=true'));
        expect(remote.uploadedChunkSizes.every((size) => size <= 5), isTrue);
      },
    );

    test(
      'reconciles existing server routeId (e.g. encoder-created) instead of duplicating routes',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        final remote = _FakeRemoteAdapter();
        remote.serverRoutesById['encoder-route-99'] = SalesRoute(
          routeId: 'encoder-route-99',
          salesmanId: 'salesman_1',
          supervisorId: 'sup_1',
          date: today,
          first: RoutePoint(lat: 0, lon: 0, imageUrl: '', timestamp: now),
          last: RoutePoint(lat: 0, lon: 0, imageUrl: '', timestamp: now),
          hasFirstCall: false,
          hasLastCall: false,
        );

        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-uuid-local',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: true,
            timestamp: now.toIso8601String(),
            locationTimeMs: now.millisecondsSinceEpoch,
            lat: 14.50,
            lon: 121.00,
          ),
        );
        await storage.enqueueCheckpoint(
          QueuedOfflineCheckpoint(
            routeId: 'offline-uuid-local',
            routeDate: today,
            lat: 14.51,
            lon: 121.01,
            timestampMs: now.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
          ),
        );

        final sync = OfflineRescueSyncService(
          storage: storage,
          remote: remote,
        );
        final result = await sync.runRescue(forceReleaseLock: true);

        expect(result.allSynced, isTrue);
        expect(remote.serverRoutesById.keys.toList(), ['encoder-route-99']);
        expect(remote.checkpointRouteIds, ['encoder-route-99']);
      },
    );

    test(
      'makes zero remote writes when offline and preserves all queued items',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        final remote = _FakeRemoteAdapter()..online = false;

        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-r2',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: true,
            timestamp: now.toIso8601String(),
            locationTimeMs: now.millisecondsSinceEpoch,
            lat: 14.50,
            lon: 121.00,
          ),
        );
        await storage.enqueueCheckpoint(
          QueuedOfflineCheckpoint(
            routeId: 'offline-r2',
            routeDate: today,
            lat: 14.51,
            lon: 121.01,
            timestampMs: now.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
          ),
        );

        final sync = OfflineRescueSyncService(
          storage: storage,
          remote: remote,
        );
        final result = await sync.runRescue(forceReleaseLock: true);

        expect(result.online, isFalse);
        expect(remote.callLog, isEmpty);
        expect(result.remainingFirstCalls, 1);
        expect(result.remainingCheckpoints, 1);
      },
    );

    test(
      'preserves partial chunk progress when internet drops mid-upload',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        final remote = _FakeRemoteAdapter()..failAfterCheckpointChunks = 1;
        remote.serverRoutesById['r-drop'] = SalesRoute(
          routeId: 'r-drop',
          salesmanId: 'salesman_1',
          supervisorId: 'sup_1',
          date: today,
          first: RoutePoint(
            lat: 14.5,
            lon: 121.0,
            imageUrl: 'https://example.test/f.jpg',
            timestamp: now,
          ),
          last: RoutePoint(lat: 14.5, lon: 121.0, imageUrl: '', timestamp: now),
          hasFirstCall: true,
          hasLastCall: false,
        );

        // 80 moving checkpoints: chunk 1 (35) succeeds, chunk 2 drops connection
        for (var i = 1; i <= 80; i++) {
          await storage.enqueueCheckpoint(
            QueuedOfflineCheckpoint(
              routeId: 'r-drop',
              routeDate: today,
              lat: 14.50 + (i * 0.001),
              lon: 121.00,
              timestampMs: now.add(Duration(seconds: i * 10)).millisecondsSinceEpoch,
            ),
          );
        }

        final sync = OfflineRescueSyncService(
          storage: storage,
          remote: remote,
        );
        final firstRun = await sync.runRescue(forceReleaseLock: true);
        expect(firstRun.uploadedCheckpoints, 35);
        expect(firstRun.remainingCheckpoints, 45);

        // Internet comes back -> finishes remaining 45 checkpoints!
        remote.online = true;
        remote.failAfterCheckpointChunks = null;
        final secondRun = await sync.runRescue(forceReleaseLock: true);
        expect(secondRun.allSynced, isTrue);
        expect(secondRun.uploadedCheckpoints, 45);
        expect(secondRun.remainingCheckpoints, 0);
      },
    );

    test(
      'unblocks Last Call when checkpoints hit Firestore 1 MiB document size limit',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        final remote = _FakeRemoteAdapter()..failCheckpointsWithDocLimit = true;
        remote.serverRoutesById['r-full'] = SalesRoute(
          routeId: 'r-full',
          salesmanId: 'salesman_1',
          supervisorId: 'sup_1',
          date: today,
          first: RoutePoint(
            lat: 14.5,
            lon: 121.0,
            imageUrl: 'https://example.test/f.jpg',
            timestamp: now,
          ),
          last: RoutePoint(lat: 14.5, lon: 121.0, imageUrl: '', timestamp: now),
          hasFirstCall: true,
          hasLastCall: false,
        );

        await storage.enqueueCheckpoint(
          QueuedOfflineCheckpoint(
            routeId: 'r-full',
            routeDate: today,
            lat: 14.51,
            lon: 121.01,
            timestampMs: now.add(const Duration(minutes: 2)).millisecondsSinceEpoch,
          ),
        );
        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'r-full',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: false,
            timestamp: now.add(const Duration(hours: 4)).toIso8601String(),
            locationTimeMs:
                now.add(const Duration(hours: 4)).millisecondsSinceEpoch,
            lat: 14.55,
            lon: 121.05,
          ),
        );

        final sync = OfflineRescueSyncService(
          storage: storage,
          remote: remote,
        );
        final result = await sync.runRescue(forceReleaseLock: true);

        expect(result.uploadedLastCalls, 1);
        expect(result.remainingLastCalls, 0);
        expect(
          result.warnings.any((w) => w.contains('size limit')),
          isTrue,
        );
      },
    );
  });

  group('Hostile-network survivability (P0/P1 audit regressions)', () {
    test(
      'ActivationService only treats explicit server rejections as fatal (preserves activation on transient errors)',
      () {
        // Transient network / gateway errors must NEVER wipe local activation
        expect(ActivationService.isDefinitiveLeaseRejectionCode('unavailable'), isFalse);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('deadline-exceeded'), isFalse);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('internal'), isFalse);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('unknown'), isFalse);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('aborted'), isFalse);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('resource-exhausted'), isFalse);

        // Explicit server lease rejections must clear activation
        expect(ActivationService.isDefinitiveLeaseRejectionCode('invalid-argument'), isTrue);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('permission-denied'), isTrue);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('unauthenticated'), isTrue);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('not-found'), isTrue);
        expect(ActivationService.isDefinitiveLeaseRejectionCode('failed-precondition'), isTrue);
      },
    );

    test(
      'VersionProvider defers forced OTA update on cold boot when offline call or pending rescue data exists',
      () async {
        final now = DateTime.now();
        final today = DateFormat('yyyy-MM-dd').format(now);
        await storage.savePendingCall(
          PendingOfflineCall(
            routeId: 'offline-ota-r1',
            salesmanId: 'salesman_1',
            supervisorId: 'sup_1',
            date: today,
            isFirst: true,
            timestamp: now.toIso8601String(),
            locationTimeMs: now.millisecondsSinceEpoch,
            lat: 14.5,
            lon: 121.0,
          ),
        );

        final versionProvider = VersionProvider();
        await versionProvider.checkVersion(
          rescueStorage: storage,
          connectivityChecker: () async => true,
          currentVersionOverride: '3.1.1',
          configFetcher: () async => {
            'latest_version': '3.2.0',
            'download_url': 'https://example.test/app.apk',
          },
        );

        // Must be deferred, NOT blocking on ForceUpdateScreen!
        expect(versionProvider.isOutdated, isFalse);
        expect(versionProvider.updateDeferred, isTrue);

        // Ending session alone while pending offline data remains still defers!
        versionProvider.setSessionActive(false);
        expect(versionProvider.isOutdated, isFalse);
        expect(versionProvider.updateDeferred, isTrue);

        // Once offline rescue finishes AND no active session -> update activates!
        versionProvider.setHasPendingOfflineData(false);
        expect(versionProvider.isOutdated, isTrue);
        expect(versionProvider.updateDeferred, isFalse);
      },
    );

    test(
      'ConnectivityCheckService.raceProbes resolves immediately on first success and returns false when all fail',
      () async {
        final sw = Stopwatch()..start();
        final ok = await ConnectivityCheckService.raceProbes([
          () async {
            await Future<void>.delayed(const Duration(seconds: 2));
            return false;
          },
          () async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return true;
          },
          () async => throw Exception('DNS failure'),
        ]);
        sw.stop();

        expect(ok, isTrue);
        expect(sw.elapsedMilliseconds, lessThan(500));

        final allFailed = await ConnectivityCheckService.raceProbes([
          () async => false,
          () async => throw Exception('timeout'),
          () async => false,
        ]);
        expect(allFailed, isFalse);
      },
    );
  });
}
