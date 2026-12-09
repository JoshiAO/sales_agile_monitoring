import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

enum DevicePermissionKey {
  notification,
  camera,
  locationAlways,
  phone,
  photosAndVideos,
  unusedAppDisabled,
  batteryUnrestricted,
  installUnknownApps,
}

enum PermissionCheckStatus {
  granted,
  limited,
  denied,
}

class PermissionRequirementItem {
  final DevicePermissionKey key;
  final String title;
  final String requiredSetting;
  final String currentDetail;
  final PermissionCheckStatus status;
  final String actionLabel;
  final String? settingsGuide;

  const PermissionRequirementItem({
    required this.key,
    required this.title,
    required this.requiredSetting,
    required this.currentDetail,
    required this.status,
    required this.actionLabel,
    this.settingsGuide,
  });

  bool get isGranted => status == PermissionCheckStatus.granted;
}

class DeviceNetworkStatus {
  final bool isWifiEnabled;
  final bool isMobileDataEnabled;
  final bool isAirplaneModeOn;
  final bool hasCellularHardware;
  final bool isLocationServiceEnabled;

  const DeviceNetworkStatus({
    required this.isWifiEnabled,
    required this.isMobileDataEnabled,
    required this.isAirplaneModeOn,
    required this.hasCellularHardware,
    required this.isLocationServiceEnabled,
  });

  /// True when Airplane Mode is OFF and at least Mobile Data or Wi-Fi radio is
  /// switched ON (even if the SIM has no load or Wi-Fi isn't connected to a
  /// router — keeping a radio ON allows A-GPS & Wi-Fi/cell positioning).
  bool get hasAnyDataRadioOn =>
      !isAirplaneModeOn && (isWifiEnabled || isMobileDataEnabled);

  String get summaryLabel {
    if (isAirplaneModeOn) return 'Airplane Mode is ON';
    if (isMobileDataEnabled && isWifiEnabled) return 'Mobile Data & Wi-Fi ON';
    if (isMobileDataEnabled) return 'Mobile Data ON';
    if (isWifiEnabled) return 'Wi-Fi ON';
    return hasCellularHardware
        ? 'Mobile Data & Wi-Fi are OFF'
        : 'Wi-Fi is OFF';
  }

  static const DeviceNetworkStatus fallbackOnline = DeviceNetworkStatus(
    isWifiEnabled: true,
    isMobileDataEnabled: true,
    isAirplaneModeOn: false,
    hasCellularHardware: true,
    isLocationServiceEnabled: true,
  );
}

class DevicePermissionsSnapshot {
  final int sdkInt;
  final DeviceNetworkStatus network;
  final List<PermissionRequirementItem> items;

  const DevicePermissionsSnapshot({
    required this.sdkInt,
    required this.network,
    required this.items,
  });

  int get totalCount => items.length;
  int get grantedCount => items.where((item) => item.isGranted).length;
  List<PermissionRequirementItem> get missingItems =>
      items.where((item) => !item.isGranted).toList();
  bool get allGranted => missingItems.isEmpty;
}

class DevicePermissionsService {
  DevicePermissionsService._();

  static const MethodChannel _channel = MethodChannel(
    'com.agile.app.jao/device_permissions',
  );

  /// Evaluates all 8 required permissions/settings plus Mobile Data / Wi-Fi /
  /// Location service toggles from Android native APIs.
  static Future<DevicePermissionsSnapshot> fetchSnapshot() async {
    if (kIsWeb || !Platform.isAndroid) {
      return _buildAllOkFallback();
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceState',
      );
      if (raw != null) {
        return parseAndroidState(raw);
      }
    } catch (e) {
      debugPrint('[DevicePermissionsService] Native getDeviceState failed: $e');
    }

