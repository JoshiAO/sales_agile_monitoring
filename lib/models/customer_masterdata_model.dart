import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';

DateTime? _parseCustomerMasterDate(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

/// Normalizes a Customer Code for deterministic lookup matching.
String normalizeCustomerMasterCode(String raw) {
  return raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
}

/// Strips leading zeros from purely numeric customer codes so lookup succeeds
/// even if Excel strips leading zeros from numeric codes.
String? numericFallbackCustomerCode(String normalizedCode) {
  if (!RegExp(r'^\d+$').hasMatch(normalizedCode)) return null;
  final stripped = normalizedCode.replaceFirst(RegExp(r'^0+'), '');
  return stripped.isEmpty ? '0' : stripped;
}

/// Normalizes a customer display name for fallback matching when code is absent.
String normalizeCustomerMasterName(String raw) {
  return raw
      .trim()
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

String _sanitizeTabField(String raw) {
  return raw
      .trim()
      .replaceAll('\t', ' ')
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
}

class CustomerMasterEntry {
  final String customerCode;
  final String customerName;
  final String address;
  final String barangay;
  final String city;
  final String province;
  final String tin;

  const CustomerMasterEntry({
    required this.customerCode,
    required this.customerName,
    required this.address,
    required this.barangay,
    required this.city,
    required this.province,
    required this.tin,
  });

  String get normalizedCode => normalizeCustomerMasterCode(customerCode);
  String get normalizedName => normalizeCustomerMasterName(customerName);

  /// Compact single-string serialization for storing inside a Firestore array:
  /// `code\tname\taddress\tbarangay\tcity\tprovince\ttin`
  String toCompactRow() {
    return [
      _sanitizeTabField(customerCode),
      _sanitizeTabField(customerName),
      _sanitizeTabField(address),
      _sanitizeTabField(barangay),
      _sanitizeTabField(city),
      _sanitizeTabField(province),
      _sanitizeTabField(tin),
    ].join('\t');
  }

  static CustomerMasterEntry? fromCompactRow(String raw) {
    final parts = raw.split('\t');
    if (parts.length < 2) return null;
    final code = parts[0].trim();
    final name = parts[1].trim();
    if (code.isEmpty && name.isEmpty) return null;
    return CustomerMasterEntry(
      customerCode: code,
      customerName: name,
      address: parts.length > 2 ? parts[2].trim() : '',
      barangay: parts.length > 3 ? parts[3].trim() : '',
      city: parts.length > 4 ? parts[4].trim() : '',
      province: parts.length > 5 ? parts[5].trim() : '',
      tin: parts.length > 6 ? parts[6].trim() : '',
    );
  }
}

class CustomerMasterParseResult {
  final List<CustomerMasterEntry> entries;
  final int totalRowsRead;
  final int skippedRows;
  final int duplicateCodesReplaced;
  final bool headerSkipped;

  const CustomerMasterParseResult({
    required this.entries,
    required this.totalRowsRead,
    required this.skippedRows,
    required this.duplicateCodesReplaced,
    required this.headerSkipped,
  });
}

/// Fast in-memory index over [CustomerMasterdata] for O(1) lookup by Customer
/// Code (exact + unambiguous numeric fallback) and unambiguous Customer Name.
class CustomerMasterLookup {
  final Map<String, CustomerMasterEntry> _byCode;
  final Map<String, CustomerMasterEntry> _byNumericCode;
  final Map<String, CustomerMasterEntry> _byUniqueName;

  CustomerMasterLookup._({
    required Map<String, CustomerMasterEntry> byCode,
    required Map<String, CustomerMasterEntry> byNumericCode,
    required Map<String, CustomerMasterEntry> byUniqueName,
  })  : _byCode = byCode,
        _byNumericCode = byNumericCode,
        _byUniqueName = byUniqueName;

  factory CustomerMasterLookup.fromMasterdata(CustomerMasterdata data) {
    final byCode = <String, CustomerMasterEntry>{};
    final numCounts = <String, int>{};
    final numEntries = <String, CustomerMasterEntry>{};
    final nameCounts = <String, int>{};
    final nameEntries = <String, CustomerMasterEntry>{};

    for (final e in data.entries) {
      final normCode = e.normalizedCode;
      if (normCode.isNotEmpty) {
        byCode[normCode] = e;
        final numFb = numericFallbackCustomerCode(normCode);
        if (numFb != null) {
          numCounts[numFb] = (numCounts[numFb] ?? 0) + 1;
          numEntries[numFb] = e;
        }
      }
      final normName = e.normalizedName;
      if (normName.isNotEmpty) {
        nameCounts[normName] = (nameCounts[normName] ?? 0) + 1;
        nameEntries[normName] = e;
      }
    }

    final byNumeric = <String, CustomerMasterEntry>{};
    for (final entry in numEntries.entries) {
      if (numCounts[entry.key] == 1) {
        byNumeric[entry.key] = entry.value;
      }
    }

    final byUniqueName = <String, CustomerMasterEntry>{};
    for (final entry in nameEntries.entries) {
      if (nameCounts[entry.key] == 1) {
        byUniqueName[entry.key] = entry.value;
      }
    }

    return CustomerMasterLookup._(
      byCode: byCode,
      byNumericCode: byNumeric,
      byUniqueName: byUniqueName,
    );
  }

  bool get isEmpty => _byCode.isEmpty && _byUniqueName.isEmpty;

  /// Looks up a customer by [customerCode] first (exact, then unambiguous
  /// leading-zero numeric fallback), and falls back to unambiguous
  /// [customerName] if code is missing or unmatched.
  CustomerMasterEntry? find({
    String? customerCode,
    String? customerName,
  }) {
    final code = customerCode?.trim() ?? '';
    if (code.isNotEmpty) {
      final norm = normalizeCustomerMasterCode(code);
      final direct = _byCode[norm];
      if (direct != null) return direct;
      final numFb = numericFallbackCustomerCode(norm);
      if (numFb != null) {
        final fb = _byNumericCode[numFb];
        if (fb != null) return fb;
      }
    }
    final name = customerName?.trim() ?? '';
    if (name.isNotEmpty) {
      final normName = normalizeCustomerMasterName(name);
      return _byUniqueName[normName];
    }
    return null;
  }
}

/// Company-scoped Customer Reference Data stored in a compact bucket array
/// (`customer_masterdata/{companyId}`, auto-chunking only if > ~700 KB).
class CustomerMasterdata {
  final String companyId;
  final int version;
  final DateTime updatedAt;
  final String? updatedBy;
  final String? updatedByName;
  final String? sourceFileName;
  final int chunkCount;
  final List<CustomerMasterEntry> entries;

  const CustomerMasterdata({
    required this.companyId,
    required this.version,
    required this.updatedAt,
    this.updatedBy,
    this.updatedByName,
    this.sourceFileName,
    this.chunkCount = 1,
    required this.entries,
  });

  factory CustomerMasterdata.empty(String companyId) {
    return CustomerMasterdata(
      companyId: companyId,
      version: 0,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      chunkCount: 1,
      entries: const [],
    );
  }

  int get customerCount => entries.length;
  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;

  CustomerMasterLookup buildLookup() =>
      CustomerMasterLookup.fromMasterdata(this);

  /// Serializes metadata + compact row slice for Firestore document storage.
  Map<String, dynamic> toPrimaryFirestoreMap({
    required List<String> primaryCompactRows,
    required int totalChunkCount,
  }) {
    return {
      'company_ID': companyId,
      'version': version,
      'customerCount': entries.length,
      'chunkCount': totalChunkCount,
      'updatedAt': Timestamp.fromDate(updatedAt),
      if (updatedBy != null && updatedBy!.isNotEmpty) 'updatedBy': updatedBy,
      if (updatedByName != null && updatedByName!.isNotEmpty)
        'updatedByName': updatedByName,
      if (sourceFileName != null && sourceFileName!.isNotEmpty)
        'sourceFileName': sourceFileName,
      'entries': primaryCompactRows,
    };
  }

  static CustomerMasterdata fromMaps({
    required Map<String, dynamic> primaryMap,
    required String companyId,
    List<Map<String, dynamic>> overflowMaps = const [],
  }) {
    final parsed = <CustomerMasterEntry>[];
    void consume(Map<String, dynamic> map) {
      final raw = map['entries'];
      if (raw is List) {
        for (final r in raw) {
          if (r is String) {
            final entry = CustomerMasterEntry.fromCompactRow(r);
            if (entry != null) parsed.add(entry);
          }
        }
      }
    }

    consume(primaryMap);
    for (final m in overflowMaps) {
      consume(m);
    }

    return CustomerMasterdata(
      companyId: companyId,
      version: (primaryMap['version'] as num?)?.toInt() ?? 0,
      updatedAt: _parseCustomerMasterDate(primaryMap['updatedAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updatedBy: primaryMap['updatedBy'] as String?,
      updatedByName: primaryMap['updatedByName'] as String?,
      sourceFileName: primaryMap['sourceFileName'] as String?,
      chunkCount: (primaryMap['chunkCount'] as num?)?.toInt() ?? 1,
      entries: List.unmodifiable(parsed),
    );
  }

  /// Generates a clean 7-column `.xlsx` template for Customer Reference upload.
  static List<int> buildTemplateWorkbookBytes() {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const sheetName = 'Customer Data';
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];

    sheet.appendRow([
      TextCellValue('Customer Code'),
      TextCellValue('Customer Name'),
      TextCellValue('Address'),
      TextCellValue('Barangay'),
      TextCellValue('City'),
      TextCellValue('Province'),
      TextCellValue('TIN'),
    ]);
    sheet.appendRow([
      TextCellValue('CUST0001'),
      TextCellValue('JENNIE STORE'),
      TextCellValue('ZONE 1 BRGY. SAN ISIDRO ZARAGOZA N.E.'),
      TextCellValue('San Isidro'),
      TextCellValue('Zaragoza'),
      TextCellValue('Nueva Ecija'),
      TextCellValue('123-456-789-000'),
    ]);
    sheet.appendRow([
      TextCellValue('CUST0002'),
      TextCellValue('ALLYSA STORE'),
      TextCellValue('PUROK 2 BRGY. LIWAYWAY SANTA ROSA N.E.'),
      TextCellValue('Liwayway'),
      TextCellValue('Santa Rosa'),
      TextCellValue('Nueva Ecija'),
      TextCellValue(''),
    ]);

    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 7,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: const {0, 6},
      boldCols: const {0, 1},
      customColWidths: const {
        0: 16,
        1: 26,
        2: 40,
        3: 20,
        4: 20,
        5: 18,
        6: 18,
      },
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate Customer Data template workbook.');
    }
    return encoded;
  }

  /// Parses an uploaded `.xlsx` or `.csv` file into [CustomerMasterParseResult].
  static CustomerMasterParseResult parseFileBytes({
    required Uint8List bytes,
    required String fileName,
  }) {
    final lower = fileName.trim().toLowerCase();
    final List<List<String>> rows;
    if (lower.endsWith('.csv') || lower.endsWith('.txt')) {
      rows = _parseCsvRows(bytes);
    } else if (lower.endsWith('.xlsx')) {
      rows = _parseXlsxRows(bytes);
    } else {
      throw const FormatException(
        'Unsupported file format. Please upload an Excel (.xlsx) or CSV (.csv) file.',
      );
    }

    if (rows.isEmpty) {
      throw const FormatException('The selected file is empty.');
    }

    int codeCol = 0;
    int nameCol = 1;
    int addrCol = 2;
    int brgyCol = 3;
    int cityCol = 4;
    int provCol = 5;
    int tinCol = 6;
    bool headerSkipped = false;
    int startIdx = 0;

    final firstRow = rows.first;
    final headerTokens = firstRow
        .map((c) => c.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ''))
        .toList();

    bool matchesAny(String token, List<String> candidates) =>
        candidates.any((c) => token == c || token.contains(c));

    int? findCol(List<String> exact, [List<String> contains = const []]) {
      for (var i = 0; i < headerTokens.length; i++) {
        if (exact.contains(headerTokens[i])) return i;
      }
      if (contains.isNotEmpty) {
        for (var i = 0; i < headerTokens.length; i++) {
          if (matchesAny(headerTokens[i], contains)) return i;
        }
      }
      return null;
    }

    final detCode = findCol(
      ['customercode', 'custcode', 'code', 'accountcode', 'outletcode'],
      ['customercode', 'custcode', 'outletcode'],
    );
    final detName = findCol(
      ['customername', 'custname', 'name', 'storename', 'outletname', 'registeredname'],
      ['customername', 'storename', 'outletname'],
    );
    final detAddr = findCol(['address', 'fulladdress', 'streetaddress'], ['address']);
    final detBrgy = findCol(['barangay', 'brgy', 'bgy'], ['barangay', 'brgy']);
    final detCity = findCol(
      ['city', 'municipality', 'citymunicipality', 'town', 'citytown'],
      ['city', 'municipality'],
    );
    final detProv = findCol(['province', 'prov'], ['province']);
    final detTin = findCol(['tin', 'tinno', 'tinnumber', 'taxid'], ['tin']);

    if (detCode != null || detName != null || detBrgy != null || detCity != null) {
      headerSkipped = true;
      startIdx = 1;
      if (detCode != null) codeCol = detCode;
      if (detName != null) nameCol = detName;
      addrCol = detAddr ?? -1;
      brgyCol = detBrgy ?? -1;
      cityCol = detCity ?? -1;
      provCol = detProv ?? -1;
      tinCol = detTin ?? -1;
    }

    String readCell(List<String> row, int col) {
      if (col < 0 || col >= row.length) return '';
      return row[col].trim();
    }

    final deduped = <String, CustomerMasterEntry>{};
    int totalRowsRead = 0;
    int skippedRows = 0;
    int duplicatesReplaced = 0;

    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (row.every((c) => c.trim().isEmpty)) continue;
      totalRowsRead++;

      final code = readCell(row, codeCol);
      final name = readCell(row, nameCol);
      final address = readCell(row, addrCol);
      final barangay = readCell(row, brgyCol);
      final city = readCell(row, cityCol);
      final province = readCell(row, provCol);
      final tin = readCell(row, tinCol);

      if (code.isEmpty && name.isEmpty) {
        skippedRows++;
        continue;
      }

      final key = code.isNotEmpty
          ? 'C:${normalizeCustomerMasterCode(code)}'
          : 'N:${normalizeCustomerMasterName(name)}';
      if (deduped.containsKey(key)) {
        duplicatesReplaced++;
      }
      deduped[key] = CustomerMasterEntry(
        customerCode: code,
        customerName: name.isNotEmpty ? name : code,
        address: address,
        barangay: barangay,
        city: city,
        province: province,
        tin: tin,
      );
    }

    if (deduped.isEmpty) {
      throw const FormatException(
        'No valid customer rows found. Ensure Customer Code and Customer Name columns are populated.',
      );
    }

    return CustomerMasterParseResult(
      entries: List.unmodifiable(deduped.values),
      totalRowsRead: totalRowsRead,
      skippedRows: skippedRows,
      duplicateCodesReplaced: duplicatesReplaced,
      headerSkipped: headerSkipped,
    );
  }

  static List<List<String>> _parseXlsxRows(Uint8List bytes) {
    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (e) {
      throw FormatException('Unable to read Excel (.xlsx) file: $e');
    }
    if (excel.tables.isEmpty) return const [];
    final sheet = excel.tables.values.first;
    final out = <List<String>>[];
    for (final row in sheet.rows) {
      final cells = row.map((c) => _excelCellToString(c?.value)).toList();
      if (cells.any((s) => s.isNotEmpty)) {
        out.add(cells);
      }
    }
    return out;
  }

  static String _excelCellToString(CellValue? value) {
    if (value == null) return '';
    return switch (value) {
      TextCellValue(:final value) => (value.text ?? value.toString()).trim(),
      IntCellValue(:final value) => value.toString(),
      DoubleCellValue(:final value) =>
        value == value.truncateToDouble()
            ? value.toInt().toString()
            : value.toString(),
      BoolCellValue(:final value) => value ? 'true' : 'false',
      DateCellValue(:final year, :final month, :final day) =>
        '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}',
      DateTimeCellValue(:final year, :final month, :final day) =>
        '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}',
      FormulaCellValue(:final formula) => formula.trim(),
      _ => value.toString().trim(),
    };
  }

  static List<List<String>> _parseCsvRows(Uint8List bytes) {
    var content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }
    final rows = <List<String>>[];
    final currentRow = <String>[];
    final currentCell = StringBuffer();
    bool inQuotes = false;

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
          currentRow.add(currentCell.toString().trim());
          currentCell.clear();
        } else if (ch == '\r' || ch == '\n') {
          if (ch == '\r' && i + 1 < content.length && content[i + 1] == '\n') {
            i++;
          }
          currentRow.add(currentCell.toString().trim());
          currentCell.clear();
          if (currentRow.any((s) => s.isNotEmpty)) {
            rows.add(List<String>.from(currentRow));
          }
          currentRow.clear();
        } else {
          currentCell.write(ch);
        }
      }
    }
    if (currentCell.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(currentCell.toString().trim());
      if (currentRow.any((s) => s.isNotEmpty)) {
        rows.add(List<String>.from(currentRow));
      }
    }
    return rows;
  }
}

