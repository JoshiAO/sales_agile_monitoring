import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:compact_sales_monitoring/services/export_file_saver/export_file_saver.dart';

enum AgileTargetTemplateType {
  monthlyMatrix,
  singleDay,
}

class AgileTargetTemplateDownloadResult {
  final String fileName;
  final String outputPath;
  final int salesmanCount;
  final int dayCount;

  const AgileTargetTemplateDownloadResult({
    required this.fileName,
    required this.outputPath,
    required this.salesmanCount,
    required this.dayCount,
  });
}

class AgileTargetSalesmanImportSummary {
  final String salesmanId;
  final String salesmanCode;
  final String salesmanName;
  final int updatedDays;

  const AgileTargetSalesmanImportSummary({
    required this.salesmanId,
    required this.salesmanCode,
    required this.salesmanName,
    required this.updatedDays,
  });
}

class AgileTargetImportPreview {
  final AgileTargetTemplateType templateType;
  final String period; // YYYY-MM or YYYY-MM-DD
  final String fileName;
  final List<AgileTarget> targetsToSave;
  final List<AgileTargetSalesmanImportSummary> salesmanSummaries;
  final Set<String> affectedDates;
  final int skippedBlankCells;
  final List<String> warnings;

  const AgileTargetImportPreview({
    required this.templateType,
    required this.period,
    required this.fileName,
    required this.targetsToSave,
    required this.salesmanSummaries,
    required this.affectedDates,
    required this.skippedBlankCells,
    required this.warnings,
  });

  int get matchedSalesmanCount => salesmanSummaries.length;
  int get totalTargetEntries => targetsToSave.length;
  int get affectedDateCount => affectedDates.length;

  String get templateLabel =>
      templateType == AgileTargetTemplateType.monthlyMatrix
          ? 'Monthly Daily Breakdown'
          : 'Single-Day Snapshot';
}

/// Builds downloadable Excel Target Templates (Monthly 2-sheet matrix &
/// Single-Day sheet) and strictly validates & parses uploaded templates back
/// into [AgileTarget] entries.
class AgileTargetTemplateService {
  static const String templateSignature = 'KENEA_AGILE_TARGET_TEMPLATE_V1';
  static const String metaSheetName = '_TemplateMeta';
  static const String monthlyProdSheetName = 'Prod Calls Target';
  static const String monthlySttSheetName = 'STT Target';
  static const String singleDaySheetName = 'Daily Targets';

  static String _displayName(AppUser user) {
    final trimmed = user.name?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : user.displaySalesmanCode;
  }

  static String _sanitizeFileName(String name) {
    return name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  }

  static double _round2(double value) =>
      (value * 100.0).roundToDouble() / 100.0;

  static List<String> _datesInMonth(int year, int month) {
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final fmt = DateFormat('yyyy-MM-dd');
    return List<String>.generate(
      daysInMonth,
      (i) => fmt.format(DateTime(year, month, i + 1)),
    );
  }

  /// Generates `.xlsx` bytes for a **Monthly Daily Breakdown** template with
  /// two data sheets (`Prod Calls Target` and `STT Target`) plus a strict
  /// `_TemplateMeta` verification sheet.
  Uint8List buildMonthlyTemplateBytes({
    required AppUser supervisor,
    required List<AppUser> team,
    required int year,
    required int month,
    Map<String, AgileTarget> existingTargetsByKey = const {},
  }) {
    final period =
        '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';
    final dates = _datesInMonth(year, month);
    final sortedTeam = List<AppUser>.from(team)
      ..sort((a, b) => _displayName(a).compareTo(_displayName(b)));

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != monthlyProdSheetName) {
      excel.rename(defaultSheet, monthlyProdSheetName);
    }

    final prodSheet = excel[monthlyProdSheetName];
    final sttSheet = excel[monthlySttSheetName];
    final metaSheet = excel[metaSheetName];

    // Row 1: Instruction banner
    prodSheet.appendRow([
      TextCellValue('AGILE TARGET TEMPLATE — MONTHLY DAILY BREAKDOWN ($period)'),
      TextCellValue(
        'Fill Prod. Calls Target (0-100). Leave cells blank to keep existing targets unchanged.',
      ),
    ]);
    sttSheet.appendRow([
      TextCellValue('AGILE TARGET TEMPLATE — MONTHLY DAILY BREAKDOWN ($period)'),
      TextCellValue(
        'Fill STT Target (PHP). Leave cells blank to keep existing targets unchanged.',
      ),
    ]);

