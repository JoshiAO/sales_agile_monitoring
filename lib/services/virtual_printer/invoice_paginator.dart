import 'package:compact_sales_monitoring/models/transaction_model.dart';

/// Represents 1 or more consecutive physical BIR invoice rows (within a single
/// SI page) belonging to the same item so the Item Description cell can be
/// visually merged while retaining separate `No.`, `QTY`, `U-Price`, and `Amount` lines.
class MergedInvoiceRowGroup {
  final int startRowNo; // 1..linesPerPage
  final int endRowNo; // startRowNo..linesPerPage
  final List<InvoiceLineItem> items; // empty for a blank physical line

  const MergedInvoiceRowGroup({
    required this.startRowNo,
    required this.endRowNo,
    required this.items,
  });

  int get rowCount => endRowNo - startRowNo + 1;
  bool get isEmpty => items.isEmpty;
  InvoiceLineItem? get primaryItem => items.isNotEmpty ? items.first : null;
}

/// Paginates invoice line items into fixed-line BIR SI pages (default 9,
/// configurable per branch e.g. 10 for Aurora/KEA) and calculates per-page VAT.
class InvoicePaginator {
  static const int maxLinesPerPage = 9;
  static const int minAllowedLinesPerPage = 5;
  static const int maxAllowedLinesPerPage = 25;

  /// Normalizes a configured lines-per-page value into a safe positive integer,
  /// defaulting to [maxLinesPerPage] (9) when null or non-positive.
  static int normalizeLinesPerPage(int? value) {
    if (value == null || value <= 0) return maxLinesPerPage;
    return value.clamp(minAllowedLinesPerPage, maxAllowedLinesPerPage);
  }

  /// Canonical pack-hierarchy sort rank for UOMs within a single product:
  /// `CS` (0) -> `SC` (1) -> `PC` (2) -> other (3).
  static int uomSortOrder(String uom) {
    switch (normalizeUom(uom)) {
      case 'CS':
        return 0;
      case 'SC':
        return 1;
      case 'PC':
        return 2;
      default:
        return 3;
    }
  }

  /// Groups same-item UOM lines together (preserving first-seen product order
  /// and ordering UOMs `CS -> SC -> PC` inside each product) for manual entry.
  static List<InvoiceLineItem> groupItemsByProductAndUom(
    List<InvoiceLineItem> rawItems,
  ) {
    if (rawItems.length <= 1) return List<InvoiceLineItem>.from(rawItems);
    final productOrder = <String>[];
    final byProduct = <String, List<InvoiceLineItem>>{};

    for (final item in rawItems) {
      final key = _productGroupKey(item);
      if (!byProduct.containsKey(key)) {
        productOrder.add(key);
        byProduct[key] = <InvoiceLineItem>[];
      }
      byProduct[key]!.add(item);
    }

    final grouped = <InvoiceLineItem>[];
    for (final key in productOrder) {
      final list = byProduct[key]!
        ..sort((a, b) => uomSortOrder(a.uom).compareTo(uomSortOrder(b.uom)));
      grouped.addAll(list);
    }
    return grouped;
  }

  /// Builds visual row groups for a single BIR invoice page of [linesPerPage]
  /// physical lines (default 9). Consecutive items with the same product
  /// code/description are merged into one [MergedInvoiceRowGroup], and trailing
  /// unused lines up to [linesPerPage] are padded as single empty rows.
  static List<MergedInvoiceRowGroup> buildMergedRowGroups(
    List<InvoiceLineItem> pageItems, {
    int linesPerPage = maxLinesPerPage,
  }) {
    final limit = normalizeLinesPerPage(linesPerPage);
    final capped = pageItems.length > limit
        ? pageItems.sublist(0, limit)
        : pageItems;
    final groups = <MergedInvoiceRowGroup>[];

    var idx = 0;
    while (idx < capped.length) {
      final startIdx = idx;
      final firstKey = _productGroupKey(capped[startIdx]);
      var endIdx = startIdx;

      if (firstKey.isNotEmpty) {
        while (endIdx + 1 < capped.length &&
            _productGroupKey(capped[endIdx + 1]) == firstKey) {
          endIdx++;
        }
      }

      groups.add(
        MergedInvoiceRowGroup(
          startRowNo: startIdx + 1,
          endRowNo: endIdx + 1,
          items: List.unmodifiable(capped.sublist(startIdx, endIdx + 1)),
        ),
      );
      idx = endIdx + 1;
    }

    // Pad remaining physical BIR lines up to [limit]
    for (var rowNo = capped.length + 1; rowNo <= limit; rowNo++) {
      groups.add(
        MergedInvoiceRowGroup(
          startRowNo: rowNo,
          endRowNo: rowNo,
          items: const [],
        ),
      );
    }

    return List.unmodifiable(groups);
  }

  static String _productGroupKey(InvoiceLineItem item) {
    final code = item.code.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
    if (code.isNotEmpty) return 'CODE:$code';
    final desc = item.description.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    if (desc.isNotEmpty) return 'DESC:$desc';
    return '';
  }

  /// Rounds a currency value to 2 decimal places.
  static double round2(double value) => (value * 100.0).roundToDouble() / 100.0;

  /// Splits [rawItems] into pages of up to [linesPerPage] lines (default 9),
  /// assigning `pageNo` and `sequence`, and computes `TOTAL AMOUNT DUE`,
  /// `VATABLE SALES`, and `VAT` per page.
  static List<InvoicePageData> paginate(
    List<InvoiceLineItem> rawItems, {
    int linesPerPage = maxLinesPerPage,
  }) {
    final limit = normalizeLinesPerPage(linesPerPage);
    if (rawItems.isEmpty) {
      return const [
        InvoicePageData(
          pageNo: 1,
          totalPages: 1,
          items: [],
          totalAmountDue: 0.0,
          vatableSales: 0.0,
          vat: 0.0,
        ),
      ];
    }

    final totalPages = ((rawItems.length - 1) ~/ limit) + 1;
    final pages = <InvoicePageData>[];

    for (var pageIndex = 0; pageIndex < totalPages; pageIndex++) {
      final start = pageIndex * limit;
      final end = (start + limit).clamp(0, rawItems.length);
      final slice = rawItems.sublist(start, end);

      final pageItems = <InvoiceLineItem>[];
      var pageSum = 0.0;

      for (var i = 0; i < slice.length; i++) {
        final item = slice[i].copyWith(
          pageNo: pageIndex + 1,
          sequence: i + 1,
        );
        pageItems.add(item);
        pageSum += item.totalAmount;
      }

      final totalAmountDue = round2(pageSum);
      final vatableSales = round2(totalAmountDue / 1.12);
      final vat = round2(totalAmountDue - vatableSales);

      pages.add(
        InvoicePageData(
          pageNo: pageIndex + 1,
          totalPages: totalPages,
          items: List.unmodifiable(pageItems),
          totalAmountDue: totalAmountDue,
          vatableSales: vatableSales,
          vat: vat,
        ),
      );
    }

    return List.unmodifiable(pages);
  }

  /// Re-indexes [rawItems] with sequential `pageNo` and `sequence` values
  /// using [linesPerPage] lines per page (default 9).
  static List<InvoiceLineItem> assignSequences(
    List<InvoiceLineItem> rawItems, {
    int linesPerPage = maxLinesPerPage,
  }) {
    return paginate(rawItems, linesPerPage: linesPerPage)
        .expand((page) => page.items)
        .toList();
  }
}

