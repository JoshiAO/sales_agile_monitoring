import 'dart:math';
import 'package:flutter/foundation.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/approval_request_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/company_branding_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:uuid/uuid.dart';
import 'firebase_service.dart';

class FirestoreService {
  static final FirestoreService _instance = FirestoreService._internal();

  factory FirestoreService() {
    return _instance;
  }

  FirestoreService._internal();

  final FirebaseService _firebaseService = FirebaseService();
  static const uuid = Uuid();

  static String _agileDocId({
    required String date,
    required String salesmanId,
  }) {
    return '${date}_$salesmanId';
  }

  static String _announcementDocId() => uuid.v4();

  // User Management
  Future<void> createUser({
    required String uid,
    required String email,
    required UserRole role,
    String? supervisorId,
    String? encoderId,
    SalesmanClassification salesmanClassification =
        SalesmanClassification.booking,
    String? name,
    String? fsName,
    bool active = false,
    String? companyId,
    String? branchId,
    List<String> branchIds = const [],
    String? salesmanRefCode,
  }) async {
    final normalizedSingleBranch =
        (role == UserRole.salesman || role == UserRole.encoder)
            ? ((branchId?.trim().isNotEmpty == true) ? branchId!.trim() : null)
            : null;
    final normalizedMultiBranches =
        (role == UserRole.admin ||
                role == UserRole.manager ||
                role == UserRole.supervisor)
            ? branchIds
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toSet()
                .toList()
            : <String>[];
    final normalizedRefCode = role == UserRole.salesman &&
            salesmanRefCode != null &&
            salesmanRefCode.trim().isNotEmpty
        ? salesmanRefCode.trim().toUpperCase()
        : null;

    await _firebaseService.firestore.collection('users').doc(uid).set({
      'email': email,
      'name': name,
      'fsName': fsName,
      'role': roleToString(role),
      'active': active,
      'supervisorId': supervisorId,
      'encoderId': encoderId,
      'salesmanClassification':
          classificationToString(salesmanClassification),
      'profilePic': null,
      'logoutRequestPending': false,
      'logoutRequestApproved': false,
      'logoutRequestStatus': null,
      'logoutRequestedAt': null,
      'logoutResolvedAt': null,
      'logoutResolvedBy': null,
      'logoutResolvedByName': null,
      'fcmToken': null,
      'fcmTokenUpdatedAt': null,
      'company_ID': companyId,
      'branchId': normalizedSingleBranch,
      'branchIds': normalizedMultiBranches,
      'salesmanRefCode': normalizedRefCode,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  // Company Branding
  Future<CompanyBranding?> getCompanyBranding(String companyId) async {
    final collection = _firebaseService.firestore.collection('company_ID');

    // First try direct doc-id access for schemas where document id == company_ID.
    final doc = await collection.doc(companyId).get();
    if (doc.exists) {
      return CompanyBranding.fromMap(doc.data() ?? {}, companyId);
    }

    // Fallback for schemas where company_ID is a field, not the document id.
    final query = await collection
        .where('company_ID', isEqualTo: companyId)
        .limit(1)
        .get();

    if (query.docs.isEmpty) return null;
    final matched = query.docs.first;
    return CompanyBranding.fromMap(matched.data(), companyId);
  }

  // Company-scoped user queries
  Future<List<AppUser>> getUsersByRoleAndCompany(
    UserRole role,
    String companyId,
  ) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('users')
        .where('role', isEqualTo: roleToString(role))
        .where('company_ID', isEqualTo: companyId)
        .get();
    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  Future<List<AppUser>> getAllUsersByCompany(String companyId) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('users')
        .where('company_ID', isEqualTo: companyId)
        .get();
    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  // Company-scoped route queries
  Future<List<SalesRoute>> getAllRoutesByDateAndCompany(
    String companyId,
    String date,
  ) async {
    final routesMap = <String, SalesRoute>{};

    Future<void> fetchDirect() async {
      try {
        final directSnapshot = await _firebaseService.firestore
            .collection('routes')
            .where('company_ID', isEqualTo: companyId)
            .where('date', isEqualTo: date)
            .get();

        for (final doc in directSnapshot.docs) {
          routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
        }
      } catch (e) {
        debugPrint('[FirestoreService] Direct company route query failed: $e');
      }
    }

    Future<void> fetchBySupervisors() async {
      try {
        final supervisorsSnapshot = await _firebaseService.firestore
            .collection('users')
            .where('company_ID', isEqualTo: companyId)
            .where('role', isEqualTo: 'supervisor')
            .get();

        final supervisorIds =
            supervisorsSnapshot.docs.map((d) => d.id).toList();

        if (supervisorIds.isNotEmpty) {
          final batches = <Future<QuerySnapshot<Map<String, dynamic>>>>[];
          for (var i = 0; i < supervisorIds.length; i += 30) {
            final batch = supervisorIds.sublist(
              i,
              min(i + 30, supervisorIds.length),
            );
            batches.add(
              _firebaseService.firestore
                  .collection('routes')
                  .where('supervisorId', whereIn: batch)
                  .where('date', isEqualTo: date)
                  .get(),
            );
          }

          final snapshots = await Future.wait(batches);
          for (final routeSnapshot in snapshots) {
            for (final doc in routeSnapshot.docs) {
              routesMap.putIfAbsent(
                doc.id,
                () => SalesRoute.fromMap(doc.data(), routeId: doc.id),
              );
            }
          }
        }
      } catch (e) {
        debugPrint(
          '[FirestoreService] Supervisor fallback route query failed: $e',
        );
      }
    }

    await fetchDirect();
    if (routesMap.isEmpty) {
      await fetchBySupervisors();
    }
    return routesMap.values.toList();
  }

  Future<List<SalesRoute>> getAllRoutesByDateRangeAndCompany({
    required String companyId,
    required String startDate,
    required String endDate,
  }) async {
    final routesMap = <String, SalesRoute>{};

    // 1. Direct query using company_ID
    try {
      final directSnapshot = await _firebaseService.firestore
          .collection('routes')
          .where('company_ID', isEqualTo: companyId)
          .where('date', isGreaterThanOrEqualTo: startDate)
          .where('date', isLessThanOrEqualTo: endDate)
          .get();

      for (final doc in directSnapshot.docs) {
        routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
      }
    } catch (e) {
      debugPrint('[FirestoreService] Direct date range company route query failed: $e');
    }

    // 2. Fallback query via supervisor IDs only when direct company_ID query returns empty
    if (routesMap.isEmpty) {
      try {
        final supervisorsSnapshot = await _firebaseService.firestore
            .collection('users')
            .where('company_ID', isEqualTo: companyId)
            .where('role', isEqualTo: 'supervisor')
            .get();

        final supervisorIds =
            supervisorsSnapshot.docs.map((d) => d.id).toList();

        if (supervisorIds.isNotEmpty) {
          for (var i = 0; i < supervisorIds.length; i += 30) {
            final batch = supervisorIds.sublist(
              i,
              min(i + 30, supervisorIds.length),
            );
            final routeSnapshot = await _firebaseService.firestore
                .collection('routes')
                .where('supervisorId', whereIn: batch)
                .where('date', isGreaterThanOrEqualTo: startDate)
                .where('date', isLessThanOrEqualTo: endDate)
                .get();

            for (final doc in routeSnapshot.docs) {
              if (!routesMap.containsKey(doc.id)) {
                routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
              }
            }
          }
        }
      } catch (e) {
        debugPrint('[FirestoreService] Supervisor fallback date range route query failed: $e');
      }
    }

    return routesMap.values.toList();
  }

  Future<AppUser?> getUser(String uid) async {
    final doc = await _firebaseService.firestore
        .collection('users')
        .doc(uid)
        .get();
    if (!doc.exists) return null;
    return AppUser.fromMap(doc.data() ?? {}, uid: uid);
  }

  Future<void> updateUser(String uid, Map<String, dynamic> data) async {
    await _firebaseService.firestore.collection('users').doc(uid).update(data);
  }

  /// Syncs a salesman's recent route, agile target, and agile submission documents
  /// when their assigned supervisor changes (e.g. mid-day reassignment).
  /// Scoped to the last 31 days to avoid reading/writing unbounded historical docs.
  Future<void> syncSalesmanSupervisorAssignment({
    required String salesmanId,
    required String? supervisorId,
  }) async {
    if (supervisorId == null || supervisorId.isEmpty) return;

    final firestore = _firebaseService.firestore;
    final collections = ['routes', 'agile_targets', 'agile_submissions'];
    final cutoff = DateTime.now().subtract(const Duration(days: 31));
    final cutoffDate =
        '${cutoff.year.toString().padLeft(4, '0')}-${cutoff.month.toString().padLeft(2, '0')}-${cutoff.day.toString().padLeft(2, '0')}';

    try {
      final snapshots = await Future.wait(
        collections.map(
          (col) => firestore
              .collection(col)
              .where('salesmanId', isEqualTo: salesmanId)
              .where('date', isGreaterThanOrEqualTo: cutoffDate)
              .get(),
        ),
      );

      final docsToUpdate = <DocumentReference<Map<String, dynamic>>>[];
      for (final snapshot in snapshots) {
        for (final doc in snapshot.docs) {
          if (doc.data()['supervisorId'] != supervisorId) {
            docsToUpdate.add(doc.reference);
          }
        }
      }

      for (var i = 0; i < docsToUpdate.length; i += 400) {
        final end = min(i + 400, docsToUpdate.length);
        final batch = firestore.batch();
        for (final ref in docsToUpdate.sublist(i, end)) {
          batch.update(ref, {'supervisorId': supervisorId});
        }
        await batch.commit();
      }
    } catch (e) {
      debugPrint(
        '[FirestoreService] Failed to sync supervisorId for salesman $salesmanId: $e',
      );
    }
  }

  void _healSupervisorIdInBackground(
    List<DocumentReference<Map<String, dynamic>>> refs,
    String supervisorId,
  ) {
    if (refs.isEmpty) return;
    Future(() async {
      try {
        final firestore = _firebaseService.firestore;
        for (var i = 0; i < refs.length; i += 400) {
          final end = min(i + 400, refs.length);
          final batch = firestore.batch();
          for (final ref in refs.sublist(i, end)) {
            batch.update(ref, {'supervisorId': supervisorId});
          }
          await batch.commit();
        }
      } catch (_) {
        // Ignore if current user role lacks write permission (e.g. read-only fallback).
      }
    });
  }

  Future<void> toggleUserActive(String uid, bool active) async {
    await _firebaseService.firestore.collection('users').doc(uid).update({
      'active': active,
    });
  }

  Future<List<AppUser>> getUsersByRole(UserRole role) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('users')
        .where('role', isEqualTo: roleToString(role))
        .get();

    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  Future<List<AppUser>> getSalesmenByEncoder(
    String encoderId, {
    String? companyId,
  }) async {
    Query<Map<String, dynamic>> query = _firebaseService.firestore
        .collection('users')
        .where('encoderId', isEqualTo: encoderId)
        .where('role', isEqualTo: 'salesman');
    if (companyId != null && companyId.isNotEmpty) {
      query = query.where('company_ID', isEqualTo: companyId);
    }
    final querySnapshot = await query.get();
    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  Future<List<SalesRoute>> getRoutesBySalesmenAndDateRange({
    required List<String> salesmanIds,
    required String startDate,
    required String endDate,
  }) async {
    final uniqueIds = salesmanIds
        .where((id) => id.trim().isNotEmpty)
        .toSet()
        .toList();
    if (uniqueIds.isEmpty) return const [];

    final routesMap = <String, SalesRoute>{};
    for (var i = 0; i < uniqueIds.length; i += 30) {
      final batch = uniqueIds.sublist(i, min(i + 30, uniqueIds.length));
      final snapshot = await _firebaseService.firestore
          .collection('routes')
          .where('salesmanId', whereIn: batch)
          .where('date', isGreaterThanOrEqualTo: startDate)
          .where('date', isLessThanOrEqualTo: endDate)
          .get();

      for (final doc in snapshot.docs) {
        routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
      }
    }
    return routesMap.values.toList();
  }

  Future<List<AppUser>> getSupervisorTeam(String supervisorId) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('users')
        .where('supervisorId', isEqualTo: supervisorId)
        .get();

    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  Future<List<AppUser>> getAllUsers() async {
    final querySnapshot = await _firebaseService.firestore
        .collection('users')
        .get();

    return querySnapshot.docs
        .map((doc) => AppUser.fromMap(doc.data(), uid: doc.id))
        .toList();
  }

  // Route Management
  Future<String> createRoute({
    required String salesmanId,
    required String supervisorId,
    required String date,
    required RoutePoint first,
    required RoutePoint last,
    bool hasFirstCall = true,
    bool hasLastCall = true,
    List<RouteCheckpoint> checkpoints = const [],
    double? distance,
    String? companyId,
    String? customRouteId,
  }) async {
    final routeId = customRouteId ?? uuid.v4();

    await _firebaseService.firestore.collection('routes').doc(routeId).set({
      'salesmanId': salesmanId,
      'supervisorId': supervisorId,
      'date': date,
      'first': first.toMap(),
      'last': last.toMap(),
      'hasFirstCall': hasFirstCall,
      'hasLastCall': hasLastCall,
      'checkpoints': FieldValue.arrayUnion(
        checkpoints.map((checkpoint) => checkpoint.toMap()).toList(),
      ),
      'distance': distance,
      'company_ID': ?companyId,
      'firstRetakeRequested': false,
      'firstRetakeApproved': false,
      'lastRetakeRequested': false,
      'lastRetakeApproved': false,
      'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    return routeId;
  }

  Future<List<SalesRoute>> getRoutesByDate(
    String supervisorId,
    String date, {
    List<String>? salesmanIds,
  }) async {
    final routesMap = <String, SalesRoute>{};
    final teamIds = salesmanIds
        ?.where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    // When explicit team salesmanIds are provided (e.g. Superuser/Manager preview),
    // query directly by salesmanId in a single pass to handle mid-day supervisor
    // reassignments without reading every route document twice.
    if (teamIds != null && teamIds.isNotEmpty) {
      try {
        final staleRefs = <DocumentReference<Map<String, dynamic>>>[];
        for (var i = 0; i < teamIds.length; i += 30) {
          final batch = teamIds.sublist(i, min(i + 30, teamIds.length));
          final teamSnapshot = await _firebaseService.firestore
              .collection('routes')
              .where('salesmanId', whereIn: batch)
              .where('date', isEqualTo: date)
              .get();

          for (final doc in teamSnapshot.docs) {
            routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
            if (doc.data()['supervisorId'] != supervisorId) {
              staleRefs.add(doc.reference);
            }
          }
        }
        _healSupervisorIdInBackground(staleRefs, supervisorId);
        return routesMap.values.toList();
      } catch (e) {
        debugPrint('[FirestoreService] Team route query failed, falling back: $e');
      }
    }

    final querySnapshot = await _firebaseService.firestore
        .collection('routes')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isEqualTo: date)
        .get();

    for (final doc in querySnapshot.docs) {
      routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
    }

    return routesMap.values.toList();
  }

  Future<List<SalesRoute>> getAllRoutesByDate(String date) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('routes')
        .where('date', isEqualTo: date)
        .get();

    return querySnapshot.docs
        .map((doc) => SalesRoute.fromMap(doc.data(), routeId: doc.id))
        .toList();
  }

  Future<List<SalesRoute>> getAllRoutesByDateRange({
    required String startDate,
    required String endDate,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('routes')
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    return querySnapshot.docs
        .map((doc) => SalesRoute.fromMap(doc.data(), routeId: doc.id))
        .toList();
  }

  Future<List<SalesRoute>> getRoutesForSupervisorByDateRange({
    required String supervisorId,
    required String startDate,
    required String endDate,
    List<String>? salesmanIds,
  }) async {
    final routesMap = <String, SalesRoute>{};
    final teamIds = salesmanIds
        ?.where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (teamIds != null && teamIds.isNotEmpty) {
      try {
        final staleRefs = <DocumentReference<Map<String, dynamic>>>[];
        for (var i = 0; i < teamIds.length; i += 30) {
          final batch = teamIds.sublist(i, min(i + 30, teamIds.length));
          final teamSnapshot = await _firebaseService.firestore
              .collection('routes')
              .where('salesmanId', whereIn: batch)
              .where('date', isGreaterThanOrEqualTo: startDate)
              .where('date', isLessThanOrEqualTo: endDate)
              .get();

          for (final doc in teamSnapshot.docs) {
            routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
            if (doc.data()['supervisorId'] != supervisorId) {
              staleRefs.add(doc.reference);
            }
          }
        }
        _healSupervisorIdInBackground(staleRefs, supervisorId);
        return routesMap.values.toList();
      } catch (e) {
        debugPrint(
          '[FirestoreService] Team date-range route query failed, falling back: $e',
        );
      }
    }

    final querySnapshot = await _firebaseService.firestore
        .collection('routes')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    for (final doc in querySnapshot.docs) {
      routesMap[doc.id] = SalesRoute.fromMap(doc.data(), routeId: doc.id);
    }

    return routesMap.values.toList();
  }

  Future<List<SalesRoute>> getRoutesBySalesman(
    String salesmanId,
    String date, {
    bool serverOnly = false,
  }) async {
    final query = _firebaseService.firestore
        .collection('routes')
        .where('salesmanId', isEqualTo: salesmanId)
        .where('date', isEqualTo: date);
    final querySnapshot = serverOnly
        ? await query.get(const GetOptions(source: Source.server))
        : await query.get();

    return querySnapshot.docs
        .map((doc) => SalesRoute.fromMap(doc.data(), routeId: doc.id))
        .toList();
  }

  Future<void> updateRoute(String routeId, Map<String, dynamic> data) async {
    await _firebaseService.firestore
        .collection('routes')
        .doc(routeId)
        .update(data);
  }

  Future<void> appendRouteCheckpoint(
    String routeId,
    RouteCheckpoint checkpoint,
  ) async {
    await appendRouteCheckpointsBatch(routeId, [checkpoint]);
  }

  Future<void> appendRouteCheckpointsBatch(
    String routeId,
    List<RouteCheckpoint> checkpoints, {
    String? expectedRouteDate,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (checkpoints.isEmpty) return;

    final validCheckpoints = checkpoints.where((cp) {
      if (expectedRouteDate == null || expectedRouteDate.isEmpty) return true;
      final cpDateStr = DateFormat('yyyy-MM-dd').format(cp.timestamp);
      return cpDateStr == expectedRouteDate;
    }).toList();

    if (validCheckpoints.isEmpty) return;

    final docRef = _firebaseService.firestore.collection('routes').doc(routeId);

    // Perform a direct .update() without a preceding .get():
    // 1. Saves 1 Firestore Read per batch upload (keeping the project well within
    //    the Firebase Spark Free Tier quota for 50+ salesmen).
    // 2. Natively throws FirebaseException(code: 'not-found') if the route doc
    //    has not been created yet (e.g., pending First Call still waiting),
    //    so offline rescue keeps the checkpoints safely queued.
    await docRef.update({
      'checkpoints': FieldValue.arrayUnion(
        validCheckpoints.map((c) => c.toMap()).toList(),
      ),
    }).timeout(timeout);
  }

  /// Deduplicates a raw Firestore `transactions` list by `RouteTransaction.dedupeKey`,
  /// keeping the highest-revision / most complete copy for each invoice.
  static List<Map<String, dynamic>> _deduplicateRawTransactionMaps(
    List<dynamic> rawList,
  ) {
    final bestByKey = <String, ({RouteTransaction tx, Map<String, dynamic> map})>{};
    for (final item in rawList) {
      if (item is! Map<String, dynamic>) continue;
      final tx = RouteTransaction.fromMap(item);
      final key = tx.dedupeKey;
      final existing = bestByKey[key];
      if (existing == null || tx.isBetterDuplicateThan(existing.tx)) {
        bestByKey[key] = (tx: tx, map: item);
      }
    }
    return bestByKey.values.map((e) => e.map).toList();
  }

  /// Appends captured invoice transactions to `routes/{routeId}.transactions`
  /// using a dedupe-safe Firestore transaction so retries after an Encoder SI
  /// edit NEVER duplicate an existing invoice and NEVER downgrade `siRevision`.
  /// Throws `FirebaseException(code: 'not-found')` when the route doc does not
  /// exist yet so offline queues wait safely for First Call.
  Future<void> appendRouteTransactionsBatch(
    String routeId,
    List<RouteTransaction> transactions, {
    String? expectedRouteDate,
  }) async {
    if (transactions.isEmpty) return;

    final validTransactions = RouteTransaction.deduplicate(
      transactions.where((tx) {
        if (expectedRouteDate == null || expectedRouteDate.isEmpty) return true;
        return tx.routeDate == expectedRouteDate;
      }),
    );

    if (validTransactions.isEmpty) return;

    final db = _firebaseService.firestore;
    final docRef = db.collection('routes').doc(routeId);

    await db.runTransaction<void>((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists || snap.data() == null) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'not-found',
          message: 'Route document $routeId not found.',
        );
      }

      final rawList = List<dynamic>.from(
        (snap.data()!['transactions'] as List<dynamic>?) ?? const [],
      );
      final existingIndexByKey = <String, int>{};
      final existingTxByKey = <String, RouteTransaction>{};
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is Map<String, dynamic>) {
          final parsed = RouteTransaction.fromMap(item);
          existingIndexByKey.putIfAbsent(parsed.dedupeKey, () => i);
          existingTxByKey.putIfAbsent(parsed.dedupeKey, () => parsed);
        }
      }

      var changed = false;
      for (final incoming in validTransactions) {
        final key = incoming.dedupeKey;
        final existingIdx = existingIndexByKey[key];
        if (existingIdx == null) {
          existingIndexByKey[key] = rawList.length;
          existingTxByKey[key] = incoming;
          rawList.add(incoming.toFirestoreMap());
          changed = true;
        } else {
          final existingTx = existingTxByKey[key]!;
          if (incoming.isBetterDuplicateThan(existingTx)) {
            rawList[existingIdx] = incoming.toFirestoreMap();
            existingTxByKey[key] = incoming;
            changed = true;
          }
        }
      }

      if (changed) {
        tx.update(docRef, {'transactions': rawList});
      }
    }).timeout(const Duration(seconds: 12));
  }

  /// Writes a heartbeat timestamp to the route document.
  /// Used by the background service alive-ping to prove the OS hasn't killed it.
  /// Check 'last_ping' in Firestore console after testing.
  Future<void> updateRoutePing(String routeId) async {
    await _firebaseService.firestore.collection('routes').doc(routeId).update({
      'last_ping': FieldValue.serverTimestamp(),
    });
  }


  Future<void> savePolylineCache(
    String routeId,
    List<CachedPolylinePoint> points, {
    bool isApproximate = false,
  }) async {
    // Deprecated in v2.2.2: 1-minute checkpoints provide smooth routes directly.
  }

  Future<void> requestCallRetake({
    required String routeId,
    required bool isFirst,
    required String requestedBy,
  }) async {
    await _firebaseService.firestore.collection('routes').doc(routeId).update({
      isFirst ? 'firstRetakeRequested' : 'lastRetakeRequested': true,
      isFirst ? 'firstRetakeApproved' : 'lastRetakeApproved': false,
      isFirst ? 'firstRetakeRequestedBy' : 'lastRetakeRequestedBy': requestedBy,
      isFirst ? 'firstRetakeRequestedAt' : 'lastRetakeRequestedAt':
          FieldValue.serverTimestamp(),
    });
  }

  Future<void> approveCallRetake({
    required String routeId,
    required bool isFirst,
    required String approvedBy,
  }) async {
    await _firebaseService.firestore.collection('routes').doc(routeId).update({
      isFirst ? 'firstRetakeRequested' : 'lastRetakeRequested': false,
      isFirst ? 'firstRetakeApproved' : 'lastRetakeApproved': true,
      isFirst ? 'firstRetakeApprovedBy' : 'lastRetakeApprovedBy': approvedBy,
      isFirst ? 'firstRetakeApprovedAt' : 'lastRetakeApprovedAt':
          FieldValue.serverTimestamp(),
    });
  }

  Future<void> deleteRoutesByIds(List<String> routeIds) async {
    if (routeIds.isEmpty) return;

    final firestore = _firebaseService.firestore;
    final chunks = <List<String>>[];
    for (var index = 0; index < routeIds.length; index += 400) {
      chunks.add(
        routeIds.sublist(
          index,
          index + 400 > routeIds.length ? routeIds.length : index + 400,
        ),
      );
    }

    for (final chunk in chunks) {
      final batch = firestore.batch();
      for (final routeId in chunk) {
        batch.delete(firestore.collection('routes').doc(routeId));
      }
      await batch.commit();
    }
  }

  /// Clears stored First/Last Call image URLs on routes without deleting
  /// checkpoints, timestamps, or captured transactions.
  Future<void> clearRouteImageUrls(List<SalesRoute> routes) async {
    if (routes.isEmpty) return;

    final firestore = _firebaseService.firestore;
    for (var index = 0; index < routes.length; index += 400) {
      final end = min(index + 400, routes.length);
      final batch = firestore.batch();
      for (final route in routes.sublist(index, end)) {
        final updates = <String, dynamic>{
          'imagesDeletedAt': FieldValue.serverTimestamp(),
        };
        if (route.first.imageUrl.trim().isNotEmpty) {
          updates['first.imageUrl'] = '';
        }
        if (route.hasLastCall && route.last.imageUrl.trim().isNotEmpty) {
          updates['last.imageUrl'] = '';
        }
        if (updates.length > 1) {
          batch.update(firestore.collection('routes').doc(route.routeId), updates);
        }
      }
      await batch.commit();
    }
  }

  Future<void> deleteUserData({
    required String uid,
    required UserRole role,
  }) async {
    final firestore = _firebaseService.firestore;

    // Delete user routes if the deleted account is a salesman.
    if (role == UserRole.salesman) {
      final routesSnapshot = await firestore
          .collection('routes')
          .where('salesmanId', isEqualTo: uid)
          .get();
      for (final doc in routesSnapshot.docs) {
        await doc.reference.delete();
      }
    }

    // If a supervisor is removed, clear assignments from its team.
    if (role == UserRole.supervisor) {
      final teamSnapshot = await firestore
          .collection('users')
          .where('supervisorId', isEqualTo: uid)
          .get();
      for (final doc in teamSnapshot.docs) {
        await doc.reference.update({'supervisorId': null});
      }
    }

    // If an encoder is removed, clear encoder assignments from salesmen.
    if (role == UserRole.encoder) {
      final assignedSnapshot = await firestore
          .collection('users')
          .where('encoderId', isEqualTo: uid)
          .get();
      for (final doc in assignedSnapshot.docs) {
        await doc.reference.update({'encoderId': null});
      }
    }

    await firestore.collection('users').doc(uid).delete();
  }

  Future<void> requestLogoutApproval({required String uid}) async {
    await _firebaseService.firestore.collection('users').doc(uid).update({
      'logoutRequestPending': true,
      'logoutRequestApproved': false,
      'logoutRequestStatus': 'pending',
      'logoutRequestedAt': FieldValue.serverTimestamp(),
      'logoutResolvedAt': null,
      'logoutResolvedBy': null,
    });
  }

  Future<void> resolveLogoutApproval({
    required String uid,
    required bool approved,
    required String resolvedBy,
    required String resolvedByName,
  }) async {
    await _firebaseService.firestore.collection('users').doc(uid).update({
      'logoutRequestPending': false,
      'logoutRequestApproved': approved,
      'logoutRequestStatus': approved ? 'approved' : 'rejected',
      'logoutResolvedAt': FieldValue.serverTimestamp(),
      'logoutResolvedBy': resolvedBy,
      'logoutResolvedByName': resolvedByName,
    });
  }

  Future<void> clearLogoutApproval({required String uid}) async {
    await _firebaseService.firestore.collection('users').doc(uid).update({
      'logoutRequestPending': false,
      'logoutRequestApproved': false,
      'logoutRequestStatus': null,
      'logoutRequestedAt': null,
      'logoutResolvedAt': null,
      'logoutResolvedBy': null,
      'logoutResolvedByName': null,
    });
  }

  // Agile Targets
  Future<void> upsertAgileTarget({
    required String supervisorId,
    required String salesmanId,
    required String date,
    required int productiveCallsTarget,
    required double sttTarget,
  }) async {
    final docId = _agileDocId(date: date, salesmanId: salesmanId);

    await _firebaseService.firestore
        .collection('agile_targets')
        .doc(docId)
        .set({
          'supervisorId': supervisorId,
          'salesmanId': salesmanId,
          'date': date,
          'productiveCallsTarget': productiveCallsTarget,
          'sttTarget': sttTarget,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
  }

  /// Groups [targets] into Firestore `WriteBatch` chunks that stay strictly
  /// under both the 500-write batch limit (`<= 400`) and Firestore Security
  /// Rules' 20-`get()/exists()` limit per batch (`<= 6` distinct `salesmanId`s
  /// per batch, since `isSupervisorOf(salesmanId)` reads `users/{salesmanId}`).
  @visibleForTesting
  static List<List<AgileTarget>> chunkAgileTargetsForBatches(
    List<AgileTarget> targets, {
    int maxOpsPerBatch = 400,
    int maxDistinctSalesmenPerBatch = 6,
  }) {
    if (targets.isEmpty) return const [];

    // Group by salesmanId first so all days for one salesman share a single
    // cached security-rule `users/{salesmanId}` read inside the same batch.
    final grouped = <String, List<AgileTarget>>{};
    for (final target in targets) {
      grouped.putIfAbsent(target.salesmanId, () => <AgileTarget>[]).add(target);
    }

    final chunks = <List<AgileTarget>>[];
    var currentChunk = <AgileTarget>[];
    var currentSalesmenCount = 0;

    for (final entry in grouped.entries) {
      final salesmanTargets = entry.value;
      var offset = 0;
      while (offset < salesmanTargets.length) {
        final remainingInChunk = maxOpsPerBatch - currentChunk.length;
        if (currentChunk.isNotEmpty &&
            (currentSalesmenCount >= maxDistinctSalesmenPerBatch ||
                remainingInChunk <= 0)) {
          chunks.add(currentChunk);
          currentChunk = <AgileTarget>[];
          currentSalesmenCount = 0;
        }

        final take = min(
          maxOpsPerBatch - currentChunk.length,
          salesmanTargets.length - offset,
        );
        currentChunk.addAll(salesmanTargets.sublist(offset, offset + take));
        currentSalesmenCount++;
        offset += take;
      }
    }

    if (currentChunk.isNotEmpty) {
      chunks.add(currentChunk);
    }
    return chunks;
  }

  /// Batch-upserts multiple [AgileTarget] documents in Firestore `WriteBatch`
  /// chunks safe for Firestore Security Rules' per-batch `get()/exists()` cap.
  Future<void> batchUpsertAgileTargets(List<AgileTarget> targets) async {
    if (targets.isEmpty) return;

    final collection = _firebaseService.firestore.collection('agile_targets');
    final chunks = chunkAgileTargetsForBatches(targets);

    for (final chunk in chunks) {
      final batch = _firebaseService.firestore.batch();
      for (final target in chunk) {
        final docId = _agileDocId(
          date: target.date,
          salesmanId: target.salesmanId,
        );
        batch.set(
          collection.doc(docId),
          {
            'supervisorId': target.supervisorId,
            'salesmanId': target.salesmanId,
            'date': target.date,
            'productiveCallsTarget': target.productiveCallsTarget,
            'sttTarget': target.sttTarget,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }
      await batch.commit();
    }
  }

  Future<Map<String, AgileTarget>> getAgileTargetsForSupervisorByDate({
    required String supervisorId,
    required String date,
    List<String>? salesmanIds,
  }) async {
    final map = <String, AgileTarget>{};
    final teamIds = salesmanIds
        ?.where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (teamIds != null && teamIds.isNotEmpty) {
      try {
        final staleRefs = <DocumentReference<Map<String, dynamic>>>[];
        for (var i = 0; i < teamIds.length; i += 30) {
          final batch = teamIds.sublist(i, min(i + 30, teamIds.length));
          final teamSnapshot = await _firebaseService.firestore
              .collection('agile_targets')
              .where('salesmanId', whereIn: batch)
              .where('date', isEqualTo: date)
              .get();
          for (final doc in teamSnapshot.docs) {
            final target = AgileTarget.fromMap(doc.data());
            map[target.salesmanId] = target;
            if (doc.data()['supervisorId'] != supervisorId) {
              staleRefs.add(doc.reference);
            }
          }
        }
        _healSupervisorIdInBackground(staleRefs, supervisorId);
        return map;
      } catch (e) {
        debugPrint('[FirestoreService] Team agile targets query failed, falling back: $e');
      }
    }

    final querySnapshot = await _firebaseService.firestore
        .collection('agile_targets')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isEqualTo: date)
        .get();

    for (final doc in querySnapshot.docs) {
      final target = AgileTarget.fromMap(doc.data());
      map[target.salesmanId] = target;
    }

    return map;
  }

  Future<Map<String, AgileTarget>> getAgileTargetsForSupervisorByDateRange({
    required String supervisorId,
    required String startDate,
    required String endDate,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_targets')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    final map = <String, AgileTarget>{};
    for (final doc in querySnapshot.docs) {
      final target = AgileTarget.fromMap(doc.data());
      map[_agileDocId(date: target.date, salesmanId: target.salesmanId)] =
          target;
    }
    return map;
  }

  Future<Map<String, AgileTarget>> getAgileTargetsByDate({
    required String date,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_targets')
        .where('date', isEqualTo: date)
        .get();

    final map = <String, AgileTarget>{};
    for (final doc in querySnapshot.docs) {
      final target = AgileTarget.fromMap(doc.data());
      map[target.salesmanId] = target;
    }
    return map;
  }

  Future<Map<String, AgileTarget>> getAgileTargetsByDateRange({
    required String startDate,
    required String endDate,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_targets')
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    final map = <String, AgileTarget>{};
    for (final doc in querySnapshot.docs) {
      final target = AgileTarget.fromMap(doc.data());
      map[_agileDocId(date: target.date, salesmanId: target.salesmanId)] =
          target;
    }
    return map;
  }

  // Agile Submissions
  Future<void> submitAgileSubmission({
    required String supervisorId,
    required String salesmanId,
    required String date,
    required int totalCalls,
    required int productiveCalls,
    required double sttActual,
    required bool lastCallCompleted,
  }) async {
    final docId = _agileDocId(date: date, salesmanId: salesmanId);
    final docRef = _firebaseService.firestore
        .collection('agile_submissions')
        .doc(docId);

    await _firebaseService.firestore.runTransaction((tx) async {
      final existingDoc = await tx.get(docRef);
      if (existingDoc.exists) {
        final existing = AgileSubmission.fromMap(existingDoc.data() ?? {});
        if (existing.submitted) {
          throw StateError(
            'Agile submission is already finalized for this date.',
          );
        }
      }

      tx.set(docRef, {
        'supervisorId': supervisorId,
        'salesmanId': salesmanId,
        'date': date,
        'totalCalls': totalCalls,
        'productiveCalls': productiveCalls,
        'sttActual': sttActual,
        'lastCallCompleted': lastCallCompleted,
        'submitted': true,
        'submittedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    });
  }

  /// 1 Firestore read: fetches a single salesman's daily Agile target (`agile_targets/{date}_{salesmanId}`).
  Future<AgileTarget?> getAgileTargetForSalesmanByDate({
    required String salesmanId,
    required String date,
  }) async {
    final docId = _agileDocId(date: date, salesmanId: salesmanId);
    final doc = await _firebaseService.firestore
        .collection('agile_targets')
        .doc(docId)
        .get();
    if (!doc.exists) return null;
    return AgileTarget.fromMap(doc.data() ?? {});
  }

  Future<AgileSubmission?> getAgileSubmissionForSalesmanByDate({
    required String salesmanId,
    required String date,
  }) async {
    final docId = _agileDocId(date: date, salesmanId: salesmanId);
    final doc = await _firebaseService.firestore
        .collection('agile_submissions')
        .doc(docId)
        .get();
    if (!doc.exists) return null;
    return AgileSubmission.fromMap(doc.data() ?? {});
  }

  Future<Map<String, AgileSubmission>> getAgileSubmissionsForSupervisorByDate({
    required String supervisorId,
    required String date,
    List<String>? salesmanIds,
  }) async {
    final map = <String, AgileSubmission>{};
    final teamIds = salesmanIds
        ?.where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (teamIds != null && teamIds.isNotEmpty) {
      try {
        final staleRefs = <DocumentReference<Map<String, dynamic>>>[];
        for (var i = 0; i < teamIds.length; i += 30) {
          final batch = teamIds.sublist(i, min(i + 30, teamIds.length));
          final teamSnapshot = await _firebaseService.firestore
              .collection('agile_submissions')
              .where('salesmanId', whereIn: batch)
              .where('date', isEqualTo: date)
              .get();
          for (final doc in teamSnapshot.docs) {
            final submission = AgileSubmission.fromMap(doc.data());
            map[submission.salesmanId] = submission;
            if (doc.data()['supervisorId'] != supervisorId) {
              staleRefs.add(doc.reference);
            }
          }
        }
        _healSupervisorIdInBackground(staleRefs, supervisorId);
        return map;
      } catch (e) {
        debugPrint(
          '[FirestoreService] Team agile submissions query failed, falling back: $e',
        );
      }
    }

    final querySnapshot = await _firebaseService.firestore
        .collection('agile_submissions')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isEqualTo: date)
        .get();

    for (final doc in querySnapshot.docs) {
      final submission = AgileSubmission.fromMap(doc.data());
      map[submission.salesmanId] = submission;
    }

    return map;
  }

  Future<Map<String, AgileSubmission>>
  getAgileSubmissionsForSupervisorByDateRange({
    required String supervisorId,
    required String startDate,
    required String endDate,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_submissions')
        .where('supervisorId', isEqualTo: supervisorId)
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    final map = <String, AgileSubmission>{};
    for (final doc in querySnapshot.docs) {
      final submission = AgileSubmission.fromMap(doc.data());
      map[_agileDocId(
            date: submission.date,
            salesmanId: submission.salesmanId,
          )] =
          submission;
    }
    return map;
  }

  Future<Map<String, AgileSubmission>> getAllAgileSubmissionsByDate({
    required String date,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_submissions')
        .where('date', isEqualTo: date)
        .get();

    final map = <String, AgileSubmission>{};
    for (final doc in querySnapshot.docs) {
      final submission = AgileSubmission.fromMap(doc.data());
      map[submission.salesmanId] = submission;
    }
    return map;
  }

  Future<Map<String, AgileSubmission>> getAllAgileSubmissionsByDateRange({
    required String startDate,
    required String endDate,
  }) async {
    final querySnapshot = await _firebaseService.firestore
        .collection('agile_submissions')
        .where('date', isGreaterThanOrEqualTo: startDate)
        .where('date', isLessThanOrEqualTo: endDate)
        .get();

    final map = <String, AgileSubmission>{};
    for (final doc in querySnapshot.docs) {
      final submission = AgileSubmission.fromMap(doc.data());
      map[_agileDocId(
            date: submission.date,
            salesmanId: submission.salesmanId,
          )] =
          submission;
    }
    return map;
  }

  Future<void> createAnnouncement({
    required String createdBy,
    required UserRole creatorRole,
    required String title,
    required String message,
    required DateTime startAt,
    required DateTime endAt,
    required String occurrence,
    String? imageUrl,
  }) async {
    final firestore = _firebaseService.firestore;
    final trimmedTitle = title.trim();
    final trimmedMessage = message.trim();
    final now = DateTime.now();

    final announcementId = _announcementDocId();

    final announcementData = <String, dynamic>{
      'id': announcementId,
      'createdBy': createdBy,
      'creatorRole': roleToString(creatorRole),
      'title': trimmedTitle,
      'message': trimmedMessage,
      'startAt': Timestamp.fromDate(startAt),
      'endAt': Timestamp.fromDate(endAt),
      'occurrence': occurrence,
      'imageUrl': imageUrl?.trim() ?? '',
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'audience': creatorRole == UserRole.supervisor
          ? 'supervisor_team'
          : 'all_staff',
      if (creatorRole == UserRole.supervisor) 'supervisorId': createdBy,
    };

    final recipientIds = <String>{};
    String? creatorCompanyId;
    if (creatorRole != UserRole.supervisor) {
      final creatorSnap = await firestore.collection('users').doc(createdBy).get();
      creatorCompanyId = creatorSnap.data()?['company_ID'] as String?;
    }

    if (creatorRole == UserRole.supervisor) {
      final team = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .where('supervisorId', isEqualTo: createdBy)
          .get();
      recipientIds.addAll(team.docs.map((doc) => doc.id));
    } else if (creatorCompanyId != null && creatorCompanyId.isNotEmpty) {
      final salesmen = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .where('company_ID', isEqualTo: creatorCompanyId)
          .get();
      final supervisors = await firestore
          .collection('users')
          .where('role', isEqualTo: 'supervisor')
          .where('company_ID', isEqualTo: creatorCompanyId)
          .get();
      recipientIds.addAll(salesmen.docs.map((doc) => doc.id));
      recipientIds.addAll(supervisors.docs.map((doc) => doc.id));
    } else {
      final salesmen = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .get();
      final supervisors = await firestore
          .collection('users')
          .where('role', isEqualTo: 'supervisor')
          .get();
      recipientIds.addAll(salesmen.docs.map((doc) => doc.id));
      recipientIds.addAll(supervisors.docs.map((doc) => doc.id));
    }

    final announcementBatch = firestore.batch();
    announcementBatch.set(
      firestore.collection('announcements').doc(announcementId),
      {
        ...announcementData,
        if (creatorCompanyId != null && creatorCompanyId.isNotEmpty)
          'company_ID': creatorCompanyId,
      },
    );
    await announcementBatch.commit();

    // Chunk notification writes to stay safely below Firestore's 500-write batch limit.
    final recipientList = recipientIds.toList();
    const chunkSize = 400;
    for (var i = 0; i < recipientList.length; i += chunkSize) {
      final chunk = recipientList.sublist(
        i,
        (i + chunkSize).clamp(0, recipientList.length),
      );
      final batch = firestore.batch();
      for (final recipientId in chunk) {
        final notificationRef = firestore
            .collection('users')
            .doc(recipientId)
            .collection('notifications')
            .doc();
        batch.set(notificationRef, {
          'announcementId': announcementId,
          'title': trimmedTitle,
          'message': trimmedMessage,
          'status': 'info',
          'occurrence': occurrence,
          'imageUrl': imageUrl?.trim() ?? '',
          'startAt': Timestamp.fromDate(startAt),
          'endAt': Timestamp.fromDate(endAt),
          'createdAt': FieldValue.serverTimestamp(),
          'publishedAt': Timestamp.fromDate(now),
          'readAt': null,
        });
      }
      await batch.commit();
    }
  }

  Future<void> updateAnnouncement({
    required String announcementId,
    required String title,
    required String message,
    required DateTime startAt,
    required DateTime endAt,
    required String occurrence,
    String? imageUrl,
  }) async {
    final firestore = _firebaseService.firestore;
    final trimmedTitle = title.trim();
    final trimmedMessage = message.trim();

    final announcementRef = firestore.collection('announcements').doc(announcementId);
    final announcementSnap = await announcementRef.get();
    if (!announcementSnap.exists) {
      throw Exception('Announcement not found.');
    }

    final announcementData = announcementSnap.data() ?? const <String, dynamic>{};
    final audience = announcementData['audience'] as String? ?? 'all_staff';
    final supervisorId = announcementData['supervisorId'] as String?;

    final recipientIds = <String>{};
    if (audience == 'supervisor_team' && supervisorId != null) {
      final team = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .where('supervisorId', isEqualTo: supervisorId)
          .get();
      recipientIds.addAll(team.docs.map((doc) => doc.id));
    } else {
      final salesmen = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .get();
      final supervisors = await firestore
          .collection('users')
          .where('role', isEqualTo: 'supervisor')
          .get();
      recipientIds.addAll(salesmen.docs.map((doc) => doc.id));
      recipientIds.addAll(supervisors.docs.map((doc) => doc.id));
    }

    await announcementRef.update({
      'title': trimmedTitle,
      'message': trimmedMessage,
      'startAt': Timestamp.fromDate(startAt),
      'endAt': Timestamp.fromDate(endAt),
      'occurrence': occurrence,
      'imageUrl': imageUrl?.trim() ?? '',
      'updatedAt': FieldValue.serverTimestamp(),
    });

    try {
      // Fetch notification docs for all recipients in parallel (max 10 concurrent).
      final notificationDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      final recipientList = recipientIds.toList();
      for (var i = 0; i < recipientList.length; i += 10) {
        final chunk = recipientList.sublist(
          i,
          (i + 10 > recipientList.length) ? recipientList.length : i + 10,
        );
        final snapshots = await Future.wait(
          chunk.map((recipientId) => firestore
              .collection('users')
              .doc(recipientId)
              .collection('notifications')
              .where('announcementId', isEqualTo: announcementId)
              .get()),
        );
        for (final snapshot in snapshots) {
          notificationDocs.addAll(snapshot.docs);
        }
      }

      for (var i = 0; i < notificationDocs.length; i += 400) {
        final upper =
            (i + 400 > notificationDocs.length) ? notificationDocs.length : i + 400;
        final batch = firestore.batch();
        for (final doc in notificationDocs.sublist(i, upper)) {
          batch.update(doc.reference, {
            'title': trimmedTitle,
            'message': trimmedMessage,
            'startAt': Timestamp.fromDate(startAt),
            'endAt': Timestamp.fromDate(endAt),
            'occurrence': occurrence,
            'imageUrl': imageUrl?.trim() ?? '',
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      // Announcement update already succeeded; do not fail edit UI on fan-out permission gaps.
      if (e.code != 'permission-denied') {
        rethrow;
      }
    }
  }

  Future<void> deleteAnnouncement({required String announcementId}) async {
    final firestore = _firebaseService.firestore;

    final announcementRef = firestore.collection('announcements').doc(announcementId);
    final announcementSnap = await announcementRef.get();
    final announcementData = announcementSnap.data() ?? const <String, dynamic>{};
    final audience = announcementData['audience'] as String? ?? 'all_staff';
    final supervisorId = announcementData['supervisorId'] as String?;

    final recipientIds = <String>{};
    if (audience == 'supervisor_team' && supervisorId != null) {
      final team = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .where('supervisorId', isEqualTo: supervisorId)
          .get();
      recipientIds.addAll(team.docs.map((doc) => doc.id));
    } else {
      final salesmen = await firestore
          .collection('users')
          .where('role', isEqualTo: 'salesman')
          .get();
      final supervisors = await firestore
          .collection('users')
          .where('role', isEqualTo: 'supervisor')
          .get();
      recipientIds.addAll(salesmen.docs.map((doc) => doc.id));
      recipientIds.addAll(supervisors.docs.map((doc) => doc.id));
    }

    await announcementRef.delete();

    try {
      final notificationDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      for (final recipientId in recipientIds) {
        final snapshot = await firestore
            .collection('users')
            .doc(recipientId)
            .collection('notifications')
            .where('announcementId', isEqualTo: announcementId)
            .get();
        notificationDocs.addAll(snapshot.docs);
      }

      for (var i = 0; i < notificationDocs.length; i += 400) {
        final upper =
            (i + 400 > notificationDocs.length) ? notificationDocs.length : i + 400;
        final batch = firestore.batch();
        for (final doc in notificationDocs.sublist(i, upper)) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') {
        rethrow;
      }
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchAnnouncementsByCreator({
    required String creatorId,
  }) {
    return _firebaseService.firestore
        .collection('announcements')
        .where('createdBy', isEqualTo: creatorId)
        .orderBy('createdAt', descending: true)
        .snapshots();
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchActiveAnnouncements() {
    return _firebaseService.firestore
        .collection('announcements')
        .where('endAt', isGreaterThanOrEqualTo: Timestamp.now())
        .orderBy('endAt')
        .snapshots();
  }

  Stream<int> watchAnnouncementLikeCount({required String announcementId}) {
    return _firebaseService.firestore
        .collection('announcements')
        .doc(announcementId)
        .collection('likes')
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  Stream<bool> watchIsAnnouncementLiked({
    required String announcementId,
    required String uid,
  }) {
    return _firebaseService.firestore
        .collection('announcements')
        .doc(announcementId)
        .collection('likes')
        .doc(uid)
        .snapshots()
        .map((snapshot) => snapshot.exists);
  }

  Future<void> likeAnnouncement({
    required String announcementId,
    required String uid,
  }) async {
    await _firebaseService.firestore
        .collection('announcements')
        .doc(announcementId)
        .collection('likes')
        .doc(uid)
        .set({
          'uid': uid,
          'likedAt': FieldValue.serverTimestamp(),
        });
  }

  Future<void> unlikeAnnouncement({
    required String announcementId,
    required String uid,
  }) async {
    await _firebaseService.firestore
        .collection('announcements')
        .doc(announcementId)
        .collection('likes')
        .doc(uid)
        .delete();
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchUserNotifications({
    required String uid,
  }) {
    return _firebaseService.firestore
        .collection('users')
        .doc(uid)
        .collection('notifications')
        .orderBy('createdAt', descending: true)
        .snapshots();
  }

  Stream<int> watchUnreadUserNotificationCount({required String uid}) {
    return _firebaseService.firestore
        .collection('users')
        .doc(uid)
        .collection('notifications')
        .where('readAt', isNull: true)
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  Future<void> markAllUserNotificationsRead({required String uid}) async {
    final unread = await _firebaseService.firestore
        .collection('users')
        .doc(uid)
        .collection('notifications')
        .where('readAt', isNull: true)
        .get();

    if (unread.docs.isEmpty) return;

    // Chunk into batches of 400 to stay safely under the Firestore 500-write limit.
    for (var i = 0; i < unread.docs.length; i += 400) {
      final upper = (i + 400 > unread.docs.length) ? unread.docs.length : i + 400;
      final batch = _firebaseService.firestore.batch();
      for (final doc in unread.docs.sublist(i, upper)) {
        batch.update(doc.reference, {'readAt': FieldValue.serverTimestamp()});
      }
      await batch.commit();
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchSalesmanNotifications({
    required String uid,
  }) {
    return watchUserNotifications(uid: uid);
  }

  Stream<int> watchUnreadSalesmanNotificationCount({required String uid}) {
    return watchUnreadUserNotificationCount(uid: uid);
  }

  Future<void> markAllSalesmanNotificationsRead({required String uid}) async {
    await markAllUserNotificationsRead(uid: uid);
  }
  Future<Map<String, dynamic>?> getAppConfig() async {
    final doc = await _firebaseService.firestore
        .collection('settings')
        .doc('app_config')
        .get();
    return doc.data();
  }

  Future<void> updateAppConfig(String latestVersion, String downloadUrl) async {
    await _firebaseService.firestore
        .collection('settings')
        .doc('app_config')
        .set({
      'latest_version': latestVersion,
      'download_url': downloadUrl,
      'updated_at': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Updates the company default and per-branch Sales Invoice item-line limits
  /// inside `settings/app_config` without clobbering OTA version fields.
  Future<void> updateSiLineConfig({
    required int defaultLinesPerPage,
    required Map<String, int> branchLinesPerPage,
  }) async {
    await _firebaseService.firestore
        .collection('settings')
        .doc('app_config')
        .set({
      'default_si_lines_per_page': defaultLinesPerPage,
      'branch_si_lines_per_page': branchLinesPerPage,
      'si_lines_updated_at': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  // =========================================================================
  // Sales Invoice (SI) Booklet Series Management (Spark Free-Tier Optimized)
  // =========================================================================

  /// 1 Firestore read: fetches a salesman's consolidated booklet state doc.
  Future<SalesmanSiBookletState> getSalesmanSiBooklets(
    String salesmanId, {
    String? fallbackCompanyId,
  }) async {
    final doc = await _firebaseService.firestore
        .collection('si_booklets')
        .doc(salesmanId)
        .get();
    if (!doc.exists || doc.data() == null) {
      return SalesmanSiBookletState.empty(
        salesmanId,
        companyId: fallbackCompanyId,
      );
    }
    return SalesmanSiBookletState.fromMap(doc.data()!, salesmanId: salesmanId);
  }

  /// 1 Firestore read per salesman (run in parallel chunks): fetches consolidated
  /// booklet state docs for multiple salesmen (used by SI Booklet Excel export).
  Future<Map<String, SalesmanSiBookletState>> getSalesmanSiBookletsBatch(
    List<String> salesmanIds, {
    String? fallbackCompanyId,
  }) async {
    final uniqueIds = salesmanIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (uniqueIds.isEmpty) return const {};

    final result = <String, SalesmanSiBookletState>{};
    const chunkSize = 10;
    for (var i = 0; i < uniqueIds.length; i += chunkSize) {
      final chunk = uniqueIds.sublist(
        i,
        (i + chunkSize).clamp(0, uniqueIds.length),
      );
      final states = await Future.wait(
        chunk.map(
          (uid) => getSalesmanSiBooklets(
            uid,
            fallbackCompanyId: fallbackCompanyId,
          ),
        ),
      );
      for (final s in states) {
        result[s.salesmanId] = s;
      }
    }
    return result;
  }

  /// 1 Firestore read: fetches the lightweight company-wide SI booklet registry
  /// for fast overlap checks and Encoder Home summaries.
  Future<CompanySiRegistry> getCompanySiRegistry(String companyId) async {
    final trimmed = companyId.trim();
    if (trimmed.isEmpty) {
      return const CompanySiRegistry(companyId: '');
    }
    final doc = await _firebaseService.firestore
        .collection('si_booklet_registry')
        .doc(trimmed)
        .get();
    if (!doc.exists || doc.data() == null) {
      return CompanySiRegistry(companyId: trimmed);
    }
    return CompanySiRegistry.fromMap(doc.data()!, companyId: trimmed);
  }

  /// Atomically validates company-wide non-overlap and adds a new SI booklet
  /// to both `si_booklets/{salesmanId}` and `si_booklet_registry/{companyId}`.
  Future<SalesmanSiBookletState> addSiBookletTransactional({
    required String salesmanId,
    required String? salesmanName,
    required String companyId,
    required ParsedBookletRange range,
    DateTime? releaseDate,
    String? actorUid,
    String? actorName,
  }) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    final registryRef = companyId.trim().isNotEmpty
        ? db.collection('si_booklet_registry').doc(companyId.trim())
        : null;

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final bookletSnap = await tx.get(bookletRef);
      final registrySnap =
          registryRef != null ? await tx.get(registryRef) : null;

      final currentState = bookletSnap.exists && bookletSnap.data() != null
          ? SalesmanSiBookletState.fromMap(
              bookletSnap.data()!,
              salesmanId: salesmanId,
            )
          : SalesmanSiBookletState.empty(
              salesmanId,
              companyId: companyId.trim().isEmpty ? null : companyId.trim(),
            );

      final currentRegistry =
          registrySnap != null && registrySnap.exists && registrySnap.data() != null
              ? CompanySiRegistry.fromMap(
                  registrySnap.data()!,
                  companyId: companyId.trim(),
                )
              : CompanySiRegistry(companyId: companyId.trim());

      // Check overlap against company registry first (covers all salesmen).
      final companyOverlap = currentRegistry.findOverlap(
        range.startNumber,
        range.endNumber,
      );
      if (companyOverlap != null) {
        final owner = (companyOverlap.salesmanName?.isNotEmpty == true)
            ? companyOverlap.salesmanName!
            : companyOverlap.salesmanId;
        throw StateError(
          'Series ${range.startFormatted}–${range.endFormatted} overlaps with '
          'existing booklet ${companyOverlap.startFormatted}–${companyOverlap.endFormatted} '
          'assigned to $owner.',
        );
      }

      // Defensive local check against salesman's own booklets as well.
      for (final b in currentState.booklets) {
        if (b.overlapsRange(range.startNumber, range.endNumber)) {
          throw StateError(
            'Series ${range.startFormatted}–${range.endFormatted} overlaps with '
            'existing booklet ${b.rangeLabel}.',
          );
        }
      }

      final now = DateTime.now();
      final effectiveReleaseDate = releaseDate != null
          ? DateTime(releaseDate.year, releaseDate.month, releaseDate.day)
          : DateTime(now.year, now.month, now.day);
      final initialSubRange = SiBookletSubRange(
        id: uuid.v4(),
        startNumber: range.startNumber,
        endNumber: null,
        releasedDate: effectiveReleaseDate,
        retrievedDate: null,
        releasedBy: actorUid,
        releasedByName: actorName,
      );
      final newBooklet = SiBooklet(
        id: uuid.v4(),
        startNumber: range.startNumber,
        endNumber: range.endNumber,
        padWidth: range.padWidth,
        nextNumber: range.startNumber,
        subRanges: [initialSubRange],
        createdAt: now,
        createdBy: actorUid,
        createdByName: actorName,
        updatedAt: now,
      );

      final updatedState = currentState.copyWith(
        companyId: companyId.trim().isEmpty ? currentState.companyId : companyId.trim(),
        revision: currentState.revision + 1,
        booklets: [...currentState.booklets, newBooklet],
        updatedAt: now,
        hasPendingSync: false,
      );

      tx.set(bookletRef, updatedState.toFirestoreMap());

      if (registryRef != null) {
        final updatedEntries = Map<String, SiRegistryEntry>.from(
          currentRegistry.entries,
        );
        updatedEntries[newBooklet.id] = SiRegistryEntry(
          bookletId: newBooklet.id,
          salesmanId: salesmanId,
          salesmanName: salesmanName,
          startNumber: newBooklet.startNumber,
          endNumber: newBooklet.endNumber,
          padWidth: newBooklet.padWidth,
          nextNumber: newBooklet.nextNumber,
          isRetrieved: newBooklet.isRetrieved,
        );
        tx.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }

      return updatedState;
    });
  }

  /// Atomically edits an existing SI booklet:
  /// - Unused booklets: both first page and last page can be modified.
  /// - Partially used booklets: first page is locked; last page must be >= lastUsedNumber.
  Future<SalesmanSiBookletState> updateSiBookletTransactional({
    required String salesmanId,
    required String? salesmanName,
    required String companyId,
    required String bookletId,
    required ParsedBookletRange newRange,
  }) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    final registryRef = companyId.trim().isNotEmpty
        ? db.collection('si_booklet_registry').doc(companyId.trim())
        : null;

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final bookletSnap = await tx.get(bookletRef);
      final registrySnap =
          registryRef != null ? await tx.get(registryRef) : null;

      if (!bookletSnap.exists || bookletSnap.data() == null) {
        throw StateError('Booklet record not found for this salesman.');
      }

      final currentState = SalesmanSiBookletState.fromMap(
        bookletSnap.data()!,
        salesmanId: salesmanId,
      );
      final targetIdx = currentState.booklets.indexWhere((b) => b.id == bookletId);
      if (targetIdx < 0) {
        throw StateError('Selected booklet no longer exists.');
      }

      final existing = currentState.booklets[targetIdx];
      if (!existing.isUnused) {
        if (newRange.startNumber != existing.startNumber) {
          throw StateError(
            'Cannot change the first page of a booklet that is already in use.',
          );
        }
        final lastUsed = existing.lastUsedNumber!;
        if (newRange.endNumber < lastUsed) {
          throw StateError(
            'Last page cannot be less than the last used SI number '
            '(${existing.formatValue(lastUsed)}).',
          );
        }
      }

      final currentRegistry =
          registrySnap != null && registrySnap.exists && registrySnap.data() != null
              ? CompanySiRegistry.fromMap(
                  registrySnap.data()!,
                  companyId: companyId.trim(),
                )
              : CompanySiRegistry(companyId: companyId.trim());

      final companyOverlap = currentRegistry.findOverlap(
        newRange.startNumber,
        newRange.endNumber,
        excludeBookletId: bookletId,
      );
      if (companyOverlap != null) {
        final owner = (companyOverlap.salesmanName?.isNotEmpty == true)
            ? companyOverlap.salesmanName!
            : companyOverlap.salesmanId;
        throw StateError(
          'Updated range ${newRange.startFormatted}–${newRange.endFormatted} '
          'overlaps with ${companyOverlap.startFormatted}–${companyOverlap.endFormatted} '
          'assigned to $owner.',
        );
      }

      for (final b in currentState.booklets) {
        if (b.id == bookletId) continue;
        if (b.overlapsRange(newRange.startNumber, newRange.endNumber)) {
          throw StateError(
            'Updated range overlaps with existing booklet ${b.rangeLabel}.',
          );
        }
      }

      final now = DateTime.now();
      var updatedSubRanges = existing.subRanges;
      if (existing.isUnused &&
          existing.subRanges.length == 1 &&
          existing.subRanges.first.isOpen) {
        updatedSubRanges = [
          existing.subRanges.first.copyWith(startNumber: newRange.startNumber),
        ];
      }
      final updatedBooklet = existing.copyWith(
        startNumber: newRange.startNumber,
        endNumber: newRange.endNumber,
        padWidth: existing.isUnused ? newRange.padWidth : existing.padWidth,
        nextNumber: existing.isUnused
            ? newRange.startNumber
            : existing.nextNumber.clamp(
                newRange.startNumber,
                newRange.endNumber + 1,
              ),
        subRanges: updatedSubRanges,
        updatedAt: now,
      );

      final updatedList = List<SiBooklet>.from(currentState.booklets);
      updatedList[targetIdx] = updatedBooklet;

      final updatedState = currentState.copyWith(
        revision: currentState.revision + 1,
        booklets: updatedList,
        updatedAt: now,
        hasPendingSync: false,
      );

      tx.set(bookletRef, updatedState.toFirestoreMap());

      if (registryRef != null) {
        final updatedEntries = Map<String, SiRegistryEntry>.from(
          currentRegistry.entries,
        );
        updatedEntries[updatedBooklet.id] = SiRegistryEntry(
          bookletId: updatedBooklet.id,
          salesmanId: salesmanId,
          salesmanName: salesmanName,
          startNumber: updatedBooklet.startNumber,
          endNumber: updatedBooklet.endNumber,
          padWidth: updatedBooklet.padWidth,
          nextNumber: updatedBooklet.nextNumber,
          isRetrieved: updatedBooklet.isRetrieved,
        );
        tx.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }

      return updatedState;
    });
  }

  /// Atomically records a Retrieval Date & sub-range end on [bookletId],
  /// pausing live salesman allocation until Re-Released.
  Future<SalesmanSiBookletState> retrieveSiBookletTransactional({
    required String salesmanId,
    required String? salesmanName,
    required String companyId,
    required String bookletId,
    required DateTime retrievalDate,
    int? customEndNumber,
    bool noPagesUsedInCycle = false,
    String? actorUid,
    String? actorName,
    String? notes,
  }) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    final registryRef = companyId.trim().isNotEmpty
        ? db.collection('si_booklet_registry').doc(companyId.trim())
        : null;

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final bookletSnap = await tx.get(bookletRef);
      final registrySnap =
          registryRef != null ? await tx.get(registryRef) : null;

      if (!bookletSnap.exists || bookletSnap.data() == null) {
        throw StateError('Booklet record not found for this salesman.');
      }

      final currentState = SalesmanSiBookletState.fromMap(
        bookletSnap.data()!,
        salesmanId: salesmanId,
      );

      final updatedState = SiSeriesEngine.recordBookletRetrieval(
        state: currentState,
        bookletId: bookletId,
        retrievalDate: retrievalDate,
        customEndNumber: customEndNumber,
        noPagesUsedInCycle: noPagesUsedInCycle,
        actorUid: actorUid,
        actorName: actorName,
        notes: notes,
        newSubRangeId: uuid.v4(),
      );

      tx.set(bookletRef, updatedState.toFirestoreMap());

      if (registryRef != null) {
        final currentRegistry =
            registrySnap != null && registrySnap.exists && registrySnap.data() != null
                ? CompanySiRegistry.fromMap(
                    registrySnap.data()!,
                    companyId: companyId.trim(),
                  )
                : CompanySiRegistry(companyId: companyId.trim());
        final updatedEntries = Map<String, SiRegistryEntry>.from(
          currentRegistry.entries,
        );
        for (final b in updatedState.booklets) {
          updatedEntries[b.id] = SiRegistryEntry(
            bookletId: b.id,
            salesmanId: salesmanId,
            salesmanName: salesmanName ?? updatedEntries[b.id]?.salesmanName,
            startNumber: b.startNumber,
            endNumber: b.endNumber,
            padWidth: b.padWidth,
            nextNumber: b.nextNumber,
            isRetrieved: b.isRetrieved,
          );
        }
        tx.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }

      return updatedState;
    });
  }

  /// Atomically records a Re-Release Date on a retrieved booklet [bookletId],
  /// opening the next sub-range and resuming live allocation.
  Future<SalesmanSiBookletState> reReleaseSiBookletTransactional({
    required String salesmanId,
    required String? salesmanName,
    required String companyId,
    required String bookletId,
    required DateTime reReleaseDate,
    String? actorUid,
    String? actorName,
    String? notes,
  }) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    final registryRef = companyId.trim().isNotEmpty
        ? db.collection('si_booklet_registry').doc(companyId.trim())
        : null;

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final bookletSnap = await tx.get(bookletRef);
      final registrySnap =
          registryRef != null ? await tx.get(registryRef) : null;

      if (!bookletSnap.exists || bookletSnap.data() == null) {
        throw StateError('Booklet record not found for this salesman.');
      }

      final currentState = SalesmanSiBookletState.fromMap(
        bookletSnap.data()!,
        salesmanId: salesmanId,
      );

      final updatedState = SiSeriesEngine.recordBookletReRelease(
        state: currentState,
        bookletId: bookletId,
        reReleaseDate: reReleaseDate,
        actorUid: actorUid,
        actorName: actorName,
        notes: notes,
        newSubRangeId: uuid.v4(),
      );

      tx.set(bookletRef, updatedState.toFirestoreMap());

      if (registryRef != null) {
        final currentRegistry =
            registrySnap != null && registrySnap.exists && registrySnap.data() != null
                ? CompanySiRegistry.fromMap(
                    registrySnap.data()!,
                    companyId: companyId.trim(),
                  )
                : CompanySiRegistry(companyId: companyId.trim());
        final updatedEntries = Map<String, SiRegistryEntry>.from(
          currentRegistry.entries,
        );
        for (final b in updatedState.booklets) {
          updatedEntries[b.id] = SiRegistryEntry(
            bookletId: b.id,
            salesmanId: salesmanId,
            salesmanName: salesmanName ?? updatedEntries[b.id]?.salesmanName,
            startNumber: b.startNumber,
            endNumber: b.endNumber,
            padWidth: b.padWidth,
            nextNumber: b.nextNumber,
            isRetrieved: b.isRetrieved,
          );
        }
        tx.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }

      return updatedState;
    });
  }

  /// Atomically deletes a completely unused SI booklet from both documents.
  Future<SalesmanSiBookletState> deleteSiBookletTransactional({
    required String salesmanId,
    required String companyId,
    required String bookletId,
  }) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    final registryRef = companyId.trim().isNotEmpty
        ? db.collection('si_booklet_registry').doc(companyId.trim())
        : null;

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final bookletSnap = await tx.get(bookletRef);
      final registrySnap =
          registryRef != null ? await tx.get(registryRef) : null;

      if (!bookletSnap.exists || bookletSnap.data() == null) {
        throw StateError('Booklet record not found.');
      }

      final currentState = SalesmanSiBookletState.fromMap(
        bookletSnap.data()!,
        salesmanId: salesmanId,
      );
      final target = currentState.booklets.firstWhere(
        (b) => b.id == bookletId,
        orElse: () => throw StateError('Booklet not found.'),
      );

      if (!target.isUnused) {
        throw StateError(
          'Cannot delete booklet ${target.rangeLabel} because it already has '
          '${target.usedPages} used page(s).',
        );
      }

      final now = DateTime.now();
      final updatedState = currentState.copyWith(
        revision: currentState.revision + 1,
        booklets: currentState.booklets.where((b) => b.id != bookletId).toList(),
        updatedAt: now,
        hasPendingSync: false,
      );

      tx.set(bookletRef, updatedState.toFirestoreMap());

      if (registryRef != null && registrySnap != null && registrySnap.exists && registrySnap.data() != null) {
        final currentRegistry = CompanySiRegistry.fromMap(
          registrySnap.data()!,
          companyId: companyId.trim(),
        );
        final updatedEntries = Map<String, SiRegistryEntry>.from(
          currentRegistry.entries,
        )..remove(bookletId);
        tx.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }

      return updatedState;
    });
  }

  /// Syncs a salesman's locally advanced booklet pointers and voids back to
  /// `si_booklets/{salesmanId}` safely via Firestore transaction without ever
  /// clobbering an encoder's higher `revision`.
  Future<SalesmanSiBookletState> syncSalesmanBookletProgress(
    SalesmanSiBookletState localState,
  ) async {
    final db = _firebaseService.firestore;
    final bookletRef = db.collection('si_booklets').doc(localState.salesmanId);

    return db.runTransaction<SalesmanSiBookletState>((tx) async {
      final snap = await tx.get(bookletRef);
      if (!snap.exists || snap.data() == null) {
        return localState.copyWith(hasPendingSync: false);
      }

      final remote = SalesmanSiBookletState.fromMap(
        snap.data()!,
        salesmanId: localState.salesmanId,
      );

      // If an encoder modified/cascaded booklets remotely, adopt remote state.
      if (remote.revision > localState.revision) {
        return remote.copyWith(hasPendingSync: false);
      }

      final reconciled = SiSeriesEngine.reconcileBookletStates(
        local: localState,
        remote: remote,
      ).copyWith(hasPendingSync: false);

      // Write ONLY the fields permitted by `isSafeSalesmanBookletUpdate()`
      tx.update(bookletRef, {
        'booklets': reconciled.sortedBooklets
            .map((b) => b.toFirestoreMap())
            .toList(),
        'recentVoids': reconciled.recentVoids
            .map((v) => v.toFirestoreMap())
            .toList(),
        'updatedAt': reconciled.updatedAt,
      });

      return reconciled;
    }).timeout(const Duration(seconds: 12));
  }

  /// Updates an existing transaction inside `routes/{routeId}.transactions`
  /// in-place (by `transactionId`) using a Firestore Transaction so voiding an
  /// already-uploaded transaction NEVER creates a duplicate array element.
  Future<void> upsertRouteTransaction(
    String routeId,
    RouteTransaction updatedTx,
  ) async {
    final db = _firebaseService.firestore;
    final routeRef = db.collection('routes').doc(routeId);

    await db.runTransaction<void>((tx) async {
      final snap = await tx.get(routeRef);
      if (!snap.exists || snap.data() == null) {
        throw StateError('Route document $routeId not found.');
      }

      final data = snap.data()!;
      final rawList = List<dynamic>.from(
        (data['transactions'] as List<dynamic>?) ?? const [],
      );

      var found = false;
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is Map<String, dynamic> &&
            (item['transactionId'] as String?)?.trim() ==
                updatedTx.transactionId) {
          rawList[i] = updatedTx.toFirestoreMap();
          found = true;
          break;
        }
      }

      if (!found) {
        rawList.add(updatedTx.toFirestoreMap());
      }

      tx.update(routeRef, {'transactions': rawList});
    }).timeout(const Duration(seconds: 12));
  }

  /// Atomically applies an Encoder/Superuser void or un-void cascade across
  /// affected route documents, `si_booklets/{salesmanId}`, and
  /// `si_booklet_registry/{companyId}` in a single Firestore batch.
  Future<void> applyEncoderSiCascade({
    required String salesmanId,
    required String? salesmanName,
    required String? companyId,
    required List<SalesRoute> affectedRoutes,
    required EncoderCascadePreview preview,
  }) async {
    final db = _firebaseService.firestore;
    final updatedById = {
      for (final diff in preview.diffs) diff.after.transactionId: diff.after,
    };

    // Fetch latest route docs and update transactions in-place inside a batch.
    final batch = db.batch();
    for (final route in affectedRoutes) {
      final routeRef = db.collection('routes').doc(route.routeId);
      final snap = await routeRef.get();
      if (!snap.exists || snap.data() == null) continue;

      final rawList = List<dynamic>.from(
        (snap.data()!['transactions'] as List<dynamic>?) ?? const [],
      );
      var changed = false;
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is Map<String, dynamic>) {
          final id = (item['transactionId'] as String?)?.trim();
          final replacement = id != null ? updatedById[id] : null;
          if (replacement != null) {
            rawList[i] = replacement.toFirestoreMap();
            changed = true;
          }
        }
      }
      if (changed) {
        batch.update(routeRef, {
          'transactions': _deduplicateRawTransactionMaps(rawList),
        });
      }
    }

    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    batch.set(bookletRef, preview.updatedState.toFirestoreMap());

    if (companyId != null && companyId.trim().isNotEmpty) {
      final registryRef = db
          .collection('si_booklet_registry')
          .doc(companyId.trim());
      final regSnap = await registryRef.get();
      if (regSnap.exists && regSnap.data() != null) {
        final reg = CompanySiRegistry.fromMap(
          regSnap.data()!,
          companyId: companyId.trim(),
        );
        final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
        for (final b in preview.updatedState.booklets) {
          updatedEntries[b.id] = SiRegistryEntry(
            bookletId: b.id,
            salesmanId: salesmanId,
            salesmanName: salesmanName ?? updatedEntries[b.id]?.salesmanName,
            startNumber: b.startNumber,
            endNumber: b.endNumber,
            padWidth: b.padWidth,
            nextNumber: b.nextNumber,
            isRetrieved: b.isRetrieved,
          );
        }
        batch.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Atomically applies an Encoder/Superuser SI overwrite (Remove SI or Manual
  /// SI Adjustment) to the target route document, `si_booklets/{salesmanId}`,
  /// and `si_booklet_registry/{companyId}` in a single Firestore batch.
  Future<void> applyEncoderSiOverwrite({
    required String salesmanId,
    required String? salesmanName,
    required String? companyId,
    required String routeId,
    required EncoderSiOverwriteResult result,
  }) async {
    final db = _firebaseService.firestore;
    final routeRef = db.collection('routes').doc(routeId);
    final routeSnap = await routeRef.get();
    if (!routeSnap.exists || routeSnap.data() == null) {
      throw StateError('Target route document ($routeId) not found.');
    }

    final rawList = List<dynamic>.from(
      (routeSnap.data()!['transactions'] as List<dynamic>?) ?? const [],
    );
    var updatedTxFound = false;
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is Map<String, dynamic> &&
          (item['transactionId'] as String?)?.trim() ==
              result.updatedTransaction.transactionId) {
        rawList[i] = result.updatedTransaction.toFirestoreMap();
        updatedTxFound = true;
        break;
      }
    }
    if (!updatedTxFound) {
      throw StateError('Target transaction not found in route document.');
    }

    final batch = db.batch();
    batch.update(routeRef, {
      'transactions': _deduplicateRawTransactionMaps(rawList),
    });

    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    batch.set(bookletRef, result.updatedState.toFirestoreMap());

    if (companyId != null && companyId.trim().isNotEmpty) {
      final registryRef = db
          .collection('si_booklet_registry')
          .doc(companyId.trim());
      final regSnap = await registryRef.get();
      if (regSnap.exists && regSnap.data() != null) {
        final reg = CompanySiRegistry.fromMap(
          regSnap.data()!,
          companyId: companyId.trim(),
        );
        final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
        for (final b in result.updatedState.booklets) {
          updatedEntries[b.id] = SiRegistryEntry(
            bookletId: b.id,
            salesmanId: salesmanId,
            salesmanName: salesmanName ?? updatedEntries[b.id]?.salesmanName,
            startNumber: b.startNumber,
            endNumber: b.endNumber,
            padWidth: b.padWidth,
            nextNumber: b.nextNumber,
            isRetrieved: b.isRetrieved,
          );
        }
        batch.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Atomically applies a Bulk SI Re-Sequence across all affected route
  /// documents, `si_booklets/{salesmanId}`, and `si_booklet_registry/{companyId}`
  /// in a single Firestore batch.
  Future<void> applyEncoderBulkSiEdit({
    required String salesmanId,
    required String? salesmanName,
    required String? companyId,
    required List<SalesRoute> affectedRoutes,
    required BulkSiPreviewResult preview,
  }) async {
    final db = _firebaseService.firestore;
    final updatedById = {
      for (final row in preview.rows)
        if (row.hasChanged) row.after.transactionId: row.after,
    };

    final batch = db.batch();
    for (final route in affectedRoutes) {
      final hasMatching = route.transactions.any(
        (t) => updatedById.containsKey(t.transactionId),
      );
      if (!hasMatching) continue;

      final routeRef = db.collection('routes').doc(route.routeId);
      final snap = await routeRef.get();
      if (!snap.exists || snap.data() == null) continue;

      final rawList = List<dynamic>.from(
        (snap.data()!['transactions'] as List<dynamic>?) ?? const [],
      );
      var changed = false;
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is Map<String, dynamic>) {
          final id = (item['transactionId'] as String?)?.trim();
          final replacement = id != null ? updatedById[id] : null;
          if (replacement != null) {
            rawList[i] = replacement.toFirestoreMap();
            changed = true;
          }
        }
      }
      if (changed) {
        batch.update(routeRef, {
          'transactions': _deduplicateRawTransactionMaps(rawList),
        });
      }
    }

    final bookletRef = db.collection('si_booklets').doc(salesmanId);
    batch.set(bookletRef, preview.updatedState.toFirestoreMap());

    if (companyId != null && companyId.trim().isNotEmpty) {
      final registryRef = db
          .collection('si_booklet_registry')
          .doc(companyId.trim());
      final regSnap = await registryRef.get();
      if (regSnap.exists && regSnap.data() != null) {
        final reg = CompanySiRegistry.fromMap(
          regSnap.data()!,
          companyId: companyId.trim(),
        );
        final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
        for (final b in preview.updatedState.booklets) {
          updatedEntries[b.id] = SiRegistryEntry(
            bookletId: b.id,
            salesmanId: salesmanId,
            salesmanName: salesmanName ?? updatedEntries[b.id]?.salesmanName,
            startNumber: b.startNumber,
            endNumber: b.endNumber,
            padWidth: b.padWidth,
            nextNumber: b.nextNumber,
            isRetrieved: b.isRetrieved,
          );
        }
        batch.set(
          registryRef,
          CompanySiRegistry(
            companyId: companyId.trim(),
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Atomically creates or updates a manually encoded transaction for [salesman]
  /// on `transaction.routeDate`, auto-creating a lightweight route document
  /// (`hasFirstCall: false`, `hasLastCall: false`) if the salesman has no route
  /// for that date yet, and updating `si_booklets/{salesmanId}` +
  /// `si_booklet_registry/{companyId}` in the same Firestore batch when SI
  /// numbers are assigned or modified.
  Future<void> saveManualTransactionAtomic({
    required AppUser salesman,
    required RouteTransaction transaction,
    required bool isEdit,
    String? existingRouteId,
    String? companyId,
    SalesmanSiBookletState? updatedBookletState,
  }) async {
    final db = _firebaseService.firestore;
    final effectiveCompanyId =
        (companyId?.trim().isNotEmpty == true)
            ? companyId!.trim()
            : (salesman.companyId?.trim() ?? '');
    final salesmanName = (salesman.name?.trim().isNotEmpty == true)
        ? salesman.name!.trim()
        : salesman.email;

    // Resolve existing route doc for (salesmanId, routeDate)
    DocumentReference<Map<String, dynamic>>? routeRef;
    Map<String, dynamic>? routeData;

    if (existingRouteId != null && existingRouteId.trim().isNotEmpty) {
      final candidateRef = db.collection('routes').doc(existingRouteId.trim());
      final snap = await candidateRef.get();
      if (snap.exists && snap.data() != null) {
        routeRef = candidateRef;
        routeData = snap.data();
      }
    }

    if (routeRef == null) {
      final query = await db
          .collection('routes')
          .where('salesmanId', isEqualTo: salesman.uid)
          .where('date', isEqualTo: transaction.routeDate)
          .limit(1)
          .get();
      if (query.docs.isNotEmpty) {
        routeRef = query.docs.first.reference;
        routeData = query.docs.first.data();
      }
    }

    final batch = db.batch();

    if (routeRef == null || routeData == null) {
      // Auto-create lightweight transaction-only route document so Map / Calls Grid
      // never miscount this as a completed First Call.
      final newRouteRef = db.collection('routes').doc();
      final txWithRouteId = transaction.copyWith(uploadedRouteId: newRouteRef.id);
      final emptyPoint = {
        'lat': 0.0,
        'lon': 0.0,
        'imageUrl': '',
        'timestamp': Timestamp.fromDate(transaction.capturedAt),
      };
      batch.set(newRouteRef, {
        'salesmanId': salesman.uid,
        'supervisorId': salesman.supervisorId ?? '',
        if (effectiveCompanyId.isNotEmpty) 'company_ID': effectiveCompanyId,
        'date': transaction.routeDate,
        'hasFirstCall': false,
        'hasLastCall': false,
        'first': emptyPoint,
        'last': emptyPoint,
        'firstRetakeRequested': false,
        'firstRetakeApproved': false,
        'lastRetakeRequested': false,
        'lastRetakeApproved': false,
        'checkpoints': const <dynamic>[],
        'transactions': [txWithRouteId.toFirestoreMap()],
        'createdAt': FieldValue.serverTimestamp(),
      });
    } else {
      final rawList = List<dynamic>.from(
        (routeData['transactions'] as List<dynamic>?) ?? const [],
      );
      final txMap = transaction
          .copyWith(uploadedRouteId: routeRef.id)
          .toFirestoreMap();
      var replaced = false;
      if (isEdit) {
        for (var i = 0; i < rawList.length; i++) {
          final item = rawList[i];
          if (item is Map<String, dynamic> &&
              (item['transactionId'] as String?)?.trim() ==
                  transaction.transactionId) {
            rawList[i] = txMap;
            replaced = true;
            break;
          }
        }
      }
      if (!replaced) {
        rawList.add(txMap);
      }
      batch.update(routeRef, {
        'transactions': _deduplicateRawTransactionMaps(rawList),
      });
    }

    if (updatedBookletState != null) {
      final bookletRef = db.collection('si_booklets').doc(salesman.uid);
      batch.set(bookletRef, updatedBookletState.toFirestoreMap());

      if (effectiveCompanyId.isNotEmpty) {
        final registryRef = db
            .collection('si_booklet_registry')
            .doc(effectiveCompanyId);
        final regSnap = await registryRef.get();
        if (regSnap.exists && regSnap.data() != null) {
          final reg = CompanySiRegistry.fromMap(
            regSnap.data()!,
            companyId: effectiveCompanyId,
          );
          final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
          for (final b in updatedBookletState.booklets) {
            updatedEntries[b.id] = SiRegistryEntry(
              bookletId: b.id,
              salesmanId: salesman.uid,
              salesmanName: salesmanName,
              startNumber: b.startNumber,
              endNumber: b.endNumber,
              padWidth: b.padWidth,
              nextNumber: b.nextNumber,
              isRetrieved: b.isRetrieved,
            );
          }
          batch.set(
            registryRef,
            CompanySiRegistry(
              companyId: effectiveCompanyId,
              entries: updatedEntries,
            ).toFirestoreMap(),
          );
        }
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Pure helper for [overrideTransactionAtomic] that updates a single
  /// transaction in-place inside [rawList] (matching by `transactionId`,
  /// falling back to original `invoiceCode`), enforcing that the new
  /// `invoiceCode` does not collide with any other transaction in [rawList].
  static List<dynamic> applyTransactionOverrideInPlace({
    required List<dynamic> rawList,
    required RouteTransaction originalTransaction,
    required RouteTransaction updatedTransaction,
    required String targetRouteId,
  }) {
    final list = List<dynamic>.from(rawList);
    final origId = originalTransaction.transactionId.trim();
    final origInv = originalTransaction.invoiceCode.trim().toUpperCase();
    final nextInv = updatedTransaction.invoiceCode.trim().toUpperCase();

    var matchedIdx = -1;
    if (origId.isNotEmpty) {
      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        if (item is Map<String, dynamic> &&
            (item['transactionId'] as String?)?.trim() == origId) {
          matchedIdx = i;
          break;
        }
      }
    }
    if (matchedIdx < 0 && origInv.isNotEmpty) {
      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        if (item is Map<String, dynamic> &&
            ((item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '') ==
                origInv) {
          matchedIdx = i;
          break;
        }
      }
    }
    if (matchedIdx < 0) {
      throw StateError(
        'Transaction "${originalTransaction.invoiceCode}" was not found on its route.',
      );
    }

    if (nextInv.isNotEmpty) {
      for (var i = 0; i < list.length; i++) {
        if (i == matchedIdx) continue;
        final item = list[i];
        if (item is! Map<String, dynamic>) continue;
        final otherInv =
            (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
        if (otherInv == nextInv) {
          throw StateError(
            'Invoice Code "${updatedTransaction.invoiceCode}" already exists on ${updatedTransaction.routeDate}.',
          );
        }
      }
    }

    list[matchedIdx] = updatedTransaction
        .copyWith(uploadedRouteId: targetRouteId)
        .toFirestoreMap();
    return _deduplicateRawTransactionMaps(list);
  }

  /// Superuser atomic override: updates every editable attribute of any
  /// transaction (SFA-captured, manual, or imported) in-place by
  /// `transactionId`, atomically moving it to another route document if
  /// `routeDate` changed, and syncing `si_booklets/{salesmanId}` +
  /// `si_booklet_registry/{companyId}` when SI assignments changed.
  Future<void> overrideTransactionAtomic({
    required AppUser salesman,
    required RouteTransaction originalTransaction,
    required RouteTransaction updatedTransaction,
    String? originalRouteId,
    String? companyId,
    SalesmanSiBookletState? updatedBookletState,
  }) async {
    final db = _firebaseService.firestore;
    final effectiveCompanyId = (companyId?.trim().isNotEmpty == true)
        ? companyId!.trim()
        : (salesman.companyId?.trim() ?? '');
    final salesmanName = (salesman.name?.trim().isNotEmpty == true)
        ? salesman.name!.trim()
        : salesman.email;

    // 1. Locate source route document containing originalTransaction
    DocumentReference<Map<String, dynamic>>? sourceRouteRef;
    Map<String, dynamic>? sourceRouteData;

    final candidateIds = <String>{
      if (originalRouteId != null && originalRouteId.trim().isNotEmpty)
        originalRouteId.trim(),
      if (originalTransaction.uploadedRouteId != null &&
          originalTransaction.uploadedRouteId!.trim().isNotEmpty)
        originalTransaction.uploadedRouteId!.trim(),
    };

    for (final candidateId in candidateIds) {
      final ref = db.collection('routes').doc(candidateId);
      final snap = await ref.get();
      if (snap.exists && snap.data() != null) {
        final rawTxs = (snap.data()!['transactions'] as List<dynamic>?) ?? const [];
        final hasMatch = rawTxs.any((item) {
          if (item is! Map<String, dynamic>) return false;
          final id = (item['transactionId'] as String?)?.trim() ?? '';
          final inv =
              (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
          return (originalTransaction.transactionId.trim().isNotEmpty &&
                  id == originalTransaction.transactionId.trim()) ||
              (originalTransaction.invoiceCode.trim().isNotEmpty &&
                  inv == originalTransaction.invoiceCode.trim().toUpperCase());
        });
        if (hasMatch) {
          sourceRouteRef = ref;
          sourceRouteData = snap.data();
          break;
        }
      }
    }

    if (sourceRouteRef == null) {
      final query = await db
          .collection('routes')
          .where('salesmanId', isEqualTo: salesman.uid)
          .where('date', isEqualTo: originalTransaction.routeDate)
          .get();
      for (final doc in query.docs) {
        final rawTxs = (doc.data()['transactions'] as List<dynamic>?) ?? const [];
        final hasMatch = rawTxs.any((item) {
          if (item is! Map<String, dynamic>) return false;
          final id = (item['transactionId'] as String?)?.trim() ?? '';
          final inv =
              (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
          return (originalTransaction.transactionId.trim().isNotEmpty &&
                  id == originalTransaction.transactionId.trim()) ||
              (originalTransaction.invoiceCode.trim().isNotEmpty &&
                  inv == originalTransaction.invoiceCode.trim().toUpperCase());
        });
        if (hasMatch) {
          sourceRouteRef = doc.reference;
          sourceRouteData = doc.data();
          break;
        }
      }
    }

    if (sourceRouteRef == null || sourceRouteData == null) {
      throw StateError(
        'Unable to locate the source route document for ${originalTransaction.invoiceCode}.',
      );
    }

    final sourceRawList = List<dynamic>.from(
      (sourceRouteData['transactions'] as List<dynamic>?) ?? const [],
    );

    final batch = db.batch();
    final sameDate =
        originalTransaction.routeDate.trim() == updatedTransaction.routeDate.trim();

    if (sameDate) {
      final nextList = applyTransactionOverrideInPlace(
        rawList: sourceRawList,
        originalTransaction: originalTransaction,
        updatedTransaction: updatedTransaction,
        targetRouteId: sourceRouteRef.id,
      );
      batch.update(sourceRouteRef, {'transactions': nextList});
    } else {
      // Remove from source route document
      final origId = originalTransaction.transactionId.trim();
      final origInv = originalTransaction.invoiceCode.trim().toUpperCase();
      final remainingSource = <dynamic>[];
      var removed = false;
      for (final item in sourceRawList) {
        if (!removed && item is Map<String, dynamic>) {
          final id = (item['transactionId'] as String?)?.trim() ?? '';
          final inv =
              (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
          if ((origId.isNotEmpty && id == origId) ||
              (origId.isEmpty && origInv.isNotEmpty && inv == origInv)) {
            removed = true;
            continue;
          }
        }
        remainingSource.add(item);
      }
      if (!removed) {
        throw StateError(
          'Transaction "${originalTransaction.invoiceCode}" was not found on its source route.',
        );
      }
      batch.update(sourceRouteRef, {'transactions': remainingSource});

      // Move into target route document (or auto-create lightweight route doc)
      final targetQuery = await db
          .collection('routes')
          .where('salesmanId', isEqualTo: salesman.uid)
          .where('date', isEqualTo: updatedTransaction.routeDate)
          .limit(1)
          .get();

      if (targetQuery.docs.isEmpty) {
        final newRouteRef = db.collection('routes').doc();
        final movedTxMap = updatedTransaction
            .copyWith(uploadedRouteId: newRouteRef.id)
            .toFirestoreMap();
        final emptyPoint = {
          'lat': 0.0,
          'lon': 0.0,
          'imageUrl': '',
          'timestamp': Timestamp.fromDate(updatedTransaction.capturedAt),
        };
        batch.set(newRouteRef, {
          'salesmanId': salesman.uid,
          'supervisorId': salesman.supervisorId ?? '',
          if (effectiveCompanyId.isNotEmpty) 'company_ID': effectiveCompanyId,
          'date': updatedTransaction.routeDate,
          'hasFirstCall': false,
          'hasLastCall': false,
          'first': emptyPoint,
          'last': emptyPoint,
          'firstRetakeRequested': false,
          'firstRetakeApproved': false,
          'lastRetakeRequested': false,
          'lastRetakeApproved': false,
          'checkpoints': const <dynamic>[],
          'transactions': [movedTxMap],
          'createdAt': FieldValue.serverTimestamp(),
        });
      } else {
        final targetDoc = targetQuery.docs.first;
        final targetRef = targetDoc.reference;
        final targetRawList = List<dynamic>.from(
          (targetDoc.data()['transactions'] as List<dynamic>?) ?? const [],
        );
        final nextInv = updatedTransaction.invoiceCode.trim().toUpperCase();
        if (nextInv.isNotEmpty) {
          for (final item in targetRawList) {
            if (item is! Map<String, dynamic>) continue;
            final otherId = (item['transactionId'] as String?)?.trim() ?? '';
            final otherInv =
                (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
            if (otherInv == nextInv && otherId != origId) {
              throw StateError(
                'Invoice Code "${updatedTransaction.invoiceCode}" already exists on ${updatedTransaction.routeDate}.',
              );
            }
          }
        }
        targetRawList.add(
          updatedTransaction
              .copyWith(uploadedRouteId: targetRef.id)
              .toFirestoreMap(),
        );
        batch.update(targetRef, {
          'transactions': _deduplicateRawTransactionMaps(targetRawList),
        });
      }
    }

    if (updatedBookletState != null) {
      final bookletRef = db.collection('si_booklets').doc(salesman.uid);
      batch.set(bookletRef, updatedBookletState.toFirestoreMap());

      if (effectiveCompanyId.isNotEmpty) {
        final registryRef = db
            .collection('si_booklet_registry')
            .doc(effectiveCompanyId);
        final regSnap = await registryRef.get();
        if (regSnap.exists && regSnap.data() != null) {
          final reg = CompanySiRegistry.fromMap(
            regSnap.data()!,
            companyId: effectiveCompanyId,
          );
          final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
          for (final b in updatedBookletState.booklets) {
            updatedEntries[b.id] = SiRegistryEntry(
              bookletId: b.id,
              salesmanId: salesman.uid,
              salesmanName: salesmanName,
              startNumber: b.startNumber,
              endNumber: b.endNumber,
              padWidth: b.padWidth,
              nextNumber: b.nextNumber,
              isRetrieved: b.isRetrieved,
            );
          }
          batch.set(
            registryRef,
            CompanySiRegistry(
              companyId: effectiveCompanyId,
              entries: updatedEntries,
            ).toFirestoreMap(),
          );
        }
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Atomically deletes a manually encoded transaction from `routes/{routeId}`
  /// and releases any assigned SI numbers back into `si_booklets/{salesmanId}`
  /// and `si_booklet_registry/{companyId}`.
  Future<void> deleteManualTransactionAtomic({
    required AppUser salesman,
    required String routeId,
    required RouteTransaction transaction,
    String? companyId,
  }) async {
    if (!transaction.isEditableOnWeb) {
      throw StateError(
        'Only manually encoded or Excel-imported transactions can be deleted.',
      );
    }
    final db = _firebaseService.firestore;
    final routeRef = db.collection('routes').doc(routeId);
    final routeSnap = await routeRef.get();
    if (!routeSnap.exists || routeSnap.data() == null) {
      throw StateError('Route document not found.');
    }

    final rawList = List<dynamic>.from(
      (routeSnap.data()!['transactions'] as List<dynamic>?) ?? const [],
    );
    final remaining = rawList.where((item) {
      if (item is Map<String, dynamic>) {
        return (item['transactionId'] as String?)?.trim() !=
            transaction.transactionId;
      }
      return true;
    }).toList();

    final batch = db.batch();
    batch.update(routeRef, {'transactions': remaining});

    if (transaction.hasAnySiAssigned) {
      final effectiveCompanyId =
          (companyId?.trim().isNotEmpty == true)
              ? companyId!.trim()
              : (salesman.companyId?.trim() ?? '');
      final bookletState = await getSalesmanSiBooklets(
        salesman.uid,
        fallbackCompanyId: effectiveCompanyId,
      );
      if (bookletState.hasBooklets) {
        final releaseResult = SiSeriesEngine.removeSiFromTransaction(
          state: bookletState,
          transaction: transaction,
        );
        final bookletRef = db.collection('si_booklets').doc(salesman.uid);
        batch.set(bookletRef, releaseResult.updatedState.toFirestoreMap());

        if (effectiveCompanyId.isNotEmpty) {
          final registryRef = db
              .collection('si_booklet_registry')
              .doc(effectiveCompanyId);
          final regSnap = await registryRef.get();
          if (regSnap.exists && regSnap.data() != null) {
            final reg = CompanySiRegistry.fromMap(
              regSnap.data()!,
              companyId: effectiveCompanyId,
            );
            final updatedEntries =
                Map<String, SiRegistryEntry>.from(reg.entries);
            final salesmanName = (salesman.name?.trim().isNotEmpty == true)
                ? salesman.name!.trim()
                : salesman.email;
            for (final b in releaseResult.updatedState.booklets) {
              updatedEntries[b.id] = SiRegistryEntry(
                bookletId: b.id,
                salesmanId: salesman.uid,
                salesmanName: salesmanName,
                startNumber: b.startNumber,
                endNumber: b.endNumber,
                padWidth: b.padWidth,
                nextNumber: b.nextNumber,
                isRetrieved: b.isRetrieved,
              );
            }
            batch.set(
              registryRef,
              CompanySiRegistry(
                companyId: effectiveCompanyId,
                entries: updatedEntries,
              ).toFirestoreMap(),
            );
          }
        }
      }
    }

    await batch.commit().timeout(const Duration(seconds: 15));
  }

  /// Fetches the salesman's existing routes across [routeDates] (`YYYY-MM-DD`)
  /// using a single `whereIn` query (chunked by 10 if needed) so the Excel
  /// importer can accurately detect duplicate invoice codes and existing route docs.
  Future<List<SalesRoute>> getRoutesForSalesmanDates({
    required String salesmanId,
    required Set<String> routeDates,
  }) async {
    if (salesmanId.trim().isEmpty || routeDates.isEmpty) return const [];
    final db = _firebaseService.firestore;
    final dateList = routeDates.toList()..sort();
    final results = <SalesRoute>[];

    for (var i = 0; i < dateList.length; i += 10) {
      final chunk = dateList.sublist(
        i,
        (i + 10).clamp(0, dateList.length),
      );
      final snap = await db
          .collection('routes')
          .where('salesmanId', isEqualTo: salesmanId.trim())
          .where('date', whereIn: chunk)
          .get();
      for (final doc in snap.docs) {
        results.add(SalesRoute.fromMap(doc.data(), routeId: doc.id));
      }
    }
    return results;
  }

  /// Atomically imports a batch of Excel-imported [transactions] for [salesman]
  /// across one or more `routeDate`s, auto-creating lightweight `hasFirstCall: false`
  /// route docs when missing, skipping any duplicate `(routeDate, invoiceCode)`
  /// already present on the server, and updating `si_booklets/{salesmanId}` +
  /// `si_booklet_registry/{companyId}` if [updatedBookletState] is provided.
  ///
  /// Returns the number of transactions actually written.
  Future<int> importTransactionsAtomic({
    required AppUser salesman,
    required List<RouteTransaction> transactions,
    List<RouteTransaction> siOverrideTransactions = const [],
    SalesmanSiBookletState? updatedBookletState,
    String? companyId,
  }) async {
    if (transactions.isEmpty && siOverrideTransactions.isEmpty) return 0;
    final db = _firebaseService.firestore;
    final effectiveCompanyId = (companyId?.trim().isNotEmpty == true)
        ? companyId!.trim()
        : (salesman.companyId?.trim() ?? '');
    final salesmanName = (salesman.name?.trim().isNotEmpty == true)
        ? salesman.name!.trim()
        : salesman.email;

    final newByDate = <String, List<RouteTransaction>>{};
    for (final tx in transactions) {
      newByDate.putIfAbsent(tx.routeDate, () => <RouteTransaction>[]).add(tx);
    }
    final overridesByDate = <String, List<RouteTransaction>>{};
    for (final tx in siOverrideTransactions) {
      overridesByDate
          .putIfAbsent(tx.routeDate, () => <RouteTransaction>[])
          .add(tx);
    }
    final allDates = <String>{...newByDate.keys, ...overridesByDate.keys};

    final batch = db.batch();
    var writtenCount = 0;

    for (final routeDate in allDates) {
      final incoming = newByDate[routeDate] ?? const <RouteTransaction>[];
      final overrides =
          overridesByDate[routeDate] ?? const <RouteTransaction>[];

      final existingSnap = await db
          .collection('routes')
          .where('salesmanId', isEqualTo: salesman.uid)
          .where('date', isEqualTo: routeDate)
          .limit(1)
          .get();

      if (existingSnap.docs.isEmpty) {
        if (incoming.isEmpty) continue;
        final newRouteRef = db.collection('routes').doc();
        final txMaps = incoming
            .map((t) => t.copyWith(uploadedRouteId: newRouteRef.id).toFirestoreMap())
            .toList();
        final earliestCaptured = incoming
            .map((t) => t.capturedAt)
            .reduce((a, b) => a.isBefore(b) ? a : b);
        final emptyPoint = {
          'lat': 0.0,
          'lon': 0.0,
          'imageUrl': '',
          'timestamp': Timestamp.fromDate(earliestCaptured),
        };
        batch.set(newRouteRef, {
          'salesmanId': salesman.uid,
          'supervisorId': salesman.supervisorId ?? '',
          if (effectiveCompanyId.isNotEmpty) 'company_ID': effectiveCompanyId,
          'date': routeDate,
          'hasFirstCall': false,
          'hasLastCall': false,
          'first': emptyPoint,
          'last': emptyPoint,
          'firstRetakeRequested': false,
          'firstRetakeApproved': false,
          'lastRetakeRequested': false,
          'lastRetakeApproved': false,
          'checkpoints': const <dynamic>[],
          'transactions': txMaps,
          'createdAt': FieldValue.serverTimestamp(),
        });
        writtenCount += incoming.length;
      } else {
        final existingDoc = existingSnap.docs.first;
        final routeRef = existingDoc.reference;
        final rawList = List<dynamic>.from(
          (existingDoc.data()['transactions'] as List<dynamic>?) ?? const [],
        );

        var modifiedForDate = false;

        // 1. Apply SI-only overrides on existing transactions in-place
        for (final ov in overrides) {
          final targetId = ov.transactionId.trim();
          final targetInv = ov.invoiceCode.trim().toUpperCase();
          var matchedIdx = -1;
          for (var i = 0; i < rawList.length; i++) {
            final item = rawList[i];
            if (item is! Map<String, dynamic>) continue;
            final itemId = (item['transactionId'] as String?)?.trim() ?? '';
            if (targetId.isNotEmpty && itemId == targetId) {
              matchedIdx = i;
              break;
            }
          }
          if (matchedIdx < 0 && targetInv.isNotEmpty) {
            for (var i = 0; i < rawList.length; i++) {
              final item = rawList[i];
              if (item is! Map<String, dynamic>) continue;
              final itemInv =
                  (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
              if (itemInv == targetInv) {
                matchedIdx = i;
                break;
              }
            }
          }
          if (matchedIdx >= 0) {
            final updatedMap =
                Map<String, dynamic>.from(rawList[matchedIdx] as Map<String, dynamic>);
            if (ov.pageSiNumbers.isNotEmpty) {
              updatedMap['pageSiNumbers'] = ov.pageSiNumbers;
            } else {
              updatedMap.remove('pageSiNumbers');
            }
            if (ov.siRevision > 0) {
              updatedMap['siRevision'] = ov.siRevision;
            }
            updatedMap.remove('siConflict');
            rawList[matchedIdx] = updatedMap;
            modifiedForDate = true;
            writtenCount++;
          }
        }

        // 2. Append brand-new invoices (skipping any existing invoiceCode)
        final existingInvoiceCodes = <String>{};
        for (final item in rawList) {
          if (item is Map<String, dynamic>) {
            final inv = (item['invoiceCode'] as String?)?.trim().toUpperCase() ?? '';
            if (inv.isNotEmpty) existingInvoiceCodes.add(inv);
          }
        }

        for (final tx in incoming) {
          final invKey = tx.invoiceCode.trim().toUpperCase();
          if (invKey.isNotEmpty && existingInvoiceCodes.contains(invKey)) {
            continue;
          }
          existingInvoiceCodes.add(invKey);
          rawList.add(
            tx.copyWith(uploadedRouteId: routeRef.id).toFirestoreMap(),
          );
          modifiedForDate = true;
          writtenCount++;
        }
        if (modifiedForDate) {
          batch.update(routeRef, {
            'transactions': _deduplicateRawTransactionMaps(rawList),
          });
        }
      }
    }

    if (writtenCount == 0) return 0;

    if (updatedBookletState != null) {
      final bookletRef = db.collection('si_booklets').doc(salesman.uid);
      batch.set(bookletRef, updatedBookletState.toFirestoreMap());

      if (effectiveCompanyId.isNotEmpty) {
        final registryRef = db
            .collection('si_booklet_registry')
            .doc(effectiveCompanyId);
        final regSnap = await registryRef.get();
        if (regSnap.exists && regSnap.data() != null) {
          final reg = CompanySiRegistry.fromMap(
            regSnap.data()!,
            companyId: effectiveCompanyId,
          );
          final updatedEntries = Map<String, SiRegistryEntry>.from(reg.entries);
          for (final b in updatedBookletState.booklets) {
            updatedEntries[b.id] = SiRegistryEntry(
              bookletId: b.id,
              salesmanId: salesman.uid,
              salesmanName: salesmanName,
              startNumber: b.startNumber,
              endNumber: b.endNumber,
              padWidth: b.padWidth,
              nextNumber: b.nextNumber,
              isRetrieved: b.isRetrieved,
            );
          }
          batch.set(
            registryRef,
            CompanySiRegistry(
              companyId: effectiveCompanyId,
              entries: updatedEntries,
            ).toFirestoreMap(),
          );
        }
      }
    }

    await batch.commit().timeout(const Duration(seconds: 20));
    return writtenCount;
  }

  /// Loads all routes containing transactions for [salesmanId] so booklet
  /// transfer / force-delete previews find every affected transaction across dates.
  Future<Map<String, List<RouteTransaction>>>
      loadAllTransactionsByRouteForSalesman(String salesmanId) async {
    if (salesmanId.trim().isEmpty) return const {};
    final db = _firebaseService.firestore;
    final snap = await db
        .collection('routes')
        .where('salesmanId', isEqualTo: salesmanId.trim())
        .get();
    final map = <String, List<RouteTransaction>>{};
    for (final doc in snap.docs) {
      final route = SalesRoute.fromMap(doc.data(), routeId: doc.id);
      if (route.transactions.isNotEmpty) {
        map[route.routeId] = route.transactions;
      }
    }
    return map;
  }

  /// Atomically transfers an SI booklet from [sourceSalesman] to [targetSalesman]
  /// (supporting unused direct transfer, full reassign with wrong-SI stripping,
  /// and custody handoff of remaining unused pages) in one atomic `WriteBatch`.
  Future<BookletTransferResult> transferSiBookletAtomic({
    required AppUser sourceSalesman,
    required AppUser targetSalesman,
    required String companyId,
    required String bookletId,
    required SiBookletTransferMode mode,
    DateTime? transferDate,
    String? actorUid,
    String? actorName,
    String? notes,
  }) async {
    final db = _firebaseService.firestore;
    final effectiveCompanyId = companyId.trim().isNotEmpty
        ? companyId.trim()
        : (sourceSalesman.companyId?.trim() ?? '');
    final sourceLabel = (sourceSalesman.name?.trim().isNotEmpty == true)
        ? sourceSalesman.name!.trim()
        : sourceSalesman.email;
    final targetLabel = (targetSalesman.name?.trim().isNotEmpty == true)
        ? targetSalesman.name!.trim()
        : targetSalesman.email;

    final sourceState = await getSalesmanSiBooklets(
      sourceSalesman.uid,
      fallbackCompanyId: effectiveCompanyId,
    );
    final targetState = await getSalesmanSiBooklets(
      targetSalesman.uid,
      fallbackCompanyId: effectiveCompanyId,
    );

    final sourceTxByRoute = (mode == SiBookletTransferMode.fullReassign)
        ? await loadAllTransactionsByRouteForSalesman(sourceSalesman.uid)
        : const <String, List<RouteTransaction>>{};

    const uuid = Uuid();
    final plan = SiSeriesEngine.planBookletTransfer(
      sourceState: sourceState,
      targetState: targetState,
      bookletId: bookletId,
      mode: mode,
      sourceTransactionsByRouteId: sourceTxByRoute,
      sourceSalesmanLabel: sourceLabel,
      targetSalesmanLabel: targetLabel,
      newBookletId: uuid.v4(),
      newSubRangeId: uuid.v4(),
      transferDate: transferDate,
      actorUid: actorUid,
      actorName: actorName,
      notes: notes,
    );

    final batch = db.batch();
    batch.set(
      db.collection('si_booklets').doc(sourceSalesman.uid),
      plan.updatedSourceState.toFirestoreMap(),
    );
    if (plan.updatedTargetState != null) {
      batch.set(
        db.collection('si_booklets').doc(targetSalesman.uid),
        plan.updatedTargetState!.toFirestoreMap(),
      );
    }

    // Update company-wide booklet registry atomically
    if (effectiveCompanyId.isNotEmpty) {
      final registryRef =
          db.collection('si_booklet_registry').doc(effectiveCompanyId);
      final regSnap = await registryRef.get();
      final currentRegistry = (regSnap.exists && regSnap.data() != null)
          ? CompanySiRegistry.fromMap(
              regSnap.data()!,
              companyId: effectiveCompanyId,
            )
          : CompanySiRegistry(companyId: effectiveCompanyId);

      final updatedEntries = Map<String, SiRegistryEntry>.from(
        currentRegistry.entries,
      );

      if (plan.removedSourceBookletId != null) {
        updatedEntries.remove(plan.removedSourceBookletId);
      }
      if (plan.cappedSourceBooklet != null) {
        final b = plan.cappedSourceBooklet!;
        updatedEntries[b.id] = SiRegistryEntry(
          bookletId: b.id,
          salesmanId: sourceSalesman.uid,
          salesmanName: sourceLabel,
          startNumber: b.startNumber,
          endNumber: b.endNumber,
          padWidth: b.padWidth,
          nextNumber: b.nextNumber,
          isRetrieved: b.isRetrieved,
        );
      }
      if (plan.movedBooklet != null) {
        final b = plan.movedBooklet!;
        updatedEntries[b.id] = SiRegistryEntry(
          bookletId: b.id,
          salesmanId: targetSalesman.uid,
          salesmanName: targetLabel,
          startNumber: b.startNumber,
          endNumber: b.endNumber,
          padWidth: b.padWidth,
          nextNumber: b.nextNumber,
          isRetrieved: b.isRetrieved,
        );
      }

      batch.set(
        registryRef,
        CompanySiRegistry(
          companyId: effectiveCompanyId,
          entries: updatedEntries,
        ).toFirestoreMap(),
      );
    }

    // Apply stripped SI updates to every affected source route doc
    await _stageStrippedTransactionsToBatch(
      db: db,
      batch: batch,
      strippedTransactions: plan.strippedTransactions,
    );

    await batch.commit().timeout(const Duration(seconds: 20));
    return plan;
  }

  /// Atomically strips wrong SI numbers & voids belonging to [bookletId] from
  /// [sourceSalesman]'s affected transactions and deletes the booklet from both
  /// `si_booklets/{salesmanId}` and `si_booklet_registry/{companyId}`.
  Future<BookletTransferResult> forceDeleteSiBookletAtomic({
    required AppUser sourceSalesman,
    required String companyId,
    required String bookletId,
  }) async {
    final db = _firebaseService.firestore;
    final effectiveCompanyId = companyId.trim().isNotEmpty
        ? companyId.trim()
        : (sourceSalesman.companyId?.trim() ?? '');
    final sourceState = await getSalesmanSiBooklets(
      sourceSalesman.uid,
      fallbackCompanyId: effectiveCompanyId,
    );
    final sourceTxByRoute =
        await loadAllTransactionsByRouteForSalesman(sourceSalesman.uid);

    final plan = SiSeriesEngine.planBookletForceDelete(
      sourceState: sourceState,
      bookletId: bookletId,
      sourceTransactionsByRouteId: sourceTxByRoute,
    );

    final batch = db.batch();
    batch.set(
      db.collection('si_booklets').doc(sourceSalesman.uid),
      plan.updatedSourceState.toFirestoreMap(),
    );

    if (effectiveCompanyId.isNotEmpty && plan.removedSourceBookletId != null) {
      final registryRef =
          db.collection('si_booklet_registry').doc(effectiveCompanyId);
      final regSnap = await registryRef.get();
      if (regSnap.exists && regSnap.data() != null) {
        final currentRegistry = CompanySiRegistry.fromMap(
          regSnap.data()!,
          companyId: effectiveCompanyId,
        );
        final updatedEntries =
            Map<String, SiRegistryEntry>.from(currentRegistry.entries)
              ..remove(plan.removedSourceBookletId);
        batch.set(
          registryRef,
          CompanySiRegistry(
            companyId: effectiveCompanyId,
            entries: updatedEntries,
          ).toFirestoreMap(),
        );
      }
    }

    await _stageStrippedTransactionsToBatch(
      db: db,
      batch: batch,
      strippedTransactions: plan.strippedTransactions,
    );

    await batch.commit().timeout(const Duration(seconds: 20));
    return plan;
  }

  Future<void> _stageStrippedTransactionsToBatch({
    required FirebaseFirestore db,
    required WriteBatch batch,
    required List<StrippedTransactionSummary> strippedTransactions,
  }) async {
    if (strippedTransactions.isEmpty) return;
    final byRoute = <String, Map<String, RouteTransaction>>{};
    for (final s in strippedTransactions) {
      byRoute.putIfAbsent(s.routeId, () => <String, RouteTransaction>{})[
          s.after.transactionId] = s.after;
    }

    for (final entry in byRoute.entries) {
      final routeRef = db.collection('routes').doc(entry.key);
      final snap = await routeRef.get();
      if (!snap.exists || snap.data() == null) continue;
      final rawList = List<dynamic>.from(
        (snap.data()!['transactions'] as List<dynamic>?) ?? const [],
      );
      var modified = false;
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is Map<String, dynamic>) {
          final txId = (item['transactionId'] as String?)?.trim() ?? '';
          final replacement = entry.value[txId];
          if (replacement != null) {
            rawList[i] = replacement.toFirestoreMap();
            modified = true;
          }
        }
      }
      if (modified) {
        batch.update(routeRef, {
          'transactions': _deduplicateRawTransactionMaps(rawList),
        });
      }
    }
  }

  /// Permanently removes duplicate invoice entries stored inside the given
  /// [routes] documents in Firestore (both within a single route doc and
  /// across multiple route docs sharing the same `(salesmanId, date)`).
  /// Returns the total number of duplicate transaction entries removed.
  Future<int> deduplicateSalesmanRoutes(List<SalesRoute> routes) async {
    if (routes.isEmpty) return 0;
    final db = _firebaseService.firestore;

    // Group routes by (salesmanId, date) so cross-doc duplicates are also cleaned
    final bySalesmanDate = <String, List<SalesRoute>>{};
    for (final r in routes) {
      bySalesmanDate.putIfAbsent('${r.salesmanId}|${r.date}', () => []).add(r);
    }

    final batch = db.batch();
    var removedTotal = 0;
    var updatedDocs = 0;

    for (final group in bySalesmanDate.values) {
      // Prefer real route doc (hasFirstCall) as primary owner when multiple docs exist
      final ordered = List<SalesRoute>.from(group)
        ..sort((a, b) {
          if (a.hasFirstCall != b.hasFirstCall) {
            return a.hasFirstCall ? -1 : 1;
          }
          return a.routeId.compareTo(b.routeId);
        });

      final claimedKeys = <String>{};
      for (final route in ordered) {
        final routeRef = db.collection('routes').doc(route.routeId);
        final snap = await routeRef.get();
        if (!snap.exists || snap.data() == null) continue;

        final rawList = List<dynamic>.from(
          (snap.data()!['transactions'] as List<dynamic>?) ?? const [],
        );
        if (rawList.isEmpty) continue;

        final deduped = _deduplicateRawTransactionMaps(rawList);
        final filtered = <Map<String, dynamic>>[];
        for (final m in deduped) {
          final key = RouteTransaction.fromMap(m).dedupeKey;
          if (claimedKeys.add(key)) {
            filtered.add(m);
          }
        }

        final removed = rawList.length - filtered.length;
        if (removed > 0) {
          batch.update(routeRef, {'transactions': filtered});
          removedTotal += removed;
          updatedDocs++;
        }
      }
    }

    if (updatedDocs > 0) {
      await batch.commit();
    }
    return removedTotal;
  }

  /// Fetches `agile_targets` for [salesmanIds] across `[startDate..endDate]`
  /// (`YYYY-MM-DD`) using the existing `(salesmanId, date)` composite index.
  Future<List<AgileTarget>> getAgileTargetsForSalesmenRange({
    required List<String> salesmanIds,
    required String startDate,
    required String endDate,
  }) async {
    final ids = salesmanIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return const [];

    final db = _firebaseService.firestore;
    final results = <AgileTarget>[];
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, (i + 30).clamp(0, ids.length));
      final snap = await db
          .collection('agile_targets')
          .where('salesmanId', whereIn: chunk)
          .where('date', isGreaterThanOrEqualTo: startDate)
          .where('date', isLessThanOrEqualTo: endDate)
          .get();
      for (final doc in snap.docs) {
        results.add(AgileTarget.fromMap(doc.data()));
      }
    }
    return results;
  }

  // ---------------------------------------------------------------------------
  // Branch Management
  // ---------------------------------------------------------------------------
  Future<List<CompanyBranch>> getBranchesByCompany(String? companyId) async {
    final trimmed = companyId?.trim() ?? '';
    Query<Map<String, dynamic>> query =
        _firebaseService.firestore.collection('branches');
    if (trimmed.isNotEmpty) {
      query = query.where('company_ID', isEqualTo: trimmed);
    }
    final snap = await query.get();
    final branches = snap.docs
        .map((d) => CompanyBranch.fromMap(d.data(), id: d.id))
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return branches;
  }

  Future<CompanyBranch> createBranch({
    required String companyId,
    required String name,
    String? code,
    bool active = true,
  }) async {
    final trimmedName = name.trim();
    final trimmedCode =
        (code != null && code.trim().isNotEmpty) ? code.trim().toUpperCase() : null;
    final docRef = _firebaseService.firestore.collection('branches').doc();
    final now = DateTime.now();
    await docRef.set({
      'company_ID': companyId.trim(),
      'name': trimmedName,
      'code': trimmedCode,
      'active': active,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return CompanyBranch(
      id: docRef.id,
      companyId: companyId.trim(),
      name: trimmedName,
      code: trimmedCode,
      active: active,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> updateBranch({
    required String branchId,
    required String name,
    String? code,
    required bool active,
  }) async {
    final trimmedCode =
        (code != null && code.trim().isNotEmpty) ? code.trim().toUpperCase() : null;
    await _firebaseService.firestore.collection('branches').doc(branchId).update({
      'name': name.trim(),
      'code': trimmedCode,
      'active': active,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> updateUserBranches({
    required String uid,
    required UserRole role,
    String? branchId,
    List<String> branchIds = const [],
  }) async {
    final normalizedSingle =
        (role == UserRole.salesman || role == UserRole.encoder)
            ? ((branchId?.trim().isNotEmpty == true) ? branchId!.trim() : null)
            : null;
    final normalizedMulti =
        (role == UserRole.admin ||
                role == UserRole.manager ||
                role == UserRole.supervisor)
            ? branchIds
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toSet()
                .toList()
            : <String>[];

    await _firebaseService.firestore.collection('users').doc(uid).update({
      'branchId': normalizedSingle,
      'branchIds': normalizedMulti,
    });
  }

  Future<void> batchUpdateUserBranches(
    Map<String, ({UserRole role, String? branchId, List<String> branchIds})>
        updatesByUid,
  ) async {
    if (updatesByUid.isEmpty) return;
    final db = _firebaseService.firestore;
    final entries = updatesByUid.entries.toList();
    for (var i = 0; i < entries.length; i += 400) {
      final chunk = entries.sublist(i, min(i + 400, entries.length));
      final batch = db.batch();
      for (final entry in chunk) {
        final role = entry.value.role;
        final normalizedSingle =
            (role == UserRole.salesman || role == UserRole.encoder)
                ? ((entry.value.branchId?.trim().isNotEmpty == true)
                    ? entry.value.branchId!.trim()
                    : null)
                : null;
        final normalizedMulti =
            (role == UserRole.admin ||
                    role == UserRole.manager ||
                    role == UserRole.supervisor)
                ? entry.value.branchIds
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toSet()
                    .toList()
                : <String>[];
        batch.update(db.collection('users').doc(entry.key), {
          'branchId': normalizedSingle,
          'branchIds': normalizedMulti,
        });
      }
      await batch.commit();
    }
  }

  // ---------------------------------------------------------------------------
  // Salesmen Reference Code Management
  // ---------------------------------------------------------------------------
  Future<void> batchUpdateSalesmanRefCodes(
    Map<String, String?> refCodesByUid,
  ) async {
    if (refCodesByUid.isEmpty) return;
    final db = _firebaseService.firestore;
    final entries = refCodesByUid.entries.toList();
    for (var i = 0; i < entries.length; i += 400) {
      final chunk = entries.sublist(i, min(i + 400, entries.length));
      final batch = db.batch();
      for (final entry in chunk) {
        final raw = entry.value?.trim();
        final normalized =
            (raw != null && raw.isNotEmpty) ? raw.toUpperCase() : null;
        batch.update(db.collection('users').doc(entry.key), {
          'salesmanRefCode': normalized,
        });
      }
      await batch.commit();
    }
  }

  // ---------------------------------------------------------------------------
  // Superuser Approval Requests Queue
  // ---------------------------------------------------------------------------
  Stream<int> watchPendingApprovalRequestsCount({
    String? companyId,
    String? requesterUid,
  }) {
    Query<Map<String, dynamic>> query = _firebaseService.firestore
        .collection('approval_requests')
        .where('status', isEqualTo: 'pending');
    final trimmedCompany = companyId?.trim() ?? '';
    if (trimmedCompany.isNotEmpty) {
      query = query.where('company_ID', isEqualTo: trimmedCompany);
    }
    if (requesterUid != null && requesterUid.trim().isNotEmpty) {
      query = query.where('requestedByUid', isEqualTo: requesterUid.trim());
    }
    return query.snapshots().map((snap) => snap.docs.length);
  }

  Stream<List<ApprovalRequest>> watchApprovalRequests({
    String? companyId,
    String? requesterUid,
  }) {
    Query<Map<String, dynamic>> query =
        _firebaseService.firestore.collection('approval_requests');
    final trimmedCompany = companyId?.trim() ?? '';
    if (trimmedCompany.isNotEmpty) {
      query = query.where('company_ID', isEqualTo: trimmedCompany);
    }
    if (requesterUid != null && requesterUid.trim().isNotEmpty) {
      query = query.where('requestedByUid', isEqualTo: requesterUid.trim());
    }
    return query.snapshots().map((snap) {
      final list = snap.docs
          .map((d) => ApprovalRequest.fromMap(d.data(), id: d.id))
          .toList()
        ..sort((a, b) {
          final ta = a.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final tb = b.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          return tb.compareTo(ta);
        });
      return list;
    });
  }

  Future<String> createApprovalRequest({
    required String companyId,
    required ApprovalRequestType type,
    required AppUser requester,
    required Map<String, dynamic> payload,
  }) async {
    final docRef =
        _firebaseService.firestore.collection('approval_requests').doc();
    await docRef.set({
      'company_ID': companyId.trim(),
      'type': approvalRequestTypeToString(type),
      'status': 'pending',
      'requestedByUid': requester.uid,
      'requestedByName': requester.name?.trim().isNotEmpty == true
          ? requester.name!.trim()
          : requester.email,
      'requestedByEmail': requester.email,
      'requestedAt': FieldValue.serverTimestamp(),
      'resolvedByUid': null,
      'resolvedByName': null,
      'resolvedAt': null,
      'rejectionReason': null,
      'executionSummary': null,
      'payload': payload,
    });
    return docRef.id;
  }

  Future<void> resolveApprovalRequest({
    required String requestId,
    required ApprovalRequestStatus status,
    required AppUser resolver,
    String? rejectionReason,
    String? executionSummary,
  }) async {
    await _firebaseService.firestore
        .collection('approval_requests')
        .doc(requestId)
        .update({
      'status': approvalRequestStatusToString(status),
      'resolvedByUid': resolver.uid,
      'resolvedByName': resolver.name?.trim().isNotEmpty == true
          ? resolver.name!.trim()
          : resolver.email,
      'resolvedAt': FieldValue.serverTimestamp(),
      'rejectionReason':
          (rejectionReason != null && rejectionReason.trim().isNotEmpty)
              ? rejectionReason.trim()
              : null,
      'executionSummary':
          (executionSummary != null && executionSummary.trim().isNotEmpty)
              ? executionSummary.trim()
              : null,
    });
  }

  Future<void> cancelApprovalRequest(String requestId) async {
    await _firebaseService.firestore
        .collection('approval_requests')
        .doc(requestId)
        .update({
      'status': 'cancelled',
      'resolvedAt': FieldValue.serverTimestamp(),
    });
  }
}
// roleToString is defined in user_model.dart and imported above.