    // Row 2: Column headers
    final headers = <CellValue?>[
      TextCellValue('Salesman Code'),
      TextCellValue('Salesman Name'),
      ...dates.map(TextCellValue.new),
    ];
    prodSheet.appendRow(headers);
    sttSheet.appendRow(headers);

    // Row 3+: Salesmen rows pre-filled with existing Firestore targets
    for (final salesman in sortedTeam) {
      final prodRow = <CellValue?>[
        TextCellValue(salesman.displaySalesmanCode),
        TextCellValue(_displayName(salesman)),
      ];
      final sttRow = <CellValue?>[
        TextCellValue(salesman.displaySalesmanCode),
        TextCellValue(_displayName(salesman)),
      ];

      for (final dateStr in dates) {
        final existing = existingTargetsByKey['${dateStr}_${salesman.uid}'];
        prodRow.add(
          existing != null ? IntCellValue(existing.productiveCallsTarget) : null,
        );
        sttRow.add(
          existing != null
              ? DoubleCellValue(_round2(existing.sttTarget))
              : null,
        );
      }

      prodSheet.appendRow(prodRow);
      sttSheet.appendRow(sttRow);
    }

    _writeMetaSheet(
      metaSheet: metaSheet,
      templateType: 'MONTHLY_MATRIX',
      period: period,
      supervisorId: supervisor.uid,
    );

    ExcelSheetStyler.styleMonthlyTargetMatrixSheet(
      sheet: prodSheet,
      bannerText:
          'AGILE TARGET TEMPLATE — MONTHLY DAILY BREAKDOWN ($period)  •  PROD. CALLS TARGET (0–100)  •  Leave cells blank to keep saved targets unchanged (Sundays shaded)',
      dates: dates,
      theme: ExcelSheetTheme.indigo,
    );
    ExcelSheetStyler.styleMonthlyTargetMatrixSheet(
      sheet: sttSheet,
      bannerText:
          'AGILE TARGET TEMPLATE — MONTHLY DAILY BREAKDOWN ($period)  •  STT TARGET (PHP)  •  Leave cells blank to keep saved targets unchanged (Sundays shaded)',
      dates: dates,
      theme: ExcelSheetTheme.teal,
    );

