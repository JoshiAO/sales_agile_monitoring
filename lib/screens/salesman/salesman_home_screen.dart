import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:uuid/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:geolocator/geolocator.dart' show Position;
import 'package:intl/intl.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:qr/qr.dart';
import 'package:saver_gallery/saver_gallery.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:compact_sales_monitoring/constants/app_constants.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/providers/version_provider.dart';
import 'package:compact_sales_monitoring/screens/salesman/permission_settings_screen.dart';
import 'package:compact_sales_monitoring/screens/salesman/salesman_booklet_settings_screen.dart';
import 'package:compact_sales_monitoring/screens/salesman/salesman_debug_screen.dart';
import 'package:compact_sales_monitoring/screens/salesman/camera_screen.dart';
import 'package:compact_sales_monitoring/services/checkpoint_queue_service.dart';
import 'package:compact_sales_monitoring/services/device_permissions_service.dart';
import 'package:compact_sales_monitoring/services/location_service.dart';
import 'package:compact_sales_monitoring/services/storage_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/si_booklet_storage_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/telemetry_service.dart';
import 'package:compact_sales_monitoring/services/background_location_service.dart';
import 'package:compact_sales_monitoring/services/connectivity_check_service.dart';
import 'package:compact_sales_monitoring/services/item_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_sync_service.dart';
import 'package:compact_sales_monitoring/services/transaction_storage_service.dart';
import 'package:compact_sales_monitoring/services/transaction_sync_service.dart';
import 'package:compact_sales_monitoring/screens/troubleshooting_screen.dart';
import 'package:compact_sales_monitoring/widgets/offline_rescue_sheet.dart';
import 'package:compact_sales_monitoring/widgets/salesman_call_booklet_card.dart';
import 'package:compact_sales_monitoring/widgets/salesman_daily_target_card.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';
import 'package:flutter_background_service/flutter_background_service.dart';

class SalesmanHomeScreen extends StatefulWidget {
  final Widget? logoutStatusPill;

  const SalesmanHomeScreen({super.key, this.logoutStatusPill});

  @override
  State<SalesmanHomeScreen> createState() => _SalesmanHomeScreenState();
}

