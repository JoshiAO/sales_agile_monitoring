import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/storage_service.dart';

class ArchiveResult {
  final String zipPath;
  final String zipFileName;
  final String workbookFileName;
  final String startDate;
  final String endDate;
  final int routeCount;
  final int imageCount;
  final List<String> dateFolders;

  const ArchiveResult({
    required this.zipPath,
    required this.zipFileName,
    required this.workbookFileName,
    required this.startDate,
    required this.endDate,
    required this.routeCount,
    required this.imageCount,
    required this.dateFolders,
  });
}

class ImageRangePreview {
  final String startDate;
  final String endDate;
  final int routeCount;
  final int imageCount;

  const ImageRangePreview({
    required this.startDate,
    required this.endDate,
    required this.routeCount,
    required this.imageCount,
  });
}

class ImageDeleteResult {
  final String startDate;
  final String endDate;
  final int affectedRouteCount;
  final int deletedImageCount;
  final int failedImageCount;

  const ImageDeleteResult({
    required this.startDate,
    required this.endDate,
    required this.affectedRouteCount,
    required this.deletedImageCount,
    required this.failedImageCount,
  });
}

class ArchiveService {
  ArchiveService({
    FirestoreService? firestoreService,
    StorageService? storageService,
    Dio? dio,
  })  : _firestoreService = firestoreService ?? FirestoreService(),
        _storageService = storageService ?? StorageService(),
        _dio = dio ?? Dio();

  final FirestoreService _firestoreService;
  final StorageService _storageService;
  final Dio _dio;

  Future<List<SalesRoute>> _loadRoutesInRange({
    required String startDate,
    required String endDate,
    String? companyId,
    Set<String>? allowedSalesmanIds,
  }) async {
    List<SalesRoute> routes;
    if (allowedSalesmanIds != null) {
      if (allowedSalesmanIds.isEmpty) return const [];
      routes = await _firestoreService.getRoutesBySalesmenAndDateRange(
        salesmanIds: allowedSalesmanIds.toList(),
        startDate: startDate,
        endDate: endDate,
      );
    } else if (companyId != null && companyId.isNotEmpty) {
      routes = await _firestoreService.getAllRoutesByDateRangeAndCompany(
        companyId: companyId,
        startDate: startDate,
        endDate: endDate,
      );
    } else {
      routes = await _firestoreService.getAllRoutesByDateRange(
        startDate: startDate,
        endDate: endDate,
      );
    }
    if (allowedSalesmanIds != null) {
      return routes
          .where((r) => allowedSalesmanIds.contains(r.salesmanId))
          .toList();
    }
    return routes;
  }

  Future<ImageRangePreview> previewSavedImages({
    required DateTime startDate,
    required DateTime endDate,
    String? companyId,
    Set<String>? allowedSalesmanIds,
  }) async {
    final start = DateFormat('yyyy-MM-dd').format(startDate);
    final end = DateFormat('yyyy-MM-dd').format(endDate);
    final routes = await _loadRoutesInRange(
      startDate: start,
      endDate: end,
      companyId: companyId,
      allowedSalesmanIds: allowedSalesmanIds,
    );

    final uniqueUrls = <String>{};
    for (final route in routes) {
      final firstUrl = route.first.imageUrl.trim();
      if (firstUrl.isNotEmpty) uniqueUrls.add(firstUrl);
      if (route.hasLastCall) {
        final lastUrl = route.last.imageUrl.trim();
        if (lastUrl.isNotEmpty) uniqueUrls.add(lastUrl);
      }
    }

    return ImageRangePreview(
      startDate: start,
      endDate: end,
      routeCount: routes.length,
      imageCount: uniqueUrls.length,
    );
  }

