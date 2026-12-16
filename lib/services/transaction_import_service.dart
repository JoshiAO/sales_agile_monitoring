import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/sfa_invoice_parser.dart';

/// Describes a row-level or invoice-level validation issue during Excel import.
class ImportRowIssue {
  final int rowNumber; // 1-based row number in the spreadsheet
  final String? invoiceCode;
  final String message;

  const ImportRowIssue({
    required this.rowNumber,
    this.invoiceCode,
    required this.message,
  });
}

/// An invoice in the uploaded file that was skipped because the salesman already
/// has a transaction with the same `(routeDate, invoiceCode)`.
class SkippedDuplicateInvoice {
  final String routeDate;
  final String invoiceCode;
  final String customerName;
  final int lineItemCount;

  const SkippedDuplicateInvoice({
    required this.routeDate,
    required this.invoiceCode,
    required this.customerName,
    required this.lineItemCount,
  });
}

/// A validated, ready-to-import transaction together with enrichment stats.
class ImportedTransactionPreview {
  final RouteTransaction transaction;
  final int masterdataDescriptionsUsed;
  final int masterdataPricesUsed;
  final bool hasAssignedSi;

  const ImportedTransactionPreview({
    required this.transaction,
    required this.masterdataDescriptionsUsed,
    required this.masterdataPricesUsed,
    required this.hasAssignedSi,
  });
}

/// An existing transaction matched by `(routeDate, invoiceCode)` whose SI
/// numbering will be overridden from the uploaded spreadsheet without altering
/// its line items, customer details, or GPS telemetry.
class ExistingInvoiceSiOverride {
  final RouteTransaction originalTransaction;
  final RouteTransaction updatedTransaction;
  final String previousSiSummary;
  final String newSiSummary;
  final int rowNumber;

  const ExistingInvoiceSiOverride({
    required this.originalTransaction,
    required this.updatedTransaction,
    required this.previousSiSummary,
    required this.newSiSummary,
    required this.rowNumber,
  });
}

/// Complete parse + validation result returned before committing to Firestore.
class TransactionImportParseResult {
  final List<ImportedTransactionPreview> readyInvoices;
  final List<ExistingInvoiceSiOverride> siOverrides;
  final List<SkippedDuplicateInvoice> skippedDuplicates;
  final List<ImportRowIssue> errors;
  final SalesmanSiBookletState? updatedBookletState;
  final Set<String> affectedDates;
  final int totalRowsRead;
  final bool headerDetected;

  const TransactionImportParseResult({
    required this.readyInvoices,
    this.siOverrides = const [],
    required this.skippedDuplicates,
    required this.errors,
    this.updatedBookletState,
    required this.affectedDates,
    required this.totalRowsRead,
    required this.headerDetected,
  });

  int get totalReadyInvoices => readyInvoices.length;
  int get totalSiOverrides => siOverrides.length;
  int get totalReadyLineItems =>
      readyInvoices.fold<int>(0, (s, e) => s + e.transaction.items.length);
  double get totalReadySales => InvoicePaginator.round2(
        readyInvoices.fold<double>(0.0, (s, e) => s + e.transaction.totalAmount),
      );
  int get totalAssignedSiInvoices =>
      readyInvoices.where((e) => e.hasAssignedSi).length;
  int get totalMasterdataDescriptionsUsed => readyInvoices.fold<int>(
        0,
        (s, e) => s + e.masterdataDescriptionsUsed,
      );
  int get totalMasterdataPricesUsed =>
      readyInvoices.fold<int>(0, (s, e) => s + e.masterdataPricesUsed);
  bool get hasReadyInvoices => readyInvoices.isNotEmpty;
  bool get hasSiOverrides => siOverrides.isNotEmpty;
  bool get hasActionableChanges =>
      readyInvoices.isNotEmpty || siOverrides.isNotEmpty;
}

/// Per-salesman result bucket produced by bulk multi-salesman Excel/CSV import.
class BulkSalesmanImportBucket {
  final AppUser salesman;
  final TransactionImportParseResult result;

  const BulkSalesmanImportBucket({
    required this.salesman,
    required this.result,
  });
}

/// Aggregate parse + validation result for a bulk multi-salesman import file.
class BulkTransactionImportParseResult {
  final List<BulkSalesmanImportBucket> buckets;
  final List<ImportRowIssue> globalErrors;
  final int totalRowsRead;
  final bool headerDetected;

  const BulkTransactionImportParseResult({
    required this.buckets,
    required this.globalErrors,
    required this.totalRowsRead,
    required this.headerDetected,
  });

  int get matchedSalesmanCount => buckets.length;
  int get readySalesmanCount =>
      buckets.where((b) => b.result.hasReadyInvoices).length;
  int get actionableSalesmanCount =>
      buckets.where((b) => b.result.hasActionableChanges).length;
  int get totalReadyInvoices =>
      buckets.fold<int>(0, (s, b) => s + b.result.totalReadyInvoices);
  int get totalSiOverrides =>
      buckets.fold<int>(0, (s, b) => s + b.result.totalSiOverrides);
  int get totalReadyLineItems =>
      buckets.fold<int>(0, (s, b) => s + b.result.totalReadyLineItems);
  double get totalReadySales => InvoicePaginator.round2(
        buckets.fold<double>(0.0, (s, b) => s + b.result.totalReadySales),
      );
  int get totalSkippedDuplicates =>
      buckets.fold<int>(0, (s, b) => s + b.result.skippedDuplicates.length);
  int get totalErrors =>
      globalErrors.length +
      buckets.fold<int>(0, (s, b) => s + b.result.errors.length);
  bool get hasReadyInvoices => totalReadyInvoices > 0;
  bool get hasSiOverrides => totalSiOverrides > 0;
  bool get hasActionableChanges =>
      totalReadyInvoices > 0 || totalSiOverrides > 0;
}

class _RawImportedLine {
  final int rowNumber;
  final String routeDate;
  final DateTime capturedAt;
  final String invoiceDateDisplay;
  final String invoiceCode;
  final String customerCode;
  final String customerName;
  final String address;
  final String? tin;
  final String itemCode;
  final String itemDescription;
  final double qty;
  final String uom;
  final double unitPrice;
  final double lineAmount;
  final String rawSiText;
  final bool usedMasterDesc;
  final bool usedMasterPrice;

  const _RawImportedLine({
    required this.rowNumber,
    required this.routeDate,
    required this.capturedAt,
    required this.invoiceDateDisplay,
    required this.invoiceCode,
    required this.customerCode,
    required this.customerName,
    required this.address,
    this.tin,
    required this.itemCode,
    required this.itemDescription,
    required this.qty,
    required this.uom,
    required this.unitPrice,
    required this.lineAmount,
    required this.rawSiText,
    required this.usedMasterDesc,
    required this.usedMasterPrice,
  });
}

/// Handles downloadable `.xlsx` template generation and Excel/CSV transaction
/// import parsing with Item Masterdata lookup, multi-UOM grouping, duplicate
/// skipping, and optional SI booklet validation.
class TransactionImportService {
  static const String templateSheetName = 'Transactions Import';
  static const String bulkTemplateSheetName = 'Bulk Transactions Import';
  static const String instructionsSheetName = 'Instructions';
  static const String templateFileName = 'transactions_import_template.xlsx';
  static const String bulkTemplateFileName =
      'bulk_transactions_import_template.xlsx';

  static final DateFormat _routeDateFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _invoiceDateFmt =
      DateFormat('dd-MMM-yyyy hh:mm:ss a', 'en_US');

  /// Builds a downloadable 2-sheet `.xlsx` template matching the Item Masterdata
  /// workflow: Sheet 1 has headers + multi-UOM & Masterdata-auto-fill samples,
  /// and Sheet 2 documents every column cleanly.
  static List<int> buildTemplateWorkbookBytes({String? sampleDate}) {
    final dateStr = (sampleDate?.trim().isNotEmpty == true)
        ? sampleDate!.trim()
        : _routeDateFmt.format(DateTime.now());

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != templateSheetName) {
      excel.rename(defaultSheet, templateSheetName);
    }

    final sheet = excel[templateSheetName];
    sheet.appendRow([
      TextCellValue('Invoice Date'),
      TextCellValue('Invoice Code'),
      TextCellValue('Customer Code'),
      TextCellValue('Customer Name'),
      TextCellValue('Address'),
      TextCellValue('TIN'),
      TextCellValue('Item Code'),
      TextCellValue('Item Description'),
      TextCellValue('Qty'),
      TextCellValue('UOM'),
      TextCellValue('Unit Price'),
      TextCellValue('Line Amount'),
      TextCellValue('SI No.'),
    ]);

