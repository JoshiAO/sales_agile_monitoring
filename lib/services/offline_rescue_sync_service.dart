import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/storage_service.dart';
import 'package:compact_sales_monitoring/services/transaction_sync_service.dart';

/// Result of stationary checkpoint compaction before chunked upload.
class CompactedCheckpointPlan {
  /// The compacted checkpoints to upload to Firestore.
  final List<QueuedOfflineCheckpoint> pointsToUpload;

  /// Maps each uploaded anchor's `timestampMs` to ALL raw queued `timestampMs`
  /// represented by that anchor (including interior stationary points collapsed
  /// into it), so removing a committed chunk clears both the uploaded points and
  /// their collapsed interior points atomically.
  final Map<int, Set<int>> coveredTimestampsByAnchor;

  final int rawCount;

  const CompactedCheckpointPlan({
    required this.pointsToUpload,
    required this.coveredTimestampsByAnchor,
    required this.rawCount,
  });

  int get collapsedCount =>
      (rawCount - pointsToUpload.length).clamp(0, rawCount);
}

enum RescueStage {
  idle,
  checkingConnection,
  firstCall,
  checkpoints,
  transactions,
  lastCall,
  completed,
  offline,
  error,
}

class OfflineRescueProgress {
  final RescueStage stage;
  final String? currentDate;
  final String message;
  final int uploadedCheckpoints;
  final int totalCheckpoints;
  final int uploadedTransactions;
  final int totalTransactions;
  final int uploadedFirstCalls;
  final int uploadedLastCalls;
  final bool isRunning;

  const OfflineRescueProgress({
    required this.stage,
    this.currentDate,
    required this.message,
    this.uploadedCheckpoints = 0,
    this.totalCheckpoints = 0,
    this.uploadedTransactions = 0,
    this.totalTransactions = 0,
    this.uploadedFirstCalls = 0,
    this.uploadedLastCalls = 0,
    this.isRunning = false,
  });
}

class OfflineRescueResult {
  final bool online;
  final bool skippedBecauseLocked;
  final int uploadedFirstCalls;
  final int uploadedCheckpoints;
  final int compactedCheckpointsRemoved;
  final int uploadedTransactions;
  final int uploadedLastCalls;
  final int remainingFirstCalls;
  final int remainingCheckpoints;
  final int remainingTransactions;
  final int remainingLastCalls;
  final List<String> warnings;
  final List<String> errors;

  const OfflineRescueResult({
    required this.online,
    this.skippedBecauseLocked = false,
    this.uploadedFirstCalls = 0,
    this.uploadedCheckpoints = 0,
    this.compactedCheckpointsRemoved = 0,
    this.uploadedTransactions = 0,
    this.uploadedLastCalls = 0,
    this.remainingFirstCalls = 0,
    this.remainingCheckpoints = 0,
    this.remainingTransactions = 0,
    this.remainingLastCalls = 0,
    this.warnings = const [],
    this.errors = const [],
  });

  int get totalRemaining =>
      remainingFirstCalls +
      remainingCheckpoints +
      remainingTransactions +
      remainingLastCalls;

  bool get allSynced => online && !skippedBecauseLocked && totalRemaining == 0;
}

/// Abstract remote operations adapter so [OfflineRescueSyncService] can be
/// rigorously unit-tested without live Firebase network calls.
abstract class OfflineRescueRemoteAdapter {
  Future<bool> hasInternetConnection();
  Future<String?> ensureAuthenticatedUid();
  Future<List<SalesRoute>> getRoutesBySalesmanFromServer(
    String salesmanId,
    String date,
  );
  Future<String> uploadCallImage(
    File file,
    String salesmanId,
    String timestamp,
  );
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
  });
  Future<void> updateRoute(String routeId, Map<String, dynamic> data);
  Future<void> appendCheckpointsChunk({
    required String routeId,
    required List<RouteCheckpoint> chunk,
    required String expectedRouteDate,
  });
  Future<Set<String>> flushTransactionsForRoute({
    required String routeId,
    required String routeDate,
  });
}

class FirebaseOfflineRescueRemoteAdapter implements OfflineRescueRemoteAdapter {
  final FirestoreService _firestore;
  final StorageService _storage;
  final TransactionSyncService _transactionSync;