  /// Deletes ONLY the saved call images in Firebase Storage for the given date
  /// range and clears `first.imageUrl` / `last.imageUrl` in Firestore.
  /// Route GPS checkpoints, call timestamps, and transactions are preserved.
  Future<ImageDeleteResult> deleteSavedImages({
    required DateTime startDate,
    required DateTime endDate,
    String? companyId,
    Set<String>? allowedSalesmanIds,
  }) async {
    final start = DateFormat('yyyy-MM-dd').format(startDate);
    final end = DateFormat('yyyy-MM-dd').format(endDate);
    final routes = await _loadRoutesInRange(
      startDate: start,
      endDate: end,
      companyId: companyId,
      allowedSalesmanIds: allowedSalesmanIds,
    );

    final routesWithImages = <SalesRoute>[];
    final imageUrls = <String>{};
    for (final route in routes) {
      var hasImage = false;
      final firstUrl = route.first.imageUrl.trim();
      if (firstUrl.isNotEmpty) {
        imageUrls.add(firstUrl);
        hasImage = true;
      }
      if (route.hasLastCall) {
        final lastUrl = route.last.imageUrl.trim();
        if (lastUrl.isNotEmpty) {
          imageUrls.add(lastUrl);
          hasImage = true;
        }
      }
      if (hasImage) {
        routesWithImages.add(route);
      }
    }

    if (imageUrls.isEmpty) {
      throw StateError('No saved images found for the selected date range.');
    }

    var deletedCount = 0;
    var failedCount = 0;
    for (final url in imageUrls) {
      try {
        await _storageService.deleteImage(url);
        deletedCount++;
      } catch (_) {
        failedCount++;
      }
    }

    await _firestoreService.clearRouteImageUrls(routesWithImages);

    return ImageDeleteResult(
      startDate: start,
      endDate: end,
      affectedRouteCount: routesWithImages.length,
      deletedImageCount: deletedCount,
      failedImageCount: failedCount,
    );
  }

  Future<ArchiveResult> archiveRoutes({
    required DateTime startDate,
    required DateTime endDate,
    bool deleteAfterArchive = false,
    String? companyId,
    Set<String>? allowedSalesmanIds,
  }) async {
    final start = DateFormat('yyyy-MM-dd').format(startDate);
    final end = DateFormat('yyyy-MM-dd').format(endDate);

    final routes = await _loadRoutesInRange(
      startDate: start,
      endDate: end,
      companyId: companyId,
      allowedSalesmanIds: allowedSalesmanIds,
    );

    if (routes.isEmpty) {
      throw StateError('No routes found for the selected archive range.');
    }

    routes.sort((left, right) {
      final dateCompare = left.date.compareTo(right.date);
      if (dateCompare != 0) return dateCompare;
      return left.salesmanId.compareTo(right.salesmanId);
    });

    final users = await _firestoreService.getAllUsers();
    final usersById = {for (final user in users) user.uid: user};

    final archive = Archive();
    final exportedImageUrls = <String>{};
    var imageCount = 0;

    for (final route in routes) {
      final salesman = usersById[route.salesmanId];
      final salesmanFolder = _sanitizeFileName(
        _displayName(salesman, fallback: route.salesmanId),
      );
      final dateFolder = route.date;
      final baseFolder = '$dateFolder/$salesmanFolder';

      imageCount += await _tryAddImage(
        archive: archive,
        filePath:
            '$baseFolder/${_buildImageName(route: route, isFirst: true)}.jpg',
        imageUrl: route.first.imageUrl,
        exportedImageUrls: exportedImageUrls,
      );

      if (route.hasLastCall) {
        imageCount += await _tryAddImage(
          archive: archive,
          filePath:
              '$baseFolder/${_buildImageName(route: route, isFirst: false)}.jpg',
          imageUrl: route.last.imageUrl,
          exportedImageUrls: exportedImageUrls,
        );
      }
    }

    final workbookName = 'routes_$start${start == end ? '' : '_to_$end'}.xlsx';
    final workbookBytes = _buildWorkbook(
      startDate: start,
      endDate: end,
      routes: routes,
      usersById: usersById,
    );
    archive.addFile(
      ArchiveFile(
        workbookName,
        workbookBytes.length,
        workbookBytes,
      ),
    );

    final encodedZip = ZipEncoder().encode(archive);
    if (encodedZip == null) {
      throw StateError('Unable to generate archive zip file.');
    }

    final zipName = 'archive_$start${start == end ? '' : '_to_$end'}.zip';

    if (kIsWeb) {
      // Trigger browser download for web builds.
      downloadFile(zipName, encodedZip);
      if (deleteAfterArchive) {
        for (final imageUrl in exportedImageUrls) {
          await _storageService.deleteImage(imageUrl);
        }
        await _firestoreService.deleteRoutesByIds(
          routes.map((route) => route.routeId).toList(),
        );
      }
      final dateFolders = routes
          .map((route) => route.date)
          .toSet()
          .toList()
        ..sort();

      return ArchiveResult(
        zipPath: 'Downloaded to browser',
        zipFileName: zipName,
        workbookFileName: workbookName,
        startDate: start,
        endDate: end,
        routeCount: routes.length,
        imageCount: imageCount,
        dateFolders: dateFolders,
      );
    }

    final outputDir = await _resolveArchiveDirectory();
    if (!await outputDir.exists()) {
      await outputDir.create(recursive: true);
    }

    final zipPath = '${outputDir.path}/$zipName';
    final zipFile = File(zipPath);
    await zipFile.writeAsBytes(encodedZip, flush: true);

    if (deleteAfterArchive) {
      for (final imageUrl in exportedImageUrls) {
        await _storageService.deleteImage(imageUrl);
      }
      await _firestoreService.deleteRoutesByIds(
        routes.map((route) => route.routeId).toList(),
      );
    }

    final dateFolders = routes
        .map((route) => route.date)
        .toSet()
        .toList()
      ..sort();

    return ArchiveResult(
      zipPath: zipPath,
      zipFileName: zipName,
      workbookFileName: workbookName,
      startDate: start,
      endDate: end,
      routeCount: routes.length,
      imageCount: imageCount,
      dateFolders: dateFolders,
    );
  }

