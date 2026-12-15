import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/salesman_performance_helper.dart';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/services/export_file_saver/export_file_saver.dart';

class AgileExportResult {
  final String outputPath;
  final String fileName;
  final int rowCount;

  const AgileExportResult({
    required this.outputPath,
    required this.fileName,
    required this.rowCount,
  });
}

class AgileExportService {
  AgileExportService({FirestoreService? firestoreService})
    : _firestoreService = firestoreService ?? FirestoreService();

  final FirestoreService _firestoreService;

  Future<AgileExportResult> exportSupervisorAgile({
    required AppUser supervisor,
    required DateTime startDate,
    required DateTime endDate,
    Set<String>? allowedSalesmanIds,
  }) async {
    final start = DateFormat('yyyy-MM-dd').format(startDate);
    final end = DateFormat('yyyy-MM-dd').format(endDate);

    final results = await Future.wait([
      _firestoreService.getSupervisorTeam(supervisor.uid),
      _firestoreService.getRoutesForSupervisorByDateRange(
        supervisorId: supervisor.uid,
        startDate: start,
        endDate: end,
      ),
      _firestoreService.getAgileTargetsForSupervisorByDateRange(
        supervisorId: supervisor.uid,
        startDate: start,
        endDate: end,
      ),
      _firestoreService.getAgileSubmissionsForSupervisorByDateRange(
        supervisorId: supervisor.uid,
        startDate: start,
        endDate: end,
      ),
    ]);

    final rawTeam = results[0] as List<AppUser>;
    final rawRoutes = results[1] as List<SalesRoute>;
    final rawTargets = results[2] as Map<String, AgileTarget>;
    final rawSubmissions = results[3] as Map<String, AgileSubmission>;

    final team = allowedSalesmanIds == null
        ? rawTeam
        : rawTeam
            .where((salesman) => allowedSalesmanIds.contains(salesman.uid))
            .toList();
    final routes = allowedSalesmanIds == null
        ? rawRoutes
        : rawRoutes
            .where((route) => allowedSalesmanIds.contains(route.salesmanId))
            .toList();
    final targets = allowedSalesmanIds == null
        ? rawTargets
        : Map<String, AgileTarget>.fromEntries(
            rawTargets.entries.where(
              (entry) => allowedSalesmanIds.contains(entry.value.salesmanId),
            ),
          );
    final submissions = allowedSalesmanIds == null
        ? rawSubmissions
        : Map<String, AgileSubmission>.fromEntries(
            rawSubmissions.entries.where(
              (entry) => allowedSalesmanIds.contains(entry.value.salesmanId),
            ),
          );

    final teamById = {for (final salesman in team) salesman.uid: salesman};
    final rows = _buildRows(
      teamById: teamById,
      routeByKey: _latestRouteByKey(routes),
      targetsByKey: targets,
      submissionsByKey: submissions,
    );

    if (rows.isEmpty) {
      throw StateError('No Agile dataset found for the selected date range.');
    }

    final rangeLabel = _formatRangeLabel(startDate, endDate);
    final supervisorName = _displayName(supervisor);
    final workbook = _buildWorkbook(
      rows,
      title: 'Agile Performance Report — $supervisorName ($rangeLabel)',
    );
    final fileName = '${_sanitizeFileName(supervisorName)} - $rangeLabel.xlsx';
    final outputPath = await _saveToDownloads(fileName, workbook);

    return AgileExportResult(
      outputPath: outputPath,
      fileName: fileName,
      rowCount: rows.length,
    );
  }