  FirebaseOfflineRescueRemoteAdapter({
    FirestoreService? firestore,
    StorageService? storage,
    TransactionSyncService? transactionSync,
  }) : _firestore = firestore ?? FirestoreService(),
       _storage = storage ?? StorageService(),
       _transactionSync = transactionSync ?? TransactionSyncService();

  @override
  Future<bool> hasInternetConnection() =>
      ConnectivityCheckService.hasInternetConnection();

  @override
  Future<String?> ensureAuthenticatedUid() async {
    User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        user = await FirebaseAuth.instance
            .authStateChanges()
            .firstWhere((u) => u != null)
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    if (user == null) return null;
    try {
      // Refresh/validate ID token so background isolates waking up after hours
      // offline don't fail Storage/Firestore calls with stale credentials.
      await user.getIdToken().timeout(const Duration(seconds: 6));
    } catch (_) {}
    return user.uid;
  }

  @override
  Future<List<SalesRoute>> getRoutesBySalesmanFromServer(
    String salesmanId,
    String date,
  ) {
    return _firestore
        .getRoutesBySalesman(salesmanId, date, serverOnly: true)
        .timeout(const Duration(seconds: 12));
  }

  @override
  Future<String> uploadCallImage(
    File file,
    String salesmanId,
    String timestamp,
  ) {
    return _storage.uploadRouteImage(file, salesmanId, timestamp);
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
  }) {
    return _firestore
        .createRoute(
          salesmanId: salesmanId,
          supervisorId: supervisorId,
          date: date,
          first: first,
          last: last,
          hasFirstCall: hasFirstCall,
          hasLastCall: hasLastCall,
          companyId: companyId,
          customRouteId: customRouteId,
        )
        .timeout(const Duration(seconds: 15));
  }

  @override
  Future<void> updateRoute(String routeId, Map<String, dynamic> data) {
    return _firestore
        .updateRoute(routeId, data)
        .timeout(const Duration(seconds: 15));
  }

  @override
  Future<void> appendCheckpointsChunk({
    required String routeId,
    required List<RouteCheckpoint> chunk,
    required String expectedRouteDate,
  }) {
    return _firestore.appendRouteCheckpointsBatch(
      routeId,
      chunk,
      expectedRouteDate: expectedRouteDate,
      timeout: const Duration(seconds: 20),
    );
  }

  @override
  Future<Set<String>> flushTransactionsForRoute({
    required String routeId,
    required String routeDate,
  }) {
    return _transactionSync.flushPendingTransactions(
      knownRouteId: routeId,
      knownRouteDate: routeDate,
    );
  }
}

/// Processes all offline captures safely once internet/data is available.
///
/// Guarantees:
/// 1. Real HTTP 204 connectivity verification BEFORE issuing Firestore writes
///    (prevents piling timed-out writes into Firestore's native persistence queue).
/// 2. Strict per-day dependency ordering:
///    **First Call → Chunked Checkpoints → Transactions → Last Call**.
/// 3. Route ID reconciliation by `(salesmanId, date)` before creating a doc.
/// 4. Smart stationary checkpoint compaction (`< 15m` dwell collapse preserving
///    arrival and departure timestamps) + chunked upload (`35 → 15 → 5 → 1`
///    adaptive halving) with per-chunk atomic removal.
/// 5. Missing-photo fallback: never deletes pending First/Last Calls if a photo
///    file is missing; falls back to stamped copy or empty `imageUrl` so routes,
///    checkpoints, and transactions are always rescued.
class OfflineRescueSyncService {
  static const int defaultChunkSize = 35;
  static const double stationaryRadiusMeters = 15.0;
  static const String _syncLockKey = 'offline_rescue_lock_ms';
  static const int _lockExpiryMs = 60000;

  static bool _isRunningInIsolate = false;
  static final StreamController<OfflineRescueProgress> _progressController =
      StreamController<OfflineRescueProgress>.broadcast();

  static Stream<OfflineRescueProgress> get progressStream =>
      _progressController.stream;

  static bool get isRunning => _isRunningInIsolate;

  final OfflineRescueStorageService _storage;
  final OfflineRescueRemoteAdapter _remote;

  OfflineRescueSyncService({
    OfflineRescueStorageService? storage,
    OfflineRescueRemoteAdapter? remote,
  }) : _storage = storage ?? OfflineRescueStorageService(),
       _remote = remote ?? FirebaseOfflineRescueRemoteAdapter();

