import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';

DateTime? _parseMasterDate(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

/// Normalizes an item code for deterministic lookup matching.
String normalizeItemMasterCode(String raw) {
  return raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
}

/// Strips leading zeros from purely numeric item codes (e.g., `001234` -> `1234`)
/// so lookup succeeds even if Excel strips leading zeros from numeric codes.
String? numericFallbackItemCode(String normalizedCode) {
  if (!RegExp(r'^\d+$').hasMatch(normalizedCode)) return null;
  final stripped = normalizedCode.replaceFirst(RegExp(r'^0+'), '');
  return stripped.isEmpty ? '0' : stripped;
}

class ItemMasterEntry {
  final String code;
  final String description;
  final double? csPrice;
  final double? scPrice;
  final double? pcPrice;

  const ItemMasterEntry({
    required this.code,
    required this.description,
    this.csPrice,
    this.scPrice,
    this.pcPrice,
  });

  String get normalizedCode => normalizeItemMasterCode(code);

  double? priceForUom(String uom) {
    final cleaned = uom.trim().toUpperCase().replaceAll(RegExp(r'[\s\-_]+'), '');
    final double? value;
    switch (cleaned) {
      case 'CS':
      case 'CASE':
      case 'CASES':
        value = csPrice;
        break;
      case 'SC':
      case 'SUBCASE':
      case 'SUBCASES':
        value = scPrice;
        break;
      case 'PC':
      case 'PCS':
      case 'PIECE':
      case 'PIECES':
      case 'PCE':
        value = pcPrice;
        break;
      default:
        value = null;
    }
    return (value != null && value > 0) ? value : null;
  }

  List<String> get availableUoms => [
        if (csPrice != null && csPrice! > 0) 'CS',
        if (scPrice != null && scPrice! > 0) 'SC',
        if (pcPrice != null && pcPrice! > 0) 'PC',
      ];

  bool get hasAnyPrice => availableUoms.isNotEmpty;

  static String _formatCompactPrice(double? price) {
    if (price == null || price <= 0) return '';
    return price.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static double? parseOptionalPrice(String? raw) {
    if (raw == null) return null;
    var cleaned = raw
        .trim()
        .replaceAll('₱', '')
        .replaceAll(RegExp(r'PHP', caseSensitive: false), '')
        .replaceAll(',', '')
        .trim();
    if (cleaned.isEmpty || cleaned == '-' || cleaned == 'N/A' || cleaned == 'n/a') {
      return null;
    }
    final parsed = double.tryParse(cleaned);
    if (parsed == null || parsed <= 0 || !parsed.isFinite) return null;
    return (parsed * 100.0).roundToDouble() / 100.0;
  }

  /// Compact single-string serialization for storing inside a single Firestore array.
  /// Backward-compatible with 2-column rows (`code\tdescription`) and extends to
  /// 5-column rows (`code\tdescription\tcs\tsc\tpc`) when any UOM price is present.
  String toCompactRow() {
    final cleanCode = code.trim().replaceAll('\t', ' ').replaceAll('\n', ' ');
    final cleanDesc = description
        .trim()
        .replaceAll('\t', ' ')
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (!hasAnyPrice) {
      return '$cleanCode\t$cleanDesc';
    }
    final cs = _formatCompactPrice(csPrice);
    final sc = _formatCompactPrice(scPrice);
    final pc = _formatCompactPrice(pcPrice);
    return '$cleanCode\t$cleanDesc\t$cs\t$sc\t$pc';
  }

  static ItemMasterEntry? fromCompactRow(String raw) {
    final parts = raw.split('\t');
    if (parts.length < 2) return null;
    final code = parts[0].trim();
    final desc = parts[1].trim();
    if (code.isEmpty || desc.isEmpty) return null;
    final cs = parts.length > 2 ? parseOptionalPrice(parts[2]) : null;
    final sc = parts.length > 3 ? parseOptionalPrice(parts[3]) : null;
    final pc = parts.length > 4 ? parseOptionalPrice(parts[4]) : null;
    return ItemMasterEntry(
      code: code,
      description: desc,
      csPrice: cs,
      scPrice: sc,
      pcPrice: pc,
    );
  }
}

class ItemMasterParseResult {
  final List<ItemMasterEntry> items;
  final int totalRowsRead;
  final int skippedRows;
  final int duplicateCodesReplaced;
  final bool headerSkipped;

  const ItemMasterParseResult({
    required this.items,
    required this.totalRowsRead,
    required this.skippedRows,
    required this.duplicateCodesReplaced,
    required this.headerSkipped,
  });
}

/// Company-scoped Item Masterdata stored as a single Firestore document
/// (`item_masterdata/{companyId}`) with a compact single array `entries`
/// so mobile devices consume only 1 read per day (or on update).
class ItemMasterdata {
  static const int maxRecommendedItems = 5000;

  final String companyId;
  final int version;
  final DateTime updatedAt;
  final String? updatedBy;
  final String? updatedByName;
  final String? sourceFileName;
  final List<ItemMasterEntry> items;

  const ItemMasterdata({
    required this.companyId,
    required this.version,
    required this.updatedAt,
    this.updatedBy,
    this.updatedByName,
    this.sourceFileName,
    required this.items,
  });

  factory ItemMasterdata.empty(String companyId) {
    return ItemMasterdata(
      companyId: companyId,
      version: 0,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      items: const [],
    );
  }

  int get itemCount => items.length;
  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;

  /// Builds an in-memory lookup table:
  /// - Exact normalized code -> description
  /// - Plus unambiguous leading-zero-stripped numeric code fallback
  Map<String, String> toLookupMap() {
    final map = <String, String>{};
    final numericFallbackCounts = <String, int>{};
    final numericFallbackValues = <String, String>{};

    for (final entry in items) {
      final norm = entry.normalizedCode;
      if (norm.isEmpty || entry.description.trim().isEmpty) continue;
      map[norm] = entry.description.trim();

      final numKey = numericFallbackItemCode(norm);
      if (numKey != null && numKey != norm) {
        numericFallbackCounts[numKey] = (numericFallbackCounts[numKey] ?? 0) + 1;
        numericFallbackValues[numKey] = entry.description.trim();
      }
    }

    // Add numeric fallback keys only when they don't collide with an exact code
    // or another distinct item code.
    for (final entry in numericFallbackValues.entries) {
      if (numericFallbackCounts[entry.key] == 1 && !map.containsKey(entry.key)) {
        map[entry.key] = entry.value;
      }
    }
    return map;
  }

  /// Resolves an invoice item [code] against [lookupMap] using exact normalized
  /// match first, then numeric leading-zero-stripped fallback.
  static String? resolveDescription(
    String code,
    Map<String, String>? lookupMap,
  ) {
    if (lookupMap == null || lookupMap.isEmpty) return null;
    final norm = normalizeItemMasterCode(code);
    if (norm.isEmpty) return null;
    final exact = lookupMap[norm];
    if (exact != null && exact.isNotEmpty) return exact;

    final numKey = numericFallbackItemCode(norm);
    if (numKey != null) {
      final fallback = lookupMap[numKey];
      if (fallback != null && fallback.isNotEmpty) return fallback;
    }
    return null;
  }

  factory ItemMasterdata.fromMap(
    Map<String, dynamic> data, {
    required String companyId,
  }) {
    final parsedItems = <ItemMasterEntry>[];
    final rawEntries = data['entries'];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is String) {
          final parsed = ItemMasterEntry.fromCompactRow(raw);
          if (parsed != null) parsedItems.add(parsed);
        } else if (raw is Map<String, dynamic>) {
          final code = (raw['code'] as String? ?? '').trim();
          final desc = (raw['description'] as String? ?? '').trim();
          if (code.isNotEmpty && desc.isNotEmpty) {
            parsedItems.add(
              ItemMasterEntry(
                code: code,
                description: desc,
                csPrice: (raw['csPrice'] as num?)?.toDouble(),
                scPrice: (raw['scPrice'] as num?)?.toDouble(),
                pcPrice: (raw['pcPrice'] as num?)?.toDouble(),
              ),
            );
          }
        }
      }
    }

    return ItemMasterdata(
      companyId: ((data['company_ID'] ?? data['companyId']) as String?)?.trim().isNotEmpty == true
          ? ((data['company_ID'] ?? data['companyId']) as String).trim()
          : companyId,
      version: (data['version'] as num?)?.toInt() ?? 1,
      updatedAt: _parseMasterDate(data['updatedAt']) ?? DateTime.now(),
      updatedBy: (data['updatedBy'] as String?)?.trim(),
      updatedByName: (data['updatedByName'] as String?)?.trim(),
      sourceFileName: (data['sourceFileName'] as String?)?.trim(),
      items: List.unmodifiable(parsedItems),
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'company_ID': companyId,
      'version': version,
      'itemCount': items.length,
      'entries': items.map((e) => e.toCompactRow()).toList(),
      'updatedAt': Timestamp.fromDate(updatedAt),
      if (updatedBy != null && updatedBy!.isNotEmpty) 'updatedBy': updatedBy,
      if (updatedByName != null && updatedByName!.isNotEmpty)
        'updatedByName': updatedByName,
      if (sourceFileName != null && sourceFileName!.isNotEmpty)
        'sourceFileName': sourceFileName,
    };
  }

  Map<String, dynamic> toLocalJson() {
    return {
      'company_ID': companyId,
      'version': version,
      'itemCount': items.length,
      'entries': items.map((e) => e.toCompactRow()).toList(),
      'updatedAt': updatedAt.millisecondsSinceEpoch,
      if (updatedBy != null && updatedBy!.isNotEmpty) 'updatedBy': updatedBy,
      if (updatedByName != null && updatedByName!.isNotEmpty)
        'updatedByName': updatedByName,
      if (sourceFileName != null && sourceFileName!.isNotEmpty)
        'sourceFileName': sourceFileName,
    };
  }

  /// Parses an `.xlsx` or `.csv` file containing 2 columns (`Item Code`, `Item Description`).
  static ItemMasterParseResult parseFileBytes({
    required Uint8List bytes,
    required String fileName,
  }) {
    final lowerName = fileName.trim().toLowerCase();
    final List<List<String>> rows;
    if (lowerName.endsWith('.xlsx')) {
      rows = _extractXlsxRows(bytes);
    } else if (lowerName.endsWith('.csv') || lowerName.endsWith('.txt')) {
      rows = _extractCsvRows(bytes);
    } else {
      // Sniff ZIP signature (`PK`) for xlsx vs plain CSV fallback.
      final isZip = bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B;
      rows = isZip ? _extractXlsxRows(bytes) : _extractCsvRows(bytes);
    }

    if (rows.isEmpty) {
      throw const FormatException('The uploaded file contains no rows.');
    }

    var startIdx = 0;
    var headerSkipped = false;
    var csColIdx = 2;
    var scColIdx = 3;
    var pcColIdx = 4;

    final firstRow = rows.first;
    if (firstRow.length >= 2 && _looksLikeHeaderRow(firstRow[0], firstRow[1])) {
      startIdx = 1;
      headerSkipped = true;
      // Detect CS, SC, PC header columns dynamically if present in any order.
      for (var c = 2; c < firstRow.length; c++) {
        final h = firstRow[c].trim().toLowerCase().replaceAll(RegExp(r'[\s\-_]+'), '');
        if (h == 'cs' || h == 'case' || h == 'cases' || h.startsWith('csprice') || h.startsWith('caseprice')) {
          csColIdx = c;
        } else if (h == 'sc' || h == 'subcase' || h == 'subcases' || h.startsWith('scprice') || h.startsWith('subcaseprice')) {
          scColIdx = c;
        } else if (h == 'pc' || h == 'pcs' || h == 'piece' || h == 'pieces' || h.startsWith('pcprice') || h.startsWith('pieceprice')) {
          pcColIdx = c;
        }
      }
    }

    final deduped = <String, ItemMasterEntry>{};
    var skipped = 0;
    var duplicates = 0;
    var dataRowsRead = 0;

    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (row.every((c) => c.trim().isEmpty)) {
        continue;
      }
      dataRowsRead++;
      if (row.length < 2) {
        skipped++;
        continue;
      }

      final code = _cleanCellCode(row[0]);
      final desc = row[1]
          .trim()
          .replaceAll(RegExp(r'[\r\n]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      if (code.isEmpty || desc.isEmpty) {
        skipped++;
        continue;
      }

      final csPrice = csColIdx < row.length
          ? ItemMasterEntry.parseOptionalPrice(row[csColIdx])
          : null;
      final scPrice = scColIdx < row.length
          ? ItemMasterEntry.parseOptionalPrice(row[scColIdx])
          : null;
      final pcPrice = pcColIdx < row.length
          ? ItemMasterEntry.parseOptionalPrice(row[pcColIdx])
          : null;

      final key = normalizeItemMasterCode(code);
      if (deduped.containsKey(key)) {
        duplicates++;
      }
      deduped[key] = ItemMasterEntry(
        code: code,
        description: desc,
        csPrice: csPrice,
        scPrice: scPrice,
        pcPrice: pcPrice,
      );
    }

    if (deduped.isEmpty) {
      throw const FormatException(
        'No valid items found. Ensure Column A has Item Code and Column B has Item Description.',
      );
    }

    if (deduped.length > maxRecommendedItems) {
      throw const FormatException(
        'File exceeds the $maxRecommendedItems item limit for single-document sync.',
      );
    }

    final sortedItems = deduped.values.toList()
      ..sort((a, b) => a.code.compareTo(b.code));

    return ItemMasterParseResult(
      items: sortedItems,
      totalRowsRead: dataRowsRead,
      skippedRows: skipped,
      duplicateCodesReplaced: duplicates,
      headerSkipped: headerSkipped,
    );
  }

  /// Generates a clean 5-column `.xlsx` template (`Item Code`, `Item Description`, `CS`, `SC`, `PC`)
  /// Superusers can fill in and upload.
  static List<int> buildTemplateWorkbookBytes() {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const sheetName = 'Item Masterdata';
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];
    sheet.appendRow([
      TextCellValue('Item Code'),
      TextCellValue('Item Description'),
      TextCellValue('CS'),
      TextCellValue('SC'),
      TextCellValue('PC'),
    ]);
    sheet.appendRow([
      TextCellValue('10001'),
      TextCellValue('SAMPLE PRODUCT DESCRIPTION 100G X 24'),
      const DoubleCellValue(612.90),
      const DoubleCellValue(61.29),
      const DoubleCellValue(6.13),
    ]);
    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 5,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.teal,
      centerAlignCols: const {0},
      rightAlignCols: const {2, 3, 4},
      boldCols: const {0},
      customColWidths: const {0: 15, 1: 40, 2: 14, 3: 14, 4: 14},
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate Item Masterdata template.');
    }
    return encoded;
  }

  static bool _looksLikeHeaderRow(String colA, String colB) {
    final a = colA.trim().toLowerCase();
    final b = colB.trim().toLowerCase();
    final aMatches = a.contains('code') ||
        a.contains('sku') ||
        a.contains('item') ||
        a.contains('product') ||
        a.contains('material');
    final bMatches = b.contains('desc') ||
        b.contains('name') ||
        b.contains('item') ||
        b.contains('product');
    return aMatches && bMatches;
  }

  static String _cleanCellCode(String raw) {
    var s = raw.trim();
    // Excel sometimes exports integer codes as "12345.0" via DoubleCellValue.
    if (RegExp(r'^\d+\.0+$').hasMatch(s)) {
      s = s.substring(0, s.indexOf('.'));
    }
    return s;
  }

  static List<List<String>> _extractXlsxRows(Uint8List bytes) {
    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (e) {
      throw FormatException('Unable to read Excel (.xlsx) file: $e');
    }
    if (excel.tables.isEmpty) {
      throw const FormatException('Excel workbook has no worksheets.');
    }

    // Use the first non-empty sheet.
    Sheet? targetSheet;
    for (final sheet in excel.tables.values) {
      if (sheet.rows.isNotEmpty) {
        targetSheet = sheet;
        break;
      }
    }
    if (targetSheet == null) return const [];

    final result = <List<String>>[];
    for (final row in targetSheet.rows) {
      final cols = row.map(_cellToString).toList();
      if (cols.any((c) => c.trim().isNotEmpty)) {
        result.add(cols);
      }
    }
    return result;
  }

  static String _cellToString(Data? cell) {
    final val = cell?.value;
    if (val == null) return '';
    if (val is TextCellValue) return val.value.toString();
    if (val is IntCellValue) return val.value.toString();
    if (val is DoubleCellValue) {
      final d = val.value;
      if (d == d.roundToDouble()) {
        return d.toInt().toString();
      }
      return d.toString();
    }
    if (val is FormulaCellValue) return val.formula;
    return val.toString();
  }

  /// RFC 4180 compliant CSV parser (handles BOM, quoted commas, escaped quotes, CRLF/LF).
  static List<List<String>> _extractCsvRows(Uint8List bytes) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }

    final rows = <List<String>>[];
    var currentRow = <String>[];
    final currentCell = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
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
          if (i + 1 < text.length && text[i + 1] == '\n') {
            i++;
          }
          currentRow.add(currentCell.toString());
          currentCell.clear();
          rows.add(currentRow);
          currentRow = <String>[];
        } else if (ch == '\n') {
          currentRow.add(currentCell.toString());
          currentCell.clear();
          rows.add(currentRow);
          currentRow = <String>[];
        } else {
          currentCell.write(ch);
        }
      }
    }

    if (currentCell.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(currentCell.toString());
      rows.add(currentRow);
    }
    return rows;
  }
}

