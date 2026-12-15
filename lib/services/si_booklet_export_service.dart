import 'dart:io';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

class SalesmanSiBookletExportRecord {
  final AppUser salesman;
  final SalesmanSiBookletState state;

  const SalesmanSiBookletExportRecord({
    required this.salesman,
    required this.state,
  });
}

class SiBookletExportResult {
  final String fileName;
  final String savedPath;
  final int subRangeCount;
  final int bookletCount;
  final int voidCount;

  const SiBookletExportResult({
    required this.fileName,
    required this.savedPath,
    required this.subRangeCount,
    required this.bookletCount,
    required this.voidCount,
  });
}

/// Builds and downloads a 3-sheet Excel workbook for SI Booklet tracking:
/// 1. `Sub-Ranges` — 1 row per physical release / retrieval cycle
/// 2. `Booklet Summary` — 1 row per physical booklet
/// 3. `Voided SIs` — audit log of voided SI numbers within the selected date range
class SiBookletExportService {
  static final DateFormat _dateOnlyFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _dateTimeFmt = DateFormat('yyyy-MM-dd HH:mm');

  static DateTime _dayOnly(DateTime dt) {
    final local = dt.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static String _salesmanLabel(AppUser user) {
    final name = user.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    return user.email;
  }

  static String _sanitizeSegment(String input) {
    final cleaned = input
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'salesmen' : cleaned;
  }

  static String _statusLabel(SiBookletStatus status) {
    switch (status) {
      case SiBookletStatus.unused:
        return 'Unused';
      case SiBookletStatus.active:
        return 'In Use';
      case SiBookletStatus.retrieved:
        return 'Retrieved';
      case SiBookletStatus.exhausted:
        return 'Exhausted';
    }
  }

  /// Returns `true` when a sub-range overlaps or falls within `[startDay..endDay]`:
  /// - Release Date falls inside `[startDay..endDay]`, OR
  /// - Retrieval Date falls inside `[startDay..endDay]`, OR
  /// - Still active/open (`retrievedDate == null`) and released on/before `endDay`, OR
  /// - Spans across `[startDay..endDay]` (`released <= startDay && retrieved >= endDay`).
  static bool subRangeMatchesDateWindow({
    required DateTime releasedDate,
    DateTime? retrievedDate,
    required DateTime startDay,
    required DateTime endDay,
  }) {
    final rel = _dayOnly(releasedDate);
    final ret = retrievedDate == null ? null : _dayOnly(retrievedDate);

    final relInRange = !rel.isBefore(startDay) && !rel.isAfter(endDay);
    if (relInRange) return true;

    if (ret != null) {
      final retInRange = !ret.isBefore(startDay) && !ret.isAfter(endDay);
      if (retInRange) return true;
      // Spans across the window
      if (!rel.isAfter(startDay) && !ret.isBefore(endDay)) return true;
      return false;
    }

    // Still open/active cycle released before or on endDay
    return !rel.isAfter(endDay);
  }

  /// Builds the 3-sheet `.xlsx` bytes and counts (exposed for unit testing).
  ({
    List<int> bytes,
    int subRangeCount,
    int bookletCount,
    int voidCount,
  }) buildWorkbook({
    required List<SalesmanSiBookletExportRecord> records,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    final startDay = _dayOnly(startDate);
    final endDay = _dayOnly(endDate);

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const subRangesSheetName = 'Sub-Ranges';
    const summarySheetName = 'Booklet Summary';
    const voidsSheetName = 'Voided SIs';

    if (defaultSheet != null && defaultSheet != subRangesSheetName) {
      excel.rename(defaultSheet, subRangesSheetName);
    }

    final subRangesSheet = excel[subRangesSheetName];
    final summarySheet = excel[summarySheetName];
    final voidsSheet = excel[voidsSheetName];

    subRangesSheet.appendRow([
      TextCellValue('Salesman Name'),
      TextCellValue('Salesman Code'),
      TextCellValue('Booklet Range'),
      TextCellValue('Cycle #'),
      TextCellValue('Sub-Range Start'),
      TextCellValue('Sub-Range End'),
      TextCellValue('Used Pages'),
      TextCellValue('Release / Re-Release Date'),
      TextCellValue('Retrieval Date'),
      TextCellValue('Cycle Status'),
      TextCellValue('Released By'),
      TextCellValue('Retrieved By'),
      TextCellValue('Notes'),
    ]);

    summarySheet.appendRow([
      TextCellValue('Salesman Name'),
      TextCellValue('Salesman Code'),
      TextCellValue('Booklet Range'),
      TextCellValue('First Page'),
      TextCellValue('Last Page'),
      TextCellValue('Total Pages'),
      TextCellValue('Used Pages'),
      TextCellValue('Upcoming Remaining'),
      TextCellValue('Released Gaps Count'),
      TextCellValue('Released Gap SIs'),
      TextCellValue('Current Status'),
      TextCellValue('Next Auto SI'),
      TextCellValue('Initial Release Date'),
      TextCellValue('Latest Retrieval Date'),
      TextCellValue('Cycles'),
      TextCellValue('Voided Count'),
    ]);

    voidsSheet.appendRow([
      TextCellValue('Voided Date/Time'),
      TextCellValue('Salesman Name'),
      TextCellValue('Salesman Code'),
      TextCellValue('SI Number'),
      TextCellValue('Page No'),
      TextCellValue('Invoice Code'),
      TextCellValue('Booklet Range'),
      TextCellValue('Reason'),
      TextCellValue('Voided By'),
      TextCellValue('Role'),
    ]);

    final sortedRecords = List<SalesmanSiBookletExportRecord>.from(records)
      ..sort(
        (a, b) => _salesmanLabel(a.salesman).toLowerCase().compareTo(
          _salesmanLabel(b.salesman).toLowerCase(),
        ),
      );

    var subRangeRows = 0;
    var bookletRows = 0;
    var voidRows = 0;

    for (final rec in sortedRecords) {
      final name = _salesmanLabel(rec.salesman);
      final email = rec.salesman.displaySalesmanCode;
      final bookletsById = {for (final b in rec.state.booklets) b.id: b};

      for (final b in rec.state.sortedBooklets) {
        final effectiveSubRanges = b.subRanges.isNotEmpty
            ? b.subRanges
            : [
                SiBookletSubRange(
                  id: 'legacy_${b.id}',
                  startNumber: b.startNumber,
                  endNumber: b.isExhausted ? b.endNumber : null,
                  releasedDate: b.createdAt,
                  retrievedDate: null,
                  releasedBy: b.createdBy,
                  releasedByName: b.createdByName,
                ),
              ];

        var bookletMatched = false;
        for (var ci = 0; ci < effectiveSubRanges.length; ci++) {
          final sub = effectiveSubRanges[ci];
          final matches = subRangeMatchesDateWindow(
            releasedDate: sub.releasedDate,
            retrievedDate: sub.retrievedDate,
            startDay: startDay,
            endDay: endDay,
          );
          if (!matches) continue;

          bookletMatched = true;
          subRangeRows++;

          final usedPages = sub.usedPagesCount(b.nextNumber, b.endNumber);
          String endCell;
          if (sub.isRetrieved) {
            endCell = sub.endNumber != null
                ? b.formatValue(sub.endNumber!)
                : 'None used';
          } else {
            final lastUsed = b.lastUsedNumber;
            endCell = (lastUsed != null && lastUsed >= sub.startNumber)
                ? '${b.formatValue(lastUsed)} (ongoing)'
                : '(ongoing)';
          }

          subRangesSheet.appendRow([
            TextCellValue(name),
            TextCellValue(email),
            TextCellValue(b.rangeLabel),
            IntCellValue(ci + 1),
            TextCellValue(sub.startFormatted(b.padWidth)),
            TextCellValue(endCell),
            IntCellValue(usedPages),
            TextCellValue(_dateOnlyFmt.format(sub.releasedDate.toLocal())),
            TextCellValue(
              sub.retrievedDate != null
                  ? _dateOnlyFmt.format(sub.retrievedDate!.toLocal())
                  : '',
            ),
            TextCellValue(sub.isRetrieved ? 'Retrieved' : 'Active'),
            TextCellValue(sub.releasedByName ?? sub.releasedBy ?? ''),
            TextCellValue(sub.retrievedByName ?? sub.retrievedBy ?? ''),
            TextCellValue(sub.notes ?? ''),
          ]);
        }

        if (!bookletMatched) continue;
        bookletRows++;

        final voidCountForBooklet = rec.state.recentVoids
            .where((v) => v.bookletId == b.id || b.containsNumber(v.numericValue))
            .length;

        summarySheet.appendRow([
          TextCellValue(name),
          TextCellValue(email),
          TextCellValue(b.rangeLabel),
          TextCellValue(b.startFormatted),
          TextCellValue(b.endFormatted),
          IntCellValue(b.totalPages),
          IntCellValue(b.usedPages),
          IntCellValue(b.upcomingRemainingPages),
          IntCellValue(b.releasedNumbers.length),
          TextCellValue(b.releasedNumbersFormatted.join(', ')),
          TextCellValue(_statusLabel(b.status)),
          TextCellValue(b.nextFormatted ?? ''),
          TextCellValue(_dateOnlyFmt.format(b.initialReleaseDate.toLocal())),
          TextCellValue(
            b.latestRetrievalDate != null
                ? _dateOnlyFmt.format(b.latestRetrievalDate!.toLocal())
                : '',
          ),
          IntCellValue(effectiveSubRanges.length),
          IntCellValue(voidCountForBooklet),
        ]);
      }

      final sortedVoids = List<SiVoidEntry>.from(rec.state.recentVoids)
        ..sort((a, b) => a.voidedAt.compareTo(b.voidedAt));

      for (final v in sortedVoids) {
        final voidDay = _dayOnly(v.voidedAt);
        if (voidDay.isBefore(startDay) || voidDay.isAfter(endDay)) {
          continue;
        }
        voidRows++;
        final owningBooklet = (v.bookletId != null ? bookletsById[v.bookletId] : null) ??
            rec.state.booklets
                .where((b) => b.containsNumber(v.numericValue))
                .firstOrNull;
        voidsSheet.appendRow([
          TextCellValue(_dateTimeFmt.format(v.voidedAt.toLocal())),
          TextCellValue(name),
          TextCellValue(email),
          TextCellValue(v.siNumber),
          IntCellValue(v.pageNo),
          TextCellValue(v.invoiceCode ?? ''),
          TextCellValue(owningBooklet?.rangeLabel ?? ''),
          TextCellValue(v.reason ?? ''),
          TextCellValue(v.voidedByName ?? v.voidedBy ?? ''),
          TextCellValue(v.voidedByRole ?? ''),
        ]);
      }
    }

    ExcelSheetStyler.styleTableSheet(
      sheet: subRangesSheet,
      columnCount: 13,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: const {1, 2, 3, 4, 5, 7, 8, 9},
      rightAlignCols: const {6},
      boldCols: const {0, 2},
      statusCols: const {9},
      customColWidths: const {
        0: 24,
        1: 15,
        2: 18,
        3: 9,
        4: 16,
        5: 16,
        6: 12,
        7: 22,
        8: 16,
        9: 14,
        10: 20,
        11: 20,
        12: 28,
      },
    );

    ExcelSheetStyler.styleTableSheet(
      sheet: summarySheet,
      columnCount: 16,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.teal,
      centerAlignCols: const {1, 2, 3, 4, 10, 11, 12, 13},
      rightAlignCols: const {5, 6, 7, 8, 14, 15},
      boldCols: const {0, 2},
      statusCols: const {10},
      customColWidths: const {
        0: 24,
        1: 15,
        2: 18,
        3: 13,
        4: 13,
        5: 12,
        6: 12,
        7: 18,
        8: 18,
        9: 24,
        10: 15,
        11: 14,
        12: 18,
        13: 18,
        14: 10,
        15: 13,
      },
    );

    ExcelSheetStyler.styleTableSheet(
      sheet: voidsSheet,
      columnCount: 10,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.rose,
      centerAlignCols: const {0, 2, 3, 4, 5, 6, 9},
      boldCols: const {3},
      customColWidths: const {
        0: 20,
        1: 24,
        2: 15,
        3: 14,
        4: 10,
        5: 18,
        6: 18,
        7: 30,
        8: 20,
        9: 14,
      },
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to encode SI Booklets Excel workbook.');
    }

    return (
      bytes: encoded,
      subRangeCount: subRangeRows,
      bookletCount: bookletRows,
      voidCount: voidRows,
    );
  }

  /// Generates and downloads/saves the 3-sheet SI Booklets Excel workbook.
  Future<SiBookletExportResult> exportToExcel({
    required List<SalesmanSiBookletExportRecord> records,
    required DateTime startDate,
    required DateTime endDate,
    required String filePrefix,
  }) async {
    final built = buildWorkbook(
      records: records,
      startDate: startDate,
      endDate: endDate,
    );

    final startStr = _dateOnlyFmt.format(startDate);
    final endStr = _dateOnlyFmt.format(endDate);
    final rangeTag = startStr == endStr ? startStr : '${startStr}_to_$endStr';
    final fileName = 'si_booklets_${_sanitizeSegment(filePrefix)}_$rangeTag.xlsx';

    if (kIsWeb) {
      downloadFile(fileName, built.bytes);
      return SiBookletExportResult(
        fileName: fileName,
        savedPath: 'Browser download: $fileName',
        subRangeCount: built.subRangeCount,
        bookletCount: built.bookletCount,
        voidCount: built.voidCount,
      );
    }

    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(built.bytes, flush: true);

    return SiBookletExportResult(
      fileName: fileName,
      savedPath: file.path,
      subRangeCount: built.subRangeCount,
      bookletCount: built.bookletCount,
      voidCount: built.voidCount,
    );
  }
}

