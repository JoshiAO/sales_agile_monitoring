import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

/// Builds and downloads a 3-sheet BI Analytics Excel workbook:
/// 1. `BI Summary` — All 12 KPIs + Top Cities, Barangays, and Customers
/// 2. `Weekly Grids` — Daily Sun–Sat First/Last Call, STT (Actual vs Target),
///    and Productive Calls (Actual vs Target) per salesman
/// 3. `Barangay Breakdown` — Barangay-level Sales, Productive Calls, Invoices,
///    and centroid GPS coordinates
class TransactionsAnalyticsExportService {
  static final DateFormat _dayHeaderFmt = DateFormat('EEE (MMM d)');
  static final DateFormat _timeFmt = DateFormat('h:mm a');

  static String _sanitizeSegment(String input) {
    final cleaned = input
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'analytics' : cleaned;
  }

  /// Generates `.xlsx` bytes directly (exposed for unit testing).
  static List<int> buildWorkbookBytes({
    required TransactionsAnalyticsSnapshot snapshot,
    required String weekLabel,
  }) {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const summaryName = 'BI Summary';
    final isDaily = snapshot.isSingleDay;
    final perfSheetName = isDaily ? 'Daily Performance' : 'Weekly Grids';
    const brgyName = 'Barangay Breakdown';

    if (defaultSheet != null && defaultSheet != summaryName) {
      excel.rename(defaultSheet, summaryName);
    }

    final summary = excel[summaryName];
    final grids = excel[perfSheetName];
    final brgy = excel[brgyName];

    // -------------------------------------------------------------------------
    // Sheet 1: BI Summary
    // -------------------------------------------------------------------------
    summary.appendRow([
      TextCellValue('Transactions BI Analytics Report'),
      TextCellValue(snapshot.scopeTitle),
    ]);
    summary.appendRow([
      TextCellValue('Period'),
      TextCellValue(weekLabel),
    ]);
    summary.appendRow([
      TextCellValue('Scope Detail'),
      TextCellValue(snapshot.scopeSubtitle),
    ]);
    summary.appendRow([TextCellValue('')]);

    final kpiHeaderRow = summary.rows.length;
    summary.appendRow([
      TextCellValue('KPI Metric'),
      TextCellValue('Value'),
      TextCellValue('Notes'),
    ]);
    if (isDaily) {
      summary.appendRow([
        TextCellValue('Total Daily Sales'),
        DoubleCellValue(snapshot.totalWeeklySales),
        TextCellValue('${snapshot.totalInvoices} invoice(s)'),
      ]);
      if (snapshot.grandTargetStt > 0 && snapshot.grandSttPct != null) {
        summary.appendRow([
          TextCellValue('Daily Sales vs Target'),
          TextCellValue('${snapshot.grandSttPct!.toStringAsFixed(1)}%'),
          TextCellValue(
            'Target PHP ${snapshot.grandTargetStt.toStringAsFixed(2)}',
          ),
        ]);
      } else {
        summary.appendRow([
          TextCellValue('Avg. Sales / Salesman'),
          DoubleCellValue(snapshot.averageSalesPerSalesman),
          TextCellValue(
            'Across ${snapshot.activeSalesmenWithActivity > 0 ? snapshot.activeSalesmenWithActivity : snapshot.salesmenCount} active salesman(s)',
          ),
        ]);
      }
      summary.appendRow([
        TextCellValue('Total Daily Customers'),
        IntCellValue(snapshot.totalWeeklyCustomers),
        TextCellValue('Unique purchasing customers (Daily Prod. Calls)'),
      ]);
      if (snapshot.grandTargetProdCalls > 0 &&
          snapshot.grandProdCallsPct != null) {
        summary.appendRow([
          TextCellValue('Daily Calls vs Target'),
          TextCellValue('${snapshot.grandProdCallsPct!.toStringAsFixed(1)}%'),
          TextCellValue('Target ${snapshot.grandTargetProdCalls} calls'),
        ]);
      } else {
        summary.appendRow([
          TextCellValue('Avg. Calls / Salesman'),
          DoubleCellValue(snapshot.averageCallsPerSalesman),
          TextCellValue(
            'Across ${snapshot.activeSalesmenWithActivity > 0 ? snapshot.activeSalesmenWithActivity : snapshot.salesmenCount} active salesman(s)',
          ),
        ]);
      }
    } else {
      summary.appendRow([
        TextCellValue('Total Weekly Sales'),
        DoubleCellValue(snapshot.totalWeeklySales),
        TextCellValue('${snapshot.totalInvoices} invoice(s)'),
      ]);
      summary.appendRow([
        TextCellValue('Average Daily Sales'),
        DoubleCellValue(snapshot.averageDailySales),
        TextCellValue(
          'Across ${snapshot.effectiveWorkingDays} working day(s) (max ${TransactionsAnalyticsService.maxWorkingDaysPerWeek})',
        ),
      ]);
      summary.appendRow([
        TextCellValue('Total Weekly Customers'),
        IntCellValue(snapshot.totalWeeklyCustomers),
        TextCellValue('Sum of daily unique customers (Prod. Calls)'),
      ]);
      summary.appendRow([
        TextCellValue('Average Daily Customers'),
        DoubleCellValue(snapshot.averageDailyCustomers),
        TextCellValue(
          'Across ${snapshot.effectiveWorkingDays} working day(s) (max ${TransactionsAnalyticsService.maxWorkingDaysPerWeek})',
        ),
      ]);
    }
    summary.appendRow([
      TextCellValue('Total SI Booklet Used'),
      IntCellValue(snapshot.totalSiBookletsUsed),
      TextCellValue('Distinct booklets matched in selected week'),
    ]);
    summary.appendRow([
      TextCellValue('Total Numbers of SI Page Used'),
      IntCellValue(snapshot.totalSiPagesUsed),
      TextCellValue(
        '${snapshot.assignedSiPages} assigned + ${snapshot.voidedSiPages} voided',
      ),
    ]);
    summary.appendRow([
      TextCellValue('Highest City'),
      TextCellValue(snapshot.highestCity?.city ?? 'N/A'),
      DoubleCellValue(snapshot.highestCity?.totalSales ?? 0.0),
    ]);
    summary.appendRow([
      TextCellValue('Highest Barangay'),
      TextCellValue(snapshot.highestBarangay?.displayLabel ?? 'N/A'),
      DoubleCellValue(snapshot.highestBarangay?.totalSales ?? 0.0),
    ]);
    summary.appendRow([
      TextCellValue('Highest Customer'),
      TextCellValue(snapshot.highestCustomer?.customerName ?? 'N/A'),
      DoubleCellValue(snapshot.highestCustomer?.totalSales ?? 0.0),
    ]);
    final kpiLastRow = summary.rows.length - 1;

    summary.appendRow([TextCellValue('')]);
    final citiesHeaderRow = summary.rows.length;
    summary.appendRow([
      TextCellValue('Top Cities'),
      TextCellValue('Sales'),
      TextCellValue('Prod. Calls'),
      TextCellValue('Invoices'),
    ]);
    for (final c in snapshot.cityRankings.take(15)) {
      summary.appendRow([
        TextCellValue(c.city),
        DoubleCellValue(c.totalSales),
        IntCellValue(c.productiveCalls),
        IntCellValue(c.invoiceCount),
      ]);
    }
    final citiesLastRow = summary.rows.length - 1;

    summary.appendRow([TextCellValue('')]);
    final customersHeaderRow = summary.rows.length;
    summary.appendRow([
      TextCellValue('Top Customers'),
      TextCellValue('City'),
      TextCellValue('Barangay'),
      TextCellValue('Sales'),
      TextCellValue('Invoices'),
    ]);
    for (final c in snapshot.customerRankings.take(25)) {
      summary.appendRow([
        TextCellValue(c.customerName),
        TextCellValue(c.city),
        TextCellValue(c.barangay),
        DoubleCellValue(c.totalSales),
        IntCellValue(c.invoiceCount),
      ]);
    }
    final customersLastRow = summary.rows.length - 1;

    // Style Sheet 1: BI Summary
    ExcelSheetStyler.styleMergedBannerRow(
      sheet: summary,
      rowIndex: 0,
      columnCount: 5,
      text: 'Transactions BI Analytics Report — ${snapshot.scopeTitle}',
      theme: ExcelSheetTheme.indigo,
      rowHeight: 30,
      fontSize: 12,
    );
    ExcelSheetStyler.styleMetaRow(
      sheet: summary,
      rowIndex: 1,
      columnCount: 5,
      theme: ExcelSheetTheme.indigo,
      boldCols: const {0},
    );
    ExcelSheetStyler.styleMetaRow(
      sheet: summary,
      rowIndex: 2,
      columnCount: 5,
      theme: ExcelSheetTheme.indigo,
      boldCols: const {0},
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: summary,
      columnCount: 3,
      headerRowIndex: kpiHeaderRow,
      lastDataRowIndex: kpiLastRow,
      theme: ExcelSheetTheme.indigo,
      rightAlignCols: const {1},
      boldCols: const {0, 1},
      autoFitColumns: false,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: summary,
      columnCount: 4,
      headerRowIndex: citiesHeaderRow,
      lastDataRowIndex: citiesLastRow,
      theme: ExcelSheetTheme.teal,
      rightAlignCols: const {1, 2, 3},
      boldCols: const {0},
      autoFitColumns: false,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: summary,
      columnCount: 5,
      headerRowIndex: customersHeaderRow,
      lastDataRowIndex: customersLastRow,
      theme: ExcelSheetTheme.slateBlue,
      rightAlignCols: const {3, 4},
      boldCols: const {0},
      autoFitColumns: false,
    );
    ExcelSheetStyler.autoSizeColumns(
      sheet: summary,
      columnCount: 5,
      startRowIndex: 1,
      customWidths: const {0: 32, 1: 24, 2: 36, 3: 18, 4: 14},
    );

    // -------------------------------------------------------------------------
    // Sheet 2: Daily Performance (Single Day) OR Weekly Grids (7 Days)
    // -------------------------------------------------------------------------
    if (isDaily) {
      grids.appendRow([
        TextCellValue('DAILY SALESMAN PERFORMANCE ($weekLabel)'),
      ]);
      grids.appendRow([
        TextCellValue('Salesman'),
        TextCellValue('First Call'),
        TextCellValue('Last Call'),
        TextCellValue('Actual Prod. Calls'),
        TextCellValue('Target Prod. Calls'),
        TextCellValue('Prod. %'),
        TextCellValue('Actual STT'),
        TextCellValue('Target STT'),
        TextCellValue('STT %'),
        TextCellValue('Invoices'),
      ]);

      for (final row in snapshot.salesmanRows) {
        final dayCell = row.days.isNotEmpty ? row.days.first : null;
        final fcText = (dayCell != null && dayCell.firstCallTime != null)
            ? _timeFmt.format(dayCell.firstCallTime!.toLocal())
            : (dayCell?.hasFirstCall == true ? 'Done' : '—');
        final lcText = (dayCell != null &&
                dayCell.hasLastCall &&
                dayCell.lastCallTime != null)
            ? _timeFmt.format(dayCell.lastCallTime!.toLocal())
            : (dayCell?.hasFirstCall == true ? 'Pending' : '—');

        grids.appendRow([
          TextCellValue(row.salesmanLabel),
          TextCellValue(fcText),
          TextCellValue(lcText),
          IntCellValue(row.totalActualProdCalls),
          IntCellValue(row.totalTargetProdCalls),
          TextCellValue(
            row.weeklyProdCallsPct != null
                ? '${row.weeklyProdCallsPct!.toStringAsFixed(1)}%'
                : '—',
          ),
          DoubleCellValue(row.totalActualStt),
          DoubleCellValue(row.totalTargetStt),
          TextCellValue(
            row.weeklySttPct != null
                ? '${row.weeklySttPct!.toStringAsFixed(1)}%'
                : '—',
          ),
          IntCellValue(row.totalInvoices),
        ]);
      }

      int? totalRowIndex;
      if (snapshot.salesmanRows.length > 1) {
        totalRowIndex = grids.rows.length;
        final completedCount = snapshot.salesmanRows
            .where(
              (r) =>
                  r.days.isNotEmpty &&
                  r.days.first.hasFirstCall &&
                  r.days.first.hasLastCall,
            )
            .length;
        grids.appendRow([
          TextCellValue('TOTAL (${snapshot.salesmanRows.length} salesmen)'),
          TextCellValue('$completedCount completed'),
          TextCellValue(''),
          IntCellValue(snapshot.grandActualProdCalls),
          IntCellValue(snapshot.grandTargetProdCalls),
          TextCellValue(
            snapshot.grandProdCallsPct != null
                ? '${snapshot.grandProdCallsPct!.toStringAsFixed(1)}%'
                : '—',
          ),
          DoubleCellValue(snapshot.grandActualStt),
          DoubleCellValue(snapshot.grandTargetStt),
          TextCellValue(
            snapshot.grandSttPct != null
                ? '${snapshot.grandSttPct!.toStringAsFixed(1)}%'
                : '—',
          ),
          IntCellValue(snapshot.totalInvoices),
        ]);
      }

      ExcelSheetStyler.styleMergedBannerRow(
        sheet: grids,
        rowIndex: 0,
        columnCount: 10,
        text: 'DAILY SALESMAN PERFORMANCE ($weekLabel)',
        theme: ExcelSheetTheme.teal,
        rowHeight: 28,
        fontSize: 12,
      );
      ExcelSheetStyler.styleTableSheet(
        sheet: grids,
        columnCount: 10,
        headerRowIndex: 1,
        totalRowIndex: totalRowIndex,
        theme: ExcelSheetTheme.teal,
        centerAlignCols: const {1, 2, 5, 8},
        rightAlignCols: const {3, 4, 6, 7, 9},
        boldCols: const {0, 6},
        customColWidths: const {
          0: 26,
          1: 14,
          2: 14,
          3: 17,
          4: 17,
          5: 12,
          6: 16,
          7: 16,
          8: 12,
          9: 11,
        },
      );
    } else {
    final dayHeaders = snapshot.weekDays.map((d) => _dayHeaderFmt.format(d)).toList();
    final dayCount = dayHeaders.length;
    final dayColIndices = {for (var i = 0; i < dayCount; i++) i + 1};

    // Section A: First Call & Last Call
    final secATitleRow = grids.rows.length;
    grids.appendRow([TextCellValue('FIRST CALL & LAST CALL ($weekLabel)')]);
    final secAHeaderRow = grids.rows.length;
    grids.appendRow([
      TextCellValue('Salesman'),
      for (final h in dayHeaders) TextCellValue(h),
      TextCellValue('Completed (/${TransactionsAnalyticsService.maxWorkingDaysPerWeek})'),
    ]);
    for (final row in snapshot.salesmanRows) {
      grids.appendRow([
        TextCellValue(row.salesmanLabel),
        for (final cell in row.days)
          TextCellValue(_formatCallCell(cell)),
        TextCellValue(
          '${row.completedCallDays} / ${TransactionsAnalyticsService.maxWorkingDaysPerWeek}',
        ),
      ]);
    }
    final secALastRow = grids.rows.length - 1;

    grids.appendRow([TextCellValue('')]);

    // Section B: STT (Actual vs Target)
    final secBTitleRow = grids.rows.length;
    grids.appendRow([TextCellValue('STT — ACTUAL / TARGET ($weekLabel)')]);
    final secBHeaderRow = grids.rows.length;
    grids.appendRow([
      TextCellValue('Salesman'),
      for (final h in dayHeaders) TextCellValue(h),
      TextCellValue('Weekly Actual STT'),
      TextCellValue('Weekly Target STT'),
      TextCellValue('Achievement %'),
    ]);
    for (final row in snapshot.salesmanRows) {
      grids.appendRow([
        TextCellValue(row.salesmanLabel),
        for (final cell in row.days)
          TextCellValue(_formatSttCell(cell)),
        DoubleCellValue(row.totalActualStt),
        DoubleCellValue(row.totalTargetStt),
        TextCellValue(
          row.weeklySttPct != null
              ? '${row.weeklySttPct!.toStringAsFixed(1)}%'
              : '—',
        ),
      ]);
    }
    final secBLastRow = grids.rows.length - 1;

    grids.appendRow([TextCellValue('')]);

    // Section C: Productive Calls (Actual vs Target)
    final secCTitleRow = grids.rows.length;
    grids.appendRow([TextCellValue('PRODUCTIVE CALLS — ACTUAL / TARGET ($weekLabel)')]);
    final secCHeaderRow = grids.rows.length;
    grids.appendRow([
      TextCellValue('Salesman'),
      for (final h in dayHeaders) TextCellValue(h),
      TextCellValue('Weekly Actual Prod.'),
      TextCellValue('Weekly Target Prod.'),
      TextCellValue('Achievement %'),
    ]);
    for (final row in snapshot.salesmanRows) {
      grids.appendRow([
        TextCellValue(row.salesmanLabel),
        for (final cell in row.days)
          TextCellValue(_formatProdCell(cell)),
        IntCellValue(row.totalActualProdCalls),
        IntCellValue(row.totalTargetProdCalls),
        TextCellValue(
          row.weeklyProdCallsPct != null
              ? '${row.weeklyProdCallsPct!.toStringAsFixed(1)}%'
              : '—',
        ),
      ]);
    }
    final secCLastRow = grids.rows.length - 1;

    final secACols = 2 + dayCount;
    final secBCCols = 4 + dayCount;
    ExcelSheetStyler.styleSectionHeaderRow(
      sheet: grids,
      rowIndex: secATitleRow,
      columnCount: secACols,
      theme: ExcelSheetTheme.slateBlue,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: grids,
      columnCount: secACols,
      headerRowIndex: secAHeaderRow,
      lastDataRowIndex: secALastRow,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: {...dayColIndices, dayCount + 1},
      boldCols: const {0},
      autoFitColumns: false,
    );
    ExcelSheetStyler.styleSectionHeaderRow(
      sheet: grids,
      rowIndex: secBTitleRow,
      columnCount: secBCCols,
      theme: ExcelSheetTheme.teal,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: grids,
      columnCount: secBCCols,
      headerRowIndex: secBHeaderRow,
      lastDataRowIndex: secBLastRow,
      theme: ExcelSheetTheme.teal,
      centerAlignCols: {...dayColIndices, dayCount + 3},
      rightAlignCols: {dayCount + 1, dayCount + 2},
      boldCols: {0, dayCount + 1, dayCount + 3},
      autoFitColumns: false,
    );
    ExcelSheetStyler.styleSectionHeaderRow(
      sheet: grids,
      rowIndex: secCTitleRow,
      columnCount: secBCCols,
      theme: ExcelSheetTheme.indigo,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: grids,
      columnCount: secBCCols,
      headerRowIndex: secCHeaderRow,
      lastDataRowIndex: secCLastRow,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: {...dayColIndices, dayCount + 3},
      rightAlignCols: {dayCount + 1, dayCount + 2},
      boldCols: {0, dayCount + 1, dayCount + 3},
      autoFitColumns: false,
    );
    final gridWidths = <int, double>{
      0: 26,
      for (var i = 0; i < dayCount; i++) i + 1: 20,
      dayCount + 1: 18,
      dayCount + 2: 18,
      dayCount + 3: 15,
    };
    ExcelSheetStyler.autoSizeColumns(
      sheet: grids,
      columnCount: secBCCols,
      startRowIndex: 1,
      customWidths: gridWidths,
    );
    }

    // -------------------------------------------------------------------------
    // Sheet 3: Barangay Breakdown
    // -------------------------------------------------------------------------
    brgy.appendRow([
      TextCellValue('Sales Rank'),
      TextCellValue('Prod. Calls Rank'),
      TextCellValue('Barangay'),
      TextCellValue('City / Municipality'),
      TextCellValue('Total Sales'),
      TextCellValue('Productive Calls'),
      TextCellValue('Invoices'),
      TextCellValue('Geo Pins'),
      TextCellValue('Centroid Lat'),
      TextCellValue('Centroid Lon'),
    ]);
    for (final h in snapshot.barangayHotspots) {
      brgy.appendRow([
        IntCellValue(h.salesRank),
        IntCellValue(h.prodCallsRank),
        TextCellValue(h.barangay),
        TextCellValue(h.city),
        DoubleCellValue(h.totalSales),
        IntCellValue(h.productiveCalls),
        IntCellValue(h.invoiceCount),
        IntCellValue(h.geoPinCount),
        h.centroidLat != null
            ? DoubleCellValue(h.centroidLat!)
            : TextCellValue(''),
        h.centroidLon != null
            ? DoubleCellValue(h.centroidLon!)
            : TextCellValue(''),
      ]);
    }
    ExcelSheetStyler.styleTableSheet(
      sheet: brgy,
      columnCount: 10,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: const {0, 1},
      rightAlignCols: const {4, 5, 6, 7, 8, 9},
      boldCols: const {2, 4},
      customColWidths: const {
        0: 12,
        1: 16,
        2: 24,
        3: 24,
        4: 16,
        5: 16,
        6: 12,
        7: 11,
        8: 14,
        9: 14,
      },
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to encode BI Analytics workbook.');
    }
    return encoded;
  }

