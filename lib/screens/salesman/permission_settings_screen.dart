import 'package:flutter/material.dart';

import '../../services/device_permissions_service.dart';

class PermissionSettingsScreen extends StatefulWidget {
  const PermissionSettingsScreen({super.key});

  @override
  State<PermissionSettingsScreen> createState() =>
      _PermissionSettingsScreenState();
}

class _PermissionSettingsScreenState extends State<PermissionSettingsScreen>
    with WidgetsBindingObserver {
  DevicePermissionsSnapshot? _snapshot;
  bool _isLoading = true;
  bool _isRequestingBulk = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final snapshot = await DevicePermissionsService.fetchSnapshot();
    if (!mounted) return;
    setState(() {
      _snapshot = snapshot;
      _isLoading = false;
    });
  }

  Future<void> _handleItemAction(PermissionRequirementItem item) async {
    final sdk = _snapshot?.sdkInt ?? 33;
    if (item.isGranted) {
      switch (item.key) {
        case DevicePermissionKey.notification:
          await DevicePermissionsService.openNotificationSettings();
          break;
        case DevicePermissionKey.unusedAppDisabled:
          await DevicePermissionsService.openUnusedAppSettings();
          break;
        case DevicePermissionKey.batteryUnrestricted:
          await DevicePermissionsService.openBatterySettings(
            directDialog: false,
          );
          break;
        case DevicePermissionKey.installUnknownApps:
          await DevicePermissionsService.openInstallUnknownAppsSettings();
          break;
        case DevicePermissionKey.camera:
        case DevicePermissionKey.locationAlways:
        case DevicePermissionKey.phone:
        case DevicePermissionKey.photosAndVideos:
          await DevicePermissionsService.openAppSettingsPage();
          break;
      }
    } else {
      await DevicePermissionsService.requestOrFixPermission(
        item.key,
        sdkInt: sdk,
      );
    }
    await _refresh();
  }

  Future<void> _handleRequestMissing() async {
    final snap = _snapshot;
    if (snap == null || _isRequestingBulk) return;
    setState(() => _isRequestingBulk = true);
    try {
      final stillMissing =
          await DevicePermissionsService.requestRuntimeMissingPermissions(snap);
      await _refresh();
      if (!mounted) return;
      if (stillMissing) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Some settings require toggling in Android Settings. Tap any red/amber item below to jump straight to it.',
            ),
            duration: Duration(seconds: 4),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('All required permissions are now configured!'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isRequestingBulk = false);
      }
    }
  }

  IconData _iconForKey(DevicePermissionKey key) {
    switch (key) {
      case DevicePermissionKey.notification:
        return Icons.notifications_active_outlined;
      case DevicePermissionKey.camera:
        return Icons.camera_alt_outlined;
      case DevicePermissionKey.locationAlways:
        return Icons.location_on_outlined;
      case DevicePermissionKey.phone:
        return Icons.phone_android_outlined;
      case DevicePermissionKey.photosAndVideos:
        return Icons.photo_library_outlined;
      case DevicePermissionKey.unusedAppDisabled:
        return Icons.pause_circle_outline_rounded;
      case DevicePermissionKey.batteryUnrestricted:
        return Icons.battery_charging_full_rounded;
      case DevicePermissionKey.installUnknownApps:
        return Icons.system_update_alt_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Permission Settings'),
        actions: [
          IconButton(
            tooltip: 'Refresh status',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading || snap == null
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _refresh,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                      children: [
                        _buildSummaryHeader(snap),
                        const SizedBox(height: 16),
                        _buildNetworkAndGpsCard(snap.network),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Required App Permissions',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              '${snap.grantedCount}/${snap.totalCount} ready',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: snap.allGranted
                                    ? Colors.green.shade700
                                    : Colors.red.shade700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ...snap.items.map(_buildPermissionCard),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildSummaryHeader(DevicePermissionsSnapshot snap) {
    final allOk = snap.allGranted;
    final accent = allOk ? Colors.green.shade700 : Colors.red.shade700;
    final bg = allOk ? Colors.green.shade50 : Colors.red.shade50;
    final border = allOk ? Colors.green.shade200 : Colors.red.shade200;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                allOk ? Icons.verified_user_rounded : Icons.gpp_maybe_rounded,
                color: accent,
                size: 28,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      allOk
                          ? 'All ${snap.totalCount} Permissions Ready'
                          : '${snap.missingItems.length} of ${snap.totalCount} Permissions Need Action',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      allOk
                          ? 'Your device is properly configured for route tracking, camera calls, and updates.'
                          : 'Review any red or amber items below so GPS tracking, camera capture, and app updates work reliably.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!allOk)
                FilledButton.icon(
                  onPressed: _isRequestingBulk ? null : _handleRequestMissing,
                  icon: _isRequestingBulk
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.playlist_add_check_rounded, size: 18),
                  label: Text(
                    _isRequestingBulk
                        ? 'Requesting...'
                        : 'Request Missing Permissions',
                  ),
                ),
              OutlinedButton.icon(
                onPressed: () async {
                  await DevicePermissionsService.openAppSettingsPage();
                },
                icon: const Icon(Icons.settings_applications_outlined, size: 18),
                label: const Text('Open App Info'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNetworkAndGpsCard(DeviceNetworkStatus network) {
    final radioOk = network.hasAnyDataRadioOn;
    final gpsOk = network.isLocationServiceEnabled;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.signal_cellular_alt_rounded, size: 18),
                SizedBox(width: 8),
                Text(
                  'Data Radio & GPS Status',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _buildRadioStatusRow(
              icon: radioOk ? Icons.wifi_rounded : Icons.wifi_off_rounded,
              title: 'Mobile Data / Wi-Fi',
              subtitle: radioOk
                  ? '${network.summaryLabel} — assists fast, accurate GPS lock.'
                  : '${network.summaryLabel} — turn ON Mobile Data or Wi-Fi for accurate GPS positioning.',
              isOk: radioOk,
              buttonLabel: 'Data / Wi-Fi',
              onTap: DevicePermissionsService.openInternetSettings,
            ),
            const Divider(height: 18),
            _buildRadioStatusRow(
              icon: gpsOk ? Icons.gps_fixed_rounded : Icons.gps_off_rounded,
              title: 'Device Location (GPS)',
              subtitle: gpsOk
                  ? 'Location service is turned ON.'
                  : 'Device Location is turned OFF — GPS cannot lock coordinates.',
              isOk: gpsOk,
              buttonLabel: 'Location',
              onTap: DevicePermissionsService.openLocationSettings,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRadioStatusRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool isOk,
    required String buttonLabel,
    required Future<bool> Function() onTap,
  }) {
    final color = isOk ? Colors.green.shade700 : Colors.orange.shade800;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _statusChip(
                    label: isOk ? 'ON' : 'OFF',
                    color: color,
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        isOk
            ? TextButton(
                onPressed: onTap,
                child: Text(buttonLabel),
              )
            : FilledButton.tonal(
                onPressed: onTap,
                child: Text(buttonLabel),
              ),
      ],
    );
  }

  Widget _buildPermissionCard(PermissionRequirementItem item) {
    final Color statusColor;
    final String statusLabel;
    switch (item.status) {
      case PermissionCheckStatus.granted:
        statusColor = Colors.green.shade700;
        statusLabel = 'ALLOWED';
        break;
      case PermissionCheckStatus.limited:
        statusColor = Colors.orange.shade800;
        statusLabel = 'LIMITED';
        break;
      case PermissionCheckStatus.denied:
        statusColor = Colors.red.shade700;
        statusLabel = 'DENIED';
        break;
    }

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: item.isGranted
              ? Colors.grey.shade300
              : statusColor.withValues(alpha: 0.45),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(_iconForKey(item.key), color: statusColor, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            item.title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          _statusChip(label: statusLabel, color: statusColor),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.requiredSetting,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.currentDetail,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                item.isGranted
                    ? TextButton(
                        onPressed: () => _handleItemAction(item),
                        child: Text(item.actionLabel),
                      )
                    : FilledButton(
                        onPressed: () => _handleItemAction(item),
                        style: FilledButton.styleFrom(
                          backgroundColor: statusColor,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 36),
                        ),
                        child: Text(
                          item.actionLabel,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
              ],
            ),
            if (!item.isGranted && item.settingsGuide != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: Colors.grey.shade700,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        item.settingsGuide!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statusChip({required String label, required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }
}

