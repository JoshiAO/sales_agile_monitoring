import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

/// Builds a GC-ready Landscape A4 BI Analytics PDF report containing:
/// - Branded header (App/Company title + Scope Name without email + Week Range)
/// - 3-column Executive Band (Left 2x3 KPIs, Center Map Analysis snapshot + Top-3
///   Barangay legend, Right 2x3 Highlights)
/// - Auto-paginated Weekly Grids (First/Last Call with X / 6 Completed, STT
///   Actual vs Target, and Productive Calls Actual vs Target)
/// - Subtle Sales Agile Monitoring footer with timestamp and page numbers.
class TransactionsAnalyticsPdfService {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00');
  static final NumberFormat _compactMoneyFmt = NumberFormat('#,##0');
  static final DateFormat _dayHeaderFmt = DateFormat('EEE\nMMM d');
  static final DateFormat _timeFmt = DateFormat('h:mm a');
  static final DateFormat _generatedFmt = DateFormat('MMM d, yyyy h:mm a');

  // Brand & status palette (matches the Web BI dashboard)
  static const PdfColor _tealPrimary = PdfColor.fromInt(0xFF0F766E);
  static const PdfColor _tealDark = PdfColor.fromInt(0xFF115E59);
  static const PdfColor _tealSoft = PdfColor.fromInt(0xFFE6F4F1);
  static const PdfColor _indigo = PdfColor.fromInt(0xFF4338CA);
  static const PdfColor _orange = PdfColor.fromInt(0xFFC2410C);
  static const PdfColor _purple = PdfColor.fromInt(0xFF7E22CE);
  static const PdfColor _border = PdfColor.fromInt(0xFFD1D5DB);
  static const PdfColor _headerBg = PdfColor.fromInt(0xFFF3F4F6);
  static const PdfColor _textDark = PdfColor.fromInt(0xFF111827);
  static const PdfColor _textMuted = PdfColor.fromInt(0xFF4B5563);

  static const PdfColor _greenBg = PdfColor.fromInt(0xFFE6F4EA);
  static const PdfColor _greenFg = PdfColor.fromInt(0xFF137333);
  static const PdfColor _amberBg = PdfColor.fromInt(0xFFFEF7E0);
  static const PdfColor _amberFg = PdfColor.fromInt(0xFFB06000);
  static const PdfColor _redBg = PdfColor.fromInt(0xFFFCE8E6);
  static const PdfColor _redFg = PdfColor.fromInt(0xFFC5221F);
  static const PdfColor _futureBg = PdfColor.fromInt(0xFFF9FAFB);

  static String _sanitizeSegment(String input) {
    final cleaned = input
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'analytics' : cleaned;
  }

  static String _php(double value, {bool compact = false}) {
    if (compact) {
      if (value >= 1000000) {
        return 'PHP ${(value / 1000000).toStringAsFixed(2)}M';
      }
      if (value >= 10000) {
        return 'PHP ${(value / 1000).toStringAsFixed(1)}k';
      }
      return 'PHP ${_compactMoneyFmt.format(value)}';
    }
    return 'PHP ${_moneyFmt.format(value)}';
  }

  static String _safeAscii(String input) {
    // Strip non-ASCII glyphs (e.g. peso sign or smart bullets) so built-in
    // PDF Helvetica never renders missing-glyph boxes.
    return input
        .replaceAll('₱', 'PHP ')
        .replaceAll('•', '|')
        .replaceAll('—', '-')
        .replaceAll('–', '-')
        .replaceAll(RegExp(r'[^\x20-\x7E\n]'), '');
  }

