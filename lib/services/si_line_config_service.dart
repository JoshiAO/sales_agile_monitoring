import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/firebase_service.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';

/// Company & per-branch Sales Invoice (SI) physical item-line configuration
/// stored inside `settings/app_config`.
///
/// Example: Aurora (KEA) uses 10 item lines per BIR SI sheet while
/// Nueva Ecija (KNE) uses 9 item lines per BIR SI sheet.
class SiLineConfig {
  final int defaultLinesPerPage;

  /// Map of `branchId -> linesPerPage` overrides.
  final Map<String, int> branchLinesPerPage;

  const SiLineConfig({
    this.defaultLinesPerPage = InvoicePaginator.maxLinesPerPage,
    this.branchLinesPerPage = const {},
  });

  static const SiLineConfig fallback = SiLineConfig();

  /// Resolves the configured lines-per-page for [branchId], falling back to
  /// [defaultLinesPerPage] when [branchId] is null, blank, or has no override.
  int linesPerPageForBranch(String? branchId) {
    final trimmed = branchId?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      final override = branchLinesPerPage[trimmed];
      if (override != null && override > 0) {
        return InvoicePaginator.normalizeLinesPerPage(override);
      }
    }
    return InvoicePaginator.normalizeLinesPerPage(defaultLinesPerPage);
  }

  bool hasBranchOverride(String? branchId) {
    final trimmed = branchId?.trim() ?? '';
    return trimmed.isNotEmpty && branchLinesPerPage.containsKey(trimmed);
  }

  factory SiLineConfig.fromAppConfigMap(Map<String, dynamic>? data) {
    if (data == null) return fallback;

    final rawDefault = data['default_si_lines_per_page'];
    final parsedDefault = rawDefault is num
        ? InvoicePaginator.normalizeLinesPerPage(rawDefault.toInt())
        : InvoicePaginator.maxLinesPerPage;

    final overrides = <String, int>{};
    final rawMap = data['branch_si_lines_per_page'];
    if (rawMap is Map) {
      rawMap.forEach((key, value) {
        final branchId = key.toString().trim();
        if (branchId.isEmpty) return;
        final parsed = value is num
            ? value.toInt()
            : int.tryParse(value?.toString() ?? '');
        if (parsed != null && parsed > 0) {
          overrides[branchId] = InvoicePaginator.normalizeLinesPerPage(parsed);
        }
      });
    }

    return SiLineConfig(
      defaultLinesPerPage: parsedDefault,
      branchLinesPerPage: Map.unmodifiable(overrides),
    );
  }

  Map<String, dynamic> toAppConfigFields() {
    final cleanMap = <String, int>{};
    branchLinesPerPage.forEach((branchId, lines) {
      final trimmed = branchId.trim();
      if (trimmed.isEmpty) return;
      cleanMap[trimmed] = InvoicePaginator.normalizeLinesPerPage(lines);
    });
    return {
      'default_si_lines_per_page':
          InvoicePaginator.normalizeLinesPerPage(defaultLinesPerPage),
      'branch_si_lines_per_page': cleanMap,
    };
  }

  Map<String, dynamic> toJsonMap() => toAppConfigFields();

  SiLineConfig copyWith({
    int? defaultLinesPerPage,
    Map<String, int>? branchLinesPerPage,
  }) {
    return SiLineConfig(
      defaultLinesPerPage: defaultLinesPerPage != null
          ? InvoicePaginator.normalizeLinesPerPage(defaultLinesPerPage)
          : this.defaultLinesPerPage,
      branchLinesPerPage: branchLinesPerPage != null
          ? Map.unmodifiable(branchLinesPerPage)
          : this.branchLinesPerPage,
    );
  }
}

/// Manages fetching, caching (memory + Android cross-isolate `SharedPreferences`),
/// and resolving per-branch Sales Invoice item-line limits from `settings/app_config`.
class SiLineConfigService {
  static const String _cachedBranchIdPrefsKey = 'cached_user_branch_id_v1';
  static const String _cachedConfigPrefsKey = 'cached_si_line_config_v1';

  static SiLineConfig? _memoryCache;
  static DateTime? _memoryFetchedAt;
  static const Duration _memoryTtl = Duration(minutes: 5);

  final FirebaseService _firebaseService = FirebaseService();

  /// Updates the in-memory cache immediately (called after Superuser saves
  /// settings or when `VersionProvider` fetches `settings/app_config`).
  static void primeMemoryCache(SiLineConfig config) {
    _memoryCache = config;
    _memoryFetchedAt = DateTime.now();
  }

  static void invalidateCache() {
    _memoryCache = null;
    _memoryFetchedAt = null;
  }

