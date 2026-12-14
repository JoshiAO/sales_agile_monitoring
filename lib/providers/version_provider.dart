import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';

class VersionProvider with ChangeNotifier {
  FirestoreService? _firestoreService;
  FirestoreService get _fs => _firestoreService ??= FirestoreService();
  bool _isChecking = true;
  bool _isOutdated = false;
  String? _downloadUrl;
  String? _currentVersion;
  String? _latestVersion;

  // Session-aware & offline-rescue-aware update deferral.
  bool _sessionActive = false;
  bool _hasPendingOfflineData = false;
  bool _updateDeferred = false;
  String? _deferredDownloadUrl;
  String? _deferredLatestVersion;

  bool get isChecking => _isChecking;
  bool get isOutdated => _isOutdated;
  String? get downloadUrl => _downloadUrl;
  String? get currentVersion => _currentVersion;
  String? get latestVersion => _latestVersion;

  /// True when a version update was found but deferred because an active
  /// call session or pending offline data rescue is in progress.
  bool get updateDeferred => _updateDeferred;

  bool get _shouldDeferUpdate => _sessionActive || _hasPendingOfflineData;

  void _applyDeferredUpdateIfSafe() {
    if (!_shouldDeferUpdate && _updateDeferred) {
      _isOutdated = true;
      _downloadUrl = _deferredDownloadUrl;
      _latestVersion = _deferredLatestVersion;
      _updateDeferred = false;
      _deferredDownloadUrl = null;
      _deferredLatestVersion = null;
      debugPrint(
        '[VersionProvider] Deferred update now active. Latest: $_latestVersion',
      );
      notifyListeners();
    }
  }

  /// Called by [SalesmanHomeScreen] when a call session starts (First Call
  /// completed) or ends (Last Call completed or retake).
  void setSessionActive(bool active) {
    _sessionActive = active;
    debugPrint(
      '[VersionProvider] Session active: $active, pendingOffline: $_hasPendingOfflineData, updateDeferred: $_updateDeferred',
    );
    _applyDeferredUpdateIfSafe();
  }

  /// Called when offline pending counts change so a forced OTA update never
  /// traps unsynced calls, checkpoints, or transactions before rescue finishes.
  void setHasPendingOfflineData(bool hasPending) {
    if (_hasPendingOfflineData == hasPending) return;
    _hasPendingOfflineData = hasPending;
    debugPrint(
      '[VersionProvider] Pending offline data: $hasPending, sessionActive: $_sessionActive, updateDeferred: $_updateDeferred',
    );
    _applyDeferredUpdateIfSafe();
  }

  Future<bool> _detectLocalSessionOrPendingOffline({
    OfflineRescueStorageService? rescueStorage,
  }) async {
    try {
      final storage = rescueStorage ?? OfflineRescueStorageService();
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final activeCall = await storage.hasActiveCallForDate(today);
      if (activeCall) {
        _sessionActive = true;
      }
      final summary = await storage.getPendingSummary();
      _hasPendingOfflineData = summary.hasAnythingPending;
      return _shouldDeferUpdate;
    } catch (_) {
      return _shouldDeferUpdate;
    }
  }

  Future<void> checkVersion({
    OfflineRescueStorageService? rescueStorage,
    Future<Map<String, dynamic>?> Function()? configFetcher,
    Future<bool> Function()? connectivityChecker,
    String? currentVersionOverride,
  }) async {
    if (kIsWeb) {
      _isChecking = false;
      notifyListeners();
      return; // No OTA updates for web
    }

    try {
      // Detect any active offline shift or queued rescue items BEFORE deciding
      // whether to trigger ForceUpdateScreen on cold boot.
      await _detectLocalSessionOrPendingOffline(rescueStorage: rescueStorage);

      final isOnline = connectivityChecker != null
          ? await connectivityChecker()
          : await ConnectivityCheckService.hasInternetConnection();
      if (!isOnline) {
        return;
      }

      if (currentVersionOverride != null) {
        _currentVersion = currentVersionOverride;
      } else {
        final packageInfo = await PackageInfo.fromPlatform();
        _currentVersion = packageInfo.version;
      }

      final config = configFetcher != null
          ? await configFetcher()
          : await _fs.getAppConfig().timeout(
              const Duration(seconds: 5),
            );
      if (config != null) {
        // Piggyback SI item-line config caching on the existing startup read
        // (zero extra Firestore reads on mobile).
        try {
          await SiLineConfigService.saveCachedConfig(
            SiLineConfig.fromAppConfigMap(config),
          );
        } catch (_) {}

        final fetchedLatest = config['latest_version'] as String?;
        final url = config['download_url'] as String?;

        if (fetchedLatest != null &&
            _isVersionOutdated(_currentVersion!, fetchedLatest)) {
          if (_shouldDeferUpdate) {
            // An active call session or unsynced offline data exists — defer
            // the update so the salesman can finish their route & rescue data.
            _updateDeferred = true;
            _deferredDownloadUrl = url;
            _deferredLatestVersion = fetchedLatest;
            _isOutdated = false;
            debugPrint(
              '[VersionProvider] Update available ($fetchedLatest) but active/pending offline state detected. Deferring.',
            );
          } else {
            _isOutdated = true;
            _downloadUrl = url;
            _latestVersion = fetchedLatest;
            debugPrint('[VersionProvider] Update available. Showing ForceUpdateScreen.');
          }
        } else {
          _latestVersion = fetchedLatest;
        }
      }
    } catch (e) {
      debugPrint('Failed to check version: $e');
    } finally {
      _isChecking = false;
      notifyListeners();
    }
  }

  bool _isVersionOutdated(String current, String latest) {
    // Simple semantic versioning check (e.g. 1.0.0 vs 1.1.0)
    try {
      final currentClean = current.split('+')[0].trim();
      final latestClean = latest.split('+')[0].trim();
      final currentParts = currentClean.split('.').map(int.parse).toList();
      final latestParts = latestClean.split('.').map(int.parse).toList();

      for (var i = 0; i < 3; i++) {
        final c = i < currentParts.length ? currentParts[i] : 0;
        final l = i < latestParts.length ? latestParts[i] : 0;
        if (l > c) return true;
        if (l < c) return false;
      }
    } catch (e) {
      // If parsing fails, do a basic string compare
      return current.trim() != latest.trim();
    }
    return false;
  }
}