class _SalesmanHomeScreenState extends State<SalesmanHomeScreen>
    with WidgetsBindingObserver {
  static const double _maxCheckpointAccuracyMeters = 80.0;
  static const int _maxUploadBytes = 300 * 1024;

  final LocationService _locationService = LocationService();
  final StorageService _storageService = StorageService();
  final FirestoreService _firestoreService = FirestoreService();
  final CheckpointQueueService _checkpointQueue = CheckpointQueueService();
  final OfflineRescueStorageService _rescueStorage =
      OfflineRescueStorageService();
  final OfflineRescueSyncService _rescueSync = OfflineRescueSyncService();

  RoutePoint? _firstPoint;
  RoutePoint? _lastPoint;
  String? _todayRouteId;
  bool _firstRetakeRequested = false;
  bool _firstRetakeApproved = false;
  bool _lastRetakeRequested = false;
  bool _lastRetakeApproved = false;
  String? _firstLocalImagePath;
  String? _lastLocalImagePath;
  bool _isUploading = false;
  bool _isConnectivityChecking = false;
  bool _isCapturingLocation = false;
  bool _isRescuing = false;
  OfflineRescueSummary _offlineSummary = const OfflineRescueSummary(days: []);
  DevicePermissionsSnapshot? _permissionsSnapshot;
  bool _hasPromptedDataRadioOff = false;
  bool _isShowingDataRadioDialog = false;
  String? _loadedForDate;
  AgileTarget? _todayTarget;
  bool _isLoadingTarget = true;
  int? _vanActualProductiveCalls;
  double? _vanActualStt;
  SalesmanSiBookletState? _siBookletState;
  DateTime? _siBookletLastSyncedAt;
  bool _isLoadingSiBooklets = true;
  bool _isSyncingSiBooklets = false;
  StreamSubscription<geo.Position>? _locationSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<OfflineRescueProgress>? _rescueProgressSubscription;
  Timer? _connectivityDebounceTimer;
  Timer? _midnightRolloverTimer;
  DateTime? _lastCheckpointTime;
  double? _lastCheckpointLat;
  double? _lastCheckpointLon;

  String get _todayDate => DateFormat('yyyy-MM-dd').format(DateTime.now());

  void _scheduleMidnightRollover() {
    _midnightRolloverTimer?.cancel();

    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    final delay = nextMidnight.difference(now);

    _midnightRolloverTimer = Timer(delay, () async {
      if (!mounted) return;

      // 1. Flush any pending offline call/checkpoints/transactions from the day that just
      //    ended to their own historical route document BEFORE stopping/cleaning.
      await BackgroundLocationService.flushPendingBatch().catchError((_) {});
      await _checkpointQueue
          .flush(_firestoreService.appendRouteCheckpoint)
          .catchError((_) {});
      await TransactionSyncService().flushPendingTransactions().catchError(
        (_) => <String>{},
      );
      // 2. Stop the background service for the previous day's session.
      await BackgroundLocationService.stopTracking().catchError((_) {});
      // 3. Clean up stale session state before loading the new day.
      await BackgroundLocationService.cleanupStaleSession(_todayDate).catchError((_) {});

      if (!mounted) return;
      _resetRouteState();
      _loadTodayRoute();
      _scheduleMidnightRollover();
    });
  }

  String _googleMapsLink(double lat, double lon) {
    return 'https://www.google.com/maps/search/?api=1&query=$lat,$lon';
  }

  Future<void> _handleLogoutTapped() async {
    final authProvider = context.read<AuthProvider>();
    final user = authProvider.currentUser;
    if (user == null) {
      return;
    }

    final latestUser = await _firestoreService.getUser(user.uid);
    if (!mounted) return;

    if (latestUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to validate logout access.')),
      );
      return;
    }

    if (latestUser.logoutRequestApproved) {
      await _firestoreService.clearLogoutApproval(uid: latestUser.uid);
      if (!mounted) return;
      await authProvider.logout();
      return;
    }

    if (latestUser.logoutRequestPending) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Logout Request Pending'),
          content: const Text(
            'Your logout request is still pending. Please wait for superuser approval.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Request Logout Approval'),
        content: const Text(
          'Do you want to send a logout request to superuser?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await _firestoreService.requestLogoutApproval(uid: user.uid);
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Logout request sent. Wait for superuser response.',
                    ),
                  ),
                );
              } catch (error) {
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Failed to send request: $error')),
                );
              }
            },
            child: const Text('Send Request'),
          ),
        ],
      ),
    );
  }

  void _showAlertsModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (modalContext) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        expand: false,
        builder: (_, scrollController) =>
            SalesmanAlertsModalContent(scrollController: scrollController),
      ),
    );
  }

  Future<_StampedImageResult> _createStampedCallImage({
    required File sourceFile,
    required String salesmanName,
    required Position position,
    required DateTime capturedAt,
    bool isOffline = false,
  }) async {
    final bytes = await sourceFile.readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return _StampedImageResult(localFile: sourceFile, uploadFile: sourceFile);
    }

    final baseImage = img.bakeOrientation(decoded);
    final output = img.Image.from(baseImage);

    // Place all details in a bottom-right rectangular panel.
    final panelPadding = max(12, (output.width * 0.015).toInt());
    final panelWidth = max(450, (output.width * 0.45).toInt());
    final panelHeight = 165;
    final panelX = output.width - panelWidth - panelPadding;
    final panelY = output.height - panelHeight - panelPadding;

    // Outer soft shadow block
    img.fillRect(
      output,
      x1: panelX - 2,
      y1: panelY - 2,
      x2: panelX + panelWidth + 2,
      y2: panelY + panelHeight + 2,
      color: img.ColorRgba8(0, 0, 0, 120),
    );

    img.fillRect(
      output,
      x1: panelX,
      y1: panelY,
      x2: panelX + panelWidth,
      y2: panelY + panelHeight,
      color: img.ColorRgba8(18, 20, 24, 205),
    );

    // White border for clearer legibility against any background.
    img.drawRect(
      output,
      x1: panelX,
      y1: panelY,
      x2: panelX + panelWidth,
      y2: panelY + panelHeight,
      color: img.ColorRgba8(255, 255, 255, 210),
    );

    final mapsUrl = _googleMapsLink(position.latitude, position.longitude);
    const innerPadding = 12;
    
    // Draw Title Centered
    final titleStr = 'CALL DETAILS';
    final titleX = panelX + (panelWidth ~/ 2) - 75; // Approx centering for arial24
    final titleY = panelY + innerPadding;
    img.drawString(
      output,
      titleStr,
      font: img.arial24,
      x: titleX,
      y: titleY,
      color: img.ColorRgb8(255, 255, 255),
    );

    final contentStartY = titleY + 32;

    // Build QR Code
    final qrSize = 100;
    final qrImage = img.Image(width: qrSize, height: qrSize);
    img.fill(qrImage, color: img.ColorRgb8(255, 255, 255));

    final qr = QrCode.fromData(
      data: mapsUrl,
      errorCorrectLevel: QrErrorCorrectLevel.M,
    );
    final qrImageData = QrImage(qr);
    final moduleCount = qrImageData.moduleCount;
    final block = qrSize / moduleCount;

    for (var y = 0; y < moduleCount; y++) {
      for (var x = 0; x < moduleCount; x++) {
        if (!qrImageData.isDark(y, x)) continue;
        final x1 = (x * block).floor();
        final y1 = (y * block).floor();
        final x2 = ((x + 1) * block).ceil() - 1;
        final y2 = ((y + 1) * block).ceil() - 1;
        img.fillRect(
          qrImage,
          x1: x1,
          y1: y1,
          x2: x2,
          y2: y2,
          color: img.ColorRgb8(0, 0, 0),
        );
      }
    }

    // Place QR Code on the Left
    final qrX = panelX + innerPadding + 4;
    final qrY = contentStartY;

    img.fillRect(
      output,
      x1: qrX - 4,
      y1: qrY - 4,
      x2: qrX + qrSize + 4,
      y2: qrY + qrSize + 4,
      color: img.ColorRgb8(255, 255, 255),
    );
    img.compositeImage(output, qrImage, dstX: qrX, dstY: qrY);

    // OFFLINE banner — horizontal red rectangle in the top-left corner.
    // Drawn after all other elements so it is always visible on any background.
    if (isOffline) {
      const offlineBannerPadH = 16;
      const offlineBannerPadV = 10;
      const offlineBannerW = 162;
      const offlineBannerH = 24 + (offlineBannerPadV * 2);
      const offlineBannerX = 12;
      const offlineBannerY = 12;

      // Semi-transparent red background.
      img.fillRect(
        output,
        x1: offlineBannerX,
        y1: offlineBannerY,
        x2: offlineBannerX + offlineBannerW,
        y2: offlineBannerY + offlineBannerH,
        color: img.ColorRgba8(220, 38, 38, 230),
      );
      // White border for contrast on any background.
      img.drawRect(
        output,
        x1: offlineBannerX,
        y1: offlineBannerY,
        x2: offlineBannerX + offlineBannerW,
        y2: offlineBannerY + offlineBannerH,
        color: img.ColorRgba8(255, 255, 255, 210),
      );
      // "OFFLINE" text in white.
      img.drawString(
        output,
        'OFFLINE',
        font: img.arial24,
        x: offlineBannerX + offlineBannerPadH,
        y: offlineBannerY + offlineBannerPadV,
        color: img.ColorRgb8(255, 255, 255),
      );
    }

    // Place Text Details on the Right
    final textX = qrX + qrSize + 16;
    var textY = contentStartY + 4;

    final lines = <String>[
      'Salesman: $salesmanName',
      'Long-Lat: ${position.longitude.toStringAsFixed(6)}, ${position.latitude.toStringAsFixed(6)}',
      'Date: ${DateFormat('yyyy-MM-dd').format(capturedAt)}',
      'Time: ${DateFormat('hh:mm a').format(capturedAt)}',
    ];

    for (final line in lines) {
      img.drawString(
        output,
        line,
        font: img.arial14,
        x: textX,
        y: textY,
        color: img.ColorRgb8(255, 255, 255),
      );
      textY += 24;
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localDir = Directory('${appDir.path}/call_images');
    if (!await localDir.exists()) {
      await localDir.create(recursive: true);
    }

    final fileBase = 'call_${capturedAt.millisecondsSinceEpoch}';
    final localPath = '${localDir.path}/$fileBase.jpg';
    final uploadPath = '${localDir.path}/${fileBase}_compressed.jpg';

    final localFile = File(localPath);
    await localFile.writeAsBytes(img.encodeJpg(output, quality: 88));

    var uploadImage = output;
    if (uploadImage.width >= uploadImage.height && uploadImage.width > 1080) {
      uploadImage = img.copyResize(uploadImage, width: 1080);
    } else if (uploadImage.height > 1080) {
      uploadImage = img.copyResize(uploadImage, height: 1080);
    }

    final uploadFile = File(uploadPath);
    await _writeCompressedUpload(
      uploadImage: uploadImage,
      outputFile: uploadFile,
      maxBytes: _maxUploadBytes,
    );

    return _StampedImageResult(localFile: localFile, uploadFile: uploadFile);
  }

  Future<void> _writeCompressedUpload({
    required img.Image uploadImage,
    required File outputFile,
    required int maxBytes,
  }) async {
    var workingImage = uploadImage;
    var quality = 78;
    List<int> encoded = img.encodeJpg(workingImage, quality: quality);

    while (encoded.length > maxBytes && quality > 40) {
      quality -= 8;
      encoded = img.encodeJpg(workingImage, quality: quality);
    }

    while (encoded.length > maxBytes && workingImage.width > 720) {
      final nextWidth = max(720, (workingImage.width * 0.85).round());
      workingImage = img.copyResize(workingImage, width: nextWidth);
      encoded = img.encodeJpg(workingImage, quality: quality);

      while (encoded.length > maxBytes && quality > 32) {
        quality -= 4;
        encoded = img.encodeJpg(workingImage, quality: quality);
      }
    }

    await outputFile.writeAsBytes(encoded, flush: true);
  }

  Future<String?> _saveStampedImageToGallery({
    required File stampedFile,
    required DateTime capturedAt,
    required bool isFirst,
  }) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isIOS) {
        final status = await Permission.photosAddOnly.request();
        if (!status.isGranted && !status.isLimited) {
          return 'Photo library permission was not granted.';
        }
      }

      final fileName =
          'call_${isFirst ? 'first' : 'last'}_${DateFormat('yyyyMMdd_HHmmss').format(capturedAt)}.jpg';

      final result = await SaverGallery.saveFile(
        filePath: stampedFile.path,
        fileName: fileName,
        androidRelativePath: 'Pictures/CompactSalesMonitoring/Calls',
        skipIfExists: false,
      );

      return result.isSuccess
          ? null
          : (result.errorMessage ?? 'Failed to save image to gallery.');
    } catch (e) {
      return 'Gallery save failed: $e';
    }
  }

  Future<String?> _resolveLocalImagePath(DateTime timestamp) async {
    if (kIsWeb) return null;
    final appDir = await getApplicationDocumentsDirectory();
    final localPath =
        '${appDir.path}/call_images/call_${timestamp.millisecondsSinceEpoch}.jpg';
    final file = File(localPath);
    return file.existsSync() ? localPath : null;
  }

  void _previewCallImage({required bool isFirst, required RoutePoint point}) {
    final localPath = isFirst ? _firstLocalImagePath : _lastLocalImagePath;
    final imageProvider = (!kIsWeb && localPath != null && File(localPath).existsSync())
        ? FileImage(File(localPath)) as ImageProvider
        : NetworkImage(point.imageUrl);

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          insetPadding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Text(
                      isFirst ? 'First Call Image' : 'Last Call Image',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: InteractiveViewer(
                  child: Image(image: imageProvider, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// Detects a stale/orphaned session left by a previous day where the
  /// salesman never completed Last Call. If the stored route_start_time
  /// is from a different date, we stop the background service and clean
  /// up before loading today's route — preventing app freeze.
  Future<void> _guardAgainstStaleSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();

      final activeRouteId = prefs.getString('active_route_id');
      final routeStartStr = prefs.getString('route_start_time');

      if (activeRouteId != null && routeStartStr != null) {
        final routeStartDate = DateTime.parse(routeStartStr);
        final startDateStr = DateFormat('yyyy-MM-dd').format(routeStartDate);
        if (startDateStr != _todayDate) {
          debugPrint(
            '[SalesmanHomeScreen] Stale session detected (started $startDateStr, today is $_todayDate). Flushing & cleaning up...',
          );
          await BackgroundLocationService.flushPendingBatch();
          await BackgroundLocationService.stopTracking();
          await BackgroundLocationService.cleanupStaleSession(_todayDate);
        }
      } else if (activeRouteId != null && routeStartStr == null) {
        // active_route_id exists but no start time — corrupted state.
        debugPrint('[SalesmanHomeScreen] Corrupted session state detected. Flushing & cleaning up...');
        await BackgroundLocationService.flushPendingBatch();
        await BackgroundLocationService.stopTracking();
        await BackgroundLocationService.cleanupStaleSession(_todayDate);
      }
    } catch (e) {
      debugPrint('[SalesmanHomeScreen] _guardAgainstStaleSession error (non-fatal): $e');
    }
  }

  Future<void> _refreshOfflineSummary() async {
    if (kIsWeb) return;
    try {
      final summary = await _rescueStorage.getPendingSummary();
      if (!mounted) return;
      setState(() => _offlineSummary = summary);
      context.read<VersionProvider>().setHasPendingOfflineData(
        summary.hasAnythingPending,
      );
    } catch (_) {}
  }

  void _openOfflineRescueSheet() {
    OfflineRescueSheet.show(
      context,
      onRescueCompleted: () {
        if (!mounted) return;
        _refreshOfflineSummary();
        _loadTodayRoute();
      },
    );
  }

  void _startAutoRescueListeners() {
    if (kIsWeb) return;

    _rescueProgressSubscription?.cancel();
    _rescueProgressSubscription = OfflineRescueSyncService.progressStream
        .listen((progress) {
      if (!mounted) return;
      final wasRunning = _isRescuing;
      setState(() => _isRescuing = progress.isRunning);
      if (wasRunning && !progress.isRunning) {
        _refreshOfflineSummary();
        if (progress.stage == RescueStage.completed) {
          _loadTodayRoute();
        }
      }
    });

    _connectivitySubscription?.cancel();
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      if (mounted) {
        _refreshDevicePermissions();
      }
      final hasRadio = results.any((r) => r != ConnectivityResult.none);
      if (!hasRadio) return;
      _connectivityDebounceTimer?.cancel();
      _connectivityDebounceTimer = Timer(const Duration(seconds: 3), () async {
        if (!mounted) return;
        final summary = await _rescueStorage.getPendingSummary();
        if (mounted) {
          setState(() => _offlineSummary = summary);
        }
        if (summary.hasAnythingPending) {
          await _rescueSync.runRescue();
          if (mounted) {
            await _refreshOfflineSummary();
            await _loadTodayRoute();
          }
        }
      });
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleMidnightRollover();
    _startAutoRescueListeners();
    _refreshDevicePermissions(promptIfRadioOff: true);
    // Guard first — detect and clean stale sessions before loading today's route.
    _guardAgainstStaleSession().then((_) async {
      await _rescueStorage.migrateLegacySharedPreferences().catchError((_) {});
      BackgroundLocationService.flushPendingBatchIfDue().catchError((_) {});
      _checkpointQueue
          .flush(_firestoreService.appendRouteCheckpoint)
          .catchError((_) {});
      TransactionSyncService().flushPendingTransactions().catchError(
        (_) => <String>{},
      );
      final currentUser = mounted
          ? context.read<AuthProvider>().currentUser
          : null;
      if (currentUser != null && currentUser.isVanExTruck) {
        ItemMasterdataService.saveCachedCompanyId(currentUser.companyId);
        SiLineConfigService.saveCachedBranchId(currentUser.branchId);
        SiLineConfigService()
            .syncIfNeeded(branchId: currentUser.branchId)
            .catchError((_) => null);
        ItemMasterdataService()
            .syncIfNeeded(companyId: currentUser.companyId)
            .catchError((_) => null);
        TransactionSyncService()
            .refreshBookletsFromFirestore(
              currentUser.uid,
              companyId: currentUser.companyId,
            )
            .catchError((_) => null);
      }
      if (mounted) {
        await _refreshOfflineSummary();
        _loadTodayRoute();
      }
    }).catchError((Object e) {
      debugPrint('[SalesmanHomeScreen] initState guard error: $e');
      BackgroundLocationService.flushPendingBatchIfDue().catchError((_) {});
      if (mounted) {
        _refreshOfflineSummary();
        _loadTodayRoute();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Throttled rescue on resume: only writes to Firestore if offline calls,
      // transactions, failed batches, prior-day points, or >=15m elapsed exist.
      BackgroundLocationService.flushPendingBatchIfDue().then((_) {
        if (mounted) _refreshOfflineSummary();
      }).catchError((_) {});
      _checkpointQueue
          .flush(_firestoreService.appendRouteCheckpoint)
          .catchError((_) {});
      TransactionSyncService().flushPendingTransactions().catchError(
        (_) => <String>{},
      );
      _refreshOfflineSummary();
      _refreshDevicePermissions();

      if (_loadedForDate != null && _loadedForDate != _todayDate) {
        _loadTodayRoute();
      }

      _checkAndRestartBackgroundService();
    }
  }

  Future<void> _checkAndRestartBackgroundService() async {
    if (kIsWeb) return;
    String? routeId = _todayRouteId;
    RoutePoint? firstPoint = _firstPoint;
    bool hasLast = _lastPoint != null;

    if (routeId == null || firstPoint == null) {
      final session = await _rescueStorage.getSessionForDate(_todayDate);
      if (session != null && session.isActiveCall) {
        routeId = session.routeId;
        firstPoint = session.toFirstRoutePoint();
        hasLast = false;
      }
    }

    if (routeId != null && firstPoint != null && !hasLast) {
      final service = FlutterBackgroundService();
      if (!(await service.isRunning())) {
        debugPrint('[SalesmanHomeScreen] Background service was killed. Restarting...');
        await BackgroundLocationService.startTracking(routeId, firstPoint);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightRolloverTimer?.cancel();
    _connectivityDebounceTimer?.cancel();
    _connectivitySubscription?.cancel();
    _rescueProgressSubscription?.cancel();
    _locationSubscription?.cancel();
    super.dispose();
  }

  Future<void> _syncLiveDashboardPrefs({
    List<RouteCheckpoint>? remoteCheckpoints,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_firstPoint != null) {
        final firstIso = _firstPoint!.timestamp.toIso8601String();
        await prefs.setString('first_point_time', firstIso);
        await prefs.setDouble('first_point_lat', _firstPoint!.lat);
        await prefs.setDouble('first_point_lon', _firstPoint!.lon);
        await prefs.setString('route_start_time', firstIso);
        if (prefs.getDouble('last_checkpoint_lat') == null) {
          await prefs.setDouble('last_checkpoint_lat', _firstPoint!.lat);
          await prefs.setDouble('last_checkpoint_lon', _firstPoint!.lon);
        }
      } else {
        await prefs.remove('first_point_time');
        await prefs.remove('first_point_lat');
        await prefs.remove('first_point_lon');
        await prefs.remove('route_start_time');
      }

      if (_lastPoint != null) {
        final lastIso = _lastPoint!.timestamp.toIso8601String();
        await prefs.setString('last_point_time', lastIso);
        await prefs.setDouble('last_point_lat', _lastPoint!.lat);
        await prefs.setDouble('last_point_lon', _lastPoint!.lon);
        await prefs.setString('route_end_time', lastIso);
      } else {
        await prefs.remove('last_point_time');
        await prefs.remove('last_point_lat');
        await prefs.remove('last_point_lon');
        if (_firstPoint != null) {
          await prefs.remove('route_end_time');
        }
      }

      if (remoteCheckpoints != null && remoteCheckpoints.isNotEmpty) {
        final existingRaw =
            prefs.getStringList('session_checkpoints_history') ?? [];
        final byTimestamp = <int, Map<String, dynamic>>{};

        for (final raw in existingRaw) {
          try {
            final map = jsonDecode(raw) as Map<String, dynamic>;
            final ts = map['timestamp'] as int?;
            if (ts != null) {
              byTimestamp[ts] = map;
            }
          } catch (_) {}
        }

        for (final cp in remoteCheckpoints) {
          final ts = cp.timestamp.millisecondsSinceEpoch;
          byTimestamp.putIfAbsent(ts, () => {
                'routeId': _todayRouteId ?? '',
                'lat': cp.lat,
                'lon': cp.lon,
                'timestamp': ts,
              });
        }

        final sortedEntries = byTimestamp.values.toList()
          ..sort(
            (a, b) => ((a['timestamp'] as int?) ?? 0)
                .compareTo((b['timestamp'] as int?) ?? 0),
          );
        await prefs.setStringList(
          'session_checkpoints_history',
          sortedEntries.map(jsonEncode).toList(),
        );
        await prefs.setInt('checkpoint_count', sortedEntries.length);
      }
    } catch (e) {
      debugPrint('[SalesmanHomeScreen] _syncLiveDashboardPrefs error: $e');
    }
  }

  Future<void> _syncCheckpointTracking({
    List<RouteCheckpoint>? remoteCheckpoints,
  }) async {
    await _syncLiveDashboardPrefs(remoteCheckpoints: remoteCheckpoints);

    final shouldTrack =
        _todayRouteId != null && _firstPoint != null && _lastPoint == null;

    if (!shouldTrack) {
      await BackgroundLocationService.stopTracking();
      if (_lastPoint != null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            'route_end_time',
            _lastPoint!.timestamp.toIso8601String(),
          );
        } catch (_) {}
      }
      _lastCheckpointTime = null;
      _lastCheckpointLat = null;
      _lastCheckpointLon = null;
      return;
    }

    // Start checkpoint timing/distance window from first call.
    if (_firstPoint != null && _lastCheckpointTime == null) {
      _lastCheckpointTime = _firstPoint!.timestamp;
      _lastCheckpointLat = _firstPoint!.lat;
      _lastCheckpointLon = _firstPoint!.lon;
    }

    if (!kIsWeb) {
      await Permission.locationAlways.request();
    }
    
    // Check battery optimization
    if (!kIsWeb && Platform.isAndroid) {
      final isExempt = await Permission.ignoreBatteryOptimizations.isGranted;
      if (!isExempt) {
        if (mounted) {
          final shouldRequest = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Background Tracking'),
              content: const Text(
                'To accurately track your route between calls, this app needs to run in the background. '
                'Please allow "Unrestricted" battery usage for this app when prompted.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Skip'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Continue'),
                ),
              ],
            ),
          );
          if (shouldRequest == true) {
            await Permission.ignoreBatteryOptimizations.request();
          }
        }
      }
    }

    // Start tracking in background service
    await BackgroundLocationService.startTracking(_todayRouteId!, _firstPoint!);
  }



  static const String _activeFirstCallCacheKey = 'active_first_call_cache_v1';

  Future<void> _saveActiveFirstCallCache({
    required String routeId,
    required RoutePoint firstPoint,
    String? localImagePath,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _activeFirstCallCacheKey,
        jsonEncode({
          'routeId': routeId,
          'date': _todayDate,
          'firstPoint': {
            'lat': firstPoint.lat,
            'lon': firstPoint.lon,
            'imageUrl': firstPoint.imageUrl,
            'timestampMs': firstPoint.timestamp.millisecondsSinceEpoch,
          },
          'localImagePath': localImagePath,
        }),
      );
    } catch (e) {
      debugPrint('[SalesmanHomeScreen] Failed to save active first call cache: $e');
    }
  }

  Future<void> _clearActiveFirstCallCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_activeFirstCallCacheKey);
    } catch (_) {}
  }

  Future<void> _loadTodayTarget() async {
    if (!mounted) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) {
      setState(() => _isLoadingTarget = false);
      return;
    }

    AgileTarget? fetchedTarget = _todayTarget;
    try {
      fetchedTarget = await _firestoreService
          .getAgileTargetForSalesmanByDate(
            salesmanId: user.uid,
            date: _todayDate,
          )
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('[SalesmanHomeScreen] Unable to load daily target (offline): $e');
    }

    int? actualProductive;
    double? actualStt;
    if (user.isVanExTruck && !kIsWeb) {
      try {
        final txs = await TransactionStorageService().getTransactionsForDate(
          _todayDate,
        );
        final uniqueCustomers = <String>{};
        var sttSum = 0.0;
        for (final tx in txs) {
          sttSum += tx.totalAmount;
          final code = tx.customerCode.trim().toUpperCase();
          final name = tx.customerName
              .trim()
              .replaceAll(RegExp(r'\s+'), ' ')
              .toUpperCase();
          final key = code.isNotEmpty ? code : name;
          if (key.isNotEmpty) {
            uniqueCustomers.add(key);
          }
        }
        actualProductive = uniqueCustomers.length;
        actualStt = sttSum;
      } catch (e) {
        debugPrint('[SalesmanHomeScreen] Local transaction actuals error: $e');
      }
    }

    if (!mounted) return;
    setState(() {
      _todayTarget = fetchedTarget;
      _vanActualProductiveCalls = actualProductive;
      _vanActualStt = actualStt;
      _isLoadingTarget = false;
    });
  }

  Future<void> _loadSiBookletCardState() async {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null || user.isBooking || !AppConstants.enableTransactionsFeature) {
      if (mounted) setState(() => _isLoadingSiBooklets = false);
      return;
    }
    try {
      final bookletStorage = SiBookletStorageService();
      final localState = await bookletStorage.getBookletState(user.uid);
      final lastSynced = await bookletStorage.getLastSyncedAt(user.uid);
      if (!mounted) return;
      setState(() {
        _siBookletState = localState;
        _siBookletLastSyncedAt = lastSynced;
        _isLoadingSiBooklets = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingSiBooklets = false);
    }
  }

  Future<void> _handleSyncSiBookletsFromCallPage() async {
    if (_isSyncingSiBooklets) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    setState(() => _isSyncingSiBooklets = true);
    try {
      final res = await TransactionSyncService().syncBookletsBidirectional(
        user.uid,
        companyId: user.companyId,
      );
      if (!mounted) return;
      setState(() {
        _siBookletState = res.state;
        _siBookletLastSyncedAt = res.lastSyncedAt;
        _isSyncingSiBooklets = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.online
                ? 'SI booklets synced (${res.state.booklets.length} booklet${res.state.booklets.length == 1 ? '' : 's'}, ${res.state.totalRemainingPages} page${res.state.totalRemainingPages == 1 ? '' : 's'} left).'
                : 'Offline — showing locally cached SI booklets.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSyncingSiBooklets = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Booklet sync failed: $e')),
      );
    }
  }

  Future<void> _openSiBookletSettingsFromCallPage() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SalesmanBookletSettingsScreen(
          initialBookletState: _siBookletState,
          initialLastSyncedAt: _siBookletLastSyncedAt,
        ),
      ),
    );
    if (mounted) {
      await _loadSiBookletCardState();
    }
  }

  Future<void> _loadTodayRoute() async {
    if (!mounted) return;
    unawaited(_loadTodayTarget());
    unawaited(_loadSiBookletCardState());
    final authProvider = context.read<AuthProvider>();
    final user = authProvider.currentUser;

    if (!kIsWeb) {
      await _rescueStorage.migrateLegacySharedPreferences().catchError((_) {});
      unawaited(_refreshOfflineSummary());
    }

    if (user != null) {
      final localSession = kIsWeb
          ? null
          : await _rescueStorage.getSessionForDate(_todayDate);
      final pendingFirst = kIsWeb
          ? null
          : await _rescueStorage.getPendingCall(_todayDate, isFirst: true);
      final pendingLast = kIsWeb
          ? null
          : await _rescueStorage.getPendingCall(_todayDate, isFirst: false);

      // Stale-while-revalidate: hydrate UI immediately from durable local
      // session/pending calls BEFORE waiting on connectivity probes or server
      // queries so offline / weak-signal launch renders in < 100ms.
      final immediateFirst =
          pendingFirst?.toRoutePoint() ?? localSession?.toFirstRoutePoint();
      final immediateLast =
          pendingLast?.toRoutePoint() ?? localSession?.toLastRoutePoint();
      final immediateRouteId =
          pendingFirst?.routeId ?? pendingLast?.routeId ?? localSession?.routeId;
      if (immediateFirst != null &&
          immediateRouteId != null &&
          immediateRouteId.isNotEmpty &&
          mounted &&
          (_firstPoint == null || _loadedForDate != _todayDate)) {
        final immediateFirstPath = pendingFirst?.stampedLocalImagePath ??
            pendingFirst?.localImagePath ??
            localSession?.firstLocalImagePath;
        final immediateLastPath = pendingLast?.stampedLocalImagePath ??
            pendingLast?.localImagePath ??
            localSession?.lastLocalImagePath;
        setState(() {
          _todayRouteId = immediateRouteId;
          _firstPoint = immediateFirst;
          _lastPoint = immediateLast;
          _firstLocalImagePath = immediateFirstPath;
          _lastLocalImagePath = immediateLastPath;
        });
        context.read<VersionProvider>().setSessionActive(immediateLast == null);
      }

      List<SalesRoute> routes = [];
      bool onlineQuerySucceeded = false;

      // Only query Firestore server when real internet is available (using
      // Source.server) so an empty Firestore offline cache NEVER masquerades as
      // "no route today" and wipes an active offline/online session.
      final hasInternet = kIsWeb
          ? true
          : await ConnectivityCheckService.hasInternetConnection();
      if (hasInternet) {
        try {
          routes = await _firestoreService
              .getRoutesBySalesman(
                user.uid,
                _todayDate,
                serverOnly: !kIsWeb,
              )
              .timeout(const Duration(seconds: 12));
          onlineQuerySucceeded = true;
        } catch (e) {
          debugPrint('[SalesmanHomeScreen] Unable to load server route (offline): $e');
        }
      }

      if (routes.isNotEmpty) {
        final route = routes[0];
        final firstLocalPath = route.hasFirstCall
            ? (await _resolveLocalImagePath(route.first.timestamp) ??
                localSession?.firstLocalImagePath)
            : null;

        // If Last Call was captured offline and is still waiting to sync, keep
        // showing it locally instead of reverting to "incomplete".
        final effectiveLastPoint = route.hasLastCall
            ? route.last
            : (pendingLast?.toRoutePoint() ??
                (localSession?.hasLastCall == true
                    ? localSession!.toLastRoutePoint()
                    : null));
        final lastLocalPath = route.hasLastCall
            ? (await _resolveLocalImagePath(route.last.timestamp) ??
                localSession?.lastLocalImagePath)
            : (pendingLast?.stampedLocalImagePath ??
                pendingLast?.localImagePath ??
                localSession?.lastLocalImagePath);

        if (route.hasFirstCall) {
          await _rescueStorage.recordSessionFirstCall(
            date: _todayDate,
            routeId: route.routeId,
            salesmanId: user.uid,
            firstPoint: route.first,
            localImagePath: firstLocalPath,
            synced: true,
          );
        }
        if (route.hasLastCall) {
          await _rescueStorage.recordSessionLastCall(
            date: _todayDate,
            routeId: route.routeId,
            salesmanId: user.uid,
            lastPoint: route.last,
            fallbackFirstPoint: route.hasFirstCall ? route.first : null,
            localImagePath: lastLocalPath,
            synced: true,
          );
          await _clearActiveFirstCallCache();
        } else if (route.hasFirstCall && effectiveLastPoint == null) {
          await _saveActiveFirstCallCache(
            routeId: route.routeId,
            firstPoint: route.first,
            localImagePath: firstLocalPath,
          );
        }

        if (!mounted) return;
        setState(() {
          _todayRouteId = route.routeId;
          _firstPoint = route.hasFirstCall ? route.first : null;
          _lastPoint = effectiveLastPoint;
          _firstLocalImagePath = firstLocalPath;
          _lastLocalImagePath = lastLocalPath;
          _firstRetakeRequested = route.firstRetakeRequested;
          _firstRetakeApproved = route.firstRetakeApproved;
          _lastRetakeRequested = route.lastRetakeRequested;
          _lastRetakeApproved = route.lastRetakeApproved;
        });
        _syncCheckpointTracking(remoteCheckpoints: route.checkpoints);
        if (mounted) {
          context.read<VersionProvider>().setSessionActive(
            route.hasFirstCall && effectiveLastPoint == null,
          );
        }
      } else {
        // Restore from durable offline session or pending calls whenever present
        // (whether offline or awaiting initial server upload).
        final restoredFirst =
            pendingFirst?.toRoutePoint() ?? localSession?.toFirstRoutePoint();
        final restoredLast =
            pendingLast?.toRoutePoint() ?? localSession?.toLastRoutePoint();
        final restoredRouteId =
            pendingFirst?.routeId ?? pendingLast?.routeId ?? localSession?.routeId;

        final hasLocalTodayRoute = restoredFirst != null &&
            restoredRouteId != null &&
            restoredRouteId.isNotEmpty;

        // If server definitively returned empty AND there is no pending offline
        // First/Last Call, respect the server (e.g. route deleted by admin).
        // If offline OR any call is pending upload, preserve local state!
        final shouldPreserveLocal = hasLocalTodayRoute &&
            (!onlineQuerySucceeded ||
                pendingFirst != null ||
                pendingLast != null);

        if (shouldPreserveLocal) {
          final firstLocalPath = pendingFirst?.stampedLocalImagePath ??
              pendingFirst?.localImagePath ??
              localSession?.firstLocalImagePath ??
              await _resolveLocalImagePath(restoredFirst.timestamp);
          final lastLocalPath = pendingLast?.stampedLocalImagePath ??
              pendingLast?.localImagePath ??
              localSession?.lastLocalImagePath ??
              (restoredLast != null
                  ? await _resolveLocalImagePath(restoredLast.timestamp)
                  : null);

          if (!mounted) return;
          setState(() {
            _todayRouteId = restoredRouteId;
            _firstPoint = restoredFirst;
            _lastPoint = restoredLast;
            _firstLocalImagePath = firstLocalPath;
            _lastLocalImagePath = lastLocalPath;
            _firstRetakeRequested = false;
            _firstRetakeApproved = false;
            _lastRetakeRequested = false;
            _lastRetakeApproved = false;
            _lastCheckpointTime = restoredLast == null
                ? restoredFirst.timestamp
                : null;
            _lastCheckpointLat = restoredLast == null ? restoredFirst.lat : null;
            _lastCheckpointLon = restoredLast == null ? restoredFirst.lon : null;
          });
          _syncCheckpointTracking();
          if (mounted) {
            context.read<VersionProvider>().setSessionActive(
              restoredLast == null,
            );
          }
          _loadedForDate = _todayDate;
          return;
        }

        // Offline mid-day fallback: preserve in-memory session if already loaded.
        if (!onlineQuerySucceeded &&
            _todayRouteId != null &&
            _loadedForDate == _todayDate &&
            _firstPoint != null) {
          debugPrint(
            '[SalesmanHomeScreen] _loadTodayRoute: offline; preserving in-memory session $_todayRouteId.',
          );
          _syncCheckpointTracking();
          return;
        }

        // Only reset if server confirmed no route today and no offline call exists.
        if (onlineQuerySucceeded) {
          final prefs = await SharedPreferences.getInstance();
          await BackgroundLocationService.purgeStaleLocalCheckpoints(
            prefs,
            _todayDate,
          );
          await _clearActiveFirstCallCache();
          await BackgroundLocationService.stopTracking();
          if (!mounted) return;
          _resetRouteState();
          context.read<VersionProvider>().setSessionActive(false);
        }
      }
    }
    _loadedForDate = _todayDate;
  }

  void _resetRouteState() {
    if (!mounted) return;
    setState(() {
      _todayRouteId = null;
      _firstPoint = null;
      _lastPoint = null;
      _firstRetakeRequested = false;
      _firstRetakeApproved = false;
      _lastRetakeRequested = false;
      _lastRetakeApproved = false;
      _firstLocalImagePath = null;
      _lastLocalImagePath = null;
    });
    _syncCheckpointTracking();
  }

  Future<void> _requestRetake(bool isFirst) async {
    final authProvider = context.read<AuthProvider>();
    final user = authProvider.currentUser;
    if (user == null) return;

    if (_todayRouteId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Retake can only be requested after calls are submitted.',
          ),
        ),
      );
      return;
    }

    if (isFirst && _lastPoint != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'First call retake is not allowed once last call is taken.',
          ),
        ),
      );
      return;
    }

    if (isFirst && _firstRetakeRequested || !isFirst && _lastRetakeRequested) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${isFirst ? 'First' : 'Last'} call retake request is already pending.',
          ),
        ),
      );
      return;
    }

    if (isFirst && _firstRetakeApproved || !isFirst && _lastRetakeApproved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${isFirst ? 'First' : 'Last'} call retake already approved. You can retake now.',
          ),
        ),
      );
      return;
    }

    await _firestoreService.requestCallRetake(
      routeId: _todayRouteId!,
      isFirst: isFirst,
      requestedBy: user.uid,
    );

    setState(() {
      if (isFirst) {
        _firstRetakeRequested = true;
        _firstRetakeApproved = false;
      } else {
        _lastRetakeRequested = true;
        _lastRetakeApproved = false;
      }
    });

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${isFirst ? 'First' : 'Last'} call retake request submitted.',
        ),
      ),
    );
  }

  Future<void> _refreshDevicePermissions({bool promptIfRadioOff = false}) async {
    if (kIsWeb || !Platform.isAndroid) return;
    final snapshot = await DevicePermissionsService.fetchSnapshot();
    if (!mounted) return;
    setState(() => _permissionsSnapshot = snapshot);

    if (promptIfRadioOff &&
        !_hasPromptedDataRadioOff &&
        !snapshot.network.hasAnyDataRadioOn) {
      _hasPromptedDataRadioOff = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showEnableDataRadioDialog(
          blocking: false,
          initialStatus: snapshot.network,
        );
      });
    }
  }

  Future<void> _openPermissionSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => const PermissionSettingsScreen(),
      ),
    );
    if (mounted) {
      await _refreshDevicePermissions();
    }
  }

  /// Ensures Mobile Data or Wi-Fi radio is switched ON before taking a call so
  /// A-GPS / Wi-Fi-assisted positioning can accurately lock the GPS location.
  /// Returns `true` when at least one radio is ON, or `false` if cancelled.
  Future<bool> _ensureDataRadioEnabledForCall() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    final status = await DevicePermissionsService.checkNetworkStatus();
    if (!mounted) return false;
    if (status.hasAnyDataRadioOn) return true;

    return _showEnableDataRadioDialog(
      blocking: true,
      initialStatus: status,
    );
  }

  Future<bool> _showEnableDataRadioDialog({
    required bool blocking,
    DeviceNetworkStatus? initialStatus,
  }) async {
    if (_isShowingDataRadioDialog || !mounted) return !blocking;
    _isShowingDataRadioDialog = true;

    var currentStatus =
        initialStatus ?? await DevicePermissionsService.checkNetworkStatus();
    if (!mounted) {
      _isShowingDataRadioDialog = false;
      return false;
    }
    if (currentStatus.hasAnyDataRadioOn) {
      _isShowingDataRadioDialog = false;
      return true;
    }

    bool isChecking = false;
    String? recheckError;

    try {
      final result = await showDialog<bool>(
        context: context,
        barrierDismissible: !blocking,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (sbContext, setDialogState) {
              final airplane = currentStatus.isAirplaneModeOn;
              final hasCellular = currentStatus.hasCellularHardware;
              final targetRadios =
                  hasCellular ? 'Mobile Data or Wi-Fi' : 'Wi-Fi';

              return AlertDialog(
                icon: Icon(
                  airplane
                      ? Icons.airplanemode_active_rounded
                      : Icons.signal_cellular_off_rounded,
                  color: Colors.orange.shade800,
                  size: 40,
                ),
                title: Text(
                  airplane
                      ? 'Turn Off Airplane Mode'
                      : 'Turn On $targetRadios',
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      airplane
                          ? 'Airplane Mode is currently ON. Please turn OFF Airplane Mode and enable $targetRadios so the app can accurately lock your GPS location.'
                          : '$targetRadios is currently turned OFF. Please keep $targetRadios turned ON (even if you have no load or weak signal) so your device can lock an accurate GPS location.',
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.gps_fixed_rounded,
                            size: 18,
                            color: Colors.orange.shade800,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Current status: ${currentStatus.summaryLabel}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.orange.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (recheckError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        recheckError!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.red.shade700,
                        ),
                      ),
                    ],
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: isChecking
                        ? null
                        : () => Navigator.pop(dialogContext, false),
                    child: Text(blocking ? 'Cancel' : 'Later'),
                  ),
                  OutlinedButton.icon(
                    onPressed: isChecking
                        ? null
                        : () async {
                            await DevicePermissionsService
                                .openInternetSettings();
                          },
                    icon: const Icon(Icons.settings_rounded, size: 18),
                    label: const Text('Open Data / Wi-Fi'),
                  ),
                  FilledButton.icon(
                    onPressed: isChecking
                        ? null
                        : () async {
                            setDialogState(() {
                              isChecking = true;
                              recheckError = null;
                            });
                            final next = await DevicePermissionsService
                                .checkNetworkStatus();
                            if (!dialogContext.mounted) return;
                            if (next.hasAnyDataRadioOn) {
                              Navigator.pop(dialogContext, true);
                              return;
                            }
                            setDialogState(() {
                              currentStatus = next;
                              isChecking = false;
                              recheckError =
                                  'Still OFF (${next.summaryLabel}). Turn on $targetRadios first, then tap Re-check.';
                            });
                          },
                    icon: isChecking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline, size: 18),
                    label: Text(isChecking ? 'Checking...' : 'Re-check'),
                  ),
                ],
              );
            },
          );
        },
      );

      await _refreshDevicePermissions();
      return result == true;
    } finally {
      _isShowingDataRadioDialog = false;
    }
  }

  /// Performs a single real internet connectivity check before proceeding with
  /// camera capture, showing a retry dialog if offline.
  /// Returns `(allowed: true, isOffline: false)` when online,
  /// `(allowed: true, isOffline: true)` when user chooses "Continue Offline"
  /// (supported for both First Call and Last Call non-retake captures),
  /// or `(allowed: false, isOffline: false)` when cancelled.
  Future<({bool allowed, bool isOffline})> _showConnectivityCheckDialog({
    required bool isFirst,
    bool allowOffline = true,
  }) async {
    int retryCount = 0;
    const maxRetries = 3;

    // Perform the single initial check before showing any dialog.
    if (mounted) setState(() => _isConnectivityChecking = true);
    final connected = await ConnectivityCheckService.hasInternetConnection();
    if (mounted) setState(() => _isConnectivityChecking = false);

    if (connected) {
      return (allowed: true, isOffline: false);
    }
    if (!mounted) {
      return (allowed: false, isOffline: false);
    }

    bool isRetryingInDialog = false;

    // Not connected — show dialog.
    final bool? result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (sbContext, setDialogState) {
            final exhausted = retryCount >= maxRetries;

            return AlertDialog(
              icon: const Icon(Icons.wifi_off, color: Colors.red, size: 40),
              title: const Text('No Internet Connection'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    allowOffline
                        ? (isFirst
                            ? 'No working internet connection was detected. You can retry, or continue offline to save your First Call locally and auto-upload once signal returns.'
                            : 'No working internet connection was detected. You can retry, or continue offline to save your Last Call locally and rescue-upload all offline data once signal returns.')
                        : 'An active internet connection is required to submit an approved call retake. Please check your signal and try again.',
                  ),
                  const SizedBox(height: 12),
                  Text(
                    retryCount == 0
                        ? 'Initial connection test failed.'
                        : (exhausted
                            ? 'All $maxRetries retry attempts failed.'
                            : 'Retry $retryCount of $maxRetries failed.'),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade600,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isRetryingInDialog
                      ? null
                      : () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                if (!kIsWeb && Platform.isAndroid)
                  TextButton.icon(
                    onPressed: isRetryingInDialog
                        ? null
                        : () => DevicePermissionsService.openInternetSettings(),
                    icon: const Icon(Icons.network_cell_rounded, size: 16),
                    label: const Text('Data / Wi-Fi'),
                  ),
                // "Continue Offline" — available for both First Call and Last Call
                // (non-retake) after exhausting retries.
                if (allowOffline && exhausted)
                  TextButton(
                    onPressed: isRetryingInDialog
                        ? null
                        : () => Navigator.pop(dialogContext, null), // null = offline
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.orange.shade700,
                    ),
                    child: const Text('Continue Offline'),
                  ),
                FilledButton.icon(
                  icon: isRetryingInDialog
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  label: Text(isRetryingInDialog ? 'Checking...' : 'Try Again'),
                  onPressed: isRetryingInDialog
                      ? null
                      : () async {
                          setDialogState(() {
                            isRetryingInDialog = true;
                          });
                          final ok = await ConnectivityCheckService
                              .hasInternetConnection(forceRefresh: true);
                          if (ok) {
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext, true);
                            }
                            return;
                          }
                          if (dialogContext.mounted) {
                            setDialogState(() {
                              retryCount++;
                              isRetryingInDialog = false;
                            });
                          }
                        },
                ),
              ],
            );
          },
        );
      },
    );

    // result == true  → connected after retry
    // result == null  → continue offline
    // result == false → user cancelled
    if (result == true) {
      return (allowed: true, isOffline: false);
    }
    if (result == null && allowOffline) {
      return (allowed: true, isOffline: true);
    }
    return (allowed: false, isOffline: false);
  }

  /// Shows a modal dialog when uploading a Last Call (or First Call Retake) fails,
  /// returning `'retry'`, `'offline'`, or `'cancel'`.
  Future<String> _promptUploadRetryDialog({
    required String title,
    required String message,
    bool allowSaveOffline = false,
  }) async {
    if (!mounted) return 'cancel';
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          icon: const Icon(Icons.cloud_off, color: Colors.orange, size: 40),
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'cancel'),
              child: const Text('Cancel'),
            ),
            if (allowSaveOffline)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.orange.shade800,
                ),
                onPressed: () => Navigator.pop(dialogContext, 'offline'),
                child: const Text('Save Offline'),
              ),
            FilledButton.icon(
              icon: const Icon(Icons.cloud_upload, size: 18),
              label: const Text('Retry Upload'),
              onPressed: () => Navigator.pop(dialogContext, 'retry'),
            ),
          ],
        );
      },
    );
    return choice ?? 'cancel';
  }

  Future<void> _takePhoto(bool isFirst) async {
    try {
      if (isFirst && _firstPoint != null && !_firstRetakeApproved) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('First call is already uploaded for today.'),
          ),
        );
        return;
      }

      if (!isFirst && _lastPoint != null && !_lastRetakeApproved) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Last call is already uploaded for today.'),
          ),
        );
        return;
      }

      if (!isFirst && _firstPoint == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please take the first call first.')),
        );
        return;
      }

      // ── Stale session guard, Data/Wi-Fi radio gate & connectivity check ───
      if (isFirst && _firstPoint == null) {
        // Ensure any prior-day orphaned session is flushed and cleaned up first.
        await _guardAgainstStaleSession();
      }

      // Require Mobile Data or Wi-Fi radio ON so A-GPS / assisted positioning
      // can lock accurately even when signal/load is unavailable.
      final dataRadioReady = await _ensureDataRadioEnabledForCall();
      if (!dataRadioReady) return;

      final isRetakeCapture = (isFirst && _firstRetakeApproved && _todayRouteId != null) ||
          (!isFirst && _lastRetakeApproved && _todayRouteId != null);
      final connectivity = await _showConnectivityCheckDialog(
        isFirst: isFirst,
        allowOffline: !isRetakeCapture,
      );
      if (!connectivity.allowed) return;
      final bool isOfflineCapture = connectivity.isOffline;
      // ─────────────────────────────────────────────────────────────────────

      if (!mounted) return;

      final capturedImagePath = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => CameraScreen(isFirstCall: isFirst)),
      );

      if (capturedImagePath == null || capturedImagePath.isEmpty) return;

      Position? position;
      while (true) {
        if (mounted) setState(() => _isCapturingLocation = true);
        position = await _locationService.getCurrentLocation(
          allowStaleFallback: isOfflineCapture,
        );
        if (mounted) setState(() => _isCapturingLocation = false);

        if (position != null) break;

        if (isOfflineCapture) {
          // Offline indoor fallback: check cached coordinates in SharedPreferences
          // before asking the user whether to retry GPS or save without coordinates.
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.reload();
            final fallbackLat = prefs.getDouble('last_checkpoint_lat') ??
                prefs.getDouble('first_point_lat');
            final fallbackLon = prefs.getDouble('last_checkpoint_lon') ??
                prefs.getDouble('first_point_lon');
            if (fallbackLat != null && fallbackLon != null) {
              position = Position(
                latitude: fallbackLat,
                longitude: fallbackLon,
                timestamp: DateTime.now(),
                accuracy: 150.0,
                altitude: 0.0,
                altitudeAccuracy: 0.0,
                heading: 0.0,
                headingAccuracy: 0.0,
                speed: 0.0,
                speedAccuracy: 0.0,
              );
              break;
            }
          } catch (_) {}

          if (!mounted) return;
          final gpsChoice = await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (dialogCtx) => AlertDialog(
              icon: const Icon(Icons.location_off, color: Colors.orange, size: 38),
              title: const Text('GPS Signal Unavailable Offline'),
              content: const Text(
                'Could not lock onto a GPS fix indoors while offline. You can retry GPS, or save your call offline now so tracking and transactions can start immediately.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx, 'cancel'),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx, 'save_anyway'),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.orange.shade800,
                  ),
                  child: const Text('Save Offline Now'),
                ),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(dialogCtx, 'retry'),
                  icon: const Icon(Icons.my_location, size: 18),
                  label: const Text('Retry GPS'),
                ),
              ],
            ),
          );

          if (gpsChoice == 'retry') {
            continue;
          }
          if (gpsChoice == 'save_anyway') {
            position = Position(
              latitude: 0.0,
              longitude: 0.0,
              timestamp: DateTime.now(),
              accuracy: 999.0,
              altitude: 0.0,
              altitudeAccuracy: 0.0,
              heading: 0.0,
              headingAccuracy: 0.0,
              speed: 0.0,
              speedAccuracy: 0.0,
            );
            break;
          }
          return;
        }

        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Failed to get location')));
        return;
      }

      // Enforce strict 80m accuracy when online; when offline indoors, accept
      // the best available fix so offline calls are never silently discarded.
      if (!isOfflineCapture && position.accuracy > _maxCheckpointAccuracyMeters) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Location accuracy is low (${position.accuracy.toStringAsFixed(0)}m). Move to an open area and try again.',
            ),
          ),
        );
        return;
      }

      if (!mounted) return;
      await _uploadImage(
        File(capturedImagePath),
        position,
        isFirst,
        isOfflineCapture: isOfflineCapture,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  Future<void> _uploadImage(
    File imageFile,
    Position position,
    bool isFirst, {
    bool isOfflineCapture = false,
  }) async {
    setState(() => _isUploading = true);

    try {
      final authProvider = context.read<AuthProvider>();
      final user = authProvider.currentUser;

      if (user == null) return;

      // Use capturedAt consistently across the stamped image overlay, gallery
      // filename, and Firestore RoutePoint.timestamp so _resolveLocalImagePath
      // always matches the saved gallery image.
      final capturedAt = DateTime.now();
      final timestamp = capturedAt.toIso8601String();
      final salesmanName = user.email.split('@').first;

      var stampedResult = await _createStampedCallImage(
        sourceFile: imageFile,
        salesmanName: salesmanName,
        position: position,
        capturedAt: capturedAt,
        isOffline: isOfflineCapture,
      );

      final gallerySaveError = await _saveStampedImageToGallery(
        stampedFile: stampedResult.localFile,
        capturedAt: capturedAt,
        isFirst: isFirst,
      );

      // Fetch Device Telemetry and Data Usage once per capture (bounded so
      // slow Android UsageStats queries can never stall offline call saving).
      final telemetry = await TelemetryService.getDeviceTelemetry()
          .timeout(const Duration(seconds: 4), onTimeout: () => <String, dynamic>{})
          .catchError((_) => <String, dynamic>{});
      final dataUsage = await TelemetryService.getDataUsage()
          .timeout(
            const Duration(seconds: 4),
            onTimeout: () => {'mobile': <Map<String, dynamic>>[], 'wifi': <Map<String, dynamic>>[]},
          )
          .catchError(
            (_) => {'mobile': <Map<String, dynamic>>[], 'wifi': <Map<String, dynamic>>[]},
          );

      final mobileDataEntries = (dataUsage['mobile'] as List<dynamic>?)
          ?.map((e) => DataUsageEntry.fromMap(e as Map<String, dynamic>))
          .toList();
      final wifiDataEntries = (dataUsage['wifi'] as List<dynamic>?)
          ?.map((e) => DataUsageEntry.fromMap(e as Map<String, dynamic>))
          .toList();

      RoutePoint buildRoutePoint(String uploadedUrl) {
        return RoutePoint(
          lat: position.latitude,
          lon: position.longitude,
          imageUrl: uploadedUrl,
          timestamp: capturedAt,
          productName: telemetry['productName'] as String?,
          modelName: telemetry['modelName'] as String?,
          serialNumber: telemetry['serialNumber'] as String?,
          uuid: telemetry['uuid'] as String?,
          batteryLevel: telemetry['batteryLevel'] as int?,
          appVersion: telemetry['appVersion'] as String?,
          mobileDataUsage: mobileDataEntries,
          wifiDataUsage: wifiDataEntries,
        );
      }

      PendingOfflineCall buildPendingOfflineCall({
        required String routeId,
        required bool isFirstCall,
        required _StampedImageResult stamped,
        String? uploadedImageUrl,
      }) {
        return PendingOfflineCall(
          routeId: routeId,
          salesmanId: user.uid,
          supervisorId: user.supervisorId ?? '',
          companyId: user.companyId,
          date: _todayDate,
          isFirst: isFirstCall,
          localImagePath: stamped.uploadFile.path,
          stampedLocalImagePath: stamped.localFile.path,
          uploadedImageUrl:
              (uploadedImageUrl != null && uploadedImageUrl.isNotEmpty)
                  ? uploadedImageUrl
                  : null,
          timestamp: timestamp,
          locationTimeMs: capturedAt.millisecondsSinceEpoch,
          lat: position.latitude,
          lon: position.longitude,
          productName: telemetry['productName'] as String?,
          modelName: telemetry['modelName'] as String?,
          serialNumber: telemetry['serialNumber'] as String?,
          uuid: telemetry['uuid'] as String?,
          batteryLevel: telemetry['batteryLevel'] as int?,
          appVersion: telemetry['appVersion'] as String?,
          mobileDataUsage: mobileDataEntries?.map((e) => e.toMap()).toList(),
          wifiDataUsage: wifiDataEntries?.map((e) => e.toMap()).toList(),
        );
      }

      Future<void> saveOfflineFirstCallAndActivate({
        required String generatedRouteId,
        required _StampedImageResult stamped,
        required String existingImageUrl,
        required String snackbarMessage,
      }) async {
        final pendingCall = buildPendingOfflineCall(
          routeId: generatedRouteId,
          isFirstCall: true,
          stamped: stamped,
          uploadedImageUrl: existingImageUrl,
        );
        await _rescueStorage.savePendingCall(pendingCall);
        final routePoint = buildRoutePoint(existingImageUrl);
        // Atomically persist durable cross-isolate active call BEFORE any
        // permission dialogs so Transactions & PDF Overlay recognize it instantly.
        await _rescueStorage.recordSessionFirstCall(
          date: _todayDate,
          routeId: generatedRouteId,
          salesmanId: user.uid,
          firstPoint: routePoint,
          localImagePath: stamped.localFile.path,
          synced: false,
        );
        await _saveActiveFirstCallCache(
          routeId: generatedRouteId,
          firstPoint: routePoint,
          localImagePath: stamped.localFile.path,
        );

        if (!mounted) return;
        setState(() {
          _todayRouteId = generatedRouteId;
          _firstPoint = routePoint;
          _lastPoint = null;
          _firstLocalImagePath = stamped.localFile.path;
          _firstRetakeRequested = false;
          _firstRetakeApproved = false;
          _lastRetakeRequested = false;
          _lastRetakeApproved = false;
          _lastCheckpointTime = routePoint.timestamp;
          _lastCheckpointLat = routePoint.lat;
          _lastCheckpointLon = routePoint.lon;
        });
        _syncCheckpointTracking();
        unawaited(_refreshOfflineSummary());

        context.read<VersionProvider>().setSessionActive(true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(snackbarMessage)),
        );
      }

      Future<void> saveOfflineLastCallAndComplete({
        required String routeId,
        required _StampedImageResult stamped,
        required String existingImageUrl,
        required String snackbarMessage,
      }) async {
        final pendingCall = buildPendingOfflineCall(
          routeId: routeId,
          isFirstCall: false,
          stamped: stamped,
          uploadedImageUrl: existingImageUrl,
        );
        await _rescueStorage.savePendingCall(pendingCall);
        final routePoint = buildRoutePoint(existingImageUrl);
        // Immediately end the active-call window across all isolates and stop
        // background GPS tracking; Offline Rescue will upload in strict order
        // (First Call -> Checkpoints -> Transactions -> Last Call) once online.
        await _rescueStorage.recordSessionLastCall(
          date: _todayDate,
          routeId: routeId,
          salesmanId: user.uid,
          lastPoint: routePoint,
          fallbackFirstPoint: _firstPoint,
          localImagePath: stamped.localFile.path,
          synced: false,
        );
        await _clearActiveFirstCallCache();

        if (!mounted) return;
        setState(() {
          _todayRouteId = routeId;
          _lastPoint = routePoint;
          _lastLocalImagePath = stamped.localFile.path;
          _lastRetakeRequested = false;
          _lastRetakeApproved = false;
          _lastCheckpointTime = null;
          _lastCheckpointLat = null;
          _lastCheckpointLon = null;
        });
        _syncCheckpointTracking();
        unawaited(_refreshOfflineSummary());

        if (mounted) {
          context.read<VersionProvider>().setSessionActive(false);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(snackbarMessage),
            duration: const Duration(seconds: 5),
          ),
        );
      }

      String imageUrl = '';

      if (isFirst) {
        final bool isRetakeAttempt = _firstRetakeApproved && _todayRouteId != null;

        if (isOfflineCapture && !isRetakeAttempt) {
          final generatedRouteId = const Uuid().v4();
          await saveOfflineFirstCallAndActivate(
            generatedRouteId: generatedRouteId,
            stamped: stampedResult,
            existingImageUrl: '',
            snackbarMessage:
                'First call saved offline. Live tracking & transactions active.',
          );
          return;
        }

        // Online First Call (or First Call Retake)
        while (true) {
          try {
            if (imageUrl.isEmpty) {
              // StorageService.uploadImage handles a 25s timeout with 2 attempts.
              imageUrl = await _storageService.uploadRouteImage(
                stampedResult.uploadFile,
                user.uid,
                timestamp,
              );
            }

            final routePoint = buildRoutePoint(imageUrl);
            final existingRoutes = await _firestoreService
                .getRoutesBySalesman(user.uid, _todayDate, serverOnly: !kIsWeb)
                .timeout(const Duration(seconds: 12));

            String committedRouteId;
            if (existingRoutes.isEmpty) {
              committedRouteId = const Uuid().v4();
              await _firestoreService
                  .createRoute(
                    salesmanId: user.uid,
                    supervisorId: user.supervisorId ?? '',
                    date: _todayDate,
                    first: routePoint,
                    last: routePoint,
                    hasFirstCall: true,
                    hasLastCall: false,
                    companyId: user.companyId,
                    customRouteId: committedRouteId,
                  )
                  .timeout(const Duration(seconds: 12));
            } else {
              committedRouteId = existingRoutes.first.routeId;
              await _firestoreService
                  .updateRoute(committedRouteId, {
                    'first': routePoint.toMap(),
                    'hasFirstCall': true,
                    'firstRetakeRequested': false,
                    'firstRetakeApproved': false,
                  })
                  .timeout(const Duration(seconds: 12));
            }

            await _rescueStorage.recordSessionFirstCall(
              date: _todayDate,
              routeId: committedRouteId,
              salesmanId: user.uid,
              firstPoint: routePoint,
              localImagePath: stampedResult.localFile.path,
              synced: true,
            );
            await _rescueStorage.removePendingCall(_todayDate, isFirst: true);
            await _saveActiveFirstCallCache(
              routeId: committedRouteId,
              firstPoint: routePoint,
              localImagePath: stampedResult.localFile.path,
            );

            if (!mounted) return;
            setState(() {
              _todayRouteId = committedRouteId;
              _firstPoint = routePoint;
              if (existingRoutes.isEmpty) _lastPoint = null;
              _firstLocalImagePath = stampedResult.localFile.path;
              _firstRetakeRequested = false;
              _firstRetakeApproved = false;
              if (existingRoutes.isEmpty) {
                _lastRetakeRequested = false;
                _lastRetakeApproved = false;
              }
              _lastCheckpointTime = routePoint.timestamp;
              _lastCheckpointLat = routePoint.lat;
              _lastCheckpointLon = routePoint.lon;
            });
            _syncCheckpointTracking();
            unawaited(_refreshOfflineSummary());
            unawaited(
              TransactionSyncService()
                  .flushPendingTransactions(
                    knownRouteId: committedRouteId,
                    knownRouteDate: _todayDate,
                  )
                  .catchError((_) => <String>{}),
            );

            final versionProvider = context.read<VersionProvider>();
            versionProvider.setSessionActive(true);
            if (versionProvider.updateDeferred && existingRoutes.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'App update available — will apply after your session ends.',
                  ),
                  duration: Duration(seconds: 4),
                ),
              );
            }

            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  existingRoutes.isEmpty
                      ? (gallerySaveError == null
                          ? 'First call saved and copied to gallery. Now take the last call.'
                          : 'First call saved. Gallery copy failed.')
                      : (gallerySaveError == null
                          ? 'First call updated and copied to gallery.'
                          : 'First call updated. Gallery copy failed.'),
                ),
              ),
            );
            return;
          } catch (e) {
            debugPrint('[SalesmanHomeScreen] Online First Call upload failed: $e');
            if (isRetakeAttempt) {
              final choice = await _promptUploadRetryDialog(
                title: 'First Call Retake Upload Failed',
                message:
                    'Your photo is saved to your gallery, but updating the First Call on the server failed.\n\nPlease check your internet connection and tap "Retry Upload".',
              );
              if (choice == 'retry') continue;
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'First Call retake was not uploaded yet. Please retry when your signal stabilizes.',
                  ),
                ),
              );
              return;
            }

            // New First Call failed mid-upload — fall back to offline First Call
            // queue so the salesman can start their route immediately.
            if (!isOfflineCapture) {
              try {
                stampedResult = await _createStampedCallImage(
                  sourceFile: imageFile,
                  salesmanName: salesmanName,
                  position: position,
                  capturedAt: capturedAt,
                  isOffline: true,
                );
              } catch (_) {}
            }
            final generatedRouteId = const Uuid().v4();
            await saveOfflineFirstCallAndActivate(
              generatedRouteId: generatedRouteId,
              stamped: stampedResult,
              existingImageUrl: imageUrl,
              snackbarMessage:
                  'Connection slow — First Call saved offline & will auto-sync. Live tracking & transactions active.',
            );
            return;
          }
        }
      } else {
        // ── LAST CALL (or Last Call Retake) ──────────────────────────────────
        if (_firstPoint == null) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Please take the first call first')),
          );
          return;
        }

        final bool isLastRetakeAttempt =
            _lastRetakeApproved && _todayRouteId != null;
        final String fallbackRouteId = _todayRouteId ?? const Uuid().v4();

        if (isOfflineCapture && !isLastRetakeAttempt) {
          await saveOfflineLastCallAndComplete(
            routeId: fallbackRouteId,
            stamped: stampedResult,
            existingImageUrl: '',
            snackbarMessage:
                'Last call saved offline. Connect to internet or tap Rescue to upload all offline data safely.',
          );
          return;
        }

        while (true) {
          try {
            // 1. Rescue any pending offline First Call / checkpoints / transactions
            //    for today first (force-releasing any stale cross-isolate lock).
            await _rescueSync.runRescue(
              forceReleaseLock: true,
              onlyDate: _todayDate,
            );
            final stillPendingFirst = await _rescueStorage.getPendingCall(
              _todayDate,
              isFirst: true,
            );
            if (stillPendingFirst != null) {
              throw Exception(
                'Pending First Call has not finished uploading yet.',
              );
            }

            // 2. Upload Last Call stamped image to Firebase Storage (25s timeout, 2 attempts).
            if (imageUrl.isEmpty) {
              imageUrl = await _storageService.uploadRouteImage(
                stampedResult.uploadFile,
                user.uid,
                timestamp,
              );
            }

            final routePoint = buildRoutePoint(imageUrl);

            // 3. Query today's route from Firestore server and commit Last Call.
            final existingRoutes = await _firestoreService
                .getRoutesBySalesman(user.uid, _todayDate, serverOnly: !kIsWeb)
                .timeout(const Duration(seconds: 12));

            String committedRouteId;
            final bool isRetakeUpdate =
                existingRoutes.isNotEmpty && existingRoutes.first.hasLastCall;

            if (existingRoutes.isNotEmpty) {
              committedRouteId = existingRoutes.first.routeId;
              await _firestoreService
                  .updateRoute(committedRouteId, {
                    'last': routePoint.toMap(),
                    'hasLastCall': true,
                    'lastRetakeRequested': false,
                    'lastRetakeApproved': false,
                  })
                  .timeout(const Duration(seconds: 12));
            } else {
              committedRouteId = fallbackRouteId;
              await _firestoreService
                  .createRoute(
                    salesmanId: user.uid,
                    supervisorId: user.supervisorId ?? '',
                    date: _todayDate,
                    first: _firstPoint!,
                    last: routePoint,
                    hasFirstCall: true,
                    hasLastCall: true,
                    companyId: user.companyId,
                    customRouteId: committedRouteId,
                  )
                  .timeout(const Duration(seconds: 12));
            }

            // 4. Verified Firestore write succeeded! Record durable completed
            //    session and flush any final checkpoints/transactions.
            await _rescueStorage.recordSessionLastCall(
              date: _todayDate,
              routeId: committedRouteId,
              salesmanId: user.uid,
              lastPoint: routePoint,
              fallbackFirstPoint: _firstPoint,
              localImagePath: stampedResult.localFile.path,
              synced: true,
            );
            await _rescueStorage.removePendingCall(_todayDate, isFirst: false);
            await _clearActiveFirstCallCache();

            if (!mounted) return;
            setState(() {
              _todayRouteId = committedRouteId;
              _lastPoint = routePoint;
              _lastLocalImagePath = stampedResult.localFile.path;
              _lastRetakeRequested = false;
              _lastRetakeApproved = false;
              _lastCheckpointTime = null;
              _lastCheckpointLat = null;
              _lastCheckpointLon = null;
            });

            _syncCheckpointTracking();
            unawaited(
              _rescueSync
                  .runRescue(onlyDate: _todayDate)
                  .then((_) {
                    if (mounted) _refreshOfflineSummary();
                  })
                  .catchError((_) {}),
            );
            _checkpointQueue
                .flush(_firestoreService.appendRouteCheckpoint)
                .catchError((_) {});

            if (mounted) {
              context.read<VersionProvider>().setSessionActive(false);
            }

            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  isRetakeUpdate
                      ? (gallerySaveError == null
                          ? 'Last call updated and copied to gallery.'
                          : 'Last call updated. Gallery copy failed.')
                      : (gallerySaveError == null
                          ? 'Route saved successfully and copied to gallery.'
                          : 'Route saved successfully. Gallery copy failed.'),
                ),
              ),
            );
            return;
          } catch (e) {
            debugPrint('[SalesmanHomeScreen] Last call upload/commit failed: $e');
            final choice = await _promptUploadRetryDialog(
              title: 'Last Call Upload Failed',
              message: isLastRetakeAttempt
                  ? 'Your Last Call photo is saved to your gallery, but uploading failed.\n\nCheck your connection and tap "Retry Upload".'
                  : 'Your Last Call photo is saved to your gallery, but uploading failed.\n\nTap "Retry Upload" to try again, or "Save Offline" to finish your route now and upload safely via Offline Rescue once signal returns.',
              allowSaveOffline: !isLastRetakeAttempt,
            );
            if (choice == 'retry') {
              continue;
            }
            if (choice == 'offline' && !isLastRetakeAttempt) {
              if (!isOfflineCapture) {
                try {
                  stampedResult = await _createStampedCallImage(
                    sourceFile: imageFile,
                    salesmanName: salesmanName,
                    position: position,
                    capturedAt: capturedAt,
                    isOffline: true,
                  );
                } catch (_) {}
              }
              await saveOfflineLastCallAndComplete(
                routeId: fallbackRouteId,
                stamped: stampedResult,
                existingImageUrl: imageUrl,
                snackbarMessage:
                    'Last call saved offline. Offline Rescue will upload everything in order once online.',
              );
              return;
            }
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Last Call is NOT uploaded yet. You can retry or save offline when ready.',
                ),
                duration: Duration(seconds: 5),
              ),
            );
            return;
          }
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Upload error: $e')));
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final firstCallTaken = _firstPoint != null;
    final lastCallTaken = _lastPoint != null;
    final canTakeFirstCall =
        !_isUploading &&
        !_isConnectivityChecking &&
        !_isCapturingLocation &&
        !lastCallTaken &&
        (!firstCallTaken || _firstRetakeApproved);
    final canTakeLastCall =
        !_isUploading &&
        !_isConnectivityChecking &&
        !_isCapturingLocation &&
        firstCallTaken &&
        (!lastCallTaken || _lastRetakeApproved);
    final currentUser = context.watch<AuthProvider>().currentUser;
    final displayName = (currentUser?.name?.trim().isNotEmpty ?? false)
        ? currentUser!.name!.trim()
        : currentUser?.email ?? 'Salesman';
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final formattedDate = DateFormat('EEEE, MMM d, yyyy').format(DateTime.now());
    final completedSteps = (firstCallTaken ? 1 : 0) + (lastCallTaken ? 1 : 0);

    return Scaffold(
      backgroundColor: colorScheme.surfaceContainerLowest,
      appBar: AppBar(
        title: GestureDetector(
          onTap: (_firstRetakeRequested || _lastRetakeRequested)
              ? () async {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Synchronizing account status...'),
                    ),
                  );
                  await context.read<AuthProvider>().checkCurrentUser();
                  await _loadTodayRoute();
                }
              : null,
          child: const Text(
            'Sales Route',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        elevation: 0,
        scrolledUnderElevation: 1,
        actions: [
          if (kIsWeb)
            IconButton(
              icon: const Icon(Icons.help_outline),
              tooltip: 'Troubleshooting Guide',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const TroubleshootingScreen(),
                  ),
                );
              },
            ),
          if (!kIsWeb) ...[
            StreamBuilder<int>(
              stream: currentUser == null
                  ? const Stream<int>.empty()
                  : _firestoreService.watchUnreadSalesmanNotificationCount(
                      uid: currentUser.uid,
                    ),
              initialData: 0,
              builder: (context, snapshot) {
                final unread = snapshot.data ?? 0;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Notifications',
                      icon: const Icon(Icons.notifications_outlined),
                      onPressed: _showAlertsModal,
                    ),
                    if (unread > 0)
                      Positioned(
                        top: 8,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          constraints: const BoxConstraints(minWidth: 16),
                          child: Text(
                            unread > 99 ? '99+' : '$unread',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            TextButton.icon(
              onPressed: _handleLogoutTapped,
              icon: const Icon(Icons.logout, size: 18),
              label: const Text('Logout'),
            ),
            PopupMenuButton<String>(
              tooltip: 'More options',
              onSelected: (value) {
                if (value == 'permissions') {
                  _openPermissionSettings();
                } else if (value == 'rescue') {
                  _openOfflineRescueSheet();
                } else if (value == 'troubleshooting') {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const TroubleshootingScreen(),
                    ),
                  ).then((_) {
                    if (mounted) {
                      _refreshOfflineSummary();
                      _refreshDevicePermissions();
                      _loadTodayRoute();
                    }
                  });
                } else if (value == 'debug') {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const SalesmanDebugScreen(),
                    ),
                  ).then((_) {
                    if (mounted) {
                      _refreshOfflineSummary();
                      _refreshDevicePermissions();
                      _loadTodayRoute();
                    }
                  });
                }
              },
              itemBuilder: (context) {
                final missingPerms =
                    _permissionsSnapshot?.missingItems.length ?? 0;
                return [
                  PopupMenuItem<String>(
                    value: 'permissions',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        missingPerms > 0
                            ? Icons.gpp_maybe_rounded
                            : Icons.verified_user_outlined,
                        size: 20,
                        color: missingPerms > 0
                            ? Colors.red.shade700
                            : Colors.green.shade700,
                      ),
                      title: const Text('Permission Settings'),
                      trailing: missingPerms > 0
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.red.shade700,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '$missingPerms',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'rescue',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.health_and_safety_outlined, size: 20),
                      title: Text('Offline Data Rescue'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'troubleshooting',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.help_outline, size: 20),
                      title: Text('Troubleshooting Guide'),
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'debug',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.bug_report_outlined, size: 20),
                      title: Text('Debug Dashboard'),
                    ),
                  ),
                ];
              },
            ),
          ],
        ],
      ),
      body: SafeArea(
        child: DeviceActivationBannerWrapper(
          child: RefreshIndicator(
          onRefresh: () async {
            await context.read<AuthProvider>().checkCurrentUser();
            await _refreshDevicePermissions();
            await _loadTodayRoute();
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.logoutStatusPill != null) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: widget.logoutStatusPill!,
                  ),
                  const SizedBox(height: 12),
                ],

                // ── Mobile Data / Wi-Fi Radio OFF Banner ──
                if (!kIsWeb &&
                    Platform.isAndroid &&
                    _permissionsSnapshot != null &&
                    !_permissionsSnapshot!.network.hasAnyDataRadioOn) ...[
                  _buildDataRadioOffBanner(_permissionsSnapshot!.network),
                  const SizedBox(height: 12),
                ],

                // ── Missing App Permissions Warning Banner ──
                if (!kIsWeb &&
                    Platform.isAndroid &&
                    _permissionsSnapshot != null &&
                    !_permissionsSnapshot!.allGranted) ...[
                  _buildMissingPermissionsBanner(_permissionsSnapshot!),
                  const SizedBox(height: 12),
                ],

                // ── Welcome / Profile Header Card ──
                _buildWelcomeHeaderCard(
                  context: context,
                  displayName: displayName,
                  email: currentUser?.email ?? '',
                  profilePicUrl: currentUser?.profilePic,
                  isVanExTruck: currentUser?.isVanExTruck ?? false,
                  formattedDate: formattedDate,
                  firstCallTaken: firstCallTaken,
                  lastCallTaken: lastCallTaken,
                ),
                const SizedBox(height: 16),

                // ── Today's Target Card (Productive Calls & STT) ──
                SalesmanDailyTargetCard(
                  target: _todayTarget,
                  isLoading: _isLoadingTarget,
                  actualProductiveCalls: currentUser?.isVanExTruck == true
                      ? _vanActualProductiveCalls
                      : null,
                  actualStt: currentUser?.isVanExTruck == true
                      ? _vanActualStt
                      : null,
                ),
                const SizedBox(height: 20),

                // ── Pending Offline Data Rescue Banner ──
                if (!kIsWeb && _offlineSummary.hasAnythingPending) ...[
                  PendingOfflineBanner(
                    summary: _offlineSummary,
                    isRescuing: _isRescuing,
                    onOpenRescue: _openOfflineRescueSheet,
                  ),
                  const SizedBox(height: 16),
                ],

                // ── Section Header ──
                Row(
                  children: [
                    Text(
                      "TODAY'S ROUTE",
                      style: theme.textTheme.labelMedium?.copyWith(
                        letterSpacing: 0.9,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: completedSteps == 2
                            ? Colors.green.shade50
                            : colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$completedSteps / 2 Completed',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: completedSteps == 2
                              ? Colors.green.shade800
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // ── Step 1: First Call Timeline Card ──
                _buildTimelineCallCard(
                  context: context,
                  stepNumber: 1,
                  title: 'First Call',
                  point: _firstPoint,
                  localImagePath: _firstLocalImagePath,
                  isComplete: firstCallTaken,
                  isPendingUpload: _offlineSummary.days.any(
                    (d) => d.date == _todayDate && d.hasPendingFirstCall,
                  ),
                  isLocked: false,
                  isActiveStep: !firstCallTaken || _firstRetakeApproved,
                  showConnectorBelow: true,
                  retakeRequested: _firstRetakeRequested,
                  retakeApproved: _firstRetakeApproved,
                  canRequestRetake:
                      firstCallTaken && !lastCallTaken && !_firstRetakeRequested && !_firstRetakeApproved,
                  emptyHint:
                      'Capture your First Call photo to start today\'s live route tracking.',
                  onPreview: !firstCallTaken
                      ? null
                      : () => _previewCallImage(
                            isFirst: true,
                            point: _firstPoint!,
                          ),
                  onRequestRetake: () => _requestRetake(true),
                ),

                // ── Step 2: Last Call Timeline Card ──
                _buildTimelineCallCard(
                  context: context,
                  stepNumber: 2,
                  title: 'Last Call',
                  point: _lastPoint,
                  localImagePath: _lastLocalImagePath,
                  isComplete: lastCallTaken,
                  isPendingUpload: _offlineSummary.days.any(
                    (d) => d.date == _todayDate && d.hasPendingLastCall,
                  ),
                  isLocked: !firstCallTaken,
                  isActiveStep:
                      firstCallTaken && (!lastCallTaken || _lastRetakeApproved),
                  showConnectorBelow: false,
                  retakeRequested: _lastRetakeRequested,
                  retakeApproved: _lastRetakeApproved,
                  canRequestRetake:
                      lastCallTaken && !_lastRetakeRequested && !_lastRetakeApproved,
                  emptyHint: firstCallTaken
                      ? 'Ready to capture when you wrap up your route for the day.'
                      : 'Complete First Call to unlock Last Call.',
                  onPreview: !lastCallTaken
                      ? null
                      : () => _previewCallImage(
                            isFirst: false,
                            point: _lastPoint!,
                          ),
                  onRequestRetake: () => _requestRetake(false),
                ),

                const SizedBox(height: 24),

                // ── Single Smart Primary CTA Button ──
                _buildSmartPrimaryCta(
                  context: context,
                  firstCallTaken: firstCallTaken,
                  lastCallTaken: lastCallTaken,
                  canTakeFirstCall: canTakeFirstCall,
                  canTakeLastCall: canTakeLastCall,
                ),

                if (AppConstants.enableTransactionsFeature &&
                    currentUser != null &&
                    !currentUser.isBooking) ...[
                  const SizedBox(height: 20),
                  SalesmanCallBookletCard(
                    bookletState: _siBookletState,
                    lastSyncedAt: _siBookletLastSyncedAt,
                    isLoading: _isLoadingSiBooklets,
                    isSyncing: _isSyncingSiBooklets,
                    onSyncNow: _handleSyncSiBookletsFromCallPage,
                    onOpenSettings: _openSiBookletSettingsFromCallPage,
                  ),
                ],

                const SizedBox(height: 28),

                // ── App Version Footer ──
                Center(
                  child: FutureBuilder<PackageInfo>(
                    future: PackageInfo.fromPlatform(),
                    builder: (context, snapshot) {
                      final version = snapshot.data?.version ?? '';
                      final build = snapshot.data?.buildNumber ?? '';
                      final text = version.isNotEmpty ? 'v$version+$build' : '';
                      return Text(
                        text,
                        style: TextStyle(
                          fontSize: 11,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.7,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _buildDataRadioOffBanner(DeviceNetworkStatus network) {
    final targetRadios =
        network.hasCellularHardware ? 'Mobile Data or Wi-Fi' : 'Wi-Fi';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade300),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            network.isAirplaneModeOn
                ? Icons.airplanemode_active_rounded
                : Icons.signal_cellular_off_rounded,
            color: Colors.orange.shade800,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  network.summaryLabel,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.orange.shade900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Keep $targetRadios turned ON (even without load/signal) so GPS can lock your location accurately.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.orange.shade900.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () async {
              await DevicePermissionsService.openInternetSettings();
            },
            style: FilledButton.styleFrom(
              backgroundColor: Colors.orange.shade800,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Turn On', style: TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
  }

  Widget _buildMissingPermissionsBanner(DevicePermissionsSnapshot snapshot) {
    final missing = snapshot.missingItems;
    final previewNames = missing.take(3).map((e) => e.title).join(', ');
    final extra = missing.length > 3 ? ' +${missing.length - 3} more' : '';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.gpp_maybe_rounded,
            color: Colors.red.shade700,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${missing.length} Permission${missing.length == 1 ? '' : 's'} Need Attention',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.red.shade800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Missing: $previewNames$extra',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.red.shade900.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _openPermissionSettings,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Fix Now', style: TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
  }

  Widget _buildWelcomeHeaderCard({
    required BuildContext context,
    required String displayName,
    required String email,
    required String? profilePicUrl,
    required bool isVanExTruck,
    required String formattedDate,
    required bool firstCallTaken,
    required bool lastCallTaken,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    final String trackingLabel;
    final Color trackingBg;
    final Color trackingFg;
    final IconData trackingIcon;

    if (lastCallTaken) {
      trackingLabel = 'Route Completed';
      trackingBg = Colors.green.shade50;
      trackingFg = Colors.green.shade800;
      trackingIcon = Icons.check_circle_rounded;
    } else if (firstCallTaken) {
      trackingLabel = 'Tracking Active';
      trackingBg = Colors.blue.shade50;
      trackingFg = Colors.blue.shade800;
      trackingIcon = Icons.my_location_rounded;
    } else {
      trackingLabel = 'Not Started';
      trackingBg = Colors.grey.shade200;
      trackingFg = Colors.grey.shade700;
      trackingIcon = Icons.schedule_rounded;
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.calendar_today_rounded,
                size: 14,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  formattedDate,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: trackingBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(trackingIcon, size: 13, color: trackingFg),
                    const SizedBox(width: 4),
                    Text(
                      trackingLabel,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: trackingFg,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              UserAvatar(
                profilePicUrl: profilePicUrl,
                displayName: displayName,
                radius: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (email.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: isVanExTruck
                      ? Colors.indigo.shade50
                      : Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isVanExTruck
                        ? Colors.indigo.shade200
                        : Colors.teal.shade200,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isVanExTruck
                          ? Icons.local_shipping_outlined
                          : Icons.assignment_outlined,
                      size: 13,
                      color: isVanExTruck
                          ? Colors.indigo.shade700
                          : Colors.teal.shade700,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isVanExTruck ? 'Van Ex-Truck' : 'Booking',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isVanExTruck
                            ? Colors.indigo.shade700
                            : Colors.teal.shade700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTimelineCallCard({
    required BuildContext context,
    required int stepNumber,
    required String title,
    required RoutePoint? point,
    required String? localImagePath,
    required bool isComplete,
    bool isPendingUpload = false,
    required bool isLocked,
    required bool isActiveStep,
    required bool showConnectorBelow,
    required bool retakeRequested,
    required bool retakeApproved,
    required bool canRequestRetake,
    required String emptyHint,
    required VoidCallback? onPreview,
    required VoidCallback onRequestRetake,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final Color accentColor = isComplete
        ? (isPendingUpload ? Colors.amber.shade700 : Colors.green.shade600)
        : isActiveStep
            ? colorScheme.primary
            : Colors.grey.shade400;

    final String statusText;
    final Color statusBg;
    final Color statusFg;
    if (retakeApproved) {
      statusText = 'Retake Approved';
      statusBg = Colors.orange.shade50;
      statusFg = Colors.orange.shade800;
    } else if (retakeRequested) {
      statusText = 'Retake Pending';
      statusBg = Colors.amber.shade50;
      statusFg = Colors.amber.shade900;
    } else if (isComplete && isPendingUpload) {
      statusText = 'Saved Offline • Pending Upload';
      statusBg = Colors.amber.shade50;
      statusFg = Colors.amber.shade900;
    } else if (isComplete) {
      statusText = 'Completed';
      statusBg = Colors.green.shade50;
      statusFg = Colors.green.shade800;
    } else if (isLocked) {
      statusText = 'Locked';
      statusBg = Colors.grey.shade200;
      statusFg = Colors.grey.shade600;
    } else {
      statusText = 'Pending';
      statusBg = colorScheme.primaryContainer.withValues(alpha: 0.55);
      statusFg = colorScheme.primary;
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Timeline Rail
          SizedBox(
            width: 30,
            child: Column(
              children: [
                const SizedBox(height: 14),
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isComplete
                        ? Colors.green.shade600
                        : isActiveStep
                            ? colorScheme.primary
                            : Colors.grey.shade300,
                  ),
                  alignment: Alignment.center,
                  child: isComplete
                      ? const Icon(Icons.check, size: 15, color: Colors.white)
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: isActiveStep
                                ? Colors.white
                                : Colors.grey.shade700,
                          ),
                        ),
                ),
                if (showConnectorBelow)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: isComplete
                          ? Colors.green.shade300
                          : Colors.grey.shade300,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),

          // Card Content
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: showConnectorBelow ? 14 : 0),
              child: Container(
                decoration: BoxDecoration(
                  color: isLocked
                      ? colorScheme.surfaceContainerLow
                      : colorScheme.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: retakeApproved
                        ? Colors.orange.shade300
                        : isComplete
                            ? Colors.green.shade200
                            : isActiveStep
                                ? accentColor.withValues(alpha: 0.45)
                                : colorScheme.outlineVariant.withValues(
                                    alpha: 0.6,
                                  ),
                    width: isActiveStep || retakeApproved ? 1.5 : 1,
                  ),
                  boxShadow: isLocked
                      ? null
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.03),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: isLocked
                                      ? colorScheme.onSurfaceVariant
                                      : colorScheme.onSurface,
                                ),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: statusBg,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  statusText,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: statusFg,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (isComplete && point != null)
                            InkWell(
                              onTap: onPreview,
                              borderRadius: BorderRadius.circular(12),
                              child: Row(
                                children: [
                                  _buildCallThumbnail(
                                    localImagePath: localImagePath,
                                    imageUrl: point.imageUrl,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              Icons.access_time_rounded,
                                              size: 14,
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              DateFormat('h:mm a').format(
                                                point.timestamp.toLocal(),
                                              ),
                                              style: const TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Row(
                                          children: [
                                            Icon(
                                              Icons.location_on_outlined,
                                              size: 14,
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                            const SizedBox(width: 5),
                                            Expanded(
                                              child: Text(
                                                '${point.lat.toStringAsFixed(4)}, ${point.lon.toStringAsFixed(4)}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          'Tap thumbnail to preview photo',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                            color: colorScheme.primary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            Text(
                              emptyHint,
                              style: TextStyle(
                                fontSize: 13,
                                color: colorScheme.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                        ],
                      ),
                    ),

                    // Inline Retake Footer (only when call is taken)
                    if (isComplete) ...[
                      Divider(
                        height: 1,
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.5,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            if (retakeRequested) ...[
                              Icon(
                                Icons.hourglass_top_rounded,
                                size: 15,
                                color: Colors.amber.shade800,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Retake requested — awaiting approval',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.amber.shade900,
                                  ),
                                ),
                              ),
                            ] else if (retakeApproved) ...[
                              Icon(
                                Icons.check_circle_outline_rounded,
                                size: 15,
                                color: Colors.orange.shade800,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Retake approved — use button below',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.orange.shade900,
                                  ),
                                ),
                              ),
                            ] else ...[
                              const Spacer(),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                ),
                                onPressed:
                                    canRequestRetake ? onRequestRetake : null,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text(
                                  'Request Retake',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCallThumbnail({
    required String? localImagePath,
    required String imageUrl,
  }) {
    final hasLocalFile =
        !kIsWeb &&
        localImagePath != null &&
        localImagePath.isNotEmpty &&
        File(localImagePath).existsSync();

    Widget imageWidget;
    if (hasLocalFile) {
      imageWidget = Image.file(
        File(localImagePath),
        key: ValueKey(localImagePath),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _buildThumbnailFallback(),
      );
    } else if (imageUrl.isNotEmpty) {
      imageWidget = Image.network(
        imageUrl,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return const Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        },
        errorBuilder: (_, _, _) => _buildThumbnailFallback(),
      );
    } else {
      imageWidget = _buildThumbnailFallback();
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        children: [
          Container(
            width: 68,
            height: 68,
            color: Colors.grey.shade200,
            child: imageWidget,
          ),
          Positioned(
            right: 4,
            bottom: 4,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(
                Icons.open_in_full_rounded,
                size: 11,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThumbnailFallback() {
    return Center(
      child: Icon(
        Icons.image_outlined,
        size: 26,
        color: Colors.grey.shade500,
      ),
    );
  }

  Widget _buildSmartPrimaryCta({
    required BuildContext context,
    required bool firstCallTaken,
    required bool lastCallTaken,
    required bool canTakeFirstCall,
    required bool canTakeLastCall,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    if (_isUploading || _isConnectivityChecking || _isCapturingLocation) {
      return SizedBox(
        key: const ValueKey('cta_loading'),
        height: 54,
        child: FilledButton(
          onPressed: null,
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
              const SizedBox(width: 12),
              Text(
                _isCapturingLocation
                    ? 'Getting GPS location...'
                    : (_isUploading
                        ? 'Saving call photo...'
                        : 'Checking connection...'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (firstCallTaken && lastCallTaken && !_lastRetakeApproved) {
      return Container(
        key: const ValueKey('cta_completed'),
        height: 54,
        decoration: BoxDecoration(
          color: Colors.green.shade50,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.green.shade300),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.verified_rounded, color: Colors.green.shade700),
            const SizedBox(width: 8),
            Text(
              'Route Completed for Today',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Colors.green.shade800,
              ),
            ),
          ],
        ),
      );
    }

    final bool isRetakeAction =
        (_firstRetakeApproved && !lastCallTaken) || _lastRetakeApproved;
    final bool isFirstCallAction = !firstCallTaken || (_firstRetakeApproved && !lastCallTaken);
    final String label = isFirstCallAction
        ? (_firstRetakeApproved ? 'Retake First Call' : 'Take First Call')
        : (_lastRetakeApproved ? 'Retake Last Call' : 'Take Last Call');
    final VoidCallback? onPressed = isFirstCallAction
        ? (canTakeFirstCall ? () => _takePhoto(true) : null)
        : (canTakeLastCall ? () => _takePhoto(false) : null);

    return SizedBox(
      key: const ValueKey('cta_action'),
      height: 54,
      child: FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor:
              isRetakeAction ? Colors.orange.shade700 : colorScheme.primary,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Icon(
          isRetakeAction ? Icons.camera_enhance_rounded : Icons.camera_alt_rounded,
        ),
        label: Text(
          label,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _StampedImageResult {
  final File localFile;
  final File uploadFile;

  _StampedImageResult({required this.localFile, required this.uploadFile});
}

class SalesmanAlertsModalContent extends StatefulWidget {
  final ScrollController scrollController;

  const SalesmanAlertsModalContent({super.key, required this.scrollController});

  @override
  State<SalesmanAlertsModalContent> createState() =>
      _SalesmanAlertsModalContentState();
}

class _SalesmanAlertsModalContentState
    extends State<SalesmanAlertsModalContent> {
  final FirestoreService _firestoreService = FirestoreService();
  bool _isMarkingRead = false;

  String _formatDate(dynamic value) {
    if (value is Timestamp) {
      return DateFormat('MMM d, yyyy h:mm a').format(value.toDate().toLocal());
    }
    return 'Unknown time';
  }

  Future<void> _markAllAsRead(String uid) async {
    setState(() => _isMarkingRead = true);
    try {
      await _firestoreService.markAllSalesmanNotificationsRead(uid: uid);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Notifications marked as read.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to mark as read: $error')),
      );
    } finally {
      if (mounted) setState(() => _isMarkingRead = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().currentUser;
    if (user == null) {
      return const Center(child: Text('Please sign in again.'));
    }

    return Column(
      children: [
        Container(
          width: 40,
          height: 4,
          margin: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: Colors.grey.shade300,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
          child: Row(
            children: [
              Text(
                'Notifications',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const Spacer(),
              StreamBuilder<int>(
                stream: _firestoreService.watchUnreadSalesmanNotificationCount(
                  uid: user.uid,
                ),
                initialData: 0,
                builder: (context, snapshot) {
                  final unread = snapshot.data ?? 0;
                  return TextButton.icon(
                    onPressed: unread == 0 || _isMarkingRead
                        ? null
                        : () => _markAllAsRead(user.uid),
                    icon: const Icon(Icons.mark_email_read_outlined),
                    label: Text('Mark all ($unread)'),
                  );
                },
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _firestoreService.watchSalesmanNotifications(uid: user.uid),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Unable to load notifications: ${snapshot.error}',
                      textAlign: TextAlign.center,
                    ),
                  ),
                );
              }
              final docs = (snapshot.data?.docs ?? const []).where((doc) {
                final data = doc.data();
                final occurrence =
                    ((data['occurrence'] as String?) ?? '').toLowerCase();
                final isRead = data['readAt'] != null;
                // One-time notifications are removed from the list once read.
                return !(occurrence == 'once' && isRead);
              }).toList();

              if (docs.isEmpty) {
                return const Center(child: Text('No notifications yet.'));
              }
              return ListView.separated(
                controller: widget.scrollController,
                padding: const EdgeInsets.all(12),
                itemCount: docs.length,
                separatorBuilder: (separatorContext, separatorIndex) =>
                    const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final data = docs[index].data();
                  final title = (data['title'] as String?) ?? 'Notification';
                  final message = (data['message'] as String?) ?? '';
                  final status = (data['status'] as String?) ?? 'info';
                  final createdAt = data['createdAt'];
                  final isUnread = data['readAt'] == null;

                  final statusColor = switch (status) {
                    'approved' => Colors.green,
                    'rejected' => Colors.red,
                    _ => Colors.blueGrey,
                  };

                  return ListTile(
                    tileColor: isUnread ? Colors.yellow.shade50 : null,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Colors.grey.shade300),
                    ),
                    leading: CircleAvatar(
                      backgroundColor: statusColor.withValues(alpha: 0.12),
                      child: Icon(Icons.notifications, color: statusColor),
                    ),
                    title: Row(
                      children: [
                        Expanded(child: Text(title)),
                        if (isUnread)
                          Container(
                            width: 9,
                            height: 9,
                            decoration: const BoxDecoration(
                              color: Colors.red,
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 4),
                        Text(message),
                        const SizedBox(height: 6),
                        Text(
                          _formatDate(createdAt),
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                    isThreeLine: true,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