  static void _emitProgress(OfflineRescueProgress progress) {
    if (!_progressController.isClosed) {
      _progressController.add(progress);
    }
  }

  /// Releases any stuck cross-isolate rescue/flush lock without deleting any
  /// pending offline data or active session state.
  static Future<void> releaseStuckSyncLock() async {
    _isRunningInIsolate = false;
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await prefs.remove(_syncLockKey);
      await prefs.remove('flush_lock_timestamp_ms');
    } catch (_) {}
  }

  /// Smart stationary compaction: collapses repeated consecutive checkpoints
  /// within [radiusMeters] (default `15m`) while strictly preserving the first
  /// (arrival) and last (departure) points of each stationary dwell cluster.
  static CompactedCheckpointPlan compactCheckpoints(
    List<QueuedOfflineCheckpoint> raw, {
    double radiusMeters = stationaryRadiusMeters,
  }) {
    if (raw.isEmpty) {
      return const CompactedCheckpointPlan(
        pointsToUpload: [],
        coveredTimestampsByAnchor: {},
        rawCount: 0,
      );
    }

    final sorted = List<QueuedOfflineCheckpoint>.from(raw)
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    // Deduplicate identical timestamps first.
    final deduped = <QueuedOfflineCheckpoint>[];
    for (final cp in sorted) {
      if (deduped.isEmpty || deduped.last.timestampMs != cp.timestampMs) {
        deduped.add(cp);
      }
    }

    if (deduped.length <= 2) {
      return CompactedCheckpointPlan(
        pointsToUpload: deduped,
        coveredTimestampsByAnchor: {
          for (final cp in deduped) cp.timestampMs: <int>{cp.timestampMs},
        },
        rawCount: deduped.length,
      );
    }

    final pointsToUpload = <QueuedOfflineCheckpoint>[];
    final coveredByAnchor = <int, Set<int>>{};

    var clusterStart = 0;
    while (clusterStart < deduped.length) {
      final anchor = deduped[clusterStart];
      var clusterEnd = clusterStart;

      while (clusterEnd + 1 < deduped.length) {
        final next = deduped[clusterEnd + 1];
        final distMeters = _haversineMeters(
          anchor.lat,
          anchor.lon,
          next.lat,
          next.lon,
        );
        if (distMeters < radiusMeters) {
          clusterEnd++;
        } else {
          break;
        }
      }

      if (clusterEnd == clusterStart) {
        // Standalone moving point
        pointsToUpload.add(anchor);
        coveredByAnchor[anchor.timestampMs] = <int>{anchor.timestampMs};
      } else {
        // Stationary dwell cluster of >= 2 points:
        // Keep arrival (clusterStart) and departure (clusterEnd).
        // Interior points are attached to departure so they are only removed
        // from local storage once departure's chunk commits.
        final departure = deduped[clusterEnd];
        pointsToUpload.add(anchor);
        coveredByAnchor[anchor.timestampMs] = <int>{anchor.timestampMs};

        final departureCovered = <int>{departure.timestampMs};
        for (var i = clusterStart + 1; i < clusterEnd; i++) {
          departureCovered.add(deduped[i].timestampMs);
        }
        pointsToUpload.add(departure);
        coveredByAnchor[departure.timestampMs] = departureCovered;
      }

      clusterStart = clusterEnd + 1;
    }

    return CompactedCheckpointPlan(
      pointsToUpload: pointsToUpload,
      coveredTimestampsByAnchor: coveredByAnchor,
      rawCount: deduped.length,
    );
  }

  /// Next smaller chunk size for adaptive halving: `35 -> 15 -> 5 -> 1`.
  static int nextSmallerChunkSize(int current) {
    if (current > 15) return 15;
    if (current > 5) return 5;
    if (current > 1) return 1;
    return 1;
  }

  static double _haversineMeters(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const earthRadiusMeters = 6371000.0;
    final dLat = _toRadians(lat2 - lat1);
    final dLon = _toRadians(lon2 - lon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRadians(lat1)) *
            math.cos(_toRadians(lat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusMeters * c;
  }

  static double _toRadians(double deg) => deg * (math.pi / 180.0);

  /// Runs the full offline rescue pipeline across all pending dates.
  Future<OfflineRescueResult> runRescue({
    bool forceReleaseLock = false,
    String? onlyDate,
    void Function(OfflineRescueProgress progress)? onProgress,
  }) async {
    if (kIsWeb) {
      return const OfflineRescueResult(online: true);
    }

    void report(OfflineRescueProgress p) {
      _emitProgress(p);
      onProgress?.call(p);
    }

    if (forceReleaseLock) {
      await releaseStuckSyncLock();
    }

    if (_isRunningInIsolate) {
      final summary = await _storage.getPendingSummary();
      return OfflineRescueResult(
        online: true,
        skippedBecauseLocked: true,
        remainingFirstCalls: summary.totalPendingFirstCalls,
        remainingCheckpoints: summary.totalPendingCheckpoints,
        remainingTransactions: summary.totalPendingTransactions,
        remainingLastCalls: summary.totalPendingLastCalls,
      );
    }

    _isRunningInIsolate = true;
    SharedPreferences? prefs;
    var acquiredCrossIsolateLock = false;

    try {
      await _storage.migrateLegacySharedPreferences();
      await _storage.purgeExpiredData();

      try {
        prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final existingLockMs = prefs.getInt(_syncLockKey) ?? 0;
        if (!forceReleaseLock && nowMs - existingLockMs < _lockExpiryMs) {
          final summary = await _storage.getPendingSummary();
          return OfflineRescueResult(
            online: true,
            skippedBecauseLocked: true,
            remainingFirstCalls: summary.totalPendingFirstCalls,
            remainingCheckpoints: summary.totalPendingCheckpoints,
            remainingTransactions: summary.totalPendingTransactions,
            remainingLastCalls: summary.totalPendingLastCalls,
          );
        }
        await prefs.setInt(_syncLockKey, nowMs);
        acquiredCrossIsolateLock = true;
      } catch (_) {}

      final initialSummary = await _storage.getPendingSummary();
      if (!initialSummary.hasAnythingPending) {
        report(
          const OfflineRescueProgress(
            stage: RescueStage.completed,
            message: 'All offline data is already synced.',
            isRunning: false,
          ),
        );
        return const OfflineRescueResult(online: true);
      }

      report(
        OfflineRescueProgress(
          stage: RescueStage.checkingConnection,
          message: 'Checking internet connection...',
          totalCheckpoints: initialSummary.totalPendingCheckpoints,
          totalTransactions: initialSummary.totalPendingTransactions,
          isRunning: true,
        ),
      );

      final isOnline = await _remote.hasInternetConnection();
      if (!isOnline) {
        report(
          OfflineRescueProgress(
            stage: RescueStage.offline,
            message: 'No active internet connection. Offline data is safely preserved.',
            totalCheckpoints: initialSummary.totalPendingCheckpoints,
            totalTransactions: initialSummary.totalPendingTransactions,
            isRunning: false,
          ),
        );
        return OfflineRescueResult(
          online: false,
          remainingFirstCalls: initialSummary.totalPendingFirstCalls,
          remainingCheckpoints: initialSummary.totalPendingCheckpoints,
          remainingTransactions: initialSummary.totalPendingTransactions,
          remainingLastCalls: initialSummary.totalPendingLastCalls,
        );
      }

      final authedUid = await _remote.ensureAuthenticatedUid();
      if (authedUid == null || authedUid.isEmpty) {
        const msg = 'Authentication session not ready yet. Please retry once signed in.';
        await _storage.recordSyncOutcome(success: false, errorMessage: msg);
        report(
          const OfflineRescueProgress(
            stage: RescueStage.error,
            message: msg,
            isRunning: false,
          ),
        );
        return OfflineRescueResult(
          online: true,
          remainingFirstCalls: initialSummary.totalPendingFirstCalls,
          remainingCheckpoints: initialSummary.totalPendingCheckpoints,
          remainingTransactions: initialSummary.totalPendingTransactions,
          remainingLastCalls: initialSummary.totalPendingLastCalls,
          errors: const [msg],
        );
      }

      var uploadedFirstCalls = 0;
      var uploadedCheckpoints = 0;
      var compactedRemoved = 0;
      var uploadedTransactions = 0;
      var uploadedLastCalls = 0;
      final warnings = <String>[];
      final errors = <String>[];

      final targetDays = onlyDate == null
          ? initialSummary.days
          : initialSummary.days.where((d) => d.date == onlyDate).toList();

      for (final day in targetDays) {
        final date = day.date;
        // Refresh lock heartbeat per day so large multi-day backlogs never expire mid-run.
        try {
          await prefs?.setInt(
            _syncLockKey,
            DateTime.now().millisecondsSinceEpoch,
          );
        } catch (_) {}

        final session = await _storage.getSessionForDate(date);
        var resolvedRouteId = day.routeId ?? session?.routeId;

        // ── STEP 1: Pending First Call ──────────────────────────────────────
        final pendingFirst = await _storage.getPendingCall(date, isFirst: true);
        var firstCallReady = pendingFirst == null;

        if (pendingFirst != null) {
          report(
            OfflineRescueProgress(
              stage: RescueStage.firstCall,
              currentDate: date,
              message: 'Uploading First Call for $date...',
              uploadedFirstCalls: uploadedFirstCalls,
              uploadedCheckpoints: uploadedCheckpoints,
              totalCheckpoints: initialSummary.totalPendingCheckpoints,
              uploadedTransactions: uploadedTransactions,
              totalTransactions: initialSummary.totalPendingTransactions,
              uploadedLastCalls: uploadedLastCalls,
              isRunning: true,
            ),
          );

          final firstOutcome = await _syncPendingFirstCall(
            pendingFirst,
            authedUid: authedUid,
            warnings: warnings,
          );
          if (firstOutcome.succeeded) {
            resolvedRouteId = firstOutcome.routeId;
            uploadedFirstCalls++;
            firstCallReady = true;
          } else {
            errors.add('First Call ($date): ${firstOutcome.error}');
            // Cannot upload checkpoints, transactions, or Last Call for this
            // date until the route document exists on the server.
            continue;
          }
        }

        if (!firstCallReady) continue;

        // Ensure we know the authoritative routeId on server if needed.
        if (resolvedRouteId == null || resolvedRouteId.isEmpty) {
          try {
            final serverRoutes = await _remote.getRoutesBySalesmanFromServer(
              authedUid,
              date,
            );
            if (serverRoutes.isNotEmpty) {
              resolvedRouteId = serverRoutes.first.routeId;
              await _storage.remapRouteIdForDate(
                date: date,
                newRouteId: resolvedRouteId,
              );
            }
          } catch (e) {
            errors.add('Route lookup ($date): $e');
            continue;
          }
        }

        // ── STEP 2: Chunked Checkpoints (Compacted + Adaptive Halving) ──────
        final rawCheckpoints = await _storage.getPendingCheckpoints(
          routeDate: date,
        );
        var checkpointsCompletedForDate = true;
        var hitDocumentLimitOnCheckpoints = false;

        if (rawCheckpoints.isNotEmpty) {
          var targetRouteId = resolvedRouteId ?? rawCheckpoints.first.routeId;
          final plan = compactCheckpoints(rawCheckpoints);
          var chunkSize = defaultChunkSize;
          var cursor = 0;
          var reconciledRouteLookupDone = false;

          while (cursor < plan.pointsToUpload.length) {
            try {
              await prefs?.setInt(
                _syncLockKey,
                DateTime.now().millisecondsSinceEpoch,
              );
            } catch (_) {}

            final end = math.min(cursor + chunkSize, plan.pointsToUpload.length);
            final slice = plan.pointsToUpload.sublist(cursor, end);

            report(
              OfflineRescueProgress(
                stage: RescueStage.checkpoints,
                currentDate: date,
                message:
                    'Uploading checkpoints for $date (${cursor + 1}-$end of ${plan.pointsToUpload.length}, chunk $chunkSize)...',
                uploadedFirstCalls: uploadedFirstCalls,
                uploadedCheckpoints: uploadedCheckpoints,
                totalCheckpoints: initialSummary.totalPendingCheckpoints,
                uploadedTransactions: uploadedTransactions,
                totalTransactions: initialSummary.totalPendingTransactions,
                uploadedLastCalls: uploadedLastCalls,
                isRunning: true,
              ),
            );

            try {
              await _remote.appendCheckpointsChunk(
                routeId: targetRouteId,
                chunk: slice.map((c) => c.toRouteCheckpoint()).toList(),
                expectedRouteDate: date,
              );

              // Commit progress immediately for this chunk (uploaded anchors +
              // collapsed interior stationary timestamps).
              final coveredTs = <int>{};
              for (final anchor in slice) {
                coveredTs.addAll(
                  plan.coveredTimestampsByAnchor[anchor.timestampMs] ??
                      <int>{anchor.timestampMs},
                );
              }
              await _storage.removeCheckpointsForDate(
                routeDate: date,
                timestampMsSet: coveredTs,
              );

              uploadedCheckpoints += slice.length;
              compactedRemoved +=
                  (coveredTs.length - slice.length).clamp(0, coveredTs.length);
              cursor = end;
            } on FirebaseException catch (e) {
              if (e.code == 'not-found' && !reconciledRouteLookupDone) {
                reconciledRouteLookupDone = true;
                try {
                  final serverRoutes =
                      await _remote.getRoutesBySalesmanFromServer(
                    authedUid,
                    date,
                  );
                  if (serverRoutes.isNotEmpty &&
                      serverRoutes.first.routeId != targetRouteId) {
                    targetRouteId = serverRoutes.first.routeId;
                    resolvedRouteId = targetRouteId;
                    await _storage.remapRouteIdForDate(
                      date: date,
                      newRouteId: targetRouteId,
                    );
                    continue; // Retry same chunk against reconciled route doc!
                  }
                } catch (_) {}
                checkpointsCompletedForDate = false;
                errors.add(
                  'Checkpoints ($date): route document not found on server yet.',
                );
                break;
              }

              // Check if connection dropped mid-upload
              if (!await _remote.hasInternetConnection()) {
                checkpointsCompletedForDate = false;
                errors.add('Checkpoints ($date): connection lost during upload.');
                break;
              }

              if (chunkSize > 1) {
                chunkSize = nextSmallerChunkSize(chunkSize);
                warnings.add(
                  'Slow/large checkpoint write on $date (${e.code}); retrying with smaller chunk size ($chunkSize).',
                );
                continue;
              }

              checkpointsCompletedForDate = false;
              if (e.code == 'invalid-argument' ||
                  e.code == 'resource-exhausted') {
                hitDocumentLimitOnCheckpoints = true;
                warnings.add(
                  'Route document reached size limit on $date; remaining checkpoints paused so Transactions and Last Call can still sync.',
                );
              } else {
                errors.add(
                  'Checkpoints ($date): ${e.code} ${e.message ?? ''}'.trim(),
                );
              }
              break;
            } catch (e) {
              if (!await _remote.hasInternetConnection()) {
                checkpointsCompletedForDate = false;
                errors.add('Checkpoints ($date): connection lost during upload.');
                break;
              }
              if (chunkSize > 1) {
                chunkSize = nextSmallerChunkSize(chunkSize);
                warnings.add(
                  'Checkpoint chunk retry on $date; reducing chunk size to $chunkSize.',
                );
                continue;
              }
              checkpointsCompletedForDate = false;
              errors.add('Checkpoints ($date): $e');
              break;
            }
          }
        }

        // ── STEP 3: Pending Transactions & SI Booklets ──────────────────────
        if (day.pendingTransactionsCount > 0 &&
            resolvedRouteId != null &&
            resolvedRouteId.isNotEmpty) {
          report(
            OfflineRescueProgress(
              stage: RescueStage.transactions,
              currentDate: date,
              message: 'Uploading transactions for $date...',
              uploadedFirstCalls: uploadedFirstCalls,
              uploadedCheckpoints: uploadedCheckpoints,
              totalCheckpoints: initialSummary.totalPendingCheckpoints,
              uploadedTransactions: uploadedTransactions,
              totalTransactions: initialSummary.totalPendingTransactions,
              uploadedLastCalls: uploadedLastCalls,
              isRunning: true,
            ),
          );
          try {
            final ids = await _remote.flushTransactionsForRoute(
              routeId: resolvedRouteId,
              routeDate: date,
            );
            uploadedTransactions += ids.length;
          } catch (e) {
            errors.add('Transactions ($date): $e');
          }
        }

        // ── STEP 4: Pending Last Call ───────────────────────────────────────
        final pendingLast = await _storage.getPendingCall(date, isFirst: false);
        if (pendingLast != null) {
          if (!checkpointsCompletedForDate && !hitDocumentLimitOnCheckpoints) {
            warnings.add(
              'Deferred Last Call ($date) until remaining checkpoints finish uploading.',
            );
            continue;
          }

          report(
            OfflineRescueProgress(
              stage: RescueStage.lastCall,
              currentDate: date,
              message: 'Uploading Last Call for $date...',
              uploadedFirstCalls: uploadedFirstCalls,
              uploadedCheckpoints: uploadedCheckpoints,
              totalCheckpoints: initialSummary.totalPendingCheckpoints,
              uploadedTransactions: uploadedTransactions,
              totalTransactions: initialSummary.totalPendingTransactions,
              uploadedLastCalls: uploadedLastCalls,
              isRunning: true,
            ),
          );

          final lastOutcome = await _syncPendingLastCall(
            pendingLast,
            authedUid: authedUid,
            resolvedRouteId: resolvedRouteId,
            session: session,
            warnings: warnings,
          );
          if (lastOutcome.succeeded) {
            uploadedLastCalls++;
          } else {
            errors.add('Last Call ($date): ${lastOutcome.error}');
          }
        }
      }

      final afterSummary = await _storage.getPendingSummary();
      final allOk = afterSummary.totalPendingItems == 0 && errors.isEmpty;

      if (uploadedFirstCalls > 0 ||
          uploadedCheckpoints > 0 ||
          uploadedTransactions > 0 ||
          uploadedLastCalls > 0) {
        try {
          await prefs?.setString(
            'last_flush_time',
            DateTime.now().toIso8601String(),
          );
        } catch (_) {}
      }

      await _storage.recordSyncOutcome(
        success: allOk,
        errorMessage: errors.isEmpty ? null : errors.first,
      );

      try {
        await prefs?.setBool('last_flush_failed', !allOk);
      } catch (_) {}

      report(
        OfflineRescueProgress(
          stage: allOk ? RescueStage.completed : RescueStage.error,
          message: allOk
              ? 'All offline data rescued and uploaded!'
              : (errors.isNotEmpty
                  ? errors.first
                  : '${afterSummary.totalPendingItems} item(s) still pending.'),
          uploadedFirstCalls: uploadedFirstCalls,
          uploadedCheckpoints: uploadedCheckpoints,
          totalCheckpoints: initialSummary.totalPendingCheckpoints,
          uploadedTransactions: uploadedTransactions,
          totalTransactions: initialSummary.totalPendingTransactions,
          uploadedLastCalls: uploadedLastCalls,
          isRunning: false,
        ),
      );

      return OfflineRescueResult(
        online: true,
        uploadedFirstCalls: uploadedFirstCalls,
        uploadedCheckpoints: uploadedCheckpoints,
        compactedCheckpointsRemoved: compactedRemoved,
        uploadedTransactions: uploadedTransactions,
        uploadedLastCalls: uploadedLastCalls,
        remainingFirstCalls: afterSummary.totalPendingFirstCalls,
        remainingCheckpoints: afterSummary.totalPendingCheckpoints,
        remainingTransactions: afterSummary.totalPendingTransactions,
        remainingLastCalls: afterSummary.totalPendingLastCalls,
        warnings: warnings,
        errors: errors,
      );
    } finally {
      if (acquiredCrossIsolateLock) {
        try {
          await prefs?.remove(_syncLockKey);
        } catch (_) {}
      }
      _isRunningInIsolate = false;
    }
  }

  Future<({bool succeeded, String routeId, String? error})>
  _syncPendingFirstCall(
    PendingOfflineCall call, {
    required String authedUid,
    required List<String> warnings,
  }) async {
    try {
      final salesmanId =
          call.salesmanId.isNotEmpty ? call.salesmanId : authedUid;
      final imageUrl = await _uploadOrFallbackCallPhoto(
        call: call,
        salesmanId: salesmanId,
        warnings: warnings,
      );

      // Reconcile against server first so encoder-created or previously
      // partially-uploaded routes are updated in-place (no duplicate docs).
      final existingRoutes = await _remote.getRoutesBySalesmanFromServer(
        salesmanId,
        call.date,
      );

      final routePoint = call.toRoutePoint(overrideImageUrl: imageUrl);
      String committedRouteId;

      if (existingRoutes.isNotEmpty) {
        final existing = existingRoutes.first;
        committedRouteId = existing.routeId;
        if (!existing.hasFirstCall || existing.first.imageUrl.isEmpty) {
          await _remote.updateRoute(committedRouteId, {
            'first': routePoint.toMap(),
            'hasFirstCall': true,
            'firstRetakeRequested': false,
            'firstRetakeApproved': false,
          });
        }
      } else {
        committedRouteId = call.routeId;
        await _remote.createRoute(
          salesmanId: salesmanId,
          supervisorId: call.supervisorId,
          date: call.date,
          first: routePoint,
          last: routePoint,
          hasFirstCall: true,
          hasLastCall: false,
          companyId: call.companyId,
          customRouteId: committedRouteId,
        );
      }

      await _storage.markCallSyncedAndReconcileRouteId(
        date: call.date,
        routeId: committedRouteId,
        isFirst: true,
        uploadedImageUrl: imageUrl,
      );

      return (succeeded: true, routeId: committedRouteId, error: null);
    } catch (e) {
      final errText = e.toString();
      await _storage.updatePendingCall(
        call.copyWith(
          attempts: call.attempts + 1,
          lastError: errText,
          lastAttemptAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return (succeeded: false, routeId: call.routeId, error: errText);
    }
  }

  Future<({bool succeeded, String routeId, String? error})> _syncPendingLastCall(
    PendingOfflineCall call, {
    required String authedUid,
    required String? resolvedRouteId,
    required OfflineSessionRecord? session,
    required List<String> warnings,
  }) async {
    try {
      final salesmanId =
          call.salesmanId.isNotEmpty ? call.salesmanId : authedUid;
      final imageUrl = await _uploadOrFallbackCallPhoto(
        call: call,
        salesmanId: salesmanId,
        warnings: warnings,
      );

      final existingRoutes = await _remote.getRoutesBySalesmanFromServer(
        salesmanId,
        call.date,
      );

      final lastPoint = call.toRoutePoint(overrideImageUrl: imageUrl);
      String committedRouteId;

      if (existingRoutes.isNotEmpty) {
        committedRouteId = existingRoutes.first.routeId;
        await _remote.updateRoute(committedRouteId, {
          'last': lastPoint.toMap(),
          'hasLastCall': true,
          'lastRetakeRequested': false,
          'lastRetakeApproved': false,
        });
      } else {
        committedRouteId = (resolvedRouteId?.isNotEmpty == true)
            ? resolvedRouteId!
            : call.routeId;
        final fallbackFirst = session?.toFirstRoutePoint() ?? lastPoint;
        await _remote.createRoute(
          salesmanId: salesmanId,
          supervisorId: call.supervisorId,
          date: call.date,
          first: fallbackFirst,
          last: lastPoint,
          hasFirstCall: true,
          hasLastCall: true,
          companyId: call.companyId,
          customRouteId: committedRouteId,
        );
      }

      await _storage.markCallSyncedAndReconcileRouteId(
        date: call.date,
        routeId: committedRouteId,
        isFirst: false,
        uploadedImageUrl: imageUrl,
      );

      return (succeeded: true, routeId: committedRouteId, error: null);
    } catch (e) {
      final errText = e.toString();
      await _storage.updatePendingCall(
        call.copyWith(
          attempts: call.attempts + 1,
          lastError: errText,
          lastAttemptAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return (succeeded: false, routeId: call.routeId, error: errText);
    }
  }

  /// Uploads the pending call photo, trying `localImagePath` then
  /// `stampedLocalImagePath`. If both files are missing on disk, never drops
  /// the pending call — returns empty `imageUrl` with a warning so the route,
  /// checkpoints, and transactions are still rescued.
  Future<String> _uploadOrFallbackCallPhoto({
    required PendingOfflineCall call,
    required String salesmanId,
    required List<String> warnings,
  }) async {
    final cachedUrl = (call.uploadedImageUrl ?? '').trim();
    if (cachedUrl.isNotEmpty) return cachedUrl;

    File? photoFile;
    if (call.localImagePath != null &&
        call.localImagePath!.isNotEmpty &&
        File(call.localImagePath!).existsSync()) {
      photoFile = File(call.localImagePath!);
    } else if (call.stampedLocalImagePath != null &&
        call.stampedLocalImagePath!.isNotEmpty &&
        File(call.stampedLocalImagePath!).existsSync()) {
      photoFile = File(call.stampedLocalImagePath!);
    }

    if (photoFile == null) {
      warnings.add(
        '${call.isFirst ? "First" : "Last"} Call (${call.date}) local photo missing; rescued route metadata without photo.',
      );
      return '';
    }

    final uploadedUrl = await _remote.uploadCallImage(
      photoFile,
      salesmanId,
      call.timestamp,
    );

    // Persist uploaded URL immediately so retries never re-upload the image.
    await _storage.updatePendingCall(
      call.copyWith(uploadedImageUrl: uploadedUrl),
    );
    return uploadedUrl;
  }
}
