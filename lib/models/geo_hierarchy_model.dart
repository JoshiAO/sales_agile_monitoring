import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';

DateTime? _parseGeoDate(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

String _sanitizeGeoTab(String raw) {
  return raw
      .trim()
      .replaceAll('\t', ' ')
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
}

/// Normalizes a Philippine geo name (City, Barangay, Province) for fuzzy matching:
/// uppercases, standardizes common abbreviations (`STA.` -> `SANTA`,
/// `STO.` -> `SANTO`, `POB.` -> `POBLACION`, `BRGY.` stripped), and collapses
/// punctuation to single spaces.
String normalizeGeoToken(String raw) {
  var s = raw.trim().toUpperCase();
  s = s.replaceAll(RegExp(r'[.,;/\\()\-]+'), ' ');
  s = s.replaceAll(RegExp(r'\bSTA\b'), 'SANTA');
  s = s.replaceAll(RegExp(r'\bSTO\b'), 'SANTO');
  s = s.replaceAll(RegExp(r'\bPOB\b'), 'POBLACION');
  s = s.replaceAll(RegExp(r'\bBRGY\b|\bBGY\b|\bBARANGAY\b'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

/// Generates normalized aliases for a City/Municipality name so `Cabanatuan City`,
/// `City of Cabanatuan`, and `Cabanatuan` all match cleanly.
List<String> _cityAliases(String cityName) {
  final base = normalizeGeoToken(cityName);
  if (base.isEmpty) return const [];
  final out = <String>{base};
  if (base.endsWith(' CITY')) {
    final bare = base.substring(0, base.length - 5).trim();
    if (bare.isNotEmpty) {
      out.add(bare);
      out.add('CITY OF $bare');
    }
  } else if (base.startsWith('CITY OF ')) {
    final bare = base.substring(8).trim();
    if (bare.isNotEmpty) {
      out.add(bare);
      out.add('$bare CITY');
    }
  } else {
    out.add('$base CITY');
  }
  return out.toList();
}

/// Generates normalized aliases for a Barangay name (including stripping
/// parenthetical suffixes like `Soledad (Pob.)` -> `SOLEDAD`).
List<String> _barangayAliases(String barangayName) {
  final out = <String>{};
  final full = normalizeGeoToken(barangayName);
  if (full.isNotEmpty) out.add(full);
  final withoutParens = barangayName
      .replaceAll(RegExp(r'\([^)]*\)'), ' ')
      .trim();
  final bare = normalizeGeoToken(withoutParens);
  if (bare.isNotEmpty) out.add(bare);
  return out.toList();
}

class GeoHierarchyEntry {
  final String province;
  final String city;
  final String barangay;
  final String zipCode;

  const GeoHierarchyEntry({
    required this.province,
    required this.city,
    required this.barangay,
    required this.zipCode,
  });

  /// Compact single-string serialization: `province\tcity\tbarangay\tzipCode`
  String toCompactRow() {
    return [
      _sanitizeGeoTab(province),
      _sanitizeGeoTab(city),
      _sanitizeGeoTab(barangay),
      _sanitizeGeoTab(zipCode),
    ].join('\t');
  }

  static GeoHierarchyEntry? fromCompactRow(String raw) {
    final parts = raw.split('\t');
    if (parts.length < 3) return null;
    final province = parts[0].trim();
    final city = parts[1].trim();
    final barangay = parts[2].trim();
    final zip = parts.length > 3 ? parts[3].trim() : '';
    if (city.isEmpty && barangay.isEmpty) return null;
    return GeoHierarchyEntry(
      province: province,
      city: city,
      barangay: barangay,
      zipCode: zip,
    );
  }
}

class GeoHierarchyParseResult {
  final List<GeoHierarchyEntry> entries;
  final int totalRowsRead;
  final int skippedRows;
  final int duplicatesReplaced;
  final bool headerSkipped;

  const GeoHierarchyParseResult({
    required this.entries,
    required this.totalRowsRead,
    required this.skippedRows,
    required this.duplicatesReplaced,
    required this.headerSkipped,
  });
}

class ResolvedGeoLocation {
  final String province;
  final String city;
  final String barangay;
  final String zipCode;

  const ResolvedGeoLocation({
    required this.province,
    required this.city,
    required this.barangay,
    this.zipCode = '',
  });
}

/// Fast in-memory index over [GeoHierarchyData] for canonicalizing Customer
/// Reference records and parsing manual/unregistered addresses accurately.
class GeoHierarchyLookup {
  final List<GeoHierarchyEntry> _entries;

  // Normalized city alias -> canonical City name
  final Map<String, String> _cityAliasToCanonical;
  // Sorted city aliases (longest first) for regex-free word-boundary matching
  final List<String> _sortedCityAliases;
  // Canonical city -> province
  final Map<String, String> _cityToProvince;
  // Canonical city -> list of (normalizedBrgyAlias, GeoHierarchyEntry) sorted longest-first
  final Map<String, List<(String, GeoHierarchyEntry)>> _brgysByCity;
  // Global normalized barangay alias -> matching entries (used when city missing)
  final Map<String, List<GeoHierarchyEntry>> _globalBrgyIndex;
  // 4-digit ZIP code -> canonical cities
  final Map<String, Set<String>> _zipToCities;

  GeoHierarchyLookup._({
    required List<GeoHierarchyEntry> entries,
    required Map<String, String> cityAliasToCanonical,
    required List<String> sortedCityAliases,
    required Map<String, String> cityToProvince,
    required Map<String, List<(String, GeoHierarchyEntry)>> brgysByCity,
    required Map<String, List<GeoHierarchyEntry>> globalBrgyIndex,
    required Map<String, Set<String>> zipToCities,
  })  : _entries = entries,
        _cityAliasToCanonical = cityAliasToCanonical,
        _sortedCityAliases = sortedCityAliases,
        _cityToProvince = cityToProvince,
        _brgysByCity = brgysByCity,
        _globalBrgyIndex = globalBrgyIndex,
        _zipToCities = zipToCities;

  factory GeoHierarchyLookup.fromData(GeoHierarchyData data) {
    final cityAliasToCanonical = <String, String>{};
    final cityToProvince = <String, String>{};
    final brgysByCity = <String, List<(String, GeoHierarchyEntry)>>{};
    final globalBrgyIndex = <String, List<GeoHierarchyEntry>>{};
    final zipToCities = <String, Set<String>>{};

    for (final e in data.entries) {
      final city = e.city.trim();
      if (city.isEmpty) continue;

      if (e.province.trim().isNotEmpty) {
        cityToProvince.putIfAbsent(city, () => e.province.trim());
      }

      for (final alias in _cityAliases(city)) {
        cityAliasToCanonical.putIfAbsent(alias, () => city);
      }

      final zip = e.zipCode.trim();
      if (RegExp(r'^\d{4}$').hasMatch(zip)) {
        zipToCities.putIfAbsent(zip, () => <String>{}).add(city);
      }

      final brgy = e.barangay.trim();
      if (brgy.isNotEmpty) {
        final cityList = brgysByCity.putIfAbsent(city, () => []);
        for (final bAlias in _barangayAliases(brgy)) {
          cityList.add((bAlias, e));
          globalBrgyIndex.putIfAbsent(bAlias, () => []).add(e);
        }
      }
    }

    final sortedCityAliases = cityAliasToCanonical.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    for (final list in brgysByCity.values) {
      list.sort((a, b) => b.$1.length.compareTo(a.$1.length));
    }

    return GeoHierarchyLookup._(
      entries: data.entries,
      cityAliasToCanonical: cityAliasToCanonical,
      sortedCityAliases: sortedCityAliases,
      cityToProvince: cityToProvince,
      brgysByCity: brgysByCity,
      globalBrgyIndex: globalBrgyIndex,
      zipToCities: zipToCities,
    );
  }

  bool get isEmpty => _entries.isEmpty;

  static bool _containsWholePhrase(String paddedHaystack, String needle) {
    if (needle.isEmpty) return false;
    return paddedHaystack.contains(' $needle ');
  }

  /// Canonicalizes already-known `barangay`/`city`/`province` fields (e.g., from
  /// Customer Reference Data) against the official Geo Hierarchy spellings so
  /// slightly different capitalizations or `Sto.` vs `Santo` unify cleanly.
  ResolvedGeoLocation? canonicalize({
    String? barangay,
    String? city,
    String? province,
  }) {
    if (isEmpty) return null;

    String? matchedCity;
    final rawCity = city?.trim() ?? '';
    if (rawCity.isNotEmpty) {
      for (final alias in _cityAliases(rawCity)) {
        final c = _cityAliasToCanonical[alias];
        if (c != null) {
          matchedCity = c;
          break;
        }
      }
    }

    final rawBrgy = barangay?.trim() ?? '';
    if (matchedCity != null && rawBrgy.isNotEmpty) {
      final paddedBrgy = ' ${normalizeGeoToken(rawBrgy)} ';
      final candidates = _brgysByCity[matchedCity] ?? const [];
      // 1. Exact normalized barangay match
      for (final (alias, entry) in candidates) {
        if (' $alias ' == paddedBrgy) {
          return ResolvedGeoLocation(
            province: entry.province.isNotEmpty
                ? entry.province
                : (province?.trim() ?? ''),
            city: entry.city,
            barangay: entry.barangay,
            zipCode: entry.zipCode,
          );
        }
      }
      // 2. Whole-phrase match (handles e.g. "SITE SOLEDAD" -> "Soledad")
      for (final (alias, entry) in candidates) {
        if (alias.length >= 3 && _containsWholePhrase(paddedBrgy, alias)) {
          return ResolvedGeoLocation(
            province: entry.province.isNotEmpty
                ? entry.province
                : (province?.trim() ?? ''),
            city: entry.city,
            barangay: entry.barangay,
            zipCode: entry.zipCode,
          );
        }
      }
    }

    if (matchedCity != null) {
      return ResolvedGeoLocation(
        province: _cityToProvince[matchedCity] ?? (province?.trim() ?? ''),
        city: matchedCity,
        barangay: rawBrgy,
      );
    }

    // If city was blank/unmatched but barangay uniquely identifies a Geo entry
    if (rawBrgy.isNotEmpty) {
      final normB = normalizeGeoToken(rawBrgy);
      final matches = _globalBrgyIndex[normB];
      if (matches != null && matches.length == 1) {
        final e = matches.first;
        return ResolvedGeoLocation(
          province: e.province,
          city: e.city,
          barangay: e.barangay,
          zipCode: e.zipCode,
        );
      }
    }

    return null;
  }

  /// Parses a raw free-text address (e.g. from a manual or unlisted customer)
  /// directly against the uploaded Geo Hierarchy for maximum accuracy.
  ResolvedGeoLocation? resolveAddress(String rawAddress) {
    if (isEmpty || rawAddress.trim().isEmpty) return null;

    final normalized = normalizeGeoToken(rawAddress);
    if (normalized.isEmpty) return null;
    final padded = ' $normalized ';

    // Step 1: Detect City (prefer explicit city match in text, fallback to 4-digit ZIP)
    String? matchedCity;
    String? matchedCityAlias;

    for (final alias in _sortedCityAliases) {
      if (alias.length < 3) continue;
      if (_containsWholePhrase(padded, alias)) {
        matchedCity = _cityAliasToCanonical[alias];
        matchedCityAlias = alias;
        break;
      }
    }

    if (matchedCity == null) {
      for (final m in RegExp(r'\b(\d{4})\b').allMatches(rawAddress)) {
        final zip = m.group(1)!;
        final cities = _zipToCities[zip];
        if (cities != null && cities.length == 1) {
          matchedCity = cities.first;
          break;
        }
      }
    }

    // Step 2: Within matchedCity, remove the city phrase from search text so
    // a barangay sharing the city's name doesn't false-match before a more
    // specific barangay name, then check longest barangay match first.
    if (matchedCity != null) {
      var remainingPadded = padded;
      if (matchedCityAlias != null) {
        remainingPadded =
            remainingPadded.replaceFirst(' $matchedCityAlias ', ' ');
      }
      final candidates = _brgysByCity[matchedCity] ?? const [];
      for (final (alias, entry) in candidates) {
        if (alias.length < 3) continue;
        if (_containsWholePhrase(remainingPadded, alias)) {
          return ResolvedGeoLocation(
            province: entry.province,
            city: entry.city,
            barangay: entry.barangay,
            zipCode: entry.zipCode,
          );
        }
      }
      // Second pass on full padded string (in case barangay actually shares city name)
      for (final (alias, entry) in candidates) {
        if (alias.length < 3) continue;
        if (_containsWholePhrase(padded, alias)) {
          return ResolvedGeoLocation(
            province: entry.province,
            city: entry.city,
            barangay: entry.barangay,
            zipCode: entry.zipCode,
          );
        }
      }

      return ResolvedGeoLocation(
        province: _cityToProvince[matchedCity] ?? '',
        city: matchedCity,
        barangay: 'Unspecified',
      );
    }

    // Step 3: No city found — try unique global barangay match (longest first)
    final uniqueGlobalAliases = _globalBrgyIndex.entries
        .where((e) => e.value.length == 1 && e.key.length >= 4)
        .toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));

    for (final entry in uniqueGlobalAliases) {
      if (_containsWholePhrase(padded, entry.key)) {
        final geo = entry.value.first;
        return ResolvedGeoLocation(
          province: geo.province,
          city: geo.city,
          barangay: geo.barangay,
          zipCode: geo.zipCode,
        );
      }
    }

    return null;
  }
}

/// Company-scoped Geo Hierarchy Data (`geo_hierarchy/{companyId}`) storing
/// Province, City, Barangay, and ZIP Code in a compact bucket array.
class GeoHierarchyData {
  final String companyId;
  final int version;
  final DateTime updatedAt;
  final String? updatedBy;
  final String? updatedByName;
  final String? sourceFileName;
  final int chunkCount;
  final List<GeoHierarchyEntry> entries;

  const GeoHierarchyData({
    required this.companyId,
    required this.version,
    required this.updatedAt,
    this.updatedBy,
    this.updatedByName,
    this.sourceFileName,
    this.chunkCount = 1,
    required this.entries,
  });

  factory GeoHierarchyData.empty(String companyId) {
    return GeoHierarchyData(
      companyId: companyId,
      version: 0,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      chunkCount: 1,
      entries: const [],
    );
  }

  int get entryCount => entries.length;
  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;

  int get distinctProvinceCount =>
      entries.map((e) => normalizeGeoToken(e.province)).where((s) => s.isNotEmpty).toSet().length;

  int get distinctCityCount =>
      entries.map((e) => normalizeGeoToken(e.city)).where((s) => s.isNotEmpty).toSet().length;

  GeoHierarchyLookup buildLookup() => GeoHierarchyLookup.fromData(this);

  Map<String, dynamic> toPrimaryFirestoreMap({
    required List<String> primaryCompactRows,
    required int totalChunkCount,
  }) {
    return {
      'company_ID': companyId,
      'version': version,
      'entryCount': entries.length,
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

  static GeoHierarchyData fromMaps({
    required Map<String, dynamic> primaryMap,
    required String companyId,
    List<Map<String, dynamic>> overflowMaps = const [],
  }) {
    final parsed = <GeoHierarchyEntry>[];
    void consume(Map<String, dynamic> map) {
      final raw = map['entries'];
      if (raw is List) {
        for (final r in raw) {
          if (r is String) {
            final entry = GeoHierarchyEntry.fromCompactRow(r);
            if (entry != null) parsed.add(entry);
          }
        }
      }
    }

    consume(primaryMap);
    for (final m in overflowMaps) {
      consume(m);
    }

    return GeoHierarchyData(
      companyId: companyId,
      version: (primaryMap['version'] as num?)?.toInt() ?? 0,
      updatedAt: _parseGeoDate(primaryMap['updatedAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updatedBy: primaryMap['updatedBy'] as String?,
      updatedByName: primaryMap['updatedByName'] as String?,
      sourceFileName: primaryMap['sourceFileName'] as String?,
      chunkCount: (primaryMap['chunkCount'] as num?)?.toInt() ?? 1,
      entries: List.unmodifiable(parsed),
    );
  }

  /// Generates a clean 4-column `.xlsx` template for Geo Hierarchy upload.
  static List<int> buildTemplateWorkbookBytes() {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const sheetName = 'Geo Hierarchy';
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];

    sheet.appendRow([
      TextCellValue('Province'),
      TextCellValue('City'),
      TextCellValue('Barangay'),
      TextCellValue('ZIP Code'),
    ]);
    sheet.appendRow([
      TextCellValue('Nueva Ecija'),
      TextCellValue('Santa Rosa'),
      TextCellValue('Liwayway'),
      TextCellValue('3101'),
    ]);
    sheet.appendRow([
      TextCellValue('Nueva Ecija'),
      TextCellValue('Santa Rosa'),
      TextCellValue('Soledad'),
      TextCellValue('3101'),
    ]);
    sheet.appendRow([
      TextCellValue('Nueva Ecija'),
      TextCellValue('Zaragoza'),
      TextCellValue('San Isidro'),
      TextCellValue('3110'),
    ]);

    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 4,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.slateBlue,
      centerAlignCols: const {3},
      boldCols: const {0},
      customColWidths: const {0: 22, 1: 22, 2: 24, 3: 13},
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Failed to generate Geo Hierarchy template workbook.');
    }
    return encoded;
  }

  static GeoHierarchyParseResult parseFileBytes({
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

    int provCol = 0;
    int cityCol = 1;
    int brgyCol = 2;
    int zipCol = 3;
    bool headerSkipped = false;
    int startIdx = 0;

    final headerTokens = rows.first
        .map((c) => c.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ''))
        .toList();

    int? findCol(List<String> exact, [List<String> contains = const []]) {
      for (var i = 0; i < headerTokens.length; i++) {
        if (exact.contains(headerTokens[i])) return i;
      }
      for (var i = 0; i < headerTokens.length; i++) {
        if (contains.any((c) => headerTokens[i].contains(c))) return i;
      }
      return null;
    }

    final detProv = findCol(['province', 'prov'], ['province']);
    final detCity = findCol(
      ['city', 'municipality', 'citymunicipality', 'town', 'citytown'],
      ['city', 'municipality'],
    );
    final detBrgy = findCol(['barangay', 'brgy', 'bgy'], ['barangay', 'brgy']);
    final detZip = findCol(['zipcode', 'zip', 'postalcode', 'postal'], ['zip', 'postal']);

    if (detProv != null || detCity != null || detBrgy != null) {
      headerSkipped = true;
      startIdx = 1;
      provCol = detProv ?? -1;
      cityCol = detCity ?? -1;
      brgyCol = detBrgy ?? -1;
      zipCol = detZip ?? -1;
    }

    String readCell(List<String> row, int col) {
      if (col < 0 || col >= row.length) return '';
      return row[col].trim();
    }

    final deduped = <String, GeoHierarchyEntry>{};
    int totalRowsRead = 0;
    int skippedRows = 0;
    int duplicatesReplaced = 0;

    for (var i = startIdx; i < rows.length; i++) {
      final row = rows[i];
      if (row.every((c) => c.trim().isEmpty)) continue;
      totalRowsRead++;

      final province = readCell(row, provCol);
      final city = readCell(row, cityCol);
      final barangay = readCell(row, brgyCol);
      final zipCode = readCell(row, zipCol);

      if (city.isEmpty || barangay.isEmpty) {
        skippedRows++;
        continue;
      }

      final key =
          '${normalizeGeoToken(province)}|${normalizeGeoToken(city)}|${normalizeGeoToken(barangay)}';
      if (deduped.containsKey(key)) {
        duplicatesReplaced++;
      }
      deduped[key] = GeoHierarchyEntry(
        province: province,
        city: city,
        barangay: barangay,
        zipCode: zipCode,
      );
    }

    if (deduped.isEmpty) {
      throw const FormatException(
        'No valid Geo Hierarchy rows found. Ensure Province, City, and Barangay columns are populated.',
      );
    }

    return GeoHierarchyParseResult(
      entries: List.unmodifiable(deduped.values),
      totalRowsRead: totalRowsRead,
      skippedRows: skippedRows,
      duplicatesReplaced: duplicatesReplaced,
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

