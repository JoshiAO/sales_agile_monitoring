import 'package:excel/excel.dart';

/// Cohesive executive color themes shared across all exported Excel workbooks,
/// matching the Sales Agile Monitoring web dashboard aesthetic.
enum ExcelSheetTheme {
  indigo,
  teal,
  slateBlue,
  rose,
  amber,
}

class _ThemePalette {
  final String bannerBg;
  final String metaBg;
  final String metaFg;
  final String headerBg;
  final String zebraBg;
  final String totalBg;
  final String totalFg;
  final String prefilledBg;

  const _ThemePalette({
    required this.bannerBg,
    required this.metaBg,
    required this.metaFg,
    required this.headerBg,
    required this.zebraBg,
    required this.totalBg,
    required this.totalFg,
    required this.prefilledBg,
  });
}

/// Centralized Excel worksheet formatter that applies consistent typography,
/// brand-colored headers, zebra striping, crisp borders, semantic status tints,
/// numeric alignment, comfortable row heights, and auto-fitted column widths.
class ExcelSheetStyler {
  static const Map<ExcelSheetTheme, _ThemePalette> _palettes = {
    ExcelSheetTheme.indigo: _ThemePalette(
      bannerBg: '#1E1B4B',
      metaBg: '#EEF2FF',
      metaFg: '#312E81',
      headerBg: '#3730A3',
      zebraBg: '#F8FAFC',
      totalBg: '#E0E7FF',
      totalFg: '#1E1B4B',
      prefilledBg: '#EEF2FF',
    ),
    ExcelSheetTheme.teal: _ThemePalette(
      bannerBg: '#134E4A',
      metaBg: '#CCFBF1',
      metaFg: '#115E59',
      headerBg: '#0F766E',
      zebraBg: '#F0FDFA',
      totalBg: '#CCFBF1',
      totalFg: '#134E4A',
      prefilledBg: '#ECFDF5',
    ),
    ExcelSheetTheme.slateBlue: _ThemePalette(
      bannerBg: '#0F172A',
      metaBg: '#EFF6FF',
      metaFg: '#1E3A8A',
      headerBg: '#1E3A5F',
      zebraBg: '#F8FAFC',
      totalBg: '#DBEAFE',
      totalFg: '#0F172A',
      prefilledBg: '#EFF6FF',
    ),
    ExcelSheetTheme.rose: _ThemePalette(
      bannerBg: '#881337',
      metaBg: '#FFE4E6',
      metaFg: '#9F1239',
      headerBg: '#BE123C',
      zebraBg: '#FFF1F2',
      totalBg: '#FFE4E6',
      totalFg: '#881337',
      prefilledBg: '#FFF1F2',
    ),
    ExcelSheetTheme.amber: _ThemePalette(
      bannerBg: '#78350F',
      metaBg: '#FEF3C7',
      metaFg: '#92400E',
      headerBg: '#B45309',
      zebraBg: '#FFFBEB',
      totalBg: '#FEF3C7',
      totalFg: '#78350F',
      prefilledBg: '#FEF3C7',
    ),
  };

  static final Border _thinDataBorder = Border(
    borderStyle: BorderStyle.Thin,
    borderColorHex: ExcelColor.fromHexString('#CBD5E1'),
  );

  static final Border _headerBorder = Border(
    borderStyle: BorderStyle.Thin,
    borderColorHex: ExcelColor.fromHexString('#475569'),
  );

  static final Border _totalTopBorder = Border(
    borderStyle: BorderStyle.Medium,
    borderColorHex: ExcelColor.fromHexString('#334155'),
  );