  Future<int> _tryAddImage({
    required Archive archive,
    required String filePath,
    required String imageUrl,
    required Set<String> exportedImageUrls,
  }) async {
    if (imageUrl.isEmpty) return 0;

    try {
      final response = await _dio.get<List<int>>(
        imageUrl,
        options: Options(responseType: ResponseType.bytes),
      );
      if (response.statusCode != 200 || response.data == null) return 0;

      final bytes = Uint8List.fromList(response.data!);
      archive.addFile(ArchiveFile(filePath, bytes.length, bytes));
      exportedImageUrls.add(imageUrl);
      return 1;
    } catch (_) {
      return 0;
    }
  }

  Uint8List _buildWorkbook({
    required String startDate,
    required String endDate,
    required List<SalesRoute> routes,
    required Map<String, AppUser> usersById,
  }) {
    final excel = Excel.createExcel();
    const sheetName = 'Routes';
    ExcelSheetStyler.renameOrCleanDefaultSheet(excel, sheetName);
    final sheet = excel[sheetName];

    sheet.appendRow([
      TextCellValue('Archive Start'),
      TextCellValue(startDate),
      TextCellValue('Archive End'),
      TextCellValue(endDate),
    ]);
    sheet.appendRow([
      TextCellValue('Date'),
      TextCellValue('Salesman Name'),
      TextCellValue('Salesman Code'),
      TextCellValue('Supervisor Name'),
      TextCellValue('Supervisor Email'),
      TextCellValue('Route ID'),
      TextCellValue('First Call Time'),
      TextCellValue('First Call Lat'),
      TextCellValue('First Call Lon'),
      TextCellValue('Last Call Time'),
      TextCellValue('Last Call Lat'),
      TextCellValue('Last Call Lon'),
      TextCellValue('Checkpoint Count'),
      TextCellValue('Distance Km'),
      TextCellValue('First Retake Requested'),
      TextCellValue('First Retake Approved'),
      TextCellValue('Last Retake Requested'),
      TextCellValue('Last Retake Approved'),
    ]);

    for (final route in routes) {
      final salesman = usersById[route.salesmanId];
      final supervisor = usersById[route.supervisorId];

      sheet.appendRow([
        TextCellValue(route.date),
        TextCellValue(_displayName(salesman, fallback: route.salesmanId)),
        TextCellValue(salesman?.displaySalesmanCode ?? ''),
        TextCellValue(_displayName(supervisor, fallback: route.supervisorId)),
        TextCellValue(supervisor?.email ?? ''),
        TextCellValue(route.routeId),
        TextCellValue(_formatDateTime(route.first.timestamp)),
        TextCellValue(route.first.lat.toStringAsFixed(6)),
        TextCellValue(route.first.lon.toStringAsFixed(6)),
        TextCellValue(route.hasLastCall ? _formatDateTime(route.last.timestamp) : ''),
        TextCellValue(route.hasLastCall ? route.last.lat.toStringAsFixed(6) : ''),
        TextCellValue(route.hasLastCall ? route.last.lon.toStringAsFixed(6) : ''),
        TextCellValue(route.sortedCheckpoints.length.toString()),
        TextCellValue(route.distanceKm.toStringAsFixed(2)),
        TextCellValue(route.firstRetakeRequested ? 'Yes' : 'No'),
        TextCellValue(route.firstRetakeApproved ? 'Yes' : 'No'),
        TextCellValue(route.lastRetakeRequested ? 'Yes' : 'No'),
        TextCellValue(route.lastRetakeApproved ? 'Yes' : 'No'),
      ]);
    }

    ExcelSheetStyler.styleMetaRow(
      sheet: sheet,
      rowIndex: 0,
      columnCount: 18,
      theme: ExcelSheetTheme.slateBlue,
      boldCols: const {0, 2},
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 18,
      headerRowIndex: 1,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: const {0, 2, 6, 9, 14, 15, 16, 17},
      rightAlignCols: const {7, 8, 10, 11, 12, 13},
      boldCols: const {1, 2},
      statusCols: const {14, 15, 16, 17},
      customColWidths: const {
        0: 13,
        1: 24,
        2: 15,
        3: 24,
        4: 26,
        5: 22,
        6: 20,
        7: 14,
        8: 14,
        9: 20,
        10: 14,
        11: 14,
        12: 16,
        13: 13,
        14: 18,
        15: 18,
        16: 18,
        17: 18,
      },
    );

    excel.setDefaultSheet(sheetName);
    final bytes = excel.encode();
    if (bytes == null) {
      throw StateError('Unable to generate archive workbook.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<Directory> _resolveArchiveDirectory() async {
    // Prefer public Downloads so users can immediately access archives.
    if (Platform.isAndroid) {
      final publicDownloads = Directory('/storage/emulated/0/Download');
      if (await publicDownloads.exists()) {
        return Directory('${publicDownloads.path}/compact_sales_archives');
      }
    }

    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        final windowsDownloads = Directory('$userProfile/Downloads');
        if (await windowsDownloads.exists()) {
          return Directory('${windowsDownloads.path}/compact_sales_archives');
        }
      }
    }

    try {
      final directories = await getExternalStorageDirectories(
        type: StorageDirectory.downloads,
      );
      final candidate = directories?.firstOrNull;
      if (candidate != null) {
        return Directory('${candidate.path}/compact_sales_archives');
      }
    } catch (_) {
      // Fallback below.
    }

    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/compact_sales_archives');
  }

  String _buildImageName({
    required SalesRoute route,
    required bool isFirst,
  }) {
    final timestamp = isFirst ? route.first.timestamp : route.last.timestamp;
    final prefix = isFirst ? 'first_call' : 'last_call';
    return '${prefix}_${DateFormat('yyyyMMdd_HHmmss').format(timestamp)}';
  }

  String _displayName(AppUser? user, {required String fallback}) {
    final name = user?.name?.trim();
    final fsName = user?.fsName?.trim();
    if (name != null && name.isNotEmpty) return name;
    if (fsName != null && fsName.isNotEmpty) return fsName;
    final email = user?.email.trim();
    if (email != null && email.isNotEmpty) return email;
    return fallback;
  }

  String _formatDateTime(DateTime value) {
    return DateFormat('yyyy-MM-dd HH:mm:ss').format(value);
  }

  String _sanitizeFileName(String value) {
    return value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  }
}

extension<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