  /// Triggers an instant browser `.xlsx` download on Web.
  static String downloadAnalyticsExcel({
    required TransactionsAnalyticsSnapshot snapshot,
    required String weekLabel,
  }) {
    final safeScope = _sanitizeSegment(snapshot.scopeTitle);
    final safeWeek = _sanitizeSegment(weekLabel);
    final fileName = '${safeScope}_BI_Analytics_$safeWeek.xlsx';
    final bytes = buildWorkbookBytes(snapshot: snapshot, weekLabel: weekLabel);
    if (kIsWeb) {
      downloadFile(fileName, bytes);
    }
    return fileName;
  }

  static String _formatCallCell(AnalyticsDayCell c) {
    if (c.isFuture) return '—';
    if (!c.hasFirstCall && !c.hasLastCall) return 'No Calls';
    final first = c.firstCallTime != null ? _timeFmt.format(c.firstCallTime!.toLocal()) : '—';
    final last = c.hasLastCall && c.lastCallTime != null
        ? _timeFmt.format(c.lastCallTime!.toLocal())
        : 'Pending';
    return '$first / $last';
  }

  static String _formatSttCell(AnalyticsDayCell c) {
    if (c.isFuture) return '—';
    final actual = c.actualStt.toStringAsFixed(2);
    if (c.targetStt > 0) {
      return '$actual / ${c.targetStt.toStringAsFixed(2)}';
    }
    return actual;
  }

  static String _formatProdCell(AnalyticsDayCell c) {
    if (c.isFuture) return '—';
    if (c.targetProdCalls > 0) {
      return '${c.actualProdCalls} / ${c.targetProdCalls}';
    }
    return '${c.actualProdCalls}';
  }
}