  /// Renames the default sheet if it's still named `Sheet1` (or deletes a
  /// leftover empty `Sheet1` once real sheets exist).
  static void renameOrCleanDefaultSheet(Excel excel, String firstSheetName) {
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != firstSheetName) {
      excel.rename(defaultSheet, firstSheetName);
    }
  }

  /// Styles a merged title banner row across `[0 .. columnCount - 1]`.
  static void styleMergedBannerRow({
    required Sheet sheet,
    required int rowIndex,
    required int columnCount,
    required String text,
    ExcelSheetTheme theme = ExcelSheetTheme.indigo,
    double rowHeight = 28,
    int fontSize = 12,
  }) {
    if (columnCount <= 0) return;
    final palette = _palettes[theme]!;
    sheet.setRowHeight(rowIndex, rowHeight);

    final start = CellIndex.indexByColumnRow(
      columnIndex: 0,
      rowIndex: rowIndex,
    );
    final end = CellIndex.indexByColumnRow(
      columnIndex: columnCount - 1,
      rowIndex: rowIndex,
    );

    final style = CellStyle(
      backgroundColorHex: ExcelColor.fromHexString(palette.bannerBg),
      fontColorHex: ExcelColor.white,
      bold: true,
      fontSize: fontSize,
      horizontalAlign: HorizontalAlign.Left,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      leftBorder: _headerBorder,
      rightBorder: _headerBorder,
      topBorder: _headerBorder,
      bottomBorder: _headerBorder,
    );

    if (columnCount > 1) {
      sheet.merge(start, end, customValue: TextCellValue(text));
      sheet.setMergedCellStyle(start, style);
    } else {
      final cell = sheet.cell(start);
      cell.value = TextCellValue(text);
      cell.cellStyle = style;
    }
  }

  /// Styles a soft tinted metadata/subtitle row across `[0 .. columnCount - 1]`.
  static void styleMetaRow({
    required Sheet sheet,
    required int rowIndex,
    required int columnCount,
    ExcelSheetTheme theme = ExcelSheetTheme.indigo,
    double rowHeight = 22,
    Set<int> boldCols = const {},
  }) {
    if (columnCount <= 0) return;
    final palette = _palettes[theme]!;
    sheet.setRowHeight(rowIndex, rowHeight);

    for (var c = 0; c < columnCount; c++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: c, rowIndex: rowIndex),
      );
      cell.cellStyle = CellStyle(
        backgroundColorHex: ExcelColor.fromHexString(palette.metaBg),
        fontColorHex: ExcelColor.fromHexString(palette.metaFg),
        bold: boldCols.isEmpty || boldCols.contains(c),
        fontSize: 10,
        horizontalAlign: HorizontalAlign.Left,
        verticalAlign: VerticalAlign.Center,
        leftBorder: _thinDataBorder,
        rightBorder: _thinDataBorder,
        topBorder: _thinDataBorder,
        bottomBorder: _thinDataBorder,
      );
    }
  }

  /// Styles a single section-title row (e.g., inside multi-table BI sheets).
  static void styleSectionHeaderRow({
    required Sheet sheet,
    required int rowIndex,
    required int columnCount,
    ExcelSheetTheme theme = ExcelSheetTheme.indigo,
    double rowHeight = 25,
  }) {
    if (columnCount <= 0) return;
    final palette = _palettes[theme]!;
    sheet.setRowHeight(rowIndex, rowHeight);

    final start = CellIndex.indexByColumnRow(
      columnIndex: 0,
      rowIndex: rowIndex,
    );
    final existingText = _cellDisplayText(sheet.cell(start));
    final style = CellStyle(
      backgroundColorHex: ExcelColor.fromHexString(palette.bannerBg),
      fontColorHex: ExcelColor.white,
      bold: true,
      fontSize: 11,
      horizontalAlign: HorizontalAlign.Left,
      verticalAlign: VerticalAlign.Center,
      leftBorder: _headerBorder,
      rightBorder: _headerBorder,
      topBorder: _headerBorder,
      bottomBorder: _headerBorder,
    );

    if (columnCount > 1) {
      sheet.merge(
        start,
        CellIndex.indexByColumnRow(
          columnIndex: columnCount - 1,
          rowIndex: rowIndex,
        ),
        customValue: TextCellValue(existingText),
      );
      sheet.setMergedCellStyle(start, style);
    } else {
      sheet.cell(start).cellStyle = style;
    }
  }

  /// Styles a complete tabular worksheet (or sub-table slice) with branded
  /// header, zebra striping, semantic status pills, numeric alignment, optional
  /// totals row, and auto-fitted column widths.
  static void styleTableSheet({
    required Sheet sheet,
    required int columnCount,
    int headerRowIndex = 0,
    int? lastDataRowIndex,
    int? totalRowIndex,
    ExcelSheetTheme theme = ExcelSheetTheme.indigo,
    Set<int> rightAlignCols = const {},
    Set<int> centerAlignCols = const {},
    Set<int> boldCols = const {},
    Set<int> statusCols = const {},
    Map<int, double> customColWidths = const {},
    double minColWidth = 11.0,
    double maxColWidth = 42.0,
    bool autoFitColumns = true,
  }) {
    if (columnCount <= 0 || sheet.rows.isEmpty) return;
    final palette = _palettes[theme]!;
    final totalRows = sheet.rows.length;
    final effectiveLastRow = lastDataRowIndex ??
        (totalRowIndex != null ? totalRowIndex - 1 : totalRows - 1);

    // 1. Table Header Row
    if (headerRowIndex >= 0 && headerRowIndex < totalRows) {
      sheet.setRowHeight(headerRowIndex, 26);
      for (var c = 0; c < columnCount; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: headerRowIndex),
        );
        final align = rightAlignCols.contains(c)
            ? HorizontalAlign.Right
            : (centerAlignCols.contains(c)
                  ? HorizontalAlign.Center
                  : HorizontalAlign.Left);
        cell.cellStyle = CellStyle(
          backgroundColorHex: ExcelColor.fromHexString(palette.headerBg),
          fontColorHex: ExcelColor.white,
          bold: true,
          fontSize: 10,
          horizontalAlign: align,
          verticalAlign: VerticalAlign.Center,
          textWrapping: TextWrapping.WrapText,
          leftBorder: _headerBorder,
          rightBorder: _headerBorder,
          topBorder: _headerBorder,
          bottomBorder: _headerBorder,
        );
      }
    }

    // 2. Data Rows (Zebra-striped + Semantic Status Tints)
    for (var r = headerRowIndex + 1; r <= effectiveLastRow && r < totalRows; r++) {
      sheet.setRowHeight(r, 21);
      final isZebra = (r - headerRowIndex).isEven;
      final defaultBg = isZebra ? palette.zebraBg : '#FFFFFF';

      for (var c = 0; c < columnCount; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r),
        );
        final rawText = _cellDisplayText(cell);

        var bgHex = defaultBg;
        var fgHex = '#0F172A';
        var isBold = boldCols.contains(c);

        if (statusCols.contains(c)) {
          final tint = _semanticStatusTint(rawText);
          if (tint != null) {
            bgHex = tint.bg;
            fgHex = tint.fg;
            isBold = true;
          }
        }

        final align = rightAlignCols.contains(c)
            ? HorizontalAlign.Right
            : (centerAlignCols.contains(c)
                  ? HorizontalAlign.Center
                  : HorizontalAlign.Left);

        cell.cellStyle = CellStyle(
          backgroundColorHex: ExcelColor.fromHexString(bgHex),
          fontColorHex: ExcelColor.fromHexString(fgHex),
          bold: isBold,
          fontSize: 10,
          horizontalAlign: align,
          verticalAlign: VerticalAlign.Center,
          leftBorder: _thinDataBorder,
          rightBorder: _thinDataBorder,
          topBorder: _thinDataBorder,
          bottomBorder: _thinDataBorder,
        );
      }
    }

    // 3. Optional Totals / Summary Row
    if (totalRowIndex != null &&
        totalRowIndex >= 0 &&
        totalRowIndex < totalRows) {
      sheet.setRowHeight(totalRowIndex, 24);
      for (var c = 0; c < columnCount; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: totalRowIndex),
        );
        final align = rightAlignCols.contains(c)
            ? HorizontalAlign.Right
            : (centerAlignCols.contains(c)
                  ? HorizontalAlign.Center
                  : HorizontalAlign.Left);
        cell.cellStyle = CellStyle(
          backgroundColorHex: ExcelColor.fromHexString(palette.totalBg),
          fontColorHex: ExcelColor.fromHexString(palette.totalFg),
          bold: true,
          fontSize: 10,
          horizontalAlign: align,
          verticalAlign: VerticalAlign.Center,
          leftBorder: _thinDataBorder,
          rightBorder: _thinDataBorder,
          topBorder: _totalTopBorder,
          bottomBorder: _headerBorder,
        );
      }
    }

    // 4. Smart Auto-Fit Column Widths
    if (autoFitColumns) {
      autoSizeColumns(
        sheet: sheet,
        columnCount: columnCount,
        startRowIndex: headerRowIndex,
        customWidths: customColWidths,
        minWidth: minColWidth,
        maxWidth: maxColWidth,
      );
    }
  }

  /// Styles a Monthly Target Matrix sheet (`Prod Calls Target` or `STT Target`)
  /// with a merged executive banner, Sunday column highlights, sticky-feel
  /// salesman identity columns, and distinct tinting for pre-filled targets vs
  /// blank editable cells.
  static void styleMonthlyTargetMatrixSheet({
    required Sheet sheet,
    required String bannerText,
    required List<String> dates,
    required ExcelSheetTheme theme,
  }) {
    final colCount = 2 + dates.length;
    final palette = _palettes[theme]!;
    final totalRows = sheet.rows.length;

    // Row 0: Merged Banner
    styleMergedBannerRow(
      sheet: sheet,
      rowIndex: 0,
      columnCount: colCount,
      text: bannerText,
      theme: theme,
      rowHeight: 30,
      fontSize: 11,
    );

    // Detect Sundays among date columns (col index = 2 + i)
    final sundayCols = <int>{};
    for (var i = 0; i < dates.length; i++) {
      final parsed = DateTime.tryParse(dates[i]);
      if (parsed != null && parsed.weekday == DateTime.sunday) {
        sundayCols.add(2 + i);
      }
    }

    // Row 1: Column Headers
    if (totalRows > 1) {
      sheet.setRowHeight(1, 26);
      for (var c = 0; c < colCount; c++) {
        final isSunday = sundayCols.contains(c);
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 1),
        );
        cell.cellStyle = CellStyle(
          backgroundColorHex: ExcelColor.fromHexString(
            isSunday ? '#9F1239' : palette.headerBg,
          ),
          fontColorHex: ExcelColor.white,
          bold: true,
          fontSize: 10,
          horizontalAlign: c >= 2
              ? HorizontalAlign.Center
              : (c == 0 ? HorizontalAlign.Center : HorizontalAlign.Left),
          verticalAlign: VerticalAlign.Center,
          leftBorder: _headerBorder,
          rightBorder: _headerBorder,
          topBorder: _headerBorder,
          bottomBorder: _headerBorder,
        );
      }
    }

    // Row 2+: Salesman rows
    for (var r = 2; r < totalRows; r++) {
      sheet.setRowHeight(r, 22);
      final isZebra = (r - 2).isOdd;

      // Col 0: Salesman Code
      sheet
          .cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r))
          .cellStyle = CellStyle(
        backgroundColorHex: ExcelColor.fromHexString(
          isZebra ? '#E2E8F0' : '#F1F5F9',
        ),
        fontColorHex: ExcelColor.fromHexString(palette.metaFg),
        bold: true,
        fontSize: 10,
        horizontalAlign: HorizontalAlign.Center,
        verticalAlign: VerticalAlign.Center,
        leftBorder: _thinDataBorder,
        rightBorder: _thinDataBorder,
        topBorder: _thinDataBorder,
        bottomBorder: _thinDataBorder,
      );

      // Col 1: Salesman Name
      sheet
          .cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r))
          .cellStyle = CellStyle(
        backgroundColorHex: ExcelColor.fromHexString(
          isZebra ? '#F1F5F9' : '#F8FAFC',
        ),
        fontColorHex: ExcelColor.fromHexString('#0F172A'),
        bold: true,
        fontSize: 10,
        horizontalAlign: HorizontalAlign.Left,
        verticalAlign: VerticalAlign.Center,
        leftBorder: _thinDataBorder,
        rightBorder: _headerBorder,
        topBorder: _thinDataBorder,
        bottomBorder: _thinDataBorder,
      );

      // Col 2..N: Daily Target Cells
      for (var c = 2; c < colCount; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r),
        );
        final hasValue = cell.value != null && _cellDisplayText(cell).isNotEmpty;
        final isSunday = sundayCols.contains(c);

        final bgHex = hasValue
            ? palette.prefilledBg
            : (isSunday ? '#FFF1F2' : '#FFFFFF');

        cell.cellStyle = CellStyle(
          backgroundColorHex: ExcelColor.fromHexString(bgHex),
          fontColorHex: ExcelColor.fromHexString(
            hasValue ? '#0F172A' : '#475569',
          ),
          bold: hasValue,
          fontSize: 10,
          horizontalAlign: HorizontalAlign.Right,
          verticalAlign: VerticalAlign.Center,
          leftBorder: _thinDataBorder,
          rightBorder: _thinDataBorder,
          topBorder: _thinDataBorder,
          bottomBorder: _thinDataBorder,
        );
      }
    }

    sheet.setColumnWidth(0, 17);
    sheet.setColumnWidth(1, 26);
    for (var c = 2; c < colCount; c++) {
      sheet.setColumnWidth(c, 13.5);
    }
  }

  /// Auto-computes comfortable column widths scanning all rows from
  /// [startRowIndex] onward so text never clips or displays `###`.
  static void autoSizeColumns({
    required Sheet sheet,
    required int columnCount,
    int startRowIndex = 0,
    Map<int, double> customWidths = const {},
    double minWidth = 11.0,
    double maxWidth = 42.0,
  }) {
    final maxLens = List<int>.filled(columnCount, 0);
    for (var r = startRowIndex; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      for (var c = 0; c < columnCount && c < row.length; c++) {
        final text = _cellDisplayText(row[c]);
        if (text.length > maxLens[c]) {
          maxLens[c] = text.length;
        }
      }
    }

    for (var c = 0; c < columnCount; c++) {
      final override = customWidths[c];
      if (override != null) {
        sheet.setColumnWidth(c, override);
        continue;
      }
      final estimated = (maxLens[c] * 1.15) + 4.5;
      sheet.setColumnWidth(c, estimated.clamp(minWidth, maxWidth));
    }
  }

  static ({String bg, String fg})? _semanticStatusTint(String raw) {
    final v = raw.trim().toLowerCase();
    if (v.isEmpty) return null;
    if (v == 'active' ||
        v == 'completed' ||
        v == 'yes' ||
        v == 'assigned' ||
        v == 'open' ||
        v == 'ok') {
      return (bg: '#ECFDF5', fg: '#065F46');
    }
    if (v == 'voided' ||
        v == 'exhausted' ||
        v == 'inactive' ||
        v == 'conflict' ||
        v == 'error' ||
        v == 'failed') {
      return (bg: '#FEF2F2', fg: '#991B1B');
    }
    if (v == 'retrieved' ||
        v == 're-released' ||
        v == 'partial' ||
        v == 'pending' ||
        v == 'no') {
      return (bg: '#FFFBEB', fg: '#92400E');
    }
    return null;
  }

  static String _cellDisplayText(Data? cell) {
    final value = cell?.value;
    if (value == null) return '';
    if (value is TextCellValue) {
      return value.value.text ?? value.value.toString();
    }
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) return value.value.toStringAsFixed(2);
    if (value is DateCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is DateTimeCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is FormulaCellValue) return value.formula;
    return value.toString();
  }
}

