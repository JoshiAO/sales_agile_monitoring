import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/firebase_service.dart';

/// Manages company-scoped Item Masterdata (`item_masterdata/{companyId}`) with
/// a local mobile cache that refreshes at most once per calendar day (or on forced
/// refresh) to stay within Firebase Spark free-tier read quotas.
class ItemMasterdataService {
  static const String _collectionName = 'item_masterdata';
  static const String _cachedCompanyIdPrefsKey = 'cached_user_company_id_v1';
  static const String _lastSyncDatePrefsPrefix = 'item_masterdata_last_sync_v1_';

  final FirebaseService _firebaseService = FirebaseService();

  /// Persists the signed-in user's `companyId` in `SharedPreferences` so
  /// separate Android isolates (such as `InvoiceOverlayApp`) can locate the
  /// cached company Item Masterdata without querying Firestore.
  static Future<void> saveCachedCompanyId(String? companyId) async {
    if (kIsWeb) return;
    final trimmed = companyId?.trim() ?? '';
    if (trimmed.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cachedCompanyIdPrefsKey, trimmed);
    } catch (e) {
      debugPrint('[ItemMasterdataService] Failed saving companyId: $e');
    }
  }

  static Future<String?> getCachedCompanyId() async {
    if (kIsWeb) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final val = prefs.getString(_cachedCompanyIdPrefsKey)?.trim();
      return (val != null && val.isNotEmpty) ? val : null;
    } catch (_) {
      return null;
    }
  }

  /// Resolves the active user's `companyId` from local SharedPreferences first,
  /// falling back to 1 Firestore lookup of `users/{uid}.company_ID` if missing
  /// (e.g. immediately after an app upgrade before opening HomeScreen).
  Future<String> _resolveCompanyId(String? explicitCompanyId) async {
    final explicit = explicitCompanyId?.trim() ?? '';
    if (explicit.isNotEmpty) return explicit;
    final cached = await getCachedCompanyId();
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null || uid.isEmpty) return '';
      final isOnline = await ConnectivityCheckService.hasInternetConnection();
      if (!isOnline) return '';
      final userDoc = await _firebaseService.firestore
          .collection('users')
          .doc(uid)
          .get()
          .timeout(const Duration(seconds: 6));
      final cid = (userDoc.data()?['company_ID'] as String?)?.trim() ?? '';
      if (cid.isNotEmpty) {
        await saveCachedCompanyId(cid);
        return cid;
      }
    } catch (e) {
      debugPrint('[ItemMasterdataService] Fallback companyId lookup failed: $e');
    }
    return '';
  }

  /// 1 Firestore read: fetches the company's consolidated Item Masterdata doc.
  Future<ItemMasterdata> getRemoteMasterdata(String companyId) async {
    final trimmed = companyId.trim();
    if (trimmed.isEmpty) {
      return ItemMasterdata.empty('');
    }
    final doc = await _firebaseService.firestore
        .collection(_collectionName)
        .doc(trimmed)
        .get();
    if (!doc.exists || doc.data() == null) {
      return ItemMasterdata.empty(trimmed);
    }
    return ItemMasterdata.fromMap(doc.data()!, companyId: trimmed);
  }

  /// Replaces the company's Item Masterdata in Firestore (1 read + 1 write in a
  /// transaction to atomically increment `version`).
  Future<ItemMasterdata> replaceMasterdata({
    required String companyId,
    required List<ItemMasterEntry> items,
    String? updatedBy,
    String? updatedByName,
    String? sourceFileName,
  }) async {
    final trimmed = companyId.trim();
    if (trimmed.isEmpty) {
      throw StateError('Missing company ID for Item Masterdata upload.');
    }

    final db = _firebaseService.firestore;
    final docRef = db.collection(_collectionName).doc(trimmed);

    return db.runTransaction<ItemMasterdata>((tx) async {
      final snap = await tx.get(docRef);
      final currentVersion = snap.exists && snap.data() != null
          ? ((snap.data()!['version'] as num?)?.toInt() ?? 0)
          : 0;

      final next = ItemMasterdata(
        companyId: trimmed,
        version: currentVersion + 1,
        updatedAt: DateTime.now(),
        updatedBy: updatedBy,
        updatedByName: updatedByName,
        sourceFileName: sourceFileName,
        items: List.unmodifiable(items),
      );

      tx.set(docRef, next.toFirestoreMap());
      return next;
    });
  }

  Future<Directory?> _cacheDir() async {
    if (kIsWeb) return null;
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}/masterdata');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File?> _cacheFile(String companyId) async {
    final dir = await _cacheDir();
    if (dir == null) return null;
    final safeId = companyId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    return File('${dir.path}/items_$safeId.json');
  }

  Future<ItemMasterdata?> readLocalCache(String companyId) async {
    if (kIsWeb || companyId.trim().isEmpty) return null;
    final file = await _cacheFile(companyId.trim());
    if (file == null || !await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return ItemMasterdata.fromMap(decoded, companyId: companyId.trim());
    } catch (e) {
      debugPrint('[ItemMasterdataService] Failed reading cache: $e');
      return null;
    }
  }

  Future<void> writeLocalCache(ItemMasterdata data) async {
    if (kIsWeb || data.companyId.trim().isEmpty) return;
    final file = await _cacheFile(data.companyId.trim());
    if (file == null) return;
    final encoded = jsonEncode(data.toLocalJson());
    final tmpFile = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmpFile.writeAsString(encoded, flush: true);
    await tmpFile.rename(file.path);
  }

  /// Refreshes the local Item Masterdata cache from Firestore if:
  /// - [force] is true, OR
  /// - it has not been synced today (`YYYY-MM-DD`), OR
  /// - no local cache file exists yet.
  ///
  /// Guarantees at most 1 Firestore read per calendar day during normal operation.
  Future<ItemMasterdata?> syncIfNeeded({
    String? companyId,
    bool force = false,
  }) async {
    if (kIsWeb) return null;
    final resolvedCompanyId = await _resolveCompanyId(companyId);
    if (resolvedCompanyId.isEmpty) return null;

    await saveCachedCompanyId(resolvedCompanyId);

    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final lastSyncKey = '$_lastSyncDatePrefsPrefix$resolvedCompanyId';
    final lastSyncDate = prefs.getString(lastSyncKey);

    final cached = await readLocalCache(resolvedCompanyId);
    if (!force && cached != null && lastSyncDate == todayStr) {
      return cached;
    }

    try {
      final isOnline = await ConnectivityCheckService.hasInternetConnection();
      if (!isOnline) return cached;

      final remote = await getRemoteMasterdata(
        resolvedCompanyId,
      ).timeout(const Duration(seconds: 8));

      await writeLocalCache(remote);
      await prefs.setString(lastSyncKey, todayStr);
      return remote;
    } catch (e) {
      debugPrint('[ItemMasterdataService] Daily sync failed (using cache): $e');
      return cached;
    }
  }

  /// Returns the locally cached `code -> description` lookup map for invoice parsing.
  /// When [syncIfStale] is true, performs a single daily check before reading.
  Future<Map<String, String>> getLookupMapForParsing({
    String? companyId,
    bool syncIfStale = true,
  }) async {
    if (kIsWeb) return const {};
    final resolvedCompanyId = await _resolveCompanyId(companyId);
    if (resolvedCompanyId.isEmpty) return const {};

    ItemMasterdata? data;
    if (syncIfStale) {
      data = await syncIfNeeded(companyId: resolvedCompanyId);
    } else {
      data = await readLocalCache(resolvedCompanyId);
    }
    return data?.toLookupMap() ?? const {};
  }
}

