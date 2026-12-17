import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';

class ExcelSiRowChange {
  final int rowNumber;
  final RouteTransaction originalTransaction;
  final RouteTransaction updatedTransaction;
  final String previousSiSummary;
  final String newSiSummary;
  final bool isRemoval;

  const ExcelSiRowChange({
    required this.rowNumber,
    required this.originalTransaction,
    required this.updatedTransaction,
    required this.previousSiSummary,
    required this.newSiSummary,
    required this.isRemoval,
  });
}

class ExcelSiEditParseResult {
  final List<ExcelSiRowChange> changes;
  final List<ImportRowIssue> errors;
  final int unchangedCount;
  final int totalRowsRead;
  final SalesmanSiBookletState? updatedBookletState;

  const ExcelSiEditParseResult({
    required this.changes,
    required this.errors,
    required this.unchangedCount,
    required this.totalRowsRead,
    this.updatedBookletState,
  });

  int get updatedCount => changes.where((c) => !c.isRemoval).length;
  int get clearedCount => changes.where((c) => c.isRemoval).length;
  bool get hasChanges => changes.isNotEmpty;
}

/// Generates pre-filled single/ranged-date SI editing workbooks and parses
/// edited Excel/CSV uploads for Admin, Superuser, and Encoder users.
class ExcelSiEditorService {
  static const String editorSheetName = 'SI Editor';
  static const String guideSheetName = 'Booklets & Guide';

  /// Builds a styled 2-sheet `.xlsx` workbook pre-populated with all
  /// [transactions] in the selected single date or date range (sorted oldest to
  /// newest), plus a `Booklets & Guide` tab listing the salesman's assigned SI
  /// booklets and instructions.
  static List<int> buildSiEditorWorkbookBytes({
    required String salesmanLabel,
    required String salesmanCode,
    required String dateRangeLabel,
    required List<RouteTransaction> transactions,
    required SalesmanSiBookletState? bookletState,
  }) {
    final ordered = SiSeriesEngine.sortTransactionsOldestFirst(transactions);

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != editorSheetName) {
      excel.rename(defaultSheet, editorSheetName);
    }

    final sheet = excel[editorSheetName];
    sheet.appendRow([
      TextCellValue('Invoice Date'),
      TextCellValue('Invoice Code'),
      TextCellValue('Customer Name'),
      TextCellValue('Pages'),
      TextCellValue('Current SI No.'),
      TextCellValue('New SI No.'),
      TextCellValue('Total Sales'),
    ]);

    for (final tx in ordered) {
      final pageCount = tx.pageCount > 0 ? tx.pageCount : 1;
      final currentSi = tx.formattedSiSeriesSummary;
      sheet.appendRow([
        TextCellValue(tx.routeDate),
        TextCellValue(tx.invoiceCode),
        TextCellValue(tx.customerName),
        IntCellValue(pageCount),
        TextCellValue(currentSi.isEmpty ? 'UNASSIGNED' : currentSi),
        TextCellValue(''),
        DoubleCellValue(tx.totalAmount),
      ]);
    }

    final guide = excel[guideSheetName];
    guide.appendRow([
      TextCellValue('Section / Booklet'),
      TextCellValue('Details'),
      TextCellValue('Notes'),
    ]);
    guide.appendRow([
      TextCellValue('Salesman'),
      TextCellValue('$salesmanLabel ($salesmanCode)'),
      TextCellValue('Date Scope: $dateRangeLabel  •  ${ordered.length} invoice(s)'),
    ]);
    guide.appendRow([
      TextCellValue('How to Edit'),
      TextCellValue('Fill only the "New SI No." column on rows you want to change.'),
      TextCellValue(
        'Leave "New SI No." blank to keep unchanged. Type CLEAR to remove an invoice\'s SI. For multi-page invoices, use comma or range (e.g. 168886,168887 or 168886-887).',
      ),
    ]);
    guide.appendRow([
      TextCellValue('Swapping / Shifting'),
      TextCellValue('Safe in one upload'),
      TextCellValue(
        'You can shift or swap SI numbers across multiple rows in the same Excel file — collisions are checked cleanly after releasing old SIs.',
      ),
    ]);

