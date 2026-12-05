import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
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
    const gridsName = 'Weekly Grids';
    const brgyName = 'Barangay Breakdown';

    if (defaultSheet != null && defaultSheet != summaryName) {
      excel.rename(defaultSheet, summaryName);
    }

    final summary = excel[summaryName];
    final grids = excel[gridsName];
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

    summary.appendRow([
      TextCellValue('KPI Metric'),
      TextCellValue('Value'),
      TextCellValue('Notes'),
    ]);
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

    summary.appendRow([TextCellValue('')]);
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

    summary.appendRow([TextCellValue('')]);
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

    // -------------------------------------------------------------------------
    // Sheet 2: Weekly Grids (First/Last Call, STT, Productive Calls)
    // -------------------------------------------------------------------------
    final dayHeaders = snapshot.weekDays.map((d) => _dayHeaderFmt.format(d)).toList();

    // Section A: First Call & Last Call
    grids.appendRow([TextCellValue('FIRST CALL & LAST CALL ($weekLabel)')]);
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

    grids.appendRow([TextCellValue('')]);

    // Section B: STT (Actual vs Target)
    grids.appendRow([TextCellValue('STT — ACTUAL / TARGET ($weekLabel)')]);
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

    grids.appendRow([TextCellValue('')]);

    // Section C: Productive Calls (Actual vs Target)
    grids.appendRow([TextCellValue('PRODUCTIVE CALLS — ACTUAL / TARGET ($weekLabel)')]);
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