  /// Generates Landscape A4 PDF bytes (pure Dart; testable without Flutter UI).
  static Future<Uint8List> buildPdfBytes({
    required TransactionsAnalyticsSnapshot snapshot,
    required String weekLabel,
    String brandTitle = 'Sales Agile Monitoring',
    String? companyTag,
    Uint8List? mapImageBytes,
    bool mapBySales = true,
    DateTime? generatedAt,
  }) async {
    final now = generatedAt ?? DateTime.now();
    final pdf = pw.Document(
      title: 'Transactions BI Analytics - ${_safeAscii(snapshot.scopeTitle)}',
      author: _safeAscii(brandTitle),
    );

    final pw.MemoryImage? mapImg =
        (mapImageBytes != null && mapImageBytes.isNotEmpty)
            ? pw.MemoryImage(mapImageBytes)
            : null;

    const maxDays = TransactionsAnalyticsService.maxWorkingDaysPerWeek;
    final cleanBrand = _safeAscii(brandTitle);
    final cleanCompany =
        (companyTag != null && companyTag.trim().isNotEmpty)
            ? _safeAscii(companyTag.trim())
            : null;
    final cleanScope = _safeAscii(snapshot.scopeTitle);
    final cleanWeek = _safeAscii(weekLabel);
    final generatedText = _generatedFmt.format(now);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.fromLTRB(20, 18, 20, 22),
        footer: (context) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 8),
          padding: const pw.EdgeInsets.only(top: 5),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _border, width: 0.6)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                '$cleanBrand  |  Generated $generatedText',
                style: const pw.TextStyle(fontSize: 7.5, color: _textMuted),
              ),
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: pw.TextStyle(
                  fontSize: 7.5,
                  fontWeight: pw.FontWeight.bold,
                  color: _textMuted,
                ),
              ),
            ],
          ),
        ),
        build: (context) => [
          // Branded GC-ready header banner (no salesman email)
          _buildHeaderBanner(
            brandTitle: cleanBrand,
            companyTag: cleanCompany,
            scopeTitle: cleanScope,
            salesmenCount: snapshot.salesmenCount,
            weekLabel: cleanWeek,
            isSingleDay: snapshot.isSingleDay,
          ),
          pw.SizedBox(height: 10),

          // Top 3-column BI Executive Band
          _buildExecutiveBand(
            snapshot: snapshot,
            mapImg: mapImg,
            mapBySales: mapBySales,
            maxWorkingDays: maxDays,
          ),
          pw.SizedBox(height: 12),

          if (snapshot.isSingleDay) ...[
            _buildSectionHeader(
              title: 'DAILY SALESMAN PERFORMANCE',
              subtitle:
                  'Single-day First/Last Call, Productive Calls, STT Actual vs Target, and Invoices ($cleanWeek)',
              accent: _tealPrimary,
            ),
            pw.SizedBox(height: 4),
            _buildDailySalesmanTable(snapshot),
          ] else ...[
            // Weekly Grid 1: First Call and Last Call
            _buildSectionHeader(
              title: 'FIRST CALL AND LAST CALL',
              subtitle: 'Completed working days capped at $maxDays per week (Sun-Sat)',
              accent: _tealPrimary,
            ),
            pw.SizedBox(height: 4),
            _buildCallsTable(snapshot, maxWorkingDays: maxDays),
            pw.SizedBox(height: 12),

            // Weekly Grid 2: STT (Actual vs Target)
            _buildSectionHeader(
              title: 'STT (ACTUAL VS TARGET)',
              subtitle: 'Daily sales performance against Agile STT targets',
              accent: _indigo,
            ),
            pw.SizedBox(height: 4),
            _buildSttTable(snapshot),
            pw.SizedBox(height: 12),

            // Weekly Grid 3: Productive Calls (Actual vs Target)
            _buildSectionHeader(
              title: 'PRODUCTIVE CALLS (ACTUAL VS TARGET)',
              subtitle: 'Daily unique purchasing customers against Agile targets',
              accent: _orange,
            ),
            pw.SizedBox(height: 4),
            _buildProdCallsTable(snapshot),
          ],
        ],
      ),
    );

    return pdf.save();
  }

  /// Generates and triggers a browser download of the BI Analytics PDF.
  static Future<String> downloadAnalyticsPdf({
    required TransactionsAnalyticsSnapshot snapshot,
    required String weekLabel,
    String brandTitle = 'Sales Agile Monitoring',
    String? companyTag,
    Uint8List? mapImageBytes,
    bool mapBySales = true,
  }) async {
    final bytes = await buildPdfBytes(
      snapshot: snapshot,
      weekLabel: weekLabel,
      brandTitle: brandTitle,
      companyTag: companyTag,
      mapImageBytes: mapImageBytes,
      mapBySales: mapBySales,
    );
    final safeScope = _sanitizeSegment(snapshot.scopeTitle);
    final safeWeek = _sanitizeSegment(weekLabel);
    final filename = '${safeScope}_${safeWeek}_analytics.pdf';
    if (kIsWeb) {
      downloadFile(filename, bytes);
    }
    return filename;
  }

  static pw.Widget _buildHeaderBanner({
    required String brandTitle,
    required String? companyTag,
    required String scopeTitle,
    required int salesmenCount,
    required String weekLabel,
    bool isSingleDay = false,
  }) {
    final scopeMeta = salesmenCount > 1
        ? '$salesmenCount salesmen covered'
        : 'Individual Salesman Performance Report';
    final reportPrefix = isSingleDay
        ? 'Daily Transactions BI Analytics'
        : 'Weekly Transactions BI Analytics';
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: pw.BoxDecoration(
        color: _tealPrimary,
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  children: [
                    pw.Text(
                      brandTitle.toUpperCase(),
                      style: pw.TextStyle(
                        fontSize: 8,
                        fontWeight: pw.FontWeight.bold,
                        color: const PdfColor.fromInt(0xFFCCFBF1),
                        letterSpacing: 0.8,
                      ),
                    ),
                    if (companyTag != null) ...[
                      pw.SizedBox(width: 6),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: pw.BoxDecoration(
                          color: _tealDark,
                          borderRadius: pw.BorderRadius.circular(3),
                        ),
                        child: pw.Text(
                          companyTag,
                          style: pw.TextStyle(
                            fontSize: 7,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                pw.SizedBox(height: 3),
                pw.Text(
                  scopeTitle,
                  style: pw.TextStyle(
                    fontSize: 16,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.white,
                  ),
                ),
                pw.SizedBox(height: 1),
                pw.Text(
                  '$reportPrefix  |  $scopeMeta',
                  style: const pw.TextStyle(
                    fontSize: 8.5,
                    color: PdfColor.fromInt(0xFFE6FFFA),
                  ),
                ),
              ],
            ),
          ),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: pw.BoxDecoration(
              color: PdfColors.white,
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  isSingleDay ? 'REPORTING DATE' : 'REPORTING PERIOD',
                  style: pw.TextStyle(
                    fontSize: 6.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _textMuted,
                    letterSpacing: 0.5,
                  ),
                ),
                pw.SizedBox(height: 1),
                pw.Text(
                  weekLabel,
                  style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: pw.FontWeight.bold,
                    color: _tealDark,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildExecutiveBand({
    required TransactionsAnalyticsSnapshot snapshot,
    required pw.MemoryImage? mapImg,
    required bool mapBySales,
    required int maxWorkingDays,
  }) {
    final workingDaysLabel = snapshot.effectiveWorkingDays > 0
        ? 'Avg across ${snapshot.effectiveWorkingDays} working day(s) (max $maxWorkingDays)'
        : 'No selling days recorded';
    final isDaily = snapshot.isSingleDay;
    final activeSmCount = snapshot.activeSalesmenWithActivity > 0
        ? snapshot.activeSalesmenWithActivity
        : snapshot.salesmenCount;

    final secondSalesTitle = isDaily
        ? (snapshot.grandTargetStt > 0 && snapshot.grandSttPct != null
              ? 'Daily Sales vs Target'
              : 'Avg. Sales / Salesman')
        : 'Average Daily Sales';
    final secondSalesValue = isDaily
        ? (snapshot.grandTargetStt > 0 && snapshot.grandSttPct != null
              ? '${snapshot.grandSttPct!.toStringAsFixed(1)}%'
              : _php(snapshot.averageSalesPerSalesman))
        : _php(snapshot.averageDailySales);
    final secondSalesSub = isDaily
        ? (snapshot.grandTargetStt > 0 && snapshot.grandSttPct != null
              ? 'Target ${_php(snapshot.grandTargetStt)}'
              : 'Across $activeSmCount active salesman(s)')
        : workingDaysLabel;

    final secondCallsTitle = isDaily
        ? (snapshot.grandTargetProdCalls > 0 &&
                  snapshot.grandProdCallsPct != null
              ? 'Daily Calls vs Target'
              : 'Avg. Calls / Salesman')
        : 'Average Daily Customers';
    final secondCallsValue = isDaily
        ? (snapshot.grandTargetProdCalls > 0 &&
                  snapshot.grandProdCallsPct != null
              ? '${snapshot.grandProdCallsPct!.toStringAsFixed(1)}%'
              : snapshot.averageCallsPerSalesman.toStringAsFixed(1))
        : snapshot.averageDailyCustomers.toStringAsFixed(1);
    final secondCallsSub = isDaily
        ? (snapshot.grandTargetProdCalls > 0 &&
                  snapshot.grandProdCallsPct != null
              ? 'Target ${snapshot.grandTargetProdCalls} calls'
              : 'Across $activeSmCount active salesman(s)')
        : workingDaysLabel;

    final topHotspots = List<AnalyticsBarangayHotspot>.from(
      snapshot.barangayHotspots,
    )..sort(
        (a, b) => mapBySales
            ? a.salesRank.compareTo(b.salesRank)
            : a.prodCallsRank.compareTo(b.prodCallsRank),
      );

    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        // Left 2x3 KPIs
        pw.Expanded(
          flex: 32,
          child: pw.Column(
            children: [
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: isDaily ? 'Daily Sales' : 'Total Weekly Sales',
                      value: _php(snapshot.totalWeeklySales),
                      subtitle: '${snapshot.totalInvoices} invoice(s)',
                      accent: _tealPrimary,
                      highlight: true,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: secondSalesTitle,
                      value: secondSalesValue,
                      subtitle: secondSalesSub,
                      accent: _indigo,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 6),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: isDaily
                          ? 'Daily Prod. Calls'
                          : 'Total Weekly Customers',
                      value: '${snapshot.totalWeeklyCustomers}',
                      subtitle: isDaily
                          ? 'Productive calls (daily)'
                          : 'Productive calls (weekly)',
                      accent: _orange,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: secondCallsTitle,
                      value: secondCallsValue,
                      subtitle: secondCallsSub,
                      accent: _tealDark,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 6),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'Total SI Booklet Used',
                      value: '${snapshot.totalSiBookletsUsed}',
                      subtitle: 'Distinct booklets matched',
                      accent: _purple,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'Total SI Pages Used',
                      value: '${snapshot.totalSiPagesUsed}',
                      subtitle:
                          '${snapshot.assignedSiPages} used + ${snapshot.voidedSiPages} voided',
                      accent: _redFg,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        pw.SizedBox(width: 8),

        // Center Map Analysis Panel
        pw.Expanded(
          flex: 38,
          child: pw.Container(
            height: 210,
            decoration: pw.BoxDecoration(
              color: PdfColors.white,
              borderRadius: pw.BorderRadius.circular(8),
              border: pw.Border.all(color: _border, width: 0.8),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: const pw.BoxDecoration(
                    color: _headerBg,
                    borderRadius: pw.BorderRadius.vertical(
                      top: pw.Radius.circular(7),
                    ),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'MAP ANALYSIS (${mapBySales ? 'BY SALES' : 'BY PROD. CALLS'})',
                        style: pw.TextStyle(
                          fontSize: 7.5,
                          fontWeight: pw.FontWeight.bold,
                          color: _textDark,
                        ),
                      ),
                      pw.Text(
                        '${snapshot.geoPins.length} pins | ${snapshot.barangayHotspots.length} brgys',
                        style: const pw.TextStyle(
                          fontSize: 7,
                          color: _textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                pw.Expanded(
                  child: mapImg != null
                      ? pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.ClipRRect(
                            horizontalRadius: 4,
                            verticalRadius: 4,
                            child: pw.Image(mapImg, fit: pw.BoxFit.cover),
                          ),
                        )
                      : _buildFallbackHotspotsPanel(
                          topHotspots: topHotspots,
                          mapBySales: mapBySales,
                        ),
                ),
                if (topHotspots.isNotEmpty)
                  pw.Container(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: const pw.BoxDecoration(
                      color: _tealSoft,
                      borderRadius: pw.BorderRadius.vertical(
                        bottom: pw.Radius.circular(7),
                      ),
                    ),
                    child: pw.Text(
                      topHotspots
                          .take(3)
                          .map((h) {
                            final rank =
                                mapBySales ? h.salesRank : h.prodCallsRank;
                            final metric = mapBySales
                                ? _php(h.totalSales, compact: true)
                                : '${h.productiveCalls} calls';
                            return '#$rank ${_safeAscii(h.barangay)} ($metric)';
                          })
                          .join('   |   '),
                      maxLines: 1,
                      style: pw.TextStyle(
                        fontSize: 7,
                        fontWeight: pw.FontWeight.bold,
                        color: _tealDark,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        pw.SizedBox(width: 8),

        // Right 2x3 Highlights
        pw.Expanded(
          flex: 30,
          child: pw.Column(
            children: [
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST CITY',
                      value: _safeAscii(snapshot.highestCity?.city ?? 'N/A'),
                      subtitle: snapshot.highestCity != null
                          ? '${snapshot.highestCity!.productiveCalls} prod. calls'
                          : 'No data',
                      accent: _indigo,
                      compactValue: true,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST CITY SALE',
                      value: _php(snapshot.highestCity?.totalSales ?? 0),
                      subtitle: snapshot.highestCity != null
                          ? '${snapshot.highestCity!.invoiceCount} invoice(s)'
                          : 'No data',
                      accent: _tealPrimary,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 6),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST BARANGAY',
                      value: _safeAscii(
                        snapshot.highestBarangay?.barangay ?? 'N/A',
                      ),
                      subtitle: _safeAscii(
                        snapshot.highestBarangay?.city ?? 'No data',
                      ),
                      accent: _orange,
                      compactValue: true,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST BRGY SALE',
                      value: _php(snapshot.highestBarangay?.totalSales ?? 0),
                      subtitle: snapshot.highestBarangay != null
                          ? '${snapshot.highestBarangay!.productiveCalls} prod. calls'
                          : 'No data',
                      accent: _orange,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 6),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST CUSTOMER',
                      value: _safeAscii(
                        snapshot.highestCustomer?.customerName ?? 'N/A',
                      ),
                      subtitle: _safeAscii(
                        snapshot.highestCustomer?.city ?? 'No data',
                      ),
                      accent: _purple,
                      compactValue: true,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: _kpiBox(
                      title: 'HIGHEST CUST. SALE',
                      value: _php(snapshot.highestCustomer?.totalSales ?? 0),
                      subtitle: snapshot.highestCustomer != null
                          ? '${snapshot.highestCustomer!.invoiceCount} invoice(s)'
                          : 'No data',
                      accent: _purple,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  static pw.Widget _buildFallbackHotspotsPanel({
    required List<AnalyticsBarangayHotspot> topHotspots,
    required bool mapBySales,
  }) {
    if (topHotspots.isEmpty) {
      return pw.Center(
        child: pw.Text(
          'No geo-tagged transactions for this week.',
          style: const pw.TextStyle(fontSize: 8.5, color: _textMuted),
        ),
      );
    }
    return pw.Padding(
      padding: const pw.EdgeInsets.all(8),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Top Barangay Hotspots',
            style: pw.TextStyle(
              fontSize: 8.5,
              fontWeight: pw.FontWeight.bold,
              color: _tealDark,
            ),
          ),
          pw.SizedBox(height: 4),
          ...topHotspots.take(6).map((h) {
            final rank = mapBySales ? h.salesRank : h.prodCallsRank;
            return pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 2),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      '#$rank ${_safeAscii(h.displayLabel)}',
                      maxLines: 1,
                      style: const pw.TextStyle(fontSize: 7.5, color: _textDark),
                    ),
                  ),
                  pw.Text(
                    '${_php(h.totalSales, compact: true)} | ${h.productiveCalls} calls',
                    style: pw.TextStyle(
                      fontSize: 7.5,
                      fontWeight: pw.FontWeight.bold,
                      color: _tealDark,
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  static pw.Widget _kpiBox({
    required String title,
    required String value,
    required String subtitle,
    required PdfColor accent,
    bool highlight = false,
    bool compactValue = false,
  }) {
    final bg = highlight ? accent : PdfColors.white;
    final titleColor = highlight
        ? const PdfColor.fromInt(0xFFCCFBF1)
        : _textMuted;
    final valueColor = highlight ? PdfColors.white : _textDark;
    final subColor = highlight
        ? const PdfColor.fromInt(0xFFE6FFFA)
        : _textMuted;

    return pw.Container(
      height: 66,
      padding: const pw.EdgeInsets.all(7),
      decoration: pw.BoxDecoration(
        color: bg,
        borderRadius: pw.BorderRadius.circular(7),
        border: pw.Border.all(
          color: highlight ? accent : _border,
          width: 0.7,
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            title,
            maxLines: 1,
            style: pw.TextStyle(
              fontSize: 6.8,
              fontWeight: pw.FontWeight.bold,
              color: titleColor,
            ),
          ),
          pw.Text(
            value,
            maxLines: compactValue ? 2 : 1,
            style: pw.TextStyle(
              fontSize: compactValue ? 9.5 : 11.5,
              fontWeight: pw.FontWeight.bold,
              color: valueColor,
            ),
          ),
          pw.Text(
            subtitle,
            maxLines: 1,
            style: pw.TextStyle(fontSize: 6.5, color: subColor),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildSectionHeader({
    required String title,
    required String subtitle,
    required PdfColor accent,
  }) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Row(
          children: [
            pw.Container(
              width: 4,
              height: 12,
              decoration: pw.BoxDecoration(
                color: accent,
                borderRadius: pw.BorderRadius.circular(2),
              ),
            ),
            pw.SizedBox(width: 6),
            pw.Text(
              title,
              style: pw.TextStyle(
                fontSize: 9.5,
                fontWeight: pw.FontWeight.bold,
                color: _textDark,
              ),
            ),
          ],
        ),
        pw.Text(
          subtitle,
          style: const pw.TextStyle(fontSize: 7.5, color: _textMuted),
        ),
      ],
    );
  }

  static Map<int, pw.TableColumnWidth> get _gridColWidths => const {
        0: pw.FlexColumnWidth(2.2),
        1: pw.FlexColumnWidth(1.1),
        2: pw.FlexColumnWidth(1.1),
        3: pw.FlexColumnWidth(1.1),
        4: pw.FlexColumnWidth(1.1),
        5: pw.FlexColumnWidth(1.1),
        6: pw.FlexColumnWidth(1.1),
        7: pw.FlexColumnWidth(1.1),
        8: pw.FlexColumnWidth(1.45),
      };

  static pw.TableRow _buildGridHeaderRow(
    List<DateTime> weekDays,
    String summaryHeader,
  ) {
    return pw.TableRow(
      decoration: const pw.BoxDecoration(color: _headerBg),
      repeat: true,
      children: [
        _headerCell('Salesman', alignLeft: true),
        for (final d in weekDays) _headerCell(_dayHeaderFmt.format(d)),
        _headerCell(summaryHeader),
      ],
    );
  }

  static pw.Widget _headerCell(String text, {bool alignLeft = false}) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      alignment: alignLeft ? pw.Alignment.centerLeft : pw.Alignment.center,
      child: pw.Text(
        text,
        textAlign: alignLeft ? pw.TextAlign.left : pw.TextAlign.center,
        style: pw.TextStyle(
          fontSize: 7.2,
          fontWeight: pw.FontWeight.bold,
          color: _textDark,
        ),
      ),
    );
  }

  static pw.Widget _buildCallsTable(
    TransactionsAnalyticsSnapshot snapshot, {
    required int maxWorkingDays,
  }) {
    final rows = <pw.TableRow>[
      _buildGridHeaderRow(snapshot.weekDays, 'Completed'),
    ];

    for (final row in snapshot.salesmanRows) {
      final isFull = row.completedCallDays >= maxWorkingDays;
      rows.add(
        pw.TableRow(
          children: [
            _nameCell(row.salesmanLabel),
            for (final cell in row.days) _callCell(cell),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 5,
              ),
              alignment: pw.Alignment.center,
              color: isFull ? _greenBg : PdfColors.white,
              child: pw.Text(
                '${row.completedCallDays} / $maxWorkingDays',
                style: pw.TextStyle(
                  fontSize: 7.8,
                  fontWeight: pw.FontWeight.bold,
                  color: isFull ? _greenFg : _textDark,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(color: _border, width: 0.5),
      columnWidths: _gridColWidths,
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      children: rows,
    );
  }

  static pw.Widget _callCell(AnalyticsDayCell cell) {
    if (cell.isFuture) {
      return pw.Container(
        color: _futureBg,
        padding: const pw.EdgeInsets.symmetric(vertical: 5),
        alignment: pw.Alignment.center,
        child: pw.Text(
          '-',
          style: const pw.TextStyle(fontSize: 7.5, color: _textMuted),
        ),
      );
    }
    PdfColor bg;
    PdfColor fg;
    if (cell.hasFirstCall && cell.hasLastCall) {
      bg = _greenBg;
      fg = _greenFg;
    } else if (cell.hasFirstCall || cell.hasLastCall) {
      bg = _amberBg;
      fg = _amberFg;
    } else {
      bg = _redBg;
      fg = _redFg;
    }

    if (!cell.hasFirstCall && !cell.hasLastCall) {
      return pw.Container(
        color: bg,
        padding: const pw.EdgeInsets.symmetric(vertical: 5),
        alignment: pw.Alignment.center,
        child: pw.Text(
          'No Call',
          style: pw.TextStyle(
            fontSize: 6.8,
            fontWeight: pw.FontWeight.bold,
            color: fg,
          ),
        ),
      );
    }

    final firstStr =
        cell.firstCallTime != null ? _timeFmt.format(cell.firstCallTime!.toLocal()) : '--';
    final lastStr =
        cell.lastCallTime != null ? _timeFmt.format(cell.lastCallTime!.toLocal()) : '--';

    return pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3.5),
      alignment: pw.Alignment.center,
      child: pw.Column(
        children: [
          pw.Text(
            'F: $firstStr',
            style: pw.TextStyle(
              fontSize: 6.5,
              fontWeight: pw.FontWeight.bold,
              color: fg,
            ),
          ),
          pw.Text(
            'L: $lastStr',
            style: pw.TextStyle(fontSize: 6.5, color: fg),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildSttTable(TransactionsAnalyticsSnapshot snapshot) {
    final rows = <pw.TableRow>[
      _buildGridHeaderRow(snapshot.weekDays, 'Weekly STT'),
    ];

    for (final row in snapshot.salesmanRows) {
      rows.add(
        pw.TableRow(
          children: [
            _nameCell(row.salesmanLabel),
            for (final cell in row.days)
              _metricCell(
                actualText: cell.actualStt > 0
                    ? _php(cell.actualStt, compact: true)
                    : (cell.isFuture ? '-' : 'PHP 0'),
                targetText: cell.targetStt > 0
                    ? 'Tgt ${_php(cell.targetStt, compact: true)}'
                    : null,
                pct: cell.sttAchievementPct,
                hasActivity: cell.actualStt > 0,
                isFuture: cell.isFuture,
              ),
            _summaryMetricCell(
              actualText: _php(row.totalActualStt, compact: true),
              targetText: row.totalTargetStt > 0
                  ? 'Tgt ${_php(row.totalTargetStt, compact: true)}'
                  : null,
              pct: row.weeklySttPct,
            ),
          ],
        ),
      );
    }

    if (snapshot.salesmanRows.length > 1) {
      final teamPct = snapshot.grandTargetStt > 0
          ? (snapshot.grandActualStt / snapshot.grandTargetStt) * 100.0
          : null;
      rows.add(
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: _tealSoft),
          children: [
            _nameCell('TEAM TOTAL', bold: true),
            for (final d in snapshot.dailyTotals)
              _metricCell(
                actualText: d.actualStt > 0
                    ? _php(d.actualStt, compact: true)
                    : (d.isFuture ? '-' : 'PHP 0'),
                targetText: d.targetStt > 0
                    ? 'Tgt ${_php(d.targetStt, compact: true)}'
                    : null,
                pct: d.sttAchievementPct,
                hasActivity: d.actualStt > 0,
                isFuture: d.isFuture,
                bold: true,
              ),
            _summaryMetricCell(
              actualText: _php(snapshot.grandActualStt, compact: true),
              targetText: snapshot.grandTargetStt > 0
                  ? 'Tgt ${_php(snapshot.grandTargetStt, compact: true)}'
                  : null,
              pct: teamPct,
              bold: true,
            ),
          ],
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(color: _border, width: 0.5),
      columnWidths: _gridColWidths,
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      children: rows,
    );
  }

  static pw.Widget _buildProdCallsTable(
    TransactionsAnalyticsSnapshot snapshot,
  ) {
    final rows = <pw.TableRow>[
      _buildGridHeaderRow(snapshot.weekDays, 'Weekly Calls'),
    ];

    for (final row in snapshot.salesmanRows) {
      rows.add(
        pw.TableRow(
          children: [
            _nameCell(row.salesmanLabel),
            for (final cell in row.days)
              _metricCell(
                actualText: cell.actualProdCalls > 0
                    ? '${cell.actualProdCalls}'
                    : (cell.isFuture ? '-' : '0'),
                targetText: cell.targetProdCalls > 0
                    ? 'Tgt ${cell.targetProdCalls}'
                    : null,
                pct: cell.prodCallsAchievementPct,
                hasActivity: cell.actualProdCalls > 0,
                isFuture: cell.isFuture,
              ),
            _summaryMetricCell(
              actualText: '${row.totalActualProdCalls}',
              targetText: row.totalTargetProdCalls > 0
                  ? 'Tgt ${row.totalTargetProdCalls}'
                  : null,
              pct: row.weeklyProdCallsPct,
            ),
          ],
        ),
      );
    }

    if (snapshot.salesmanRows.length > 1) {
      final teamPct = snapshot.grandTargetProdCalls > 0
          ? (snapshot.grandActualProdCalls / snapshot.grandTargetProdCalls) *
              100.0
          : null;
      rows.add(
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: _tealSoft),
          children: [
            _nameCell('TEAM TOTAL', bold: true),
            for (final d in snapshot.dailyTotals)
              _metricCell(
                actualText: d.actualProdCalls > 0
                    ? '${d.actualProdCalls}'
                    : (d.isFuture ? '-' : '0'),
                targetText: d.targetProdCalls > 0
                    ? 'Tgt ${d.targetProdCalls}'
                    : null,
                pct: d.prodCallsAchievementPct,
                hasActivity: d.actualProdCalls > 0,
                isFuture: d.isFuture,
                bold: true,
              ),
            _summaryMetricCell(
              actualText: '${snapshot.grandActualProdCalls}',
              targetText: snapshot.grandTargetProdCalls > 0
                  ? 'Tgt ${snapshot.grandTargetProdCalls}'
                  : null,
              pct: teamPct,
              bold: true,
            ),
          ],
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(color: _border, width: 0.5),
      columnWidths: _gridColWidths,
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      children: rows,
    );
  }

  static pw.Widget _nameCell(String name, {bool bold = false}) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4.5),
      alignment: pw.Alignment.centerLeft,
      child: pw.Text(
        _safeAscii(name),
        maxLines: 2,
        style: pw.TextStyle(
          fontSize: 7.4,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: bold ? _tealDark : _textDark,
        ),
      ),
    );
  }

  static pw.Widget _metricCell({
    required String actualText,
    required String? targetText,
    required double? pct,
    required bool hasActivity,
    required bool isFuture,
    bool bold = false,
  }) {
    if (isFuture && !hasActivity && targetText == null) {
      return pw.Container(
        color: _futureBg,
        padding: const pw.EdgeInsets.symmetric(vertical: 5),
        alignment: pw.Alignment.center,
        child: pw.Text(
          '-',
          style: const pw.TextStyle(fontSize: 7.2, color: _textMuted),
        ),
      );
    }

    PdfColor bg;
    PdfColor fg;
    if (pct != null) {
      if (pct >= 100) {
        bg = _greenBg;
        fg = _greenFg;
      } else if (pct >= 75) {
        bg = _amberBg;
        fg = _amberFg;
      } else {
        bg = _redBg;
        fg = _redFg;
      }
    } else {
      bg = hasActivity ? _tealSoft : PdfColors.white;
      fg = hasActivity ? _tealDark : _textMuted;
    }

    return pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3.5),
      alignment: pw.Alignment.center,
      child: pw.Column(
        children: [
          pw.Text(
            actualText,
            style: pw.TextStyle(
              fontSize: 7,
              fontWeight: pw.FontWeight.bold,
              color: fg,
            ),
          ),
          if (targetText != null)
            pw.Text(
              pct != null
                  ? '$targetText (${pct.toStringAsFixed(0)}%)'
                  : targetText,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 6.2,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: fg,
              ),
            ),
        ],
      ),
    );
  }

  static pw.Widget _summaryMetricCell({
    required String actualText,
    required String? targetText,
    required double? pct,
    bool bold = false,
  }) {
    PdfColor pctColor = _tealDark;
    if (pct != null) {
      if (pct >= 100) {
        pctColor = _greenFg;
      } else if (pct >= 75) {
        pctColor = _amberFg;
      } else {
        pctColor = _redFg;
      }
    }

    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3.5),
      alignment: pw.Alignment.center,
      child: pw.Column(
        children: [
          pw.Text(
            actualText,
            style: pw.TextStyle(
              fontSize: 7.5,
              fontWeight: pw.FontWeight.bold,
              color: bold ? _tealDark : _textDark,
            ),
          ),
          if (targetText != null)
            pw.Text(
              pct != null
                  ? '$targetText | ${pct.toStringAsFixed(0)}%'
                  : targetText,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 6.3,
                fontWeight: pw.FontWeight.bold,
                color: pctColor,
              ),
            ),
        ],
      ),
    );
  }

  static pw.Widget _buildDailySalesmanTable(
    TransactionsAnalyticsSnapshot snapshot,
  ) {
    final rows = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: _headerBg),
        children: [
          _dailyHeaderCell('Salesman', align: pw.Alignment.centerLeft),
          _dailyHeaderCell('First Call / Last Call'),
          _dailyHeaderCell('Prod. Calls (Actual / Target)'),
          _dailyHeaderCell('STT (Actual / Target)'),
          _dailyHeaderCell('Invoices'),
        ],
      ),
    ];

    for (final row in snapshot.salesmanRows) {
      final dayCell = row.days.isNotEmpty ? row.days.first : null;
      rows.add(
        pw.TableRow(
          children: [
            _nameCell(row.salesmanLabel),
            _dailyCallCell(dayCell),
            _summaryMetricCell(
              actualText: '${row.totalActualProdCalls}',
              targetText: row.totalTargetProdCalls > 0
                  ? 'Tgt ${row.totalTargetProdCalls}'
                  : null,
              pct: row.weeklyProdCallsPct,
            ),
            _summaryMetricCell(
              actualText: _php(row.totalActualStt),
              targetText: row.totalTargetStt > 0
                  ? 'Tgt ${_php(row.totalTargetStt, compact: true)}'
                  : null,
              pct: row.weeklySttPct,
            ),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 4,
              ),
              alignment: pw.Alignment.center,
              child: pw.Text(
                '${row.totalInvoices}',
                style: pw.TextStyle(
                  fontSize: 7.5,
                  fontWeight: pw.FontWeight.bold,
                  color: row.totalInvoices > 0 ? _textDark : _textMuted,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (snapshot.salesmanRows.length > 1) {
      final completedCount = snapshot.salesmanRows
          .where(
            (r) =>
                r.days.isNotEmpty &&
                r.days.first.hasFirstCall &&
                r.days.first.hasLastCall,
          )
          .length;
      rows.add(
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: _tealSoft),
          children: [
            _nameCell(
              'TOTAL (${snapshot.salesmanRows.length} salesmen)',
              bold: true,
            ),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 4,
              ),
              alignment: pw.Alignment.center,
              child: pw.Text(
                '$completedCount / ${snapshot.salesmanRows.length} Completed',
                style: pw.TextStyle(
                  fontSize: 7.2,
                  fontWeight: pw.FontWeight.bold,
                  color: _tealDark,
                ),
              ),
            ),
            _summaryMetricCell(
              actualText: '${snapshot.grandActualProdCalls}',
              targetText: snapshot.grandTargetProdCalls > 0
                  ? 'Tgt ${snapshot.grandTargetProdCalls}'
                  : null,
              pct: snapshot.grandProdCallsPct,
              bold: true,
            ),
            _summaryMetricCell(
              actualText: _php(snapshot.grandActualStt),
              targetText: snapshot.grandTargetStt > 0
                  ? 'Tgt ${_php(snapshot.grandTargetStt, compact: true)}'
                  : null,
              pct: snapshot.grandSttPct,
              bold: true,
            ),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 4,
              ),
              alignment: pw.Alignment.center,
              child: pw.Text(
                '${snapshot.totalInvoices}',
                style: pw.TextStyle(
                  fontSize: 7.8,
                  fontWeight: pw.FontWeight.bold,
                  color: _tealDark,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(color: _border, width: 0.5),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.1),
        1: pw.FlexColumnWidth(1.5),
        2: pw.FlexColumnWidth(1.5),
        3: pw.FlexColumnWidth(1.8),
        4: pw.FlexColumnWidth(0.9),
      },
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      children: rows,
    );
  }

  static pw.Widget _dailyHeaderCell(
    String text, {
    pw.Alignment align = pw.Alignment.center,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      alignment: align,
      child: pw.Text(
        _safeAscii(text),
        style: pw.TextStyle(
          fontSize: 7.4,
          fontWeight: pw.FontWeight.bold,
          color: _textDark,
        ),
      ),
    );
  }

  static pw.Widget _dailyCallCell(AnalyticsDayCell? cell) {
    if (cell == null || cell.isFuture) {
      return pw.Container(
        color: _futureBg,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        alignment: pw.Alignment.center,
        child: pw.Text('-', style: const pw.TextStyle(fontSize: 7, color: _textMuted)),
      );
    }

    PdfColor bg;
    PdfColor fg;
    String line1;
    String line2 = '';

    if (cell.hasFirstCall && cell.hasLastCall) {
      bg = _greenBg;
      fg = _greenFg;
      line1 = cell.firstCallTime != null
          ? 'FC ${_timeFmt.format(cell.firstCallTime!.toLocal())}'
          : 'FC OK';
      line2 = cell.lastCallTime != null
          ? 'LC ${_timeFmt.format(cell.lastCallTime!.toLocal())}'
          : 'LC OK';
    } else if (cell.hasFirstCall) {
      bg = _amberBg;
      fg = _amberFg;
      line1 = cell.firstCallTime != null
          ? 'FC ${_timeFmt.format(cell.firstCallTime!.toLocal())}'
          : 'FC OK';
      line2 = 'LC Pending';
    } else {
      bg = _redBg;
      fg = _redFg;
      line1 = 'No Calls';
      if (cell.invoiceCount > 0) line2 = '${cell.invoiceCount} inv';
    }

    return pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3.5),
      alignment: pw.Alignment.center,
      child: pw.Column(
        children: [
          pw.Text(
            line1,
            style: pw.TextStyle(
              fontSize: 7,
              fontWeight: pw.FontWeight.bold,
              color: fg,
            ),
          ),
          if (line2.isNotEmpty)
            pw.Text(
              line2,
              style: pw.TextStyle(fontSize: 6.3, color: fg),
            ),
        ],
      ),
    );
  }
}