  Future<AgileExportResult> exportSuperuserAgileZip({
    required DateTime startDate,
    required DateTime endDate,
    Set<String>? allowedSupervisorIds,
    Set<String>? allowedSalesmanIds,
  }) async {
    final start = DateFormat('yyyy-MM-dd').format(startDate);
    final end = DateFormat('yyyy-MM-dd').format(endDate);

    final results = await Future.wait([
      _firestoreService.getUsersByRole(UserRole.supervisor),
      _firestoreService.getUsersByRole(UserRole.salesman),
      _firestoreService.getAllRoutesByDateRange(startDate: start, endDate: end),
      _firestoreService.getAgileTargetsByDateRange(
        startDate: start,
        endDate: end,
      ),
      _firestoreService.getAllAgileSubmissionsByDateRange(
        startDate: start,
        endDate: end,
      ),
    ]);

    final rawSupervisors = results[0] as List<AppUser>;
    final rawSalesmen = results[1] as List<AppUser>;
    final rawRoutes = results[2] as List<SalesRoute>;
    final rawTargets = results[3] as Map<String, AgileTarget>;
    final rawSubmissions = results[4] as Map<String, AgileSubmission>;

    final supervisors = allowedSupervisorIds == null
        ? rawSupervisors
        : rawSupervisors
            .where((u) => allowedSupervisorIds.contains(u.uid))
            .toList();
    final salesmen = allowedSalesmanIds == null
        ? rawSalesmen
        : rawSalesmen
            .where((u) => allowedSalesmanIds.contains(u.uid))
            .toList();
    final allRoutes = allowedSalesmanIds == null
        ? rawRoutes
        : rawRoutes
            .where((r) => allowedSalesmanIds.contains(r.salesmanId))
            .toList();
    final targets = allowedSalesmanIds == null
        ? rawTargets
        : Map<String, AgileTarget>.fromEntries(
            rawTargets.entries.where(
              (e) => allowedSalesmanIds.contains(e.value.salesmanId),
            ),
          );
    final submissions = allowedSalesmanIds == null
        ? rawSubmissions
        : Map<String, AgileSubmission>.fromEntries(
            rawSubmissions.entries.where(
              (e) => allowedSalesmanIds.contains(e.value.salesmanId),
            ),
          );

    final salesmenBySupervisor = <String, Map<String, AppUser>>{};
    for (final salesman in salesmen) {
      final supervisorId = salesman.supervisorId;
      if (supervisorId == null || supervisorId.isEmpty) continue;
      salesmenBySupervisor.putIfAbsent(supervisorId, () => {});
      salesmenBySupervisor[supervisorId]![salesman.uid] = salesman;
    }

    final routesBySupervisor = <String, List<SalesRoute>>{};
    for (final route in allRoutes) {
      routesBySupervisor.putIfAbsent(route.supervisorId, () => []);
      routesBySupervisor[route.supervisorId]!.add(route);
    }

    final archive = Archive();
    var totalRows = 0;

    for (final supervisor in supervisors) {
      final teamById = salesmenBySupervisor[supervisor.uid] ?? {};
      final supervisorRoutes = routesBySupervisor[supervisor.uid] ?? const [];
      final routeByKey = _latestRouteByKey(supervisorRoutes);

      final scopedTargets = <String, AgileTarget>{};
      final scopedSubmissions = <String, AgileSubmission>{};

      for (final entry in targets.entries) {
        if (entry.value.supervisorId == supervisor.uid) {
          scopedTargets[entry.key] = entry.value;
        }
      }
      for (final entry in submissions.entries) {
        if (entry.value.supervisorId == supervisor.uid) {
          scopedSubmissions[entry.key] = entry.value;
        }
      }

      final rows = _buildRows(
        teamById: teamById,
        routeByKey: routeByKey,
        targetsByKey: scopedTargets,
        submissionsByKey: scopedSubmissions,
      );

      if (rows.isEmpty) {
        continue;
      }

      final supervisorDisplay = _displayName(supervisor);
      final rangeLabel = _formatRangeLabel(startDate, endDate);
      final workbookBytes = _buildWorkbook(
        rows,
        title: 'Agile Performance Report — $supervisorDisplay ($rangeLabel)',
      );
      final supervisorFileName =
          '${_sanitizeFileName(supervisorDisplay)} - $rangeLabel.xlsx';

      archive.addFile(
        ArchiveFile(supervisorFileName, workbookBytes.length, workbookBytes),
      );

      totalRows += rows.length;
    }

    if (archive.isEmpty) {
      throw StateError('No Agile dataset found for the selected date range.');
    }

    final zipName = 'KENEA_Agil_${_formatRangeLabel(startDate, endDate)}.zip';
    final zipBytes = ZipEncoder().encode(archive);
    if (zipBytes == null) {
      throw StateError('Unable to generate Agile zip export.');
    }

    final outputPath = await _saveToDownloads(
      zipName,
      Uint8List.fromList(zipBytes),
    );

    return AgileExportResult(
      outputPath: outputPath,
      fileName: zipName,
      rowCount: totalRows,
    );
  }

  Map<String, SalesRoute> _latestRouteByKey(List<SalesRoute> routes) {
    final routeByKey = <String, SalesRoute>{};

    DateTime sortTime(SalesRoute route) {
      if (route.hasLastCall) return route.last.timestamp;
      if (route.hasFirstCall) return route.first.timestamp;
      if (route.sortedCheckpoints.isNotEmpty) {
        return route.sortedCheckpoints.last.timestamp;
      }
      return DateTime.fromMillisecondsSinceEpoch(0);
    }

    for (final route in routes) {
      final key = '${route.date}_${route.salesmanId}';
      final existing = routeByKey[key];
      if (existing == null || sortTime(route).isAfter(sortTime(existing))) {
        routeByKey[key] = route;
      }
    }

    return routeByKey;
  }