    // Sample Invoice 1: multi-UOM item (CS + PC) with explicit SFA prices
    sheet.appendRow([
      TextCellValue(dateStr),
      TextCellValue('CBINV-SAMPLE-001'),
      TextCellValue('MDIC1000649'),
      TextCellValue('SAMPLE SARI-SARI STORE'),
      TextCellValue('CABANATUAN CITY NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('6801'),
      TextCellValue('C2 SOLO APPLE SW 230ML x 24'),
      const IntCellValue(2),
      TextCellValue('CS'),
      const DoubleCellValue(326.31),
      const DoubleCellValue(652.62),
      TextCellValue(''),
    ]);
    sheet.appendRow([
      TextCellValue(dateStr),
      TextCellValue('CBINV-SAMPLE-001'),
      TextCellValue('MDIC1000649'),
      TextCellValue('SAMPLE SARI-SARI STORE'),
      TextCellValue('CABANATUAN CITY NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('6801'),
      TextCellValue('C2 SOLO APPLE SW 230ML x 24'),
      const IntCellValue(4),
      TextCellValue('PC'),
      const DoubleCellValue(13.60),
      const DoubleCellValue(54.39),
      TextCellValue(''),
    ]);

    // Sample Invoice 2: demonstrates blank description & prices auto-filled from Item Masterdata
    sheet.appendRow([
      TextCellValue(dateStr),
      TextCellValue('CBINV-SAMPLE-002'),
      TextCellValue('NEW'),
      TextCellValue('NEW UNAPPROVED STORE'),
      TextCellValue('SANTA ROSA NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('10001'),
      TextCellValue(''),
      const IntCellValue(5),
      TextCellValue('PC'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
    ]);

    final guide = excel[instructionsSheetName];
    guide.appendRow([
      TextCellValue('Column'),
      TextCellValue('Required?'),
      TextCellValue('Notes / Accepted Formats'),
    ]);
    const rows = [
      [
        'Invoice Date',
        'Optional',
        'YYYY-MM-DD (e.g. 2026-12-03), MM/DD/YYYY, DD-MMM-YYYY, or Excel Date. Blank defaults to the date selected in Transactions.',
      ],
      [
        'Invoice Code',
        'Required',
        'Rows sharing the same Invoice Date + Invoice Code are grouped into one invoice (paginated at 9 lines per BIR page). Existing Invoice Codes on the same date are skipped automatically.',
      ],
      [
        'Customer Code',
        'Optional',
        'SFA customer code (e.g. MDIC1000649). Defaults to NEW if blank.',
      ],
      [
        'Customer Name',
        'Required',
        'Registered customer / store name.',
      ],
      [
        'Address',
        'Optional',
        'Customer address displayed on the Sales Invoice.',
      ],
      [
        'TIN',
        'Optional',
        'Customer TIN if applicable.',
      ],
      [
        'Item Code',
        'Required',
        'Product SKU code. Automatically matched against company Item Masterdata.',
      ],
      [
        'Item Description',
        'Optional*',
        'Auto-filled from Item Masterdata when Item Code matches. Required only for items not yet in Item Masterdata.',
      ],
      [
        'Qty',
        'Required',
        'Positive quantity (> 0). For multi-UOM items, put each UOM on its own row with the same Invoice Code and Item Code.',
      ],
      [
        'UOM',
        'Required',
        'CS (Case), SC (Subcase), or PC (Piece). Multi-UOM rows for the same item are auto-ordered CS -> SC -> PC.',
      ],
      [
        'Unit Price',
        'Optional*',
        'VAT-inclusive unit price. If left blank, automatically pulled from Item Masterdata (CS/SC/PC column).',
      ],
      [
        'Line Amount',
        'Optional*',
        'Exact line total from SFA (preserves rounding). If blank, auto-calculated as Qty x Unit Price.',
      ],
      [
        'SI No.',
        'Optional',
        'Leave blank to assign later via Bulk Edit SI. If filled, enter 1 SI per page (e.g. 168892 or 168886,168887 or 168886-887) from this salesman\'s active booklets.',
      ],
    ];
    for (final r in rows) {
      guide.appendRow([
        TextCellValue(r[0]),
        TextCellValue(r[1]),
        TextCellValue(r[2]),
      ]);
    }

    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 13,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {0, 1, 2, 5, 6, 9, 12},
      rightAlignCols: const {8, 10, 11},
      boldCols: const {1, 11},
      customColWidths: const {
        0: 14,
        1: 20,
        2: 16,
        3: 26,
        4: 32,
        5: 16,
        6: 13,
        7: 34,
        8: 10,
        9: 9,
        10: 13,
        11: 14,
        12: 14,
      },
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: guide,
      columnCount: 3,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.amber,
      centerAlignCols: const {1},
      boldCols: const {0},
      customColWidths: const {0: 20, 1: 14, 2: 72},
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate Transactions Import template.');
    }
    return encoded;
  }

  /// Builds a downloadable 2-sheet `.xlsx` template for **Bulk Multi-Salesman**
  /// transaction imports, with `Salesman Code` as Column 1 so missing DMS
  /// invoices for multiple salesmen and dates can be uploaded in one file.
  static List<int> buildBulkTemplateWorkbookBytes({
    String? sampleDate,
    List<String> sampleSalesmanCodes = const [],
  }) {
    final dateStr = (sampleDate?.trim().isNotEmpty == true)
        ? sampleDate!.trim()
        : _routeDateFmt.format(DateTime.now());
    final sampleCode1 = sampleSalesmanCodes.isNotEmpty
        ? sampleSalesmanCodes.first
        : 'KEA0004';
    final sampleCode2 = sampleSalesmanCodes.length >= 2
        ? sampleSalesmanCodes[1]
        : 'KEA0005';

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != bulkTemplateSheetName) {
      excel.rename(defaultSheet, bulkTemplateSheetName);
    }

    final sheet = excel[bulkTemplateSheetName];
    sheet.appendRow([
      TextCellValue('Salesman Code'),
      TextCellValue('Invoice Date'),
      TextCellValue('Invoice Code'),
      TextCellValue('Customer Code'),
      TextCellValue('Customer Name'),
      TextCellValue('Address'),
      TextCellValue('TIN'),
      TextCellValue('Item Code'),
      TextCellValue('Item Description'),
      TextCellValue('Qty'),
      TextCellValue('UOM'),
      TextCellValue('Unit Price'),
      TextCellValue('Line Amount'),
      TextCellValue('SI No.'),
    ]);

    sheet.appendRow([
      TextCellValue(sampleCode1),
      TextCellValue(dateStr),
      TextCellValue('CBINV-BULK-001'),
      TextCellValue('MDIC1000649'),
      TextCellValue('SAMPLE SARI-SARI STORE'),
      TextCellValue('CABANATUAN CITY NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('6801'),
      TextCellValue('C2 SOLO APPLE SW 230ML x 24'),
      const IntCellValue(2),
      TextCellValue('CS'),
      const DoubleCellValue(326.31),
      const DoubleCellValue(652.62),
      TextCellValue(''),
    ]);
    sheet.appendRow([
      TextCellValue(sampleCode1),
      TextCellValue(dateStr),
      TextCellValue('CBINV-BULK-001'),
      TextCellValue('MDIC1000649'),
      TextCellValue('SAMPLE SARI-SARI STORE'),
      TextCellValue('CABANATUAN CITY NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('6801'),
      TextCellValue('C2 SOLO APPLE SW 230ML x 24'),
      const IntCellValue(4),
      TextCellValue('PC'),
      const DoubleCellValue(13.60),
      const DoubleCellValue(54.39),
      TextCellValue(''),
    ]);
    sheet.appendRow([
      TextCellValue(sampleCode2),
      TextCellValue(dateStr),
      TextCellValue('CBINV-BULK-002'),
      TextCellValue('NEW'),
      TextCellValue('SECOND SALESMAN STORE'),
      TextCellValue('SANTA ROSA NUEVA ECIJA'),
      TextCellValue(''),
      TextCellValue('10001'),
      TextCellValue(''),
      const IntCellValue(5),
      TextCellValue('PC'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
    ]);

    final guide = excel[instructionsSheetName];
    guide.appendRow([
      TextCellValue('Column'),
      TextCellValue('Required?'),
      TextCellValue('Notes / Accepted Formats'),
    ]);
    const rows = [
      [
        'Salesman Code',
        'Required',
        'Matches each salesman\'s DMS Reference Code (set in Users -> + -> Salesmen Reference Code Management), email prefix (e.g. KEA0004), or email.',
      ],
      [
        'Invoice Date',
        'Recommended',
        'YYYY-MM-DD (e.g. 2026-12-10), MM/DD/YYYY, DD-MMM-YYYY, or Excel Date. Blank defaults to the fallback date chosen in the import dialog.',
      ],
      [
        'Invoice Code',
        'Required',
        'Rows sharing (Salesman Code + Invoice Date + Invoice Code) are grouped into one invoice. Existing invoices on that salesman & date are skipped automatically.',
      ],
      ['Customer Code', 'Optional', 'SFA customer code. Defaults to NEW if blank.'],
      ['Customer Name', 'Required', 'Registered customer / store name.'],
      ['Address', 'Optional', 'Customer address displayed on the Sales Invoice.'],
      ['TIN', 'Optional', 'Customer TIN if applicable.'],
      ['Item Code', 'Required', 'Product SKU code matched against company Item Masterdata.'],
      [
        'Item Description',
        'Optional*',
        'Auto-filled from Item Masterdata when Item Code matches.',
      ],
      ['Qty', 'Required', 'Positive quantity (> 0).'],
      ['UOM', 'Required', 'CS (Case), SC (Subcase), or PC (Piece).'],
      [
        'Unit Price',
        'Optional*',
        'VAT-inclusive unit price. Blank pulls from Item Masterdata (CS/SC/PC).',
      ],
      [
        'Line Amount',
        'Optional*',
        'Exact line total from DMS/SFA. Blank auto-calculates Qty x Unit Price.',
      ],
      [
        'SI No.',
        'Optional',
        'Optional SI series from that salesman\'s active booklets (leave blank to assign later).',
      ],
    ];
    for (final r in rows) {
      guide.appendRow([
        TextCellValue(r[0]),
        TextCellValue(r[1]),
        TextCellValue(r[2]),
      ]);
    }

    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 14,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {0, 1, 2, 3, 6, 7, 10, 13},
      rightAlignCols: const {9, 11, 12},
      boldCols: const {0, 2, 12},
      customColWidths: const {
        0: 15,
        1: 14,
        2: 20,
        3: 16,
        4: 26,
        5: 32,
        6: 16,
        7: 13,
        8: 34,
        9: 10,
        10: 9,
        11: 13,
        12: 14,
        13: 14,
      },
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: guide,
      columnCount: 3,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.amber,
      centerAlignCols: const {1},
      boldCols: const {0},
      customColWidths: const {0: 20, 1: 14, 2: 72},
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate Bulk Transactions Import template.');
    }
    return encoded;
  }

  /// Builds a case-insensitive lookup map from DMS Reference Code, email
  /// prefix, and full email to [AppUser].
  static Map<String, AppUser> _buildSalesmanCodeLookup(List<AppUser> salesmen) {
    final lookup = <String, AppUser>{};
    // Register full email & prefix first so explicit DMS ref codes take priority.
    for (final s in salesmen) {
      final emailKey = _normalizeCode(s.email);
      if (emailKey.isNotEmpty) lookup.putIfAbsent(emailKey, () => s);
      final prefixKey = _normalizeCode(s.emailPrefix);
      if (prefixKey.isNotEmpty) lookup.putIfAbsent(prefixKey, () => s);
    }
    for (final s in salesmen) {
      final ref = s.salesmanRefCode?.trim();
      if (ref != null && ref.isNotEmpty) {
        lookup[_normalizeCode(ref)] = s;
      }
    }
    return lookup;
  }

  /// Scans a bulk multi-salesman spreadsheet and returns the affected
  /// `salesmanUid -> Set<YYYY-MM-DD>` pairs so the caller can fetch only the
  /// needed existing routes & SI booklets from Firestore before full parsing.
  static Map<String, Set<String>> extractBulkAffectedSalesmenAndDates({
    required Uint8List bytes,
    required String fileName,
    required String defaultRouteDate,
    required List<AppUser> salesmen,
  }) {
    final rows = _decodeSpreadsheetRows(bytes: bytes, fileName: fileName);
    if (rows.isEmpty) return const {};

    final headerMap = _detectHeaderColumns(rows.first);
    final hasHeader = headerMap != null;
    final startIdx = hasHeader ? 1 : 0;
    final colSalesman = headerMap?['salesmanCode'] ?? 0;
    final colDate = headerMap?['invoiceDate'] ?? 1;
    final lookup = _buildSalesmanCodeLookup(salesmen);

    final out = <String, Set<String>>{};
    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (_isRowBlank(row)) continue;
      final rawCode = colSalesman < row.length
          ? _cellToString(row[colSalesman]).trim()
          : '';
      if (rawCode.isEmpty) continue;
      final salesman = lookup[_normalizeCode(rawCode)];
      if (salesman == null) continue;

      final rawDate = colDate < row.length ? row[colDate] : null;
      final parsedDate = _parseDateCell(rawDate);
      final routeDate =
          parsedDate != null ? _routeDateFmt.format(parsedDate) : defaultRouteDate;
      out.putIfAbsent(salesman.uid, () => <String>{}).add(routeDate);
    }
    return out;
  }

  /// Parses and validates a **Bulk Multi-Salesman** `.xlsx` or `.csv` file,
  /// matching each row's `Salesman Code` to a salesman in [salesmen] and
  /// validating/paginating each salesman's transactions with Item Masterdata,
  /// duplicate skipping, and optional SI booklet checking.
  static BulkTransactionImportParseResult parseBulkImportBytes({
    required Uint8List bytes,
    required String fileName,
    required String defaultRouteDate,
    required List<AppUser> salesmen,
    Map<String, List<RouteTransaction>> existingTransactionsBySalesman =
        const {},
    Map<String, SalesmanSiBookletState?> bookletStatesBySalesman = const {},
    Map<String, int> linesPerPageBySalesman = const {},
    int defaultLinesPerPage = InvoicePaginator.maxLinesPerPage,
    ItemMasterdata? itemMasterdata,
    String? actorUid,
    String? actorName,
    bool overrideExistingSi = false,
    DateTime? now,
  }) {
    final rows = _decodeSpreadsheetRows(bytes: bytes, fileName: fileName);
    if (rows.isEmpty) {
      return const BulkTransactionImportParseResult(
        buckets: [],
        globalErrors: [
          ImportRowIssue(
            rowNumber: 1,
            message: 'The selected file has no rows.',
          ),
        ],
        totalRowsRead: 0,
        headerDetected: false,
      );
    }

    final headerMap = _detectHeaderColumns(rows.first);
    final headerDetected = headerMap != null;
    if (headerDetected && !headerMap.containsKey('salesmanCode')) {
      return const BulkTransactionImportParseResult(
        buckets: [],
        globalErrors: [
          ImportRowIssue(
            rowNumber: 1,
            message:
                'Missing "Salesman Code" column header. Download the Bulk Template (.xlsx) or switch to Single Salesman mode.',
          ),
        ],
        totalRowsRead: 0,
        headerDetected: true,
      );
    }

    final startIdx = headerDetected ? 1 : 0;
    final colSalesman = headerMap?['salesmanCode'] ?? 0;
    final colDate = headerMap?['invoiceDate'] ?? 1;
    final colInvCode = headerMap?['invoiceCode'] ?? 2;
    final colCustCode = headerMap?['customerCode'] ?? 3;
    final colCustName = headerMap?['customerName'] ?? 4;
    final colAddress = headerMap?['address'] ?? 5;
    final colTin = headerMap?['tin'] ?? 6;
    final colItemCode = headerMap?['itemCode'] ?? 7;
    final colItemDesc = headerMap?['itemDescription'] ?? 8;
    final colQty = headerMap?['qty'] ?? 9;
    final colUom = headerMap?['uom'] ?? 10;
    final colUnitPrice = headerMap?['unitPrice'] ?? 11;
    final colLineAmount = headerMap?['lineAmount'] ?? 12;
    final colSiNo = headerMap?['siNo'] ?? 13;

    final lookup = _buildSalesmanCodeLookup(salesmen);
    final globalErrors = <ImportRowIssue>[];
    final salesmanOrder = <String>[];
    final salesmanByUid = <String, AppUser>{};
    final rowsBySalesman = <String, List<({int excelRowNo, List<dynamic> row})>>{};
    var totalRowsRead = 0;

    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (_isRowBlank(row)) continue;
      totalRowsRead++;
      final excelRowNo = i + 1;
      final rawCode = colSalesman < row.length
          ? _cellToString(row[colSalesman]).trim()
          : '';
      final rawInv = colInvCode < row.length
          ? _cellToString(row[colInvCode]).trim()
          : '';

      if (rawCode.isEmpty) {
        globalErrors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: rawInv.isEmpty ? null : rawInv,
            message: 'Missing Salesman Code.',
          ),
        );
        continue;
      }

      final matched = lookup[_normalizeCode(rawCode)];
      if (matched == null) {
        globalErrors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: rawInv.isEmpty ? null : rawInv,
            message:
                'Unknown Salesman Code "$rawCode". Check Users -> Salesmen Reference Code Management or enable "Include Booking".',
          ),
        );
        continue;
      }

      if (!rowsBySalesman.containsKey(matched.uid)) {
        salesmanOrder.add(matched.uid);
        salesmanByUid[matched.uid] = matched;
        rowsBySalesman[matched.uid] = [];
      }
      rowsBySalesman[matched.uid]!.add((excelRowNo: excelRowNo, row: row));
    }

    final buckets = <BulkSalesmanImportBucket>[];
    for (final uid in salesmanOrder) {
      final salesman = salesmanByUid[uid]!;
      final repName = (salesman.name?.trim().isNotEmpty == true)
          ? salesman.name!.trim().toUpperCase()
          : salesman.displaySalesmanCode;
      final repCode = salesman.displaySalesmanCode;

      final res = _parseIndexedRowsForSalesman(
        indexedRows: rowsBySalesman[uid]!,
        headerDetected: headerDetected,
        colDate: colDate,
        colInvCode: colInvCode,
        colCustCode: colCustCode,
        colCustName: colCustName,
        colAddress: colAddress,
        colTin: colTin,
        colItemCode: colItemCode,
        colItemDesc: colItemDesc,
        colQty: colQty,
        colUom: colUom,
        colUnitPrice: colUnitPrice,
        colLineAmount: colLineAmount,
        colSiNo: colSiNo,
        defaultRouteDate: defaultRouteDate,
        salesRepName: repName,
        salesRepCode: repCode,
        actorUid: actorUid,
        actorName: actorName,
        itemMasterdata: itemMasterdata,
        existingTransactions: existingTransactionsBySalesman[uid] ?? const [],
        bookletState: bookletStatesBySalesman[uid],
        linesPerPage: linesPerPageBySalesman[uid] ?? defaultLinesPerPage,
        overrideExistingSi: overrideExistingSi,
        now: now,
      );
      buckets.add(BulkSalesmanImportBucket(salesman: salesman, result: res));
    }

    return BulkTransactionImportParseResult(
      buckets: List.unmodifiable(buckets),
      globalErrors: List.unmodifiable(globalErrors),
      totalRowsRead: totalRowsRead,
      headerDetected: headerDetected,
    );
  }

  /// Extracts all unique `YYYY-MM-DD` route dates present in the uploaded file
  /// so the caller can fetch existing routes for those exact dates before
  /// running full duplicate & SI validation.
  static Set<String> extractAffectedDates({
    required Uint8List bytes,
    required String fileName,
    required String defaultRouteDate,
  }) {
    final rows = _decodeSpreadsheetRows(bytes: bytes, fileName: fileName);
    if (rows.isEmpty) return {defaultRouteDate};

    final headerMap = _detectHeaderColumns(rows.first);
    final startIdx = headerMap != null ? 1 : 0;
    final dateCol = headerMap?['invoiceDate'] ?? 0;
    final dates = <String>{};

    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (_isRowBlank(row)) continue;
      final rawDate = dateCol < row.length ? row[dateCol] : null;
      final parsed = _parseDateCell(rawDate);
      if (parsed != null) {
        dates.add(_routeDateFmt.format(parsed));
      } else {
        dates.add(defaultRouteDate);
      }
    }
    if (dates.isEmpty) dates.add(defaultRouteDate);
    return dates;
  }

  /// Parses and validates an uploaded `.xlsx` or `.csv` file into grouped,
  /// 9-line paginated [RouteTransaction]s ready for atomic Firestore import.
  static TransactionImportParseResult parseImportBytes({
    required Uint8List bytes,
    required String fileName,
    required String defaultRouteDate,
    required String salesRepName,
    required String salesRepCode,
    String? actorUid,
    String? actorName,
    ItemMasterdata? itemMasterdata,
    List<RouteTransaction> existingTransactions = const [],
    SalesmanSiBookletState? bookletState,
    int linesPerPage = InvoicePaginator.maxLinesPerPage,
    bool overrideExistingSi = false,
    DateTime? now,
  }) {
    final rows = _decodeSpreadsheetRows(bytes: bytes, fileName: fileName);
    if (rows.isEmpty) {
      return TransactionImportParseResult(
        readyInvoices: const [],
        skippedDuplicates: const [],
        errors: const [
          ImportRowIssue(
            rowNumber: 1,
            message: 'The selected file has no rows.',
          ),
        ],
        affectedDates: {defaultRouteDate},
        totalRowsRead: 0,
        headerDetected: false,
      );
    }

    final headerMap = _detectHeaderColumns(rows.first);
    final headerDetected = headerMap != null;
    final startIdx = headerDetected ? 1 : 0;

    final colDate = headerMap?['invoiceDate'] ?? 0;
    final colInvCode = headerMap?['invoiceCode'] ?? 1;
    final colCustCode = headerMap?['customerCode'] ?? 2;
    final colCustName = headerMap?['customerName'] ?? 3;
    final colAddress = headerMap?['address'] ?? 4;
    final colTin = headerMap?['tin'] ?? 5;
    final colItemCode = headerMap?['itemCode'] ?? 6;
    final colItemDesc = headerMap?['itemDescription'] ?? 7;
    final colQty = headerMap?['qty'] ?? 8;
    final colUom = headerMap?['uom'] ?? 9;
    final colUnitPrice = headerMap?['unitPrice'] ?? 10;
    final colLineAmount = headerMap?['lineAmount'] ?? 11;
    final colSiNo = headerMap?['siNo'] ?? 12;

    final indexedRows = <({int excelRowNo, List<dynamic> row})>[];
    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (_isRowBlank(row)) continue;
      indexedRows.add((excelRowNo: i + 1, row: row));
    }

    return _parseIndexedRowsForSalesman(
      indexedRows: indexedRows,
      headerDetected: headerDetected,
      colDate: colDate,
      colInvCode: colInvCode,
      colCustCode: colCustCode,
      colCustName: colCustName,
      colAddress: colAddress,
      colTin: colTin,
      colItemCode: colItemCode,
      colItemDesc: colItemDesc,
      colQty: colQty,
      colUom: colUom,
      colUnitPrice: colUnitPrice,
      colLineAmount: colLineAmount,
      colSiNo: colSiNo,
      defaultRouteDate: defaultRouteDate,
      salesRepName: salesRepName,
      salesRepCode: salesRepCode,
      actorUid: actorUid,
      actorName: actorName,
      itemMasterdata: itemMasterdata,
      existingTransactions: existingTransactions,
      bookletState: bookletState,
      linesPerPage: linesPerPage,
      overrideExistingSi: overrideExistingSi,
      now: now,
    );
  }

  static TransactionImportParseResult _parseIndexedRowsForSalesman({
    required List<({int excelRowNo, List<dynamic> row})> indexedRows,
    required bool headerDetected,
    required int colDate,
    required int colInvCode,
    required int colCustCode,
    required int colCustName,
    required int colAddress,
    required int colTin,
    required int colItemCode,
    required int colItemDesc,
    required int colQty,
    required int colUom,
    required int colUnitPrice,
    required int colLineAmount,
    required int colSiNo,
    required String defaultRouteDate,
    required String salesRepName,
    required String salesRepCode,
    String? actorUid,
    String? actorName,
    ItemMasterdata? itemMasterdata,
    List<RouteTransaction> existingTransactions = const [],
    SalesmanSiBookletState? bookletState,
    int linesPerPage = InvoicePaginator.maxLinesPerPage,
    bool overrideExistingSi = false,
    DateTime? now,
  }) {
    final effectiveLinesPerPage =
        InvoicePaginator.normalizeLinesPerPage(linesPerPage);
    final masterByCode = _buildMasterEntryLookup(itemMasterdata);
    final defaultDateObj =
        _parseDateString(defaultRouteDate) ?? (now ?? DateTime.now());
    final baseTime = now ?? DateTime.now();

    final errors = <ImportRowIssue>[];
    final parsedLines = <_RawImportedLine>[];
    final affectedDates = <String>{};
    var totalRowsRead = 0;

    // Lookup existing transactions by `(routeDate, INVOICE_CODE)` so that when
    // `overrideExistingSi` is enabled we can update SI numbers even from
    // minimal spreadsheets (Date + Invoice Code + SI No.) without requiring
    // line item columns.
    final existingByKey = <String, RouteTransaction>{};
    for (final tx in existingTransactions) {
      final inv = tx.invoiceCode.trim().toUpperCase();
      if (inv.isNotEmpty) {
        existingByKey['${tx.routeDate.trim()}|$inv'] = tx;
      }
    }
    final existingOverrideOrder = <String>[];
    final existingOverrideBuckets =
        <String, ({int firstRow, RouteTransaction tx, String rawSiText, int rowCount})>{};

    for (final entry in indexedRows) {
      final row = entry.row;
      if (_isRowBlank(row)) continue;
      totalRowsRead++;
      final excelRowNo = entry.excelRowNo;

      String cellStr(int idx) {
        if (idx < 0 || idx >= row.length) return '';
        return _cellToString(row[idx]).trim();
      }

      final rawDateCell =
          (colDate >= 0 && colDate < row.length) ? row[colDate] : null;
      final parsedDate = _parseDateCell(rawDateCell);
      final rawDateText = _cellToString(rawDateCell).trim();
      if (rawDateText.isNotEmpty && parsedDate == null) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: cellStr(colInvCode),
            message: 'Invalid Invoice Date "$rawDateText". Use YYYY-MM-DD.',
          ),
        );
        continue;
      }

      final effectiveDate = parsedDate ??
          DateTime(
            defaultDateObj.year,
            defaultDateObj.month,
            defaultDateObj.day,
            baseTime.hour,
            baseTime.minute,
            baseTime.second,
          );
      final routeDate = _routeDateFmt.format(effectiveDate);
      affectedDates.add(routeDate);

      final invoiceCode = cellStr(colInvCode);
      if (invoiceCode.isEmpty) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            message: 'Missing Invoice Code.',
          ),
        );
        continue;
      }

      final invoiceKey = '$routeDate|${invoiceCode.toUpperCase()}';
      if (overrideExistingSi && existingByKey.containsKey(invoiceKey)) {
        final rawSiText = cellStr(colSiNo);
        final prev = existingOverrideBuckets[invoiceKey];
        if (prev == null) {
          existingOverrideOrder.add(invoiceKey);
          existingOverrideBuckets[invoiceKey] = (
            firstRow: excelRowNo,
            tx: existingByKey[invoiceKey]!,
            rawSiText: rawSiText,
            rowCount: 1,
          );
        } else {
          existingOverrideBuckets[invoiceKey] = (
            firstRow: prev.firstRow,
            tx: prev.tx,
            rawSiText: prev.rawSiText.isNotEmpty ? prev.rawSiText : rawSiText,
            rowCount: prev.rowCount + 1,
          );
        }
        continue;
      }

      final customerName = cellStr(colCustName);
      final customerCode =
          cellStr(colCustCode).isEmpty ? 'NEW' : cellStr(colCustCode);
      final address = cellStr(colAddress);
      final tinRaw = cellStr(colTin);
      final tin = tinRaw.isEmpty ? null : tinRaw;

      final itemCode = cellStr(colItemCode);
      final excelDesc = cellStr(colItemDesc);
      if (itemCode.isEmpty) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: invoiceCode,
            message: 'Missing Item Code.',
          ),
        );
        continue;
      }

      final qty = _parsePositiveNumber(cellStr(colQty));
      if (qty == null || qty <= 0) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: invoiceCode,
            message: 'Invalid Qty "${cellStr(colQty)}" (must be > 0).',
          ),
        );
        continue;
      }

      final rawUom = cellStr(colUom);
      final uom = normalizeUom(rawUom);
      if (uom != 'CS' && uom != 'SC' && uom != 'PC') {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: invoiceCode,
            message:
                'Unsupported UOM "$rawUom" (expected CS, SC, or PC).',
          ),
        );
        continue;
      }

      final masterEntry = _lookupMasterEntry(itemCode, masterByCode);
      final usedMasterDesc =
          masterEntry != null && masterEntry.description.trim().isNotEmpty;
      final resolvedDesc = usedMasterDesc
          ? masterEntry.description.trim()
          : excelDesc;
      if (resolvedDesc.isEmpty) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRowNo,
            invoiceCode: invoiceCode,
            message:
                'Item "$itemCode" is not in Item Masterdata and has no Item Description in Excel.',
          ),
        );
        continue;
      }

      final excelUnitPrice =
          ItemMasterEntry.parseOptionalPrice(cellStr(colUnitPrice));
      final excelLineAmount =
          ItemMasterEntry.parseOptionalPrice(cellStr(colLineAmount));

      double unitPrice;
      double lineAmount;
      var usedMasterPrice = false;

      if (excelUnitPrice != null && excelLineAmount != null) {
        unitPrice = InvoicePaginator.round2(excelUnitPrice);
        lineAmount = InvoicePaginator.round2(excelLineAmount);
      } else if (excelUnitPrice != null) {
        unitPrice = InvoicePaginator.round2(excelUnitPrice);
        lineAmount = InvoicePaginator.round2(unitPrice * qty);
      } else if (excelLineAmount != null) {
        lineAmount = InvoicePaginator.round2(excelLineAmount);
        unitPrice = InvoicePaginator.round2(lineAmount / qty);
      } else {
        final masterPrice = masterEntry?.priceForUom(uom);
        if (masterPrice == null || masterPrice <= 0) {
          errors.add(
            ImportRowIssue(
              rowNumber: excelRowNo,
              invoiceCode: invoiceCode,
              message:
                  'Missing Unit Price / Line Amount for "$itemCode" ($uom) and no $uom price found in Item Masterdata.',
            ),
          );
          continue;
        }
        unitPrice = InvoicePaginator.round2(masterPrice);
        lineAmount = InvoicePaginator.round2(unitPrice * qty);
        usedMasterPrice = true;
      }

      final rawSiText = cellStr(colSiNo);

      parsedLines.add(
        _RawImportedLine(
          rowNumber: excelRowNo,
          routeDate: routeDate,
          capturedAt: effectiveDate,
          invoiceDateDisplay: _invoiceDateFmt.format(effectiveDate),
          invoiceCode: invoiceCode,
          customerCode: customerCode,
          customerName: customerName,
          address: address,
          tin: tin,
          itemCode: itemCode,
          itemDescription: resolvedDesc,
          qty: qty,
          uom: uom,
          unitPrice: unitPrice,
          lineAmount: lineAmount,
          rawSiText: rawSiText,
          usedMasterDesc: usedMasterDesc,
          usedMasterPrice: usedMasterPrice,
        ),
      );
    }

    // Group valid lines into invoices by (routeDate, invoiceCode) preserving order
    final groupOrder = <String>[];
    final groupedLines = <String, List<_RawImportedLine>>{};
    for (final line in parsedLines) {
      final key = '${line.routeDate}|${line.invoiceCode.toUpperCase()}';
      if (!groupedLines.containsKey(key)) {
        groupOrder.add(key);
        groupedLines[key] = <_RawImportedLine>[];
      }
      groupedLines[key]!.add(line);
    }

    // Existing invoice keys for duplicate skipping
    final existingInvoiceKeys = <String>{
      for (final tx in existingTransactions)
        if (tx.invoiceCode.trim().isNotEmpty)
          '${tx.routeDate.trim()}|${tx.invoiceCode.trim().toUpperCase()}',
    };

    final readyInvoices = <ImportedTransactionPreview>[];
    final siOverrides = <ExistingInvoiceSiOverride>[];
    final skippedDuplicates = <SkippedDuplicateInvoice>[];

    var workingBookletState = bookletState;
    var bookletMutated = false;
    final workingAllTransactions =
        List<RouteTransaction>.from(existingTransactions);

    // Process SI overrides on existing invoices first (swap-safe two-phase
    // release + assign so renumbering/shifting multiple invoices in one upload
    // never triggers false self-collisions).
    if (overrideExistingSi && existingOverrideOrder.isNotEmpty) {
      final candidates = <({
        int rowNumber,
        RouteTransaction existingTx,
        List<String> normalizedSis,
        List<int> numerics,
      })>[];

      for (final key in existingOverrideOrder) {
        final bucket = existingOverrideBuckets[key]!;
        final existingTx = bucket.tx;
        final rawSiText = bucket.rawSiText.trim();
        if (rawSiText.isEmpty) {
          skippedDuplicates.add(
            SkippedDuplicateInvoice(
              routeDate: existingTx.routeDate,
              invoiceCode: existingTx.invoiceCode,
              customerName: existingTx.customerName,
              lineItemCount: bucket.rowCount,
            ),
          );
          continue;
        }

        final parsedSis = parseSiSeriesCell(rawSiText);
        if (parsedSis == null || parsedSis.isEmpty) {
          errors.add(
            ImportRowIssue(
              rowNumber: bucket.firstRow,
              invoiceCode: existingTx.invoiceCode,
              message:
                  'Invalid SI No. "$rawSiText". Use digits (e.g. 168892 or 168886,168887 or 168886-887).',
            ),
          );
          continue;
        }

        final expectedPages =
            existingTx.pageCount > 0 ? existingTx.pageCount : 1;
        if (parsedSis.length != expectedPages) {
          errors.add(
            ImportRowIssue(
              rowNumber: bucket.firstRow,
              invoiceCode: existingTx.invoiceCode,
              message:
                  'Existing invoice ${existingTx.invoiceCode} has $expectedPages page(s) but SI No. "$rawSiText" lists ${parsedSis.length} SI number(s).',
            ),
          );
          continue;
        }

        if (workingBookletState == null || !workingBookletState.hasBooklets) {
          errors.add(
            ImportRowIssue(
              rowNumber: bucket.firstRow,
              invoiceCode: existingTx.invoiceCode,
              message:
                  'Cannot override SI No. "$rawSiText": this salesman has no SI booklets configured.',
            ),
          );
          continue;
        }

        final normalizedSis = <String>[];
        final numerics = <int>[];
        final seenInInvoice = <int>{};
        String? bookletError;
        for (final s in parsedSis) {
          final n = int.tryParse(s.trim());
          if (n == null) {
            bookletError = 'Invalid SI number "$s".';
            break;
          }
          if (!seenInInvoice.add(n)) {
            bookletError =
                'Duplicate SI number "$s" listed across pages of ${existingTx.invoiceCode}.';
            break;
          }
          final booklet =
              SiSeriesEngine.findBookletContaining(workingBookletState, n);
          if (booklet == null) {
            bookletError =
                'SI number "$s" does not belong to any booklet assigned to this salesman.';
            break;
          }
          normalizedSis.add(booklet.formatValue(n));
          numerics.add(n);
        }
        if (bookletError != null) {
          errors.add(
            ImportRowIssue(
              rowNumber: bucket.firstRow,
              invoiceCode: existingTx.invoiceCode,
              message: 'SI No. "$rawSiText" rejected: $bookletError',
            ),
          );
          continue;
        }

        // Skip cleanly if the existing invoice already has these exact SI numbers.
        final currentPages = List<String?>.generate(
          expectedPages,
          (i) => i < existingTx.pageSiNumbers.length
              ? existingTx.pageSiNumbers[i]?.trim()
              : null,
        );
        var identical = true;
        for (var i = 0; i < expectedPages; i++) {
          final cur = currentPages[i] ?? '';
          final req = normalizedSis[i];
          final curNum = int.tryParse(cur);
          final reqNum = int.tryParse(req);
          if (cur.isEmpty ||
              (curNum != null && reqNum != null ? curNum != reqNum : cur != req)) {
            identical = false;
            break;
          }
        }
        if (identical) {
          skippedDuplicates.add(
            SkippedDuplicateInvoice(
              routeDate: existingTx.routeDate,
              invoiceCode: existingTx.invoiceCode,
              customerName: existingTx.customerName,
              lineItemCount: bucket.rowCount,
            ),
          );
          continue;
        }

        candidates.add((
          rowNumber: bucket.firstRow,
          existingTx: existingTx,
          normalizedSis: normalizedSis,
          numerics: numerics,
        ));
      }

      // Fixed-point collision validation so valid swaps/shifts succeed while
      // collisions against non-overridden invoices, voids, or duplicate rows in
      // the same file are cleanly rejected without mutating booklets.
      var surviving = List.of(candidates);
      var changed = true;
      while (changed && surviving.isNotEmpty && workingBookletState != null) {
        changed = false;
        final survivingIds =
            surviving.map((c) => c.existingTx.transactionId).toSet();
        final blocked = <int>{
          for (final v in workingBookletState.recentVoids)
            if (v.numericValue > 0) v.numericValue,
        };
        for (final tx in workingAllTransactions) {
          for (final v in tx.voidedSiEntries) {
            if (v.numericValue > 0) blocked.add(v.numericValue);
          }
          if (survivingIds.contains(tx.transactionId)) continue;
          for (final raw in tx.pageSiNumbers) {
            final n = int.tryParse(raw?.trim() ?? '');
            if (n != null) blocked.add(n);
          }
        }

        final claimedByBatch = <int, String>{};
        final nextSurviving = <({
          int rowNumber,
          RouteTransaction existingTx,
          List<String> normalizedSis,
          List<int> numerics,
        })>[];

        for (final cand in surviving) {
          String? collisionMsg;
          for (var i = 0; i < cand.numerics.length; i++) {
            final n = cand.numerics[i];
            final formatted = cand.normalizedSis[i];
            if (blocked.contains(n)) {
              collisionMsg =
                  'SI number "$formatted" is already used by another invoice or voided.';
              break;
            }
            final otherInv = claimedByBatch[n];
            if (otherInv != null) {
              collisionMsg =
                  'SI number "$formatted" is also assigned to invoice $otherInv in this upload.';
              break;
            }
          }
          if (collisionMsg != null) {
            errors.add(
              ImportRowIssue(
                rowNumber: cand.rowNumber,
                invoiceCode: cand.existingTx.invoiceCode,
                message: 'SI override rejected: $collisionMsg',
              ),
            );
            changed = true;
            continue;
          }
          for (final n in cand.numerics) {
            claimedByBatch[n] = cand.existingTx.invoiceCode;
          }
          nextSurviving.add(cand);
        }
        surviving = nextSurviving;
      }

      if (surviving.isNotEmpty && workingBookletState != null) {
        // Phase 1: release old SIs for all approved overrides
        final clearedByTxId = <String, RouteTransaction>{};
        for (final cand in surviving) {
          final orig = cand.existingTx;
          if (orig.hasAnySiAssigned) {
            final rem = SiSeriesEngine.removeSiFromTransaction(
              state: workingBookletState!,
              transaction: orig,
              now: baseTime,
            );
            workingBookletState = rem.updatedState;
            clearedByTxId[orig.transactionId] = rem.updatedTransaction;
            final idx = workingAllTransactions.indexWhere(
              (t) => t.transactionId == orig.transactionId,
            );
            if (idx >= 0) {
              workingAllTransactions[idx] = rem.updatedTransaction;
            }
          } else {
            clearedByTxId[orig.transactionId] = orig;
          }
        }

        // Phase 2: assign new SIs for all approved overrides
        for (final cand in surviving) {
          final orig = cand.existingTx;
          final cleared = clearedByTxId[orig.transactionId] ?? orig;
          try {
            final adj = SiSeriesEngine.adjustTransactionSiManually(
              state: workingBookletState!,
              transaction: cleared,
              newPageSiNumbers: cand.normalizedSis,
              allSalesmanTransactions: workingAllTransactions,
              now: baseTime,
            );
            final updatedTx = adj.updatedTransaction.copyWith(
              siRevision: orig.siRevision + 1,
            );
            workingBookletState = adj.updatedState;
            bookletMutated = true;
            final idx = workingAllTransactions.indexWhere(
              (t) => t.transactionId == orig.transactionId,
            );
            if (idx >= 0) {
              workingAllTransactions[idx] = updatedTx;
            }
            siOverrides.add(
              ExistingInvoiceSiOverride(
                originalTransaction: orig,
                updatedTransaction: updatedTx,
                previousSiSummary: orig.formattedSiSeriesSummary,
                newSiSummary: updatedTx.formattedSiSeriesSummary,
                rowNumber: cand.rowNumber,
              ),
            );
          } catch (e) {
            errors.add(
              ImportRowIssue(
                rowNumber: cand.rowNumber,
                invoiceCode: orig.invoiceCode,
                message: 'SI override rejected: $e',
              ),
            );
          }
        }
      }
    }

    // Offset seconds slightly per invoice when imported dates lack explicit times
    // so chronological ordering matches row order in Excel.
    var seqOffsetSeconds = 0;

    for (final key in groupOrder) {
      final lines = groupedLines[key]!;
      final first = lines.first;

      // Resolve customer metadata from first non-empty value across rows of this invoice
      final customerName = lines
          .map((l) => l.customerName)
          .firstWhere((v) => v.isNotEmpty, orElse: () => '');
      if (customerName.isEmpty) {
        errors.add(
          ImportRowIssue(
            rowNumber: first.rowNumber,
            invoiceCode: first.invoiceCode,
            message: 'Missing Customer Name for invoice ${first.invoiceCode}.',
          ),
        );
        continue;
      }

      if (existingInvoiceKeys.contains(key)) {
        skippedDuplicates.add(
          SkippedDuplicateInvoice(
            routeDate: first.routeDate,
            invoiceCode: first.invoiceCode,
            customerName: customerName,
            lineItemCount: lines.length,
          ),
        );
        continue;
      }

      final customerCode = lines
          .map((l) => l.customerCode)
          .firstWhere((v) => v.isNotEmpty && v != 'NEW', orElse: () => 'NEW');
      final address = lines
          .map((l) => l.address)
          .firstWhere((v) => v.isNotEmpty, orElse: () => '');
      final tin = lines
          .map((l) => l.tin)
          .firstWhere((v) => v != null && v.isNotEmpty, orElse: () => null);
      final rawSiText = lines
          .map((l) => l.rawSiText)
          .firstWhere((v) => v.isNotEmpty, orElse: () => '');

      final rawItems = <InvoiceLineItem>[
        for (var idx = 0; idx < lines.length; idx++)
          InvoiceLineItem(
            sequence: idx + 1,
            pageNo: 1,
            code: lines[idx].itemCode,
            description: lines[idx].itemDescription,
            qty: lines[idx].qty,
            uom: lines[idx].uom,
            unitPrice: lines[idx].unitPrice,
            totalAmount: lines[idx].lineAmount,
          ),
      ];

      final orderedItems = InvoicePaginator.groupItemsByProductAndUom(rawItems);
      final pages = InvoicePaginator.paginate(
        orderedItems,
        linesPerPage: effectiveLinesPerPage,
      );
      final paginatedItems = pages.expand((p) => p.items).toList();

      var csQty = 0.0;
      var scQty = 0.0;
      var pcQty = 0.0;
      var totalSum = 0.0;
      for (final item in paginatedItems) {
        totalSum += item.totalAmount;
        switch (item.uom) {
          case 'CS':
            csQty += item.qty;
            break;
          case 'SC':
            scQty += item.qty;
            break;
          case 'PC':
            pcQty += item.qty;
            break;
        }
      }

      final capturedAt = first.capturedAt.add(Duration(seconds: seqOffsetSeconds));
      seqOffsetSeconds++;

      var tx = RouteTransaction(
        transactionId: '${first.routeDate}_${first.invoiceCode}',
        routeDate: first.routeDate,
        salesRepName: salesRepName,
        salesRepCode: salesRepCode,
        customerName: customerName,
        customerCode: customerCode,
        address: address,
        tin: tin,
        invoiceCode: first.invoiceCode,
        invoiceDate: first.invoiceDateDisplay,
        items: List.unmodifiable(paginatedItems),
        csQty: InvoicePaginator.round2(csQty),
        scQty: InvoicePaginator.round2(scQty),
        pcQty: InvoicePaginator.round2(pcQty),
        totalAmount: InvoicePaginator.round2(totalSum),
        pageCount: pages.length,
        linesPerPage: effectiveLinesPerPage,
        lat: 0.0,
        lon: 0.0,
        capturedAt: capturedAt,
        pageSiNumbers: List<String?>.filled(pages.length, null),
        isManual: false,
        isImported: true,
        createdBy: actorUid,
        createdByName: actorName,
        uploadStatus: TransactionUploadStatus.uploaded,
      );

      var hasAssignedSi = false;
      if (rawSiText.isNotEmpty) {
        final parsedSis = parseSiSeriesCell(rawSiText);
        if (parsedSis == null || parsedSis.isEmpty) {
          errors.add(
            ImportRowIssue(
              rowNumber: first.rowNumber,
              invoiceCode: first.invoiceCode,
              message:
                  'Invalid SI No. "$rawSiText". Use digits (e.g. 168892 or 168886,168887 or 168886-887).',
            ),
          );
          continue;
        }
        if (parsedSis.length != pages.length) {
          errors.add(
            ImportRowIssue(
              rowNumber: first.rowNumber,
              invoiceCode: first.invoiceCode,
              message:
                  'Invoice ${first.invoiceCode} has ${pages.length} page(s) (${paginatedItems.length} lines) but SI No. "$rawSiText" lists ${parsedSis.length} SI number(s).',
            ),
          );
          continue;
        }
        if (workingBookletState == null || !workingBookletState.hasBooklets) {
          errors.add(
            ImportRowIssue(
              rowNumber: first.rowNumber,
              invoiceCode: first.invoiceCode,
              message:
                  'Cannot assign SI No. "$rawSiText": this salesman has no SI booklets configured. Leave SI No. blank or add booklets first.',
            ),
          );
          continue;
        }

        try {
          final overwrite = SiSeriesEngine.adjustTransactionSiManually(
            state: workingBookletState,
            transaction: tx,
            newPageSiNumbers: parsedSis,
            allSalesmanTransactions: workingAllTransactions,
            now: baseTime,
          );
          tx = overwrite.updatedTransaction;
          workingBookletState = overwrite.updatedState;
          bookletMutated = true;
          hasAssignedSi = true;
        } catch (e) {
          errors.add(
            ImportRowIssue(
              rowNumber: first.rowNumber,
              invoiceCode: first.invoiceCode,
              message: 'SI No. "$rawSiText" rejected: $e',
            ),
          );
          continue;
        }
      }

      workingAllTransactions.add(tx);
      readyInvoices.add(
        ImportedTransactionPreview(
          transaction: tx,
          masterdataDescriptionsUsed:
              lines.where((l) => l.usedMasterDesc).length,
          masterdataPricesUsed: lines.where((l) => l.usedMasterPrice).length,
          hasAssignedSi: hasAssignedSi,
        ),
      );
    }

    return TransactionImportParseResult(
      readyInvoices: List.unmodifiable(readyInvoices),
      siOverrides: List.unmodifiable(siOverrides),
      skippedDuplicates: List.unmodifiable(skippedDuplicates),
      errors: List.unmodifiable(errors),
      updatedBookletState: bookletMutated ? workingBookletState : null,
      affectedDates: affectedDates.isEmpty ? {defaultRouteDate} : affectedDates,
      totalRowsRead: totalRowsRead,
      headerDetected: headerDetected,
    );
  }

  /// Parses an optional `SI No.` cell into a list of formatted SI strings.
  /// Supports:
  /// - Single SI: `168892` -> `['168892']`
  /// - Comma / semicolon separated: `168886, 168887` -> `['168886', '168887']`
  /// - Full or short range: `168886-168888` or `168886-888` -> `['168886', '168887', '168888']`
  static List<String>? parseSiSeriesCell(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return const [];

    final tokens = cleaned
        .split(RegExp(r'[,;\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const [];

    final out = <String>[];
    for (final token in tokens) {
      if (token.contains('-')) {
        final parts = token.split('-');
        if (parts.length != 2) return null;
        final startStr = parts[0].trim();
        var endStr = parts[1].trim();
        if (!RegExp(r'^\d+$').hasMatch(startStr) ||
            !RegExp(r'^\d+$').hasMatch(endStr)) {
          return null;
        }
        // Expand short tail suffix like 168886-888 -> 168888
        if (endStr.length < startStr.length) {
          final prefix = startStr.substring(0, startStr.length - endStr.length);
          endStr = '$prefix$endStr';
        }
        final startNum = int.tryParse(startStr);
        final endNum = int.tryParse(endStr);
        if (startNum == null || endNum == null || endNum < startNum) {
          return null;
        }
        if (endNum - startNum > 50) return null; // guard against absurd ranges
        final padWidth = startStr.length;
        for (var n = startNum; n <= endNum; n++) {
          out.add(formatSiNumber(n, padWidth));
        }
      } else {
        if (!RegExp(r'^\d+$').hasMatch(token)) return null;
        out.add(token);
      }
    }
    return out;
  }

  static List<List<dynamic>> _decodeSpreadsheetRows({
    required Uint8List bytes,
    required String fileName,
  }) {
    final lower = fileName.trim().toLowerCase();
    if (lower.endsWith('.csv') || lower.endsWith('.txt')) {
      final text = utf8.decode(bytes, allowMalformed: true);
      return _parseCsvRows(text);
    }

    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) return const [];

    // Prefer our template sheet names if present, else first non-instructions sheet
    Sheet? targetSheet =
        excel.tables[bulkTemplateSheetName] ?? excel.tables[templateSheetName];
    if (targetSheet == null) {
      for (final entry in excel.tables.entries) {
        if (entry.key.trim().toLowerCase() != 'instructions') {
          targetSheet = entry.value;
          break;
        }
      }
      targetSheet ??= excel.tables.values.first;
    }

    return targetSheet.rows
        .map((row) => row.map((cell) => cell?.value).toList())
        .toList();
  }

  static List<List<String>> _parseCsvRows(String content) {
    final rows = <List<String>>[];
    final currentRow = <String>[];
    final currentCell = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < content.length; i++) {
      final ch = content[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < content.length && content[i + 1] == '"') {
            currentCell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          currentCell.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          currentRow.add(currentCell.toString());
          currentCell.clear();
        } else if (ch == '\r') {
          if (i + 1 < content.length && content[i + 1] == '\n') i++;
          currentRow.add(currentCell.toString());
          currentCell.clear();
          rows.add(List<String>.from(currentRow));
          currentRow.clear();
        } else if (ch == '\n') {
          currentRow.add(currentCell.toString());
          currentCell.clear();
          rows.add(List<String>.from(currentRow));
          currentRow.clear();
        } else {
          currentCell.write(ch);
        }
      }
    }

    if (currentCell.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(currentCell.toString());
      rows.add(List<String>.from(currentRow));
    }

    if (rows.isNotEmpty && rows.first.isNotEmpty) {
      rows.first[0] = rows.first[0].replaceFirst('\uFEFF', '');
    }
    return rows;
  }

  static Map<String, int>? _detectHeaderColumns(List<dynamic> firstRow) {
    final map = <String, int>{};
    for (var i = 0; i < firstRow.length; i++) {
      final h = _cellToString(firstRow[i])
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .trim();
      if (h.isEmpty) continue;

      if (h == 'salesman code' ||
          h == 'salesman ref code' ||
          h == 'salesman ref' ||
          h == 'sales rep code' ||
          h == 'salesrep code' ||
          h == 'rep code' ||
          h == 'dsp code' ||
          h == 'salesman id' ||
          h == 'salesman') {
        map.putIfAbsent('salesmanCode', () => i);
      } else if (h == 'invoice date' ||
          h == 'invoiced date' ||
          h == 'route date' ||
          h == 'date') {
        map.putIfAbsent('invoiceDate', () => i);
      } else if (h == 'invoice code' ||
          h == 'invoice no' ||
          h == 'invoice number' ||
          h == 'invoice') {
        map.putIfAbsent('invoiceCode', () => i);
      } else if (h == 'customer code' || h == 'cust code') {
        map.putIfAbsent('customerCode', () => i);
      } else if (h == 'customer name' ||
          h == 'registered name' ||
          h == 'customer' ||
          h == 'store name') {
        map.putIfAbsent('customerName', () => i);
      } else if (h == 'address' || h == 'customer address') {
        map.putIfAbsent('address', () => i);
      } else if (h == 'tin' || h == 'tax id') {
        map.putIfAbsent('tin', () => i);
      } else if (h == 'item code' ||
          h == 'product code' ||
          h == 'sku' ||
          h == 'sku code' ||
          h == 'code') {
        map.putIfAbsent('itemCode', () => i);
      } else if (h == 'item description' ||
          h == 'product description' ||
          h == 'description' ||
          h == 'item name' ||
          h == 'product name') {
        map.putIfAbsent('itemDescription', () => i);
      } else if (h == 'qty' || h == 'quantity') {
        map.putIfAbsent('qty', () => i);
      } else if (h == 'uom' || h == 'unit' || h == 'unit of measure') {
        map.putIfAbsent('uom', () => i);
      } else if (h == 'unit price' || h == 'price' || h == 'u price') {
        map.putIfAbsent('unitPrice', () => i);
      } else if (h == 'line amount' ||
          h == 'amount' ||
          h == 'line total' ||
          h == 'total' ||
          h == 'total amount') {
        map.putIfAbsent('lineAmount', () => i);
      } else if (h == 'si no' ||
          h == 'si' ||
          h == 'si series' ||
          h == 'si number' ||
          h == 'sales invoice no') {
        map.putIfAbsent('siNo', () => i);
      }
    }

    // Require at least 3 recognizable headers to classify row 1 as header row
    return map.length >= 3 ? map : null;
  }

  static bool _isRowBlank(List<dynamic> row) {
    for (final cell in row) {
      if (_cellToString(cell).trim().isNotEmpty) return false;
    }
    return true;
  }

  static String _cellToString(dynamic cell) {
    if (cell == null) return '';
    if (cell is TextCellValue) return cell.value.text ?? cell.value.toString();
    if (cell is IntCellValue) return cell.value.toString();
    if (cell is DoubleCellValue) {
      final d = cell.value;
      if (d == d.roundToDouble()) return d.toInt().toString();
      return d.toString();
    }
    if (cell is DateCellValue) {
      return '${cell.year.toString().padLeft(4, '0')}-'
          '${cell.month.toString().padLeft(2, '0')}-'
          '${cell.day.toString().padLeft(2, '0')}';
    }
    if (cell is DateTimeCellValue) {
      final dt = DateTime(
        cell.year,
        cell.month,
        cell.day,
        cell.hour,
        cell.minute,
        cell.second,
      );
      return DateFormat('yyyy-MM-dd HH:mm:ss').format(dt);
    }
    if (cell is BoolCellValue) return cell.value.toString();
    if (cell is FormulaCellValue) return cell.formula;
    return cell.toString();
  }

  static DateTime? _parseDateCell(dynamic cell) {
    if (cell == null) return null;
    if (cell is DateCellValue) {
      return DateTime(cell.year, cell.month, cell.day, 9, 0, 0);
    }
    if (cell is DateTimeCellValue) {
      return DateTime(
        cell.year,
        cell.month,
        cell.day,
        cell.hour,
        cell.minute,
        cell.second,
      );
    }
    if (cell is IntCellValue) {
      return _tryExcelSerialDate(cell.value.toDouble());
    }
    if (cell is DoubleCellValue) {
      return _tryExcelSerialDate(cell.value);
    }
    final text = _cellToString(cell).trim();
    if (text.isEmpty) return null;
    final asSerial = double.tryParse(text);
    if (asSerial != null && asSerial > 20000 && asSerial < 80000) {
      return _tryExcelSerialDate(asSerial);
    }
    return _parseDateString(text);
  }

  static DateTime? _tryExcelSerialDate(double serial) {
    if (serial < 20000 || serial > 80000) return null;
    final days = serial.floor();
    final fraction = serial - days;
    final seconds = (fraction * 86400).round();
    // Excel epoch (1899-12-30 accounts for Excel's 1900 leap-year bug)
    return DateTime(1899, 12, 30)
        .add(Duration(days: days, seconds: seconds == 0 ? 32400 : seconds));
  }

  static DateTime? _parseDateString(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return null;

    final sfaParsed = SfaInvoiceParser.tryParseInvoiceDateTime(cleaned);
    if (sfaParsed != null) {
      if (sfaParsed.hour == 0 && sfaParsed.minute == 0 && sfaParsed.second == 0) {
        return DateTime(sfaParsed.year, sfaParsed.month, sfaParsed.day, 9, 0, 0);
      }
      return sfaParsed;
    }

    for (final pattern in const [
      'MM/dd/yyyy hh:mm:ss a',
      'M/d/yyyy h:mm:ss a',
      'MM/dd/yyyy HH:mm:ss',
      'MM/dd/yyyy',
      'M/d/yyyy',
      'yyyy/MM/dd',
      'dd/MM/yyyy',
      'MMM d, yyyy',
      'MMM dd, yyyy',
    ]) {
      try {
        final dt = DateFormat(pattern, 'en_US').parseStrict(cleaned);
        if (dt.hour == 0 && dt.minute == 0 && dt.second == 0) {
          return DateTime(dt.year, dt.month, dt.day, 9, 0, 0);
        }
        return dt;
      } catch (_) {}
    }
    return null;
  }

  static double? _parsePositiveNumber(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^0-9.\-]'), '').trim();
    if (cleaned.isEmpty) return null;
    final val = double.tryParse(cleaned);
    if (val == null || val.isNaN || val.isInfinite || val <= 0) return null;
    return val;
  }

  static String _normalizeCode(String raw) =>
      raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');

  static Map<String, ItemMasterEntry> _buildMasterEntryLookup(
    ItemMasterdata? data,
  ) {
    if (data == null || data.items.isEmpty) return const {};
    final map = <String, ItemMasterEntry>{};
    for (final entry in data.items) {
      final norm = _normalizeCode(entry.code);
      if (norm.isEmpty) continue;
      map[norm] = entry;
    }
    return map;
  }

  static ItemMasterEntry? _lookupMasterEntry(
    String rawCode,
    Map<String, ItemMasterEntry> lookup,
  ) {
    if (lookup.isEmpty) return null;
    final norm = _normalizeCode(rawCode);
    if (norm.isEmpty) return null;
    final direct = lookup[norm];
    if (direct != null) return direct;
    final stripped = norm.replaceFirst(RegExp(r'^0+'), '');
    if (stripped.isNotEmpty && stripped != norm) {
      final match = lookup[stripped];
      if (match != null) return match;
    }
    return null;
  }
}