  /// Persists the signed-in user's `branchId` in `SharedPreferences` so
  /// separate Android isolates (such as `InvoiceOverlayApp`) can resolve the
  /// salesman's branch SI line limit offline with zero network latency.
  static Future<void> saveCachedBranchId(String? branchId) async {
    if (kIsWeb) return;
    final trimmed = branchId?.trim() ?? '';
    try {
      final prefs = await SharedPreferences.getInstance();
      if (trimmed.isEmpty) {
        await prefs.remove(_cachedBranchIdPrefsKey);
      } else {
        await prefs.setString(_cachedBranchIdPrefsKey, trimmed);
      }
    } catch (e) {
      debugPrint('[SiLineConfigService] Failed saving branchId: $e');
    }
  }

  static Future<String?> getCachedBranchId() async {
    if (kIsWeb) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final val = prefs.getString(_cachedBranchIdPrefsKey)?.trim();
      return (val != null && val.isNotEmpty) ? val : null;
    } catch (_) {
      return null;
    }
  }

  /// Persists [config] locally for offline and cross-isolate Android use.
  static Future<void> saveCachedConfig(SiLineConfig config) async {
    primeMemoryCache(config);
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cachedConfigPrefsKey,
        jsonEncode(config.toJsonMap()),
      );
    } catch (e) {
      debugPrint('[SiLineConfigService] Failed saving local config: $e');
    }
  }

  static Future<SiLineConfig?> getCachedConfig() async {
    if (_memoryCache != null) return _memoryCache;
    if (kIsWeb) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_cachedConfigPrefsKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final cfg = SiLineConfig.fromAppConfigMap(
          Map<String, dynamic>.from(decoded),
        );
        primeMemoryCache(cfg);
        return cfg;
      }
    } catch (e) {
      debugPrint('[SiLineConfigService] Failed reading local config: $e');
    }
    return null;
  }

  /// Fetches `settings/app_config` (using short memory TTL unless [forceRefresh])
  /// and caches it locally on mobile. Never throws — falls back cleanly to
  /// local cache or [SiLineConfig.fallback] (9 lines).
  Future<SiLineConfig> getConfig({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _memoryCache != null &&
        _memoryFetchedAt != null &&
        DateTime.now().difference(_memoryFetchedAt!) < _memoryTtl) {
      return _memoryCache!;
    }

    try {
      final doc = await _firebaseService.firestore
          .collection('settings')
          .doc('app_config')
          .get()
          .timeout(const Duration(seconds: 6));
      final cfg = SiLineConfig.fromAppConfigMap(doc.data());
      await saveCachedConfig(cfg);
      return cfg;
    } catch (e) {
      debugPrint('[SiLineConfigService] Remote fetch failed: $e');
      return (await getCachedConfig()) ?? SiLineConfig.fallback;
    }
  }

  /// Background sync helper for Android startup/resume (non-blocking).
  Future<SiLineConfig?> syncIfNeeded({String? branchId}) async {
    if (branchId != null) {
      await saveCachedBranchId(branchId);
    }
    if (!kIsWeb) {
      final online = await ConnectivityCheckService.hasInternetConnection();
      if (!online) return getCachedConfig();
    }
    return getConfig(forceRefresh: true);
  }

  /// Resolves the SI lines-per-page for the currently signed-in Android user
  /// directly from local cache with zero network stall. Falls back to Firestore
  /// only when [allowRemoteFallback] is true and local cache is empty.
  Future<int> resolveLinesPerPageForCurrentUser({
    String? explicitBranchId,
    bool allowRemoteFallback = false,
  }) async {
    var branchId = explicitBranchId?.trim();
    if (branchId == null || branchId.isEmpty) {
      branchId = await getCachedBranchId();
    }

    var config = await getCachedConfig();

    if (allowRemoteFallback &&
        (config == null || branchId == null || branchId.isEmpty)) {
      try {
        final online = kIsWeb
            ? true
            : await ConnectivityCheckService.hasInternetConnection();
        if (online) {
          if (branchId == null || branchId.isEmpty) {
            final uid = FirebaseAuth.instance.currentUser?.uid;
            if (uid != null && uid.isNotEmpty) {
              final userDoc = await _firebaseService.firestore
                  .collection('users')
                  .doc(uid)
                  .get()
                  .timeout(const Duration(seconds: 5));
              final remoteBranch =
                  (userDoc.data()?['branchId'] as String?)?.trim();
              if (remoteBranch != null && remoteBranch.isNotEmpty) {
                branchId = remoteBranch;
                await saveCachedBranchId(remoteBranch);
              }
            }
          }
          config ??= await getConfig(forceRefresh: true);
        }
      } catch (e) {
        debugPrint('[SiLineConfigService] Remote fallback error: $e');
      }
    }

    return (config ?? SiLineConfig.fallback).linesPerPageForBranch(branchId);
  }
}