    excel.setDefaultSheet(monthlyProdSheetName);
    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Unable to generate Monthly Target Template workbook.');
    }
    return Uint8List.fromList(encoded);
  }

  /// Generates `.xlsx` bytes for a **Single-Day Snapshot** template with 1
  /// clean data sheet (`Daily Targets`) plus `_TemplateMeta`.
  Uint8List buildSingleDayTemplateBytes({
    required AppUser supervisor,
    required List<AppUser> team,
    required DateTime date,
    Map<String, AgileTarget> existingTargetsBySalesman = const {},
  }) {
    final period = DateFormat('yyyy-MM-dd').format(date);
    final sortedTeam = List<AppUser>.from(team)
      ..sort((a, b) => _displayName(a).compareTo(_displayName(b)));

    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != singleDaySheetName) {
      excel.rename(defaultSheet, singleDaySheetName);
    }

    final sheet = excel[singleDaySheetName];
    final metaSheet = excel[metaSheetName];

    sheet.appendRow([
      TextCellValue('AGILE TARGET TEMPLATE — SINGLE-DAY SNAPSHOT ($period)'),
      TextCellValue(
        'Fill Prod. Calls Target (0-100) and STT Target (PHP). Leave cells blank to keep existing targets unchanged.',
      ),
    ]);
    sheet.appendRow([
      TextCellValue('Salesman Code'),
      TextCellValue('Salesman Name'),
      TextCellValue('Prod. Calls Target'),
      TextCellValue('STT Target'),
    ]);

    for (final salesman in sortedTeam) {
      final existing = existingTargetsBySalesman[salesman.uid];
      sheet.appendRow([
        TextCellValue(salesman.displaySalesmanCode),
        TextCellValue(_displayName(salesman)),
        existing != null ? IntCellValue(existing.productiveCallsTarget) : null,
        existing != null ? DoubleCellValue(_round2(existing.sttTarget)) : null,
      ]);
    }

    _writeMetaSheet(
      metaSheet: metaSheet,
      templateType: 'SINGLE_DAY',
      period: period,
      supervisorId: supervisor.uid,
    );

    ExcelSheetStyler.styleMergedBannerRow(
      sheet: sheet,
      rowIndex: 0,
      columnCount: 4,
      text:
          'AGILE TARGET TEMPLATE — SINGLE-DAY SNAPSHOT ($period)  •  Leave cells blank to keep saved targets unchanged',
      theme: ExcelSheetTheme.indigo,
      rowHeight: 30,
      fontSize: 11,
    );
    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 4,
      headerRowIndex: 1,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {0},
      rightAlignCols: const {2, 3},
      boldCols: const {0, 1},
      customColWidths: const {0: 18, 1: 28, 2: 20, 3: 20},
    );

    excel.setDefaultSheet(singleDaySheetName);
    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Unable to generate Single-Day Target Template workbook.');
    }
    return Uint8List.fromList(encoded);
  }

  void _writeMetaSheet({
    required Sheet metaSheet,
    required String templateType,
    required String period,
    required String supervisorId,
  }) {
    metaSheet.appendRow([TextCellValue('Key'), TextCellValue('Value')]);
    metaSheet.appendRow([
      TextCellValue('signature'),
      TextCellValue(templateSignature),
    ]);
    metaSheet.appendRow([
      TextCellValue('templateType'),
      TextCellValue(templateType),
    ]);
    metaSheet.appendRow([TextCellValue('period'), TextCellValue(period)]);
    metaSheet.appendRow([
      TextCellValue('supervisorId'),
      TextCellValue(supervisorId),
    ]);
    metaSheet.appendRow([
      TextCellValue('notice'),
      TextCellValue(
        'DO NOT EDIT THIS SHEET. Required for strict Target Template validation.',
      ),
    ]);
    ExcelSheetStyler.styleTableSheet(
      sheet: metaSheet,
      columnCount: 2,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.amber,
      boldCols: const {0},
      customColWidths: const {0: 18, 1: 62},
    );
  }

  /// Generates and downloads the Monthly Target Template `.xlsx`.
  Future<AgileTargetTemplateDownloadResult> downloadMonthlyTemplate({
    required AppUser supervisor,
    required List<AppUser> team,
    required int year,
    required int month,
    Map<String, AgileTarget> existingTargetsByKey = const {},
  }) async {
    final bytes = buildMonthlyTemplateBytes(
      supervisor: supervisor,
      team: team,
      year: year,
      month: month,
      existingTargetsByKey: existingTargetsByKey,
    );
    final period =
        '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';
    final fileName =
        '${_sanitizeFileName(_displayName(supervisor))} - Agile_Target_Template_Monthly_$period.xlsx';
    final outputPath = await saveExportFile(fileName, bytes);
    return AgileTargetTemplateDownloadResult(
      fileName: fileName,
      outputPath: outputPath,
      salesmanCount: team.length,
      dayCount: DateTime(year, month + 1, 0).day,
    );
  }

  /// Generates and downloads the Single-Day Target Template `.xlsx`.
  Future<AgileTargetTemplateDownloadResult> downloadSingleDayTemplate({
    required AppUser supervisor,
    required List<AppUser> team,
    required DateTime date,
    Map<String, AgileTarget> existingTargetsBySalesman = const {},
  }) async {
    final bytes = buildSingleDayTemplateBytes(
      supervisor: supervisor,
      team: team,
      date: date,
      existingTargetsBySalesman: existingTargetsBySalesman,
    );
    final period = DateFormat('yyyy-MM-dd').format(date);
    final fileName =
        '${_sanitizeFileName(_displayName(supervisor))} - Agile_Target_Template_Daily_$period.xlsx';
    final outputPath = await saveExportFile(fileName, bytes);
    return AgileTargetTemplateDownloadResult(
      fileName: fileName,
      outputPath: outputPath,
      salesmanCount: team.length,
      dayCount: 1,
    );
  }

  /// Strictly validates and parses an uploaded Target Template `.xlsx` file.
  ///
  /// Throws a [FormatException] with an actionable message if the file is not
  /// an official Target Template (missing signature, wrong sheets, or altered
  /// header columns). Blank target cells are skipped so existing targets remain
  /// untouched; explicit `0` values overwrite to zero.
  AgileTargetImportPreview parseTemplateBytes({
    required Uint8List bytes,
    required String fileName,
    required AppUser supervisor,
    required List<AppUser> team,
    Map<String, AgileTarget> existingTargetsByKey = const {},
  }) {
    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (_) {
      throw const FormatException(
        'Unable to read spreadsheet. Please upload a valid .xlsx file downloaded from Target Manager.',
      );
    }

    final metaSheet = excel.tables[metaSheetName];
    if (metaSheet == null) {
      throw const FormatException(
        'Strict Template Check Failed: This file is not an official Agile Target Template. Please download the template from Target Manager and fill it out without removing sheets.',
      );
    }

    final meta = <String, String>{};
    for (final row in metaSheet.rows) {
      if (row.length < 2) continue;
      final k = _cellAsText(row[0])?.trim();
      final v = _cellAsText(row[1])?.trim();
      if (k != null && k.isNotEmpty && v != null) {
        meta[k] = v;
      }
    }

    if (meta['signature'] != templateSignature) {
      throw const FormatException(
        'Strict Template Check Failed: Missing or invalid Target Template signature. Please download a fresh template from Target Manager.',
      );
    }

    final rawType = meta['templateType'] ?? '';
    final period = (meta['period'] ?? '').trim();

    final salesmanLookup = _buildSalesmanLookup(team);

    if (rawType == 'MONTHLY_MATRIX') {
      if (!RegExp(r'^\d{4}-\d{2}$').hasMatch(period)) {
        throw const FormatException(
          'Strict Template Check Failed: Invalid month metadata in template.',
        );
      }
      return _parseMonthlyMatrix(
        excel: excel,
        period: period,
        fileName: fileName,
        supervisor: supervisor,
        salesmanLookup: salesmanLookup,
        existingTargetsByKey: existingTargetsByKey,
      );
    } else if (rawType == 'SINGLE_DAY') {
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(period)) {
        throw const FormatException(
          'Strict Template Check Failed: Invalid date metadata in template.',
        );
      }
      return _parseSingleDay(
        excel: excel,
        period: period,
        fileName: fileName,
        supervisor: supervisor,
        salesmanLookup: salesmanLookup,
        existingTargetsByKey: existingTargetsByKey,
      );
    } else {
      throw const FormatException(
        'Strict Template Check Failed: Unrecognized Target Template type. Please download a fresh template from Target Manager.',
      );
    }
  }

  AgileTargetImportPreview _parseMonthlyMatrix({
    required Excel excel,
    required String period,
    required String fileName,
    required AppUser supervisor,
    required Map<String, AppUser> salesmanLookup,
    required Map<String, AgileTarget> existingTargetsByKey,
  }) {
    final prodSheet = excel.tables[monthlyProdSheetName];
    final sttSheet = excel.tables[monthlySttSheetName];
    if (prodSheet == null || sttSheet == null) {
      throw const FormatException(
        'Strict Template Check Failed: Monthly template must contain both "Prod Calls Target" and "STT Target" sheets.',
      );
    }

    final warnings = <String>[];
    var skippedBlankCells = 0;

    // Parsed cell updates keyed by '${date}_${salesmanId}'.
    final prodUpdates = <String, int>{};
    final sttUpdates = <String, double>{};
    final touchedKeys = <String>{};
    final salesmanById = <String, AppUser>{};

    void parseMatrixSheet({
      required Sheet sheet,
      required String sheetLabel,
      required bool isProdCalls,
    }) {
      if (sheet.rows.length < 2) {
        throw FormatException(
          'Strict Template Check Failed: "$sheetLabel" sheet is missing required header rows.',
        );
      }

      // Header row is row index 1 (Row 2 in Excel); tolerate row index 0 if banner deleted.
      var headerRowIdx = 1;
      if (!_isExpectedMatrixHeader(sheet.rows[headerRowIdx])) {
        if (_isExpectedMatrixHeader(sheet.rows[0])) {
          headerRowIdx = 0;
        } else {
          throw FormatException(
            'Strict Template Check Failed: "$sheetLabel" header row must start with "Salesman Code" and "Salesman Name".',
          );
        }
      }

      final headerRow = sheet.rows[headerRowIdx];
      final dateByCol = <int, String>{};
      for (var c = 2; c < headerRow.length; c++) {
        final parsedDate = _parseDateHeaderCell(headerRow[c]);
        if (parsedDate != null) {
          dateByCol[c] = parsedDate;
        }
      }

      if (dateByCol.isEmpty) {
        throw FormatException(
          'Strict Template Check Failed: No valid date columns (YYYY-MM-DD) found in "$sheetLabel".',
        );
      }

      for (var r = headerRowIdx + 1; r < sheet.rows.length; r++) {
        final row = sheet.rows[r];
        if (row.isEmpty) continue;
        final rawCode = _cellAsText(row.isNotEmpty ? row[0] : null)?.trim() ?? '';
        final rawName = row.length > 1 ? (_cellAsText(row[1])?.trim() ?? '') : '';
        if (rawCode.isEmpty && rawName.isEmpty) continue;

        final salesman = _resolveSalesman(
          salesmanLookup,
          code: rawCode,
          name: rawName,
        );
        if (salesman == null) {
          warnings.add(
            '$sheetLabel Row ${r + 1}: Unknown salesman "$rawCode" ($rawName) — skipped.',
          );
          continue;
        }
        salesmanById[salesman.uid] = salesman;

        for (final entry in dateByCol.entries) {
          final colIdx = entry.key;
          final dateStr = entry.value;
          final cell = colIdx < row.length ? row[colIdx] : null;

          if (_isCellBlank(cell)) {
            skippedBlankCells++;
            continue;
          }

          final key = '${dateStr}_${salesman.uid}';
          if (isProdCalls) {
            final parsed = _parseIntTarget(cell);
            if (parsed == null || parsed < 0 || parsed > 100) {
              warnings.add(
                '$sheetLabel Row ${r + 1} ($rawCode, $dateStr): Invalid Prod. Calls target "${_cellAsText(cell) ?? ''}" (must be 0–100) — skipped.',
              );
              continue;
            }
            prodUpdates[key] = parsed;
            touchedKeys.add(key);
          } else {
            final parsed = _parseSttTarget(cell);
            if (parsed == null || parsed < 0) {
              warnings.add(
                '$sheetLabel Row ${r + 1} ($rawCode, $dateStr): Invalid STT target "${_cellAsText(cell) ?? ''}" (must be >= 0) — skipped.',
              );
              continue;
            }
            sttUpdates[key] = parsed;
            touchedKeys.add(key);
          }
        }
      }
    }

    parseMatrixSheet(
      sheet: prodSheet,
      sheetLabel: monthlyProdSheetName,
      isProdCalls: true,
    );
    parseMatrixSheet(
      sheet: sttSheet,
      sheetLabel: monthlySttSheetName,
      isProdCalls: false,
    );

    return _buildImportPreview(
      templateType: AgileTargetTemplateType.monthlyMatrix,
      period: period,
      fileName: fileName,
      supervisor: supervisor,
      touchedKeys: touchedKeys,
      prodUpdates: prodUpdates,
      sttUpdates: sttUpdates,
      salesmanById: salesmanById,
      existingTargetsByKey: existingTargetsByKey,
      skippedBlankCells: skippedBlankCells,
      warnings: warnings,
    );
  }

  AgileTargetImportPreview _parseSingleDay({
    required Excel excel,
    required String period,
    required String fileName,
    required AppUser supervisor,
    required Map<String, AppUser> salesmanLookup,
    required Map<String, AgileTarget> existingTargetsByKey,
  }) {
    final sheet = excel.tables[singleDaySheetName];
    if (sheet == null) {
      throw const FormatException(
        'Strict Template Check Failed: Single-Day template must contain the "Daily Targets" sheet.',
      );
    }
    if (sheet.rows.length < 2) {
      throw const FormatException(
        'Strict Template Check Failed: "Daily Targets" sheet is missing required header rows.',
      );
    }

    var headerRowIdx = 1;
    if (!_isExpectedSingleDayHeader(sheet.rows[headerRowIdx])) {
      if (_isExpectedSingleDayHeader(sheet.rows[0])) {
        headerRowIdx = 0;
      } else {
        throw const FormatException(
          'Strict Template Check Failed: Header row must be "Salesman Code | Salesman Name | Prod. Calls Target | STT Target".',
        );
      }
    }

    final warnings = <String>[];
    var skippedBlankCells = 0;
    final prodUpdates = <String, int>{};
    final sttUpdates = <String, double>{};
    final touchedKeys = <String>{};
    final salesmanById = <String, AppUser>{};

    for (var r = headerRowIdx + 1; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      if (row.isEmpty) continue;
      final rawCode = _cellAsText(row.isNotEmpty ? row[0] : null)?.trim() ?? '';
      final rawName = row.length > 1 ? (_cellAsText(row[1])?.trim() ?? '') : '';
      if (rawCode.isEmpty && rawName.isEmpty) continue;

      final salesman = _resolveSalesman(
        salesmanLookup,
        code: rawCode,
        name: rawName,
      );
      if (salesman == null) {
        warnings.add(
          'Row ${r + 1}: Unknown salesman "$rawCode" ($rawName) — skipped.',
        );
        continue;
      }
      salesmanById[salesman.uid] = salesman;

      final key = '${period}_${salesman.uid}';
      final prodCell = row.length > 2 ? row[2] : null;
      final sttCell = row.length > 3 ? row[3] : null;

      if (_isCellBlank(prodCell)) {
        skippedBlankCells++;
      } else {
        final parsed = _parseIntTarget(prodCell);
        if (parsed == null || parsed < 0 || parsed > 100) {
          warnings.add(
            'Row ${r + 1} ($rawCode): Invalid Prod. Calls target "${_cellAsText(prodCell) ?? ''}" (must be 0–100) — skipped.',
          );
        } else {
          prodUpdates[key] = parsed;
          touchedKeys.add(key);
        }
      }

      if (_isCellBlank(sttCell)) {
        skippedBlankCells++;
      } else {
        final parsed = _parseSttTarget(sttCell);
        if (parsed == null || parsed < 0) {
          warnings.add(
            'Row ${r + 1} ($rawCode): Invalid STT target "${_cellAsText(sttCell) ?? ''}" (must be >= 0) — skipped.',
          );
        } else {
          sttUpdates[key] = parsed;
          touchedKeys.add(key);
        }
      }
    }

    return _buildImportPreview(
      templateType: AgileTargetTemplateType.singleDay,
      period: period,
      fileName: fileName,
      supervisor: supervisor,
      touchedKeys: touchedKeys,
      prodUpdates: prodUpdates,
      sttUpdates: sttUpdates,
      salesmanById: salesmanById,
      existingTargetsByKey: existingTargetsByKey,
      skippedBlankCells: skippedBlankCells,
      warnings: warnings,
    );
  }

  AgileTargetImportPreview _buildImportPreview({
    required AgileTargetTemplateType templateType,
    required String period,
    required String fileName,
    required AppUser supervisor,
    required Set<String> touchedKeys,
    required Map<String, int> prodUpdates,
    required Map<String, double> sttUpdates,
    required Map<String, AppUser> salesmanById,
    required Map<String, AgileTarget> existingTargetsByKey,
    required int skippedBlankCells,
    required List<String> warnings,
  }) {
    final sortedKeys = touchedKeys.toList()..sort();
    final targetsToSave = <AgileTarget>[];
    final affectedDates = <String>{};
    final dayCountsBySalesman = <String, int>{};

    for (final key in sortedKeys) {
      final sep = key.indexOf('_');
      if (sep <= 0) continue;
      final dateStr = key.substring(0, sep);
      final salesmanId = key.substring(sep + 1);
      final existing = existingTargetsByKey[key];

      final salesman = salesmanById[salesmanId];
      final effectiveSupervisorId =
          (salesman?.supervisorId?.trim().isNotEmpty ?? false)
              ? salesman!.supervisorId!.trim()
              : ((existing?.supervisorId.trim().isNotEmpty ?? false)
                    ? existing!.supervisorId.trim()
                    : supervisor.uid);

      final prodTarget =
          prodUpdates[key] ?? existing?.productiveCallsTarget ?? 0;
      final sttTarget = _round2(sttUpdates[key] ?? existing?.sttTarget ?? 0.0);

      targetsToSave.add(
        AgileTarget(
          salesmanId: salesmanId,
          supervisorId: effectiveSupervisorId,
          date: dateStr,
          productiveCallsTarget: prodTarget,
          sttTarget: sttTarget,
        ),
      );
      affectedDates.add(dateStr);
      dayCountsBySalesman[salesmanId] =
          (dayCountsBySalesman[salesmanId] ?? 0) + 1;
    }

    final summaries = dayCountsBySalesman.entries.map((entry) {
      final sm = salesmanById[entry.key];
      return AgileTargetSalesmanImportSummary(
        salesmanId: entry.key,
        salesmanCode: sm?.displaySalesmanCode ?? entry.key,
        salesmanName: sm != null ? _displayName(sm) : entry.key,
        updatedDays: entry.value,
      );
    }).toList()
      ..sort((a, b) => a.salesmanName.compareTo(b.salesmanName));

    return AgileTargetImportPreview(
      templateType: templateType,
      period: period,
      fileName: fileName,
      targetsToSave: targetsToSave,
      salesmanSummaries: summaries,
      affectedDates: affectedDates,
      skippedBlankCells: skippedBlankCells,
      warnings: warnings,
    );
  }

  /// Extracts the `period` (`YYYY-MM` or `YYYY-MM-DD`) and template type from
  /// `_TemplateMeta` quickly before fetching existing Firestore targets for
  /// blank-cell merging.
  ({AgileTargetTemplateType templateType, String startDate, String endDate})
      inspectTemplatePeriod(Uint8List bytes) {
    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (_) {
      throw const FormatException(
        'Unable to read spreadsheet. Please upload a valid .xlsx file downloaded from Target Manager.',
      );
    }

    final metaSheet = excel.tables[metaSheetName];
    if (metaSheet == null) {
      throw const FormatException(
        'Strict Template Check Failed: This file is not an official Agile Target Template. Please download the template from Target Manager.',
      );
    }

    final meta = <String, String>{};
    for (final row in metaSheet.rows) {
      if (row.length < 2) continue;
      final k = _cellAsText(row[0])?.trim();
      final v = _cellAsText(row[1])?.trim();
      if (k != null && k.isNotEmpty && v != null) {
        meta[k] = v;
      }
    }

    if (meta['signature'] != templateSignature) {
      throw const FormatException(
        'Strict Template Check Failed: Missing or invalid Target Template signature.',
      );
    }

    final rawType = meta['templateType'] ?? '';
    final period = (meta['period'] ?? '').trim();

    if (rawType == 'MONTHLY_MATRIX' &&
        RegExp(r'^\d{4}-\d{2}$').hasMatch(period)) {
      final parts = period.split('-');
      final year = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final lastDay = DateTime(year, month + 1, 0).day;
      return (
        templateType: AgileTargetTemplateType.monthlyMatrix,
        startDate: '$period-01',
        endDate: '$period-${lastDay.toString().padLeft(2, '0')}',
      );
    }

    if (rawType == 'SINGLE_DAY' &&
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(period)) {
      return (
        templateType: AgileTargetTemplateType.singleDay,
        startDate: period,
        endDate: period,
      );
    }

    throw const FormatException(
      'Strict Template Check Failed: Unrecognized template type or period metadata.',
    );
  }

  static bool _isExpectedMatrixHeader(List<Data?> row) {
    if (row.length < 3) return false;
    final h0 = _cellAsText(row[0])?.trim().toLowerCase() ?? '';
    final h1 = _cellAsText(row[1])?.trim().toLowerCase() ?? '';
    return h0 == 'salesman code' && h1 == 'salesman name';
  }

  static bool _isExpectedSingleDayHeader(List<Data?> row) {
    if (row.length < 4) return false;
    final h0 = _cellAsText(row[0])?.trim().toLowerCase() ?? '';
    final h1 = _cellAsText(row[1])?.trim().toLowerCase() ?? '';
    final h2 = _cellAsText(row[2])?.trim().toLowerCase() ?? '';
    final h3 = _cellAsText(row[3])?.trim().toLowerCase() ?? '';
    return h0 == 'salesman code' &&
        h1 == 'salesman name' &&
        h2.contains('prod') &&
        h3.contains('stt');
  }

  static Map<String, AppUser> _buildSalesmanLookup(List<AppUser> team) {
    final map = <String, AppUser>{};
    for (final sm in team) {
      final code = sm.displaySalesmanCode.trim().toUpperCase();
      if (code.isNotEmpty) map['code:$code'] = sm;
      final refCode = sm.salesmanRefCode?.trim().toUpperCase() ?? '';
      if (refCode.isNotEmpty) map['code:$refCode'] = sm;
      final name = (sm.name?.trim() ?? '').toUpperCase();
      if (name.isNotEmpty) map['name:$name'] = sm;
    }
    return map;
  }

  static AppUser? _resolveSalesman(
    Map<String, AppUser> lookup, {
    required String code,
    required String name,
  }) {
    final normCode = code.trim().toUpperCase();
    if (normCode.isNotEmpty && lookup.containsKey('code:$normCode')) {
      return lookup['code:$normCode'];
    }
    final normName = name.trim().toUpperCase();
    if (normName.isNotEmpty && lookup.containsKey('name:$normName')) {
      return lookup['name:$normName'];
    }
    return null;
  }

  static bool _isCellBlank(Data? cell) {
    if (cell == null || cell.value == null) return true;
    final text = _cellAsText(cell);
    return text == null || text.trim().isEmpty;
  }

  static String? _cellAsText(Data? cell) {
    final value = cell?.value;
    if (value == null) return null;
    if (value is TextCellValue) return value.value.text ?? value.value.toString();
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) return value.value.toString();
    if (value is DateCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is DateTimeCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is FormulaCellValue) return value.formula;
    return value.toString();
  }

  static String? _parseDateHeaderCell(Data? cell) {
    final value = cell?.value;
    if (value == null) return null;
    if (value is DateCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is DateTimeCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    final raw = _cellAsText(cell)?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) {
      return raw;
    }
    final isoMatch = RegExp(r'(\d{4}-\d{2}-\d{2})').firstMatch(raw);
    if (isoMatch != null) return isoMatch.group(1);

    for (final pattern in ['MM/dd/yyyy', 'M/d/yyyy', 'yyyy/MM/dd']) {
      try {
        final parsed = DateFormat(pattern).parseStrict(raw);
        return DateFormat('yyyy-MM-dd').format(parsed);
      } catch (_) {}
    }
    return null;
  }

  /// Parses clipboard or Excel cell text into a clean integer Prod. Calls target.
  static int? parseProductiveTargetText(String raw) {
    final cleaned = _cleanNumericString(raw);
    if (cleaned.isEmpty) return null;
    final asInt = int.tryParse(cleaned);
    if (asInt != null) return asInt;
    final asDouble = double.tryParse(cleaned);
    if (asDouble == null || !asDouble.isFinite) return null;
    // Accept whole-number decimals like "25.0" or "25.00" from Excel.
    if ((asDouble - asDouble.roundToDouble()).abs() < 0.0001) {
      return asDouble.round();
    }
    return null;
  }

  /// Parses clipboard or Excel cell text into a 2-decimal STT target.
  static double? parseSttTargetText(String raw) {
    final cleaned = _cleanNumericString(raw);
    if (cleaned.isEmpty) return null;
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) return null;
    return _round2(parsed);
  }

  static String _cleanNumericString(String raw) {
    return raw
        .trim()
        .replaceAll('₱', '')
        .replaceAll(RegExp(r'php', caseSensitive: false), '')
        .replaceAll(',', '')
        .replaceAll(' ', '');
  }

  static int? _parseIntTarget(Data? cell) {
    final value = cell?.value;
    if (value == null) return null;
    if (value is IntCellValue) return value.value;
    if (value is DoubleCellValue) {
      if ((value.value - value.value.roundToDouble()).abs() < 0.0001) {
        return value.value.round();
      }
      return null;
    }
    final text = _cellAsText(cell);
    if (text == null) return null;
    return parseProductiveTargetText(text);
  }

  static double? _parseSttTarget(Data? cell) {
    final value = cell?.value;
    if (value == null) return null;
    if (value is IntCellValue) return _round2(value.value.toDouble());
    if (value is DoubleCellValue) return _round2(value.value);
    final text = _cellAsText(cell);
    if (text == null) return null;
    return parseSttTargetText(text);
  }
}