    if (bookletState != null && bookletState.hasBooklets) {
      for (final b in bookletState.sortedBooklets) {
        final gaps = b.releasedNumbers.isEmpty
            ? 'None'
            : b.releasedNumbers.map(b.formatValue).join(', ');
        guide.appendRow([
          TextCellValue('Booklet ${b.rangeLabel}'),
          TextCellValue(
            'Status: ${b.status.name.toUpperCase()}  •  Next: ${b.isExhausted ? 'Exhausted' : b.formatValue(b.nextNumber)}  •  ${b.remainingPages} left',
          ),
          TextCellValue('Skipped / Released Gaps: $gaps'),
        ]);
      }
    } else {
      guide.appendRow([
        TextCellValue('Booklets'),
        TextCellValue('No SI booklets configured'),
        TextCellValue('Add a booklet in Manage SI Booklets before assigning new SIs.'),
      ]);
    }

    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 7,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {0, 1, 3, 4, 5},
      rightAlignCols: const {6},
      boldCols: const {1, 5},
      customColWidths: const {
        0: 14,
        1: 22,
        2: 32,
        3: 9,
        4: 18,
        5: 20,
        6: 15,
      },
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: guide,
      columnCount: 3,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.amber,
      boldCols: const {0},
      customColWidths: const {0: 24, 1: 42, 2: 64},
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate SI Editor workbook.');
    }
    return encoded;
  }

  /// Parses an edited SI Editor `.xlsx` or `.csv` file and computes swap-safe
  /// SI updates + removals against [scopedTransactions] and [allSalesmanTransactions].
  static ExcelSiEditParseResult parseSiEditorBytes({
    required Uint8List bytes,
    required String fileName,
    required List<RouteTransaction> scopedTransactions,
    required List<RouteTransaction> allSalesmanTransactions,
    required SalesmanSiBookletState? bookletState,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final rows = _decodeRows(bytes: bytes, fileName: fileName);
    if (rows.isEmpty) {
      return const ExcelSiEditParseResult(
        changes: [],
        errors: [
          ImportRowIssue(rowNumber: 1, message: 'The selected file has no rows.'),
        ],
        unchangedCount: 0,
        totalRowsRead: 0,
      );
    }

    final headerMap = _detectHeaders(rows.first);
    if (headerMap == null ||
        !headerMap.containsKey('invoiceCode') ||
        !headerMap.containsKey('newSi')) {
      return const ExcelSiEditParseResult(
        changes: [],
        errors: [
          ImportRowIssue(
            rowNumber: 1,
            message:
                'Missing required headers ("Invoice Code" and "New SI No."). Please download and edit the SI Worksheet (.xlsx).',
          ),
        ],
        unchangedCount: 0,
        totalRowsRead: 0,
      );
    }

    final colDate = headerMap['invoiceDate'] ?? -1;
    final colInvCode = headerMap['invoiceCode']!;
    final colNewSi = headerMap['newSi']!;

    final byDateAndInv = <String, RouteTransaction>{};
    final byInvUnique = <String, RouteTransaction?>{};
    for (final tx in scopedTransactions) {
      final inv = tx.invoiceCode.trim().toUpperCase();
      if (inv.isEmpty) continue;
      byDateAndInv['${tx.routeDate.trim()}|$inv'] = tx;
      if (byInvUnique.containsKey(inv)) {
        byInvUnique[inv] = null; // ambiguous across dates
      } else {
        byInvUnique[inv] = tx;
      }
    }

    final errors = <ImportRowIssue>[];
    var unchangedCount = 0;
    var totalRowsRead = 0;

    final seenTxIds = <String>{};
    final removalCandidates = <({int rowNumber, RouteTransaction orig})>[];
    final assignCandidates = <({
      int rowNumber,
      RouteTransaction orig,
      List<String> normalizedSis,
      List<int> numerics,
    })>[];

    for (var i = 1; i < rows.length; i++) {
      final row = rows[i];
      if (_isBlankRow(row)) continue;
      totalRowsRead++;
      final excelRow = i + 1;

      String cellStr(int idx) =>
          (idx < 0 || idx >= row.length) ? '' : _cellToString(row[idx]).trim();

      final rawDate = cellStr(colDate);
      final rawInv = cellStr(colInvCode);
      final rawNewSi = cellStr(colNewSi);

      if (rawInv.isEmpty) {
        if (rawNewSi.isNotEmpty) {
          errors.add(
            ImportRowIssue(
              rowNumber: excelRow,
              message: 'Missing Invoice Code for New SI "$rawNewSi".',
            ),
          );
        }
        continue;
      }

      final invUpper = rawInv.toUpperCase();
      final normDate = _normalizeIsoDate(rawDate);
      RouteTransaction? matched;
      if (normDate != null) {
        matched = byDateAndInv['$normDate|$invUpper'];
      }
      matched ??= byInvUnique[invUpper];

      if (matched == null) {
        if (rawNewSi.isNotEmpty) {
          errors.add(
            ImportRowIssue(
              rowNumber: excelRow,
              invoiceCode: rawInv,
              message:
                  'Invoice "$rawInv"${normDate != null ? ' ($normDate)' : ''} was not found in the selected date range.',
            ),
          );
        }
        continue;
      }

      if (!seenTxIds.add(matched.transactionId)) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRow,
            invoiceCode: matched.invoiceCode,
            message:
                'Duplicate row for invoice "${matched.invoiceCode}" in this sheet.',
          ),
        );
        continue;
      }

      if (rawNewSi.isEmpty) {
        unchangedCount++;
        continue;
      }

      final upperNewSi = rawNewSi.toUpperCase();
      if (upperNewSi == 'CLEAR' ||
          upperNewSi == 'NONE' ||
          upperNewSi == 'REMOVE' ||
          upperNewSi == '-') {
        if (!matched.hasAnySiAssigned) {
          unchangedCount++;
          continue;
        }
        removalCandidates.add((rowNumber: excelRow, orig: matched));
        continue;
      }

      final parsedSis = TransactionImportService.parseSiSeriesCell(rawNewSi);
      if (parsedSis == null || parsedSis.isEmpty) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRow,
            invoiceCode: matched.invoiceCode,
            message:
                'Invalid New SI No. "$rawNewSi". Use digits (e.g. 168892 or 168886-887) or CLEAR.',
          ),
        );
        continue;
      }

      final expectedPages = matched.pageCount > 0 ? matched.pageCount : 1;
      if (parsedSis.length != expectedPages) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRow,
            invoiceCode: matched.invoiceCode,
            message:
                'Invoice ${matched.invoiceCode} has $expectedPages page(s), but "$rawNewSi" lists ${parsedSis.length} SI number(s).',
          ),
        );
        continue;
      }

      if (bookletState == null || !bookletState.hasBooklets) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRow,
            invoiceCode: matched.invoiceCode,
            message:
                'Cannot assign "$rawNewSi": this salesman has no SI booklets configured.',
          ),
        );
        continue;
      }

      final normalizedSis = <String>[];
      final numerics = <int>[];
      final seenInInvoice = <int>{};
      String? bookletErr;
      for (final s in parsedSis) {
        final n = int.tryParse(s.trim());
        if (n == null) {
          bookletErr = 'Invalid SI number "$s".';
          break;
        }
        if (!seenInInvoice.add(n)) {
          bookletErr = 'Duplicate SI number "$s" across pages.';
          break;
        }
        final bk = SiSeriesEngine.findBookletContaining(bookletState, n);
        if (bk == null) {
          bookletErr =
              'SI number "$s" does not belong to any booklet of this salesman.';
          break;
        }
        normalizedSis.add(bk.formatValue(n));
        numerics.add(n);
      }
      if (bookletErr != null) {
        errors.add(
          ImportRowIssue(
            rowNumber: excelRow,
            invoiceCode: matched.invoiceCode,
            message: bookletErr,
          ),
        );
        continue;
      }

      // Check if unchanged
      final curPages = List<String?>.generate(
        expectedPages,
        (idx) => idx < matched!.pageSiNumbers.length
            ? matched.pageSiNumbers[idx]?.trim()
            : null,
      );
      var identical = true;
      for (var p = 0; p < expectedPages; p++) {
        final cur = curPages[p] ?? '';
        final req = normalizedSis[p];
        final curN = int.tryParse(cur);
        final reqN = int.tryParse(req);
        if (cur.isEmpty ||
            (curN != null && reqN != null ? curN != reqN : cur != req)) {
          identical = false;
          break;
        }
      }
      if (identical) {
        unchangedCount++;
        continue;
      }

      assignCandidates.add((
        rowNumber: excelRow,
        orig: matched,
        normalizedSis: normalizedSis,
        numerics: numerics,
      ));
    }

    // Build working list of all salesman transactions (deduped by transactionId)
    final txById = <String, RouteTransaction>{
      for (final t in allSalesmanTransactions) t.transactionId: t,
      for (final t in scopedTransactions) t.transactionId: t,
    };
    final workingAll = txById.values.toList();
    var workingBooklets = bookletState;
    var bookletMutated = false;

    final removalIds =
        removalCandidates.map((r) => r.orig.transactionId).toSet();

    // Fixed-point collision validation for swap-safe multi-row SI edits
    var survivingAssigns = List.of(assignCandidates);
    var changed = true;
    while (changed && survivingAssigns.isNotEmpty && workingBooklets != null) {
      changed = false;
      final editedIds = {
        ...removalIds,
        ...survivingAssigns.map((c) => c.orig.transactionId),
      };
      final blocked = <int>{
        for (final v in workingBooklets.recentVoids)
          if (v.numericValue > 0) v.numericValue,
      };
      for (final tx in workingAll) {
        for (final v in tx.voidedSiEntries) {
          if (v.numericValue > 0) blocked.add(v.numericValue);
        }
        if (editedIds.contains(tx.transactionId)) continue;
        for (final raw in tx.pageSiNumbers) {
          final n = int.tryParse(raw?.trim() ?? '');
          if (n != null) blocked.add(n);
        }
      }

      final claimedByBatch = <int, String>{};
      final nextSurviving = <({
        int rowNumber,
        RouteTransaction orig,
        List<String> normalizedSis,
        List<int> numerics,
      })>[];

      for (final cand in survivingAssigns) {
        String? errMsg;
        for (var p = 0; p < cand.numerics.length; p++) {
          final n = cand.numerics[p];
          final formatted = cand.normalizedSis[p];
          if (blocked.contains(n)) {
            errMsg =
                'SI number "$formatted" is already used by another invoice or voided.';
            break;
          }
          final otherInv = claimedByBatch[n];
          if (otherInv != null) {
            errMsg =
                'SI number "$formatted" is also assigned to invoice $otherInv in this sheet.';
            break;
          }
        }
        if (errMsg != null) {
          errors.add(
            ImportRowIssue(
              rowNumber: cand.rowNumber,
              invoiceCode: cand.orig.invoiceCode,
              message: errMsg,
            ),
          );
          changed = true;
          continue;
        }
        for (final n in cand.numerics) {
          claimedByBatch[n] = cand.orig.invoiceCode;
        }
        nextSurviving.add(cand);
      }
      survivingAssigns = nextSurviving;
    }

    final changes = <ExcelSiRowChange>[];

    // Phase 1: apply removals + release old SIs of all surviving assigns
    final clearedByTxId = <String, RouteTransaction>{};
    for (final rem in removalCandidates) {
      final orig = rem.orig;
      if (workingBooklets != null &&
          workingBooklets.hasBooklets &&
          orig.hasAnySiAssigned) {
        final res = SiSeriesEngine.removeSiFromTransaction(
          state: workingBooklets,
          transaction: orig,
          now: timestamp,
        );
        workingBooklets = res.updatedState;
        bookletMutated = true;
        final updatedTx = res.updatedTransaction.copyWith(
          pageSiNumbers: const [],
        );
        final idx =
            workingAll.indexWhere((t) => t.transactionId == orig.transactionId);
        if (idx >= 0) workingAll[idx] = updatedTx;
        changes.add(
          ExcelSiRowChange(
            rowNumber: rem.rowNumber,
            originalTransaction: orig,
            updatedTransaction: updatedTx,
            previousSiSummary: orig.formattedSiSeriesSummary,
            newSiSummary: 'UNASSIGNED',
            isRemoval: true,
          ),
        );
      } else {
        final updatedTx = orig.copyWith(
          pageSiNumbers: const [],
          siRevision: orig.siRevision + 1,
          siConflict: false,
        );
        final idx =
            workingAll.indexWhere((t) => t.transactionId == orig.transactionId);
        if (idx >= 0) workingAll[idx] = updatedTx;
        changes.add(
          ExcelSiRowChange(
            rowNumber: rem.rowNumber,
            originalTransaction: orig,
            updatedTransaction: updatedTx,
            previousSiSummary: orig.formattedSiSeriesSummary,
            newSiSummary: 'UNASSIGNED',
            isRemoval: true,
          ),
        );
      }
    }

    if (survivingAssigns.isNotEmpty && workingBooklets != null) {
      for (final cand in survivingAssigns) {
        final orig = cand.orig;
        if (orig.hasAnySiAssigned) {
          final rem = SiSeriesEngine.removeSiFromTransaction(
            state: workingBooklets!,
            transaction: orig,
            now: timestamp,
          );
          workingBooklets = rem.updatedState;
          clearedByTxId[orig.transactionId] = rem.updatedTransaction;
          final idx = workingAll
              .indexWhere((t) => t.transactionId == orig.transactionId);
          if (idx >= 0) workingAll[idx] = rem.updatedTransaction;
        } else {
          clearedByTxId[orig.transactionId] = orig;
        }
      }

      // Phase 2: assign new SIs for all surviving assigns
      for (final cand in survivingAssigns) {
        final orig = cand.orig;
        final cleared = clearedByTxId[orig.transactionId] ?? orig;
        try {
          final adj = SiSeriesEngine.adjustTransactionSiManually(
            state: workingBooklets!,
            transaction: cleared,
            newPageSiNumbers: cand.normalizedSis,
            allSalesmanTransactions: workingAll,
            now: timestamp,
          );
          final updatedTx = adj.updatedTransaction.copyWith(
            siRevision: orig.siRevision + 1,
          );
          workingBooklets = adj.updatedState;
          bookletMutated = true;
          final idx = workingAll
              .indexWhere((t) => t.transactionId == orig.transactionId);
          if (idx >= 0) workingAll[idx] = updatedTx;
          changes.add(
            ExcelSiRowChange(
              rowNumber: cand.rowNumber,
              originalTransaction: orig,
              updatedTransaction: updatedTx,
              previousSiSummary: orig.formattedSiSeriesSummary,
              newSiSummary: updatedTx.formattedSiSeriesSummary,
              isRemoval: false,
            ),
          );
        } catch (e) {
          errors.add(
            ImportRowIssue(
              rowNumber: cand.rowNumber,
              invoiceCode: orig.invoiceCode,
              message: e.toString().replaceFirst('Bad state: ', ''),
            ),
          );
        }
      }
    }

    changes.sort((a, b) => a.rowNumber.compareTo(b.rowNumber));

    return ExcelSiEditParseResult(
      changes: List.unmodifiable(changes),
      errors: List.unmodifiable(errors),
      unchangedCount: unchangedCount,
      totalRowsRead: totalRowsRead,
      updatedBookletState: bookletMutated ? workingBooklets : null,
    );
  }

  static List<List<dynamic>> _decodeRows({
    required Uint8List bytes,
    required String fileName,
  }) {
    final lower = fileName.trim().toLowerCase();
    if (lower.endsWith('.csv') || lower.endsWith('.txt')) {
      final text = utf8.decode(bytes, allowMalformed: true);
      final lines = const LineSplitter().convert(text);
      return lines.map(_splitCsvLine).toList();
    }
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) return const [];
    Sheet? target = excel.tables[editorSheetName];
    target ??= excel.tables.entries
        .firstWhere(
          (e) => !e.key.toLowerCase().contains('guide'),
          orElse: () => excel.tables.entries.first,
        )
        .value;
    return target.rows
        .map((r) => r.map((c) => c?.value).toList())
        .toList();
  }

  static List<String> _splitCsvLine(String line) {
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < line.length && line[i + 1] == '"') {
            buf.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          buf.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          out.add(buf.toString());
          buf.clear();
        } else {
          buf.write(ch);
        }
      }
    }
    out.add(buf.toString());
    if (out.isNotEmpty) {
      out[0] = out[0].replaceFirst('\uFEFF', '');
    }
    return out;
  }

  static Map<String, int>? _detectHeaders(List<dynamic> firstRow) {
    final map = <String, int>{};
    for (var i = 0; i < firstRow.length; i++) {
      final h = _cellToString(firstRow[i])
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .trim();
      if (h == 'invoice date' || h == 'route date' || h == 'date') {
        map.putIfAbsent('invoiceDate', () => i);
      } else if (h == 'invoice code' ||
          h == 'invoice no' ||
          h == 'invoice number' ||
          h == 'invoice') {
        map.putIfAbsent('invoiceCode', () => i);
      } else if (h == 'new si no' ||
          h == 'new si' ||
          h == 'new si number' ||
          h == 'si no' ||
          h == 'si number' ||
          h == 'si') {
        // Prefer explicit "New SI No." over "Current SI No."
        if (h.startsWith('new si')) {
          map['newSi'] = i;
        } else {
          map.putIfAbsent('newSi', () => i);
        }
      }
    }
    return map.containsKey('invoiceCode') && map.containsKey('newSi')
        ? map
        : null;
  }

  static bool _isBlankRow(List<dynamic> row) =>
      row.every((c) => _cellToString(c).trim().isEmpty);

  static String _cellToString(dynamic cell) {
    if (cell == null) return '';
    if (cell is TextCellValue) return cell.value.text ?? cell.value.toString();
    if (cell is IntCellValue) return cell.value.toString();
    if (cell is DoubleCellValue) {
      final d = cell.value;
      return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
    }
    if (cell is DateCellValue) {
      final y = cell.year.toString().padLeft(4, '0');
      final m = cell.month.toString().padLeft(2, '0');
      final d = cell.day.toString().padLeft(2, '0');
      return '$y-$m-$d';
    }
    return cell.toString();
  }

  static String? _normalizeIsoDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return s;
    final parsed = DateTime.tryParse(s);
    if (parsed != null) {
      return '${parsed.year.toString().padLeft(4, '0')}-'
          '${parsed.month.toString().padLeft(2, '0')}-'
          '${parsed.day.toString().padLeft(2, '0')}';
    }
    return null;
  }
}