  List<_AgileExportRow> _buildRows({
    required Map<String, AppUser> teamById,
    required Map<String, SalesRoute> routeByKey,
    required Map<String, AgileTarget> targetsByKey,
    required Map<String, AgileSubmission> submissionsByKey,
  }) {
    final keys = <String>{
      ...routeByKey.keys,
      ...targetsByKey.keys,
      ...submissionsByKey.keys,
    };

    for (final salesmanId in teamById.keys) {
      final hasAnyKey = keys.any((key) => key.endsWith('_$salesmanId'));
      if (!hasAnyKey) {
        // Keep rows focused on dates that actually have inputs.
        continue;
      }
    }

    final orderedKeys = keys.toList()..sort();
    final rows = <_AgileExportRow>[];

    for (final key in orderedKeys) {
      final target = targetsByKey[key];
      final submission = submissionsByKey[key];
      final route = routeByKey[key];
      final salesmanId =
          target?.salesmanId ?? submission?.salesmanId ?? route?.salesmanId;

      if (salesmanId == null || salesmanId.isEmpty) {
        continue;
      }

      final salesman = teamById[salesmanId];
      final dateText = _dateFromDocKey(key);
      if (dateText == null) {
        continue;
      }

      final effectiveActuals = salesman != null
          ? SalesmanPerformanceHelper.resolveForDate(
              salesman: salesman,
              agileSubmission: submission,
              salesmanRoutes: route == null ? const [] : [route],
            )
          : null;

      rows.add(
        _AgileExportRow(
          date: dateText,
          salesmanId: salesmanId,
          salesmanEmail: salesman?.displaySalesmanCode ?? '',
          salesmanName: _displayName(salesman, fallback: salesmanId),
          firstCall: route != null && route.hasFirstCall
              ? _formatTime(route.first.timestamp)
              : '--',
          lastCall: route != null && route.hasLastCall
              ? _formatTime(route.last.timestamp)
              : '--',
          routeTotalCalls: route == null
              ? 0
              : (route.hasFirstCall ? 1 : 0) +
                    (route.hasLastCall ? 1 : 0) +
                    route.sortedCheckpoints.length,
          productiveCallsTarget: target?.productiveCallsTarget ?? 0,
          actualProductiveCalls:
              effectiveActuals?.productiveCalls ??
              (submission?.productiveCalls ?? 0),
          sttTarget: target?.sttTarget ?? 0.0,
          actualStt: effectiveActuals?.stt ?? (submission?.sttActual ?? 0.0),
        ),
      );
    }

    return rows;
  }