    return _fetchFallbackViaPlugins();
  }

  /// Fast check of Mobile Data / Wi-Fi / Airplane Mode / Location toggles.
  static Future<DeviceNetworkStatus> checkNetworkStatus() async {
    final snapshot = await fetchSnapshot();
    return snapshot.network;
  }

  /// Parses the raw Android native state map into a typed snapshot.
  /// Exposed as `@visibleForTesting` so unit tests can verify every state
  /// combination (denied, limited, Samsung One UI, Android 11–15, etc.).
  @visibleForTesting
  static DevicePermissionsSnapshot parseAndroidState(
    Map<String, dynamic> raw,
  ) {
    final sdkInt = (raw['sdkInt'] as num?)?.toInt() ?? 33;
    final isAirplaneModeOn = raw['isAirplaneModeOn'] == true;
    final hasCellularHardware = raw['hasCellularHardware'] != false;
    final isWifiEnabled = raw['isWifiEnabled'] == true;
    final isMobileDataEnabled = raw['isMobileDataEnabled'] == true;
    final isLocationServiceEnabled = raw['isLocationServiceEnabled'] != false;

    final notificationGranted = raw['notificationGranted'] == true;
    final cameraGranted = raw['cameraGranted'] == true;
    final locationWhenInUseGranted = raw['locationWhenInUseGranted'] == true;
    final locationFineGranted = raw['locationFineGranted'] == true;
    final locationAlwaysGranted = raw['locationAlwaysGranted'] == true;
    final phoneGranted = raw['phoneGranted'] == true;
    final photosVideosStatusRaw =
        (raw['photosVideosStatus'] as String?) ?? 'denied';
    final unusedAppSupported = raw['unusedAppSupported'] != false;
    final unusedAppDisabled = raw['unusedAppDisabled'] == true;
    final batteryUnrestricted = raw['batteryUnrestricted'] == true;
    final installUnknownAppsAllowed = raw['installUnknownAppsAllowed'] == true;

    final PermissionCheckStatus locationStatus;
    final String locationDetail;
    final String locationAction;
    if (locationAlwaysGranted && locationFineGranted) {
      locationStatus = PermissionCheckStatus.granted;
      locationDetail = 'Allowed all the time (Precise)';
      locationAction = 'Verify';
    } else if (locationAlwaysGranted && !locationFineGranted) {
      locationStatus = PermissionCheckStatus.limited;
      locationDetail =
          'Allowed all the time, but Precise Location is OFF — enable Precise Location for accurate GPS.';
      locationAction = 'Enable Precise';
    } else if (locationWhenInUseGranted) {
      locationStatus = PermissionCheckStatus.limited;
      locationDetail =
          'Currently set to "While using the app" — change to "Allow all the time" for background route tracking.';
      locationAction = 'Set All the Time';
    } else {
      locationStatus = PermissionCheckStatus.denied;
      locationDetail = 'Denied — required for First/Last Call GPS and route tracking.';
      locationAction = 'Allow';
    }

    final PermissionCheckStatus photosStatus;
    final String photosDetail;
    final String photosAction;
    if (photosVideosStatusRaw == 'granted') {
      photosStatus = PermissionCheckStatus.granted;
      photosDetail = 'Always allow all photos and videos';
      photosAction = 'Verify';
    } else if (photosVideosStatusRaw == 'limited') {
      photosStatus = PermissionCheckStatus.limited;
      photosDetail =
          'Limited access selected — open Settings > Permissions > Photos and videos and choose "Always allow all".';
      photosAction = 'Allow All';
    } else {
      photosStatus = PermissionCheckStatus.denied;
      photosDetail =
          'Denied — required to save stamped call photos and read invoice files.';
      photosAction = 'Allow';
    }

    final items = <PermissionRequirementItem>[
      PermissionRequirementItem(
        key: DevicePermissionKey.notification,
        title: 'Notifications',
        requiredSetting: 'Required: Allowed',
        currentDetail: notificationGranted
            ? 'Allowed — tracking & sync notifications can be shown.'
            : 'Denied or turned off — required for background tracking status and alerts.',
        status: notificationGranted
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: notificationGranted ? 'Open' : 'Allow',
        settingsGuide: 'App info > Notifications > Allow notifications',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.camera,
        title: 'Camera',
        requiredSetting: 'Required: Allow only while using the app',
        currentDetail: cameraGranted
            ? 'Allowed while using the app.'
            : 'Denied — required to capture First Call and Last Call photos.',
        status: cameraGranted
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: cameraGranted ? 'Open' : 'Allow',
        settingsGuide:
            'App info > Permissions > Camera > Allow only while using the app',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.locationAlways,
        title: 'Location',
        requiredSetting: 'Required: Allow all the time (Precise)',
        currentDetail: locationDetail,
        status: locationStatus,
        actionLabel: locationAction,
        settingsGuide:
            'App info > Permissions > Location > Allow all the time (with Precise location ON)',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.phone,
        title: 'Phone',
        requiredSetting: 'Required: Allowed',
        currentDetail: phoneGranted
            ? 'Allowed — mobile network state and device telemetry accessible.'
            : 'Denied — required for mobile data status checks and device telemetry.',
        status: phoneGranted
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: phoneGranted ? 'Open' : 'Allow',
        settingsGuide: 'App info > Permissions > Phone > Allow',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.photosAndVideos,
        title: 'Photos and Videos',
        requiredSetting: 'Required: Always allow all',
        currentDetail: photosDetail,
        status: photosStatus,
        actionLabel: photosAction,
        settingsGuide:
            'App info > Permissions > Photos and videos > Always allow all',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.unusedAppDisabled,
        title: 'Manage App if Unused',
        requiredSetting: 'Required: Turned OFF',
        currentDetail: !unusedAppSupported
            ? 'Not applicable on this Android version.'
            : (unusedAppDisabled
                ? 'Turned OFF — Android will not revoke permissions or hibernate the app.'
                : 'Turned ON — tap Fix and toggle OFF "Remove permissions / Manage app if unused" so offline data and permissions are never auto-cleared.'),
        status: (!unusedAppSupported || unusedAppDisabled)
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: unusedAppDisabled ? 'Open' : 'Turn Off',
        settingsGuide:
            'App info > Permissions > Turn OFF "Pause app activity if unused" / "Manage app if unused"',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.batteryUnrestricted,
        title: 'Battery',
        requiredSetting: 'Required: Unrestricted',
        currentDetail: batteryUnrestricted
            ? 'Unrestricted — background route tracking is protected from battery sleep.'
            : 'Optimized / Restricted — set Battery to "Unrestricted" so background checkpoints keep recording.',
        status: batteryUnrestricted
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: batteryUnrestricted ? 'Open' : 'Set Unrestricted',
        settingsGuide: 'App info > Battery > Select "Unrestricted"',
      ),
      PermissionRequirementItem(
        key: DevicePermissionKey.installUnknownApps,
        title: 'Install Unknown Apps',
        requiredSetting: 'Required: Allowed',
        currentDetail: installUnknownAppsAllowed
            ? 'Allowed — in-app APK updates can install smoothly.'
            : 'Not allowed — enable "Allow from this source" so app updates can install automatically.',
        status: installUnknownAppsAllowed
            ? PermissionCheckStatus.granted
            : PermissionCheckStatus.denied,
        actionLabel: installUnknownAppsAllowed ? 'Open' : 'Allow',
        settingsGuide:
            'App info > Install unknown apps > Turn ON "Allow from this source"',
      ),
    ];

    return DevicePermissionsSnapshot(
      sdkInt: sdkInt,
      network: DeviceNetworkStatus(
        isWifiEnabled: isWifiEnabled,
        isMobileDataEnabled: isMobileDataEnabled,
        isAirplaneModeOn: isAirplaneModeOn,
        hasCellularHardware: hasCellularHardware,
        isLocationServiceEnabled: isLocationServiceEnabled,
      ),
      items: items,
    );
  }

  /// Attempts to grant or open the exact Android settings page for [key].
  static Future<void> requestOrFixPermission(
    DevicePermissionKey key, {
    int sdkInt = 33,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;

    switch (key) {
      case DevicePermissionKey.notification:
        final status = await Permission.notification.request();
        if (!status.isGranted) {
          await openNotificationSettings();
        }
        break;

      case DevicePermissionKey.camera:
        final status = await Permission.camera.request();
        if (!status.isGranted) {
          await openAppSettingsPage();
        }
        break;

      case DevicePermissionKey.locationAlways:
        var whenInUse = await Permission.locationWhenInUse.status;
        if (!whenInUse.isGranted) {
          whenInUse = await Permission.locationWhenInUse.request();
        }
        if (whenInUse.isGranted) {
          final always = await Permission.locationAlways.request();
          if (!always.isGranted) {
            await openAppSettingsPage();
          }
        } else {
          await openAppSettingsPage();
        }
        break;

      case DevicePermissionKey.phone:
        final status = await Permission.phone.request();
        if (!status.isGranted) {
          await openAppSettingsPage();
        }
        break;

      case DevicePermissionKey.photosAndVideos:
        if (sdkInt >= 33) {
          final photos = await Permission.photos.request();
          final videos = await Permission.videos.request();
          if (!photos.isGranted || !videos.isGranted) {
            await openAppSettingsPage();
          }
        } else {
          final storage = await Permission.storage.request();
          if (!storage.isGranted) {
            await openAppSettingsPage();
          }
        }
        break;

      case DevicePermissionKey.unusedAppDisabled:
        await openUnusedAppSettings();
        break;

      case DevicePermissionKey.batteryUnrestricted:
        final granted = await Permission.ignoreBatteryOptimizations.isGranted;
        if (granted) {
          await openAppSettingsPage();
        } else {
          final opened = await openBatterySettings(directDialog: true);
          if (!opened) {
            await Permission.ignoreBatteryOptimizations.request();
          }
        }
        break;

      case DevicePermissionKey.installUnknownApps:
        await openInstallUnknownAppsSettings();
        break;
    }
  }

  /// Requests all runtime-promptable missing permissions in sequence.
  /// Returns `true` if any special settings-only items still need user toggles.
  static Future<bool> requestRuntimeMissingPermissions(
    DevicePermissionsSnapshot snapshot,
  ) async {
    if (kIsWeb || !Platform.isAndroid) return false;

    for (final item in snapshot.missingItems) {
      switch (item.key) {
        case DevicePermissionKey.notification:
          await Permission.notification.request();
          break;
        case DevicePermissionKey.camera:
          await Permission.camera.request();
          break;
        case DevicePermissionKey.locationAlways:
          final whenInUse = await Permission.locationWhenInUse.request();
          if (whenInUse.isGranted) {
            await Permission.locationAlways.request();
          }
          break;
        case DevicePermissionKey.phone:
          await Permission.phone.request();
          break;
        case DevicePermissionKey.photosAndVideos:
          if (snapshot.sdkInt >= 33) {
            await Permission.photos.request();
            await Permission.videos.request();
          } else {
            await Permission.storage.request();
          }
          break;
        case DevicePermissionKey.batteryUnrestricted:
          await Permission.ignoreBatteryOptimizations.request();
          break;
        case DevicePermissionKey.unusedAppDisabled:
        case DevicePermissionKey.installUnknownApps:
          // Handled via dedicated Android settings intents so the user isn't
          // bounced across multiple settings screens at once.
          break;
      }
    }

    final refreshed = await fetchSnapshot();
    return !refreshed.allGranted;
  }

  static Future<bool> openInternetSettings() =>
      _invokeSettings('openInternetSettings');

  static Future<bool> openWifiSettings() =>
      _invokeSettings('openWifiSettings');

  static Future<bool> openMobileDataSettings() =>
      _invokeSettings('openMobileDataSettings');

  static Future<bool> openLocationSettings() =>
      _invokeSettings('openLocationSettings');

  static Future<bool> openNotificationSettings() =>
      _invokeSettings('openNotificationSettings');

  static Future<bool> openUnusedAppSettings() =>
      _invokeSettings('openUnusedAppSettings');

  static Future<bool> openBatterySettings({bool directDialog = true}) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'openBatterySettings',
        {'directDialog': directDialog},
      );
      return ok == true;
    } catch (e) {
      debugPrint('[DevicePermissionsService] openBatterySettings error: $e');
      return openAppSettings();
    }
  }

  static Future<bool> openInstallUnknownAppsSettings() =>
      _invokeSettings('openInstallUnknownAppsSettings');

  static Future<bool> openAppSettingsPage() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final opened = await _invokeSettings('openAppSettings');
    if (opened) return true;
    return openAppSettings();
  }

  static Future<bool> _invokeSettings(String method) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(method);
      return ok == true;
    } catch (e) {
      debugPrint('[DevicePermissionsService] $method failed: $e');
      return false;
    }
  }

  static Future<DevicePermissionsSnapshot> _fetchFallbackViaPlugins() async {
    var hasWifi = false;
    var hasMobile = false;
    try {
      final results = await Connectivity().checkConnectivity();
      hasWifi = results.contains(ConnectivityResult.wifi);
      hasMobile = results.contains(ConnectivityResult.mobile);
    } catch (_) {}

    Future<bool> safeGranted(Permission p) async {
      try {
        return await p.isGranted;
      } catch (_) {
        return false;
      }
    }

    final notif = await safeGranted(Permission.notification);
    final cam = await safeGranted(Permission.camera);
    final locWhenInUse = await safeGranted(Permission.locationWhenInUse);
    final locAlways = await safeGranted(Permission.locationAlways);
    final phone = await safeGranted(Permission.phone);
    final photos = await safeGranted(Permission.photos);
    final videos = await safeGranted(Permission.videos);
    final storage = await safeGranted(Permission.storage);
    final battery = await safeGranted(Permission.ignoreBatteryOptimizations);
    final install = await safeGranted(Permission.requestInstallPackages);

    final String photosStatus;
    if ((photos && videos) || storage) {
      photosStatus = 'granted';
    } else if (photos || videos) {
      photosStatus = 'limited';
    } else {
      photosStatus = 'denied';
    }

    return parseAndroidState({
      'sdkInt': 33,
      'isAirplaneModeOn': false,
      'hasCellularHardware': true,
      'isWifiEnabled': hasWifi,
      'isMobileDataEnabled': hasMobile,
      'isLocationServiceEnabled': true,
      'notificationGranted': notif,
      'cameraGranted': cam,
      'locationWhenInUseGranted': locWhenInUse,
      'locationFineGranted': locWhenInUse,
      'locationAlwaysGranted': locAlways,
      'phoneGranted': phone,
      'photosVideosStatus': photosStatus,
      'unusedAppSupported': true,
      'unusedAppDisabled': false,
      'batteryUnrestricted': battery,
      'installUnknownAppsAllowed': install,
    });
  }

  static DevicePermissionsSnapshot _buildAllOkFallback() {
    return parseAndroidState({
      'sdkInt': 33,
      'isAirplaneModeOn': false,
      'hasCellularHardware': true,
      'isWifiEnabled': true,
      'isMobileDataEnabled': true,
      'isLocationServiceEnabled': true,
      'notificationGranted': true,
      'cameraGranted': true,
      'locationWhenInUseGranted': true,
      'locationFineGranted': true,
      'locationAlwaysGranted': true,
      'phoneGranted': true,
      'photosVideosStatus': 'granted',
      'unusedAppSupported': false,
      'unusedAppDisabled': true,
      'batteryUnrestricted': true,
      'installUnknownAppsAllowed': true,
    });
  }
}

