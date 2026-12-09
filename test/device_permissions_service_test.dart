import 'package:compact_sales_monitoring/services/device_permissions_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DevicePermissionsService.parseAndroidState', () {
    Map<String, dynamic> allGrantedMap() => <String, dynamic>{
          'sdkInt': 34,
          'isAirplaneModeOn': false,
          'hasCellularHardware': true,
          'isWifiEnabled': false,
          'isMobileDataEnabled': true,
          'isLocationServiceEnabled': true,
          'notificationGranted': true,
          'cameraGranted': true,
          'locationWhenInUseGranted': true,
          'locationFineGranted': true,
          'locationAlwaysGranted': true,
          'phoneGranted': true,
          'photosVideosStatus': 'granted',
          'unusedAppSupported': true,
          'unusedAppDisabled': true,
          'batteryUnrestricted': true,
          'installUnknownAppsAllowed': true,
        };

    test('reports all 8 required permissions granted when fully configured', () {
      final snap = DevicePermissionsService.parseAndroidState(allGrantedMap());

      expect(snap.totalCount, 8);
      expect(snap.grantedCount, 8);
      expect(snap.allGranted, isTrue);
      expect(snap.missingItems, isEmpty);
      expect(
        snap.items.map((e) => e.key).toList(),
        <DevicePermissionKey>[
          DevicePermissionKey.notification,
          DevicePermissionKey.camera,
          DevicePermissionKey.locationAlways,
          DevicePermissionKey.phone,
          DevicePermissionKey.photosAndVideos,
          DevicePermissionKey.unusedAppDisabled,
          DevicePermissionKey.batteryUnrestricted,
          DevicePermissionKey.installUnknownApps,
        ],
      );
      expect(snap.network.hasAnyDataRadioOn, isTrue);
      expect(snap.network.summaryLabel, 'Mobile Data ON');
    });

    test('flags limited Location (while-in-use) and limited Photos & Videos', () {
      final map = allGrantedMap()
        ..['locationAlwaysGranted'] = false
        ..['photosVideosStatus'] = 'limited';

      final snap = DevicePermissionsService.parseAndroidState(map);

      expect(snap.allGranted, isFalse);
      expect(snap.grantedCount, 6);
      expect(snap.missingItems.length, 2);

      final loc = snap.items.firstWhere(
        (i) => i.key == DevicePermissionKey.locationAlways,
      );
      expect(loc.status, PermissionCheckStatus.limited);
      expect(loc.actionLabel, 'Set All the Time');

      final photos = snap.items.firstWhere(
        (i) => i.key == DevicePermissionKey.photosAndVideos,
      );
      expect(photos.status, PermissionCheckStatus.limited);
      expect(photos.actionLabel, 'Allow All');
    });

    test('flags Manage App if Unused, Battery, and Install Unknown Apps when unset', () {
      final map = allGrantedMap()
        ..['unusedAppDisabled'] = false
        ..['batteryUnrestricted'] = false
        ..['installUnknownAppsAllowed'] = false;

      final snap = DevicePermissionsService.parseAndroidState(map);

      expect(snap.grantedCount, 5);
      expect(
        snap.missingItems.map((e) => e.key).toSet(),
        <DevicePermissionKey>{
          DevicePermissionKey.unusedAppDisabled,
          DevicePermissionKey.batteryUnrestricted,
          DevicePermissionKey.installUnknownApps,
        },
      );
    });

    test('detects when both Mobile Data and Wi-Fi radios are OFF or Airplane Mode is ON', () {
      final bothOff = allGrantedMap()
        ..['isWifiEnabled'] = false
        ..['isMobileDataEnabled'] = false;
      final snapOff = DevicePermissionsService.parseAndroidState(bothOff);
      expect(snapOff.network.hasAnyDataRadioOn, isFalse);
      expect(snapOff.network.summaryLabel, 'Mobile Data & Wi-Fi are OFF');

      final wifiOnlyTabletOff = Map<String, dynamic>.from(bothOff)
        ..['hasCellularHardware'] = false;
      final snapTablet =
          DevicePermissionsService.parseAndroidState(wifiOnlyTabletOff);
      expect(snapTablet.network.hasAnyDataRadioOn, isFalse);
      expect(snapTablet.network.summaryLabel, 'Wi-Fi is OFF');

      final airplane = allGrantedMap()
        ..['isAirplaneModeOn'] = true
        ..['isWifiEnabled'] = true;
      final snapAirplane = DevicePermissionsService.parseAndroidState(airplane);
      expect(snapAirplane.network.hasAnyDataRadioOn, isFalse);
      expect(snapAirplane.network.summaryLabel, 'Airplane Mode is ON');
    });
  });
}