  Uint8List _buildWorkbook(
    List<_AgileExportRow> rows, {
    required String title,
  }) {
    final excel = Excel.createExcel();
    const sheetName = 'Agile';
    ExcelSheetStyler.renameOrCleanDefaultSheet(excel, sheetName);
    final sheet = excel[sheetName];

    // Row 0: Executive Title Banner (merged across all 13 columns below)
    sheet.appendRow([TextCellValue(title)]);

    // Row 1: Column Headers
    sheet.appendRow([
      TextCellValue('Date'),
      TextCellValue('Salesman ID'),
      TextCellValue('Salesman Code'),
      TextCellValue('Salesman Name'),
      TextCellValue('First Call'),
      TextCellValue('Last Call'),
      TextCellValue('Route Total Calls'),
      TextCellValue('Prod. Calls Target'),
      TextCellValue('Actual Prod. Calls'),
      TextCellValue('Prod. Calls %'),
      TextCellValue('STT Target'),
      TextCellValue('Actual STT'),
      TextCellValue('STT %'),
    ]);

    var sumRouteCalls = 0;
    var sumProdTarget = 0;
    var sumProdActual = 0;
    var sumSttTarget = 0.0;
    var sumSttActual = 0.0;

    for (final row in rows) {
      sumRouteCalls += row.routeTotalCalls;
      sumProdTarget += row.productiveCallsTarget;
      sumProdActual += row.actualProductiveCalls;
      sumSttTarget += row.sttTarget;
      sumSttActual += row.actualStt;

      final prodPct = row.productiveCallsTarget > 0
          ? '${((row.actualProductiveCalls / row.productiveCallsTarget) * 100).toStringAsFixed(1)}%'
          : '—';
      final sttPct = row.sttTarget > 0
          ? '${((row.actualStt / row.sttTarget) * 100).toStringAsFixed(1)}%'
          : '—';

      sheet.appendRow([
        TextCellValue(row.date),
        TextCellValue(row.salesmanId),
        TextCellValue(row.salesmanEmail),
        TextCellValue(row.salesmanName),
        TextCellValue(row.firstCall),
        TextCellValue(row.lastCall),
        IntCellValue(row.routeTotalCalls),
        IntCellValue(row.productiveCallsTarget),
        IntCellValue(row.actualProductiveCalls),
        TextCellValue(prodPct),
        DoubleCellValue(double.parse(row.sttTarget.toStringAsFixed(2))),
        DoubleCellValue(double.parse(row.actualStt.toStringAsFixed(2))),
        TextCellValue(sttPct),
      ]);
    }

    // Bottom Summary / Totals Row
    final totalProdPct = sumProdTarget > 0
        ? '${((sumProdActual / sumProdTarget) * 100).toStringAsFixed(1)}%'
        : '—';
    final totalSttPct = sumSttTarget > 0
        ? '${((sumSttActual / sumSttTarget) * 100).toStringAsFixed(1)}%'
        : '—';
    final totalRowIndex = sheet.rows.length;
    sheet.appendRow([
      TextCellValue('TOTAL (${rows.length} rows)'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      IntCellValue(sumRouteCalls),
      IntCellValue(sumProdTarget),
      IntCellValue(sumProdActual),
      TextCellValue(totalProdPct),
      DoubleCellValue(double.parse(sumSttTarget.toStringAsFixed(2))),
      DoubleCellValue(double.parse(sumSttActual.toStringAsFixed(2))),
      TextCellValue(totalSttPct),
    ]);

    ExcelSheetStyler.styleMergedBannerRow(
      sheet: sheet,
      rowIndex: 0,
      columnCount: 13,
      text: title,
      theme: ExcelSheetTheme.indigo,
      rowHeight: 30,
      fontSize: 12,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 13,
      headerRowIndex: 1,
      totalRowIndex: totalRowIndex,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {0, 2, 4, 5, 9, 12},
      rightAlignCols: const {6, 7, 8, 10, 11},
      boldCols: const {2, 3},
      customColWidths: const {
        0: 13,
        1: 22,
        2: 15,
        3: 24,
        4: 12,
        5: 12,
        6: 16,
        7: 17,
        8: 17,
        9: 14,
        10: 15,
        11: 15,
        12: 12,
      },
    );

    excel.setDefaultSheet(sheetName);
    final bytes = excel.encode();
    if (bytes == null) {
      throw StateError('Unable to generate Agile workbook.');
    }

    return Uint8List.fromList(bytes);
  }

  Future<String> _saveToDownloads(String fileName, Uint8List bytes) async {
    return saveExportFile(fileName, bytes);
  }

  String _formatRangeLabel(DateTime startDate, DateTime endDate) {
    final short = DateFormat('yyyyMMdd');
    final start = short.format(startDate);
    final end = short.format(endDate);
    return start == end ? start : '${start}_to_$end';
  }

  String _formatTime(DateTime dateTime) {
    return DateFormat('hh:mm a').format(dateTime);
  }

  String? _dateFromDocKey(String key) {
    final underscoreIndex = key.indexOf('_');
    if (underscoreIndex <= 0) return null;

    final rawDate = key.substring(0, underscoreIndex);
    try {
      final parsed = DateTime.parse(rawDate);
      return DateFormat('MM/dd/yyyy').format(parsed);
    } catch (_) {
      return null;
    }
  }

  String _displayName(AppUser? user, {String fallback = 'Unknown'}) {
    if (user == null) return fallback;
    final trimmedName = user.name?.trim() ?? '';
    if (trimmedName.isNotEmpty) return trimmedName;
    if (user.email.trim().isNotEmpty) return user.email.trim();
    return fallback;
  }

  String _sanitizeFileName(String name) {
    return name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  }
}

class _AgileExportRow {
  final String date;
  final String salesmanId;
  final String salesmanEmail;
  final String salesmanName;
  final String firstCall;
  final String lastCall;
  final int routeTotalCalls;
  final int productiveCallsTarget;
  final int actualProductiveCalls;
  final double sttTarget;
  final double actualStt;

  const _AgileExportRow({
    required this.date,
    required this.salesmanId,
    required this.salesmanEmail,
    required this.salesmanName,
    required this.firstCall,
    required this.lastCall,
    required this.routeTotalCalls,
    required this.productiveCallsTarget,
    required this.actualProductiveCalls,
    required this.sttTarget,
    required this.actualStt,
  });
}
