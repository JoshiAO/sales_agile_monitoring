import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/daily_invoice_pdf_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/sfa_invoice_parser.dart';
import 'package:compact_sales_monitoring/widgets/sales_invoice_viewer.dart';

void main() {
  group('Part A: Multi-UOM SFA PDF Parsing & Item Masterdata Lookup', () {
    final masterdata = ItemMasterdata(
      companyId: 'COMP1',
      version: 2,
      updatedAt: DateTime(2026, 12, 3),
      items: const [
        ItemMasterEntry(
          code: '6801',
          description: 'Knorr Sinigang Sampalok 11g x 24',
          csPrice: 326.31,
          pcPrice: 13.60,
        ),
        ItemMasterEntry(
          code: '78107',
          description: 'Sunsilk Smooth & Manageable 15ml',
          csPrice: 1812.14,
          scPrice: 151.01,
          pcPrice: 6.30,
        ),
        ItemMasterEntry(
          code: '67797',
          description: 'Dove Pink Beauty Bar 90g',
          scPrice: 410.00,
          pcPrice: 34.17,
        ),
      ],
    );
    final lookup = masterdata.toLookupMap();

    test(
      'ALLYSA STORE regression: captures both Case and Piece UOM lines even if 2nd structured row lacks code/desc',
      () {
        const rawText = 'PROFORMA INVOICE\n'
            'SalesRep Name: FERDINAND FERNANDO\n'
            'SalesRep Code: kne0026\n'
            'Customer Name: ALLYSA STORE\n'
            'Customer Code: B3103C0011\n'
            'Address: CABANATUAN CITY NUEVA ECIJA\n'
            'Invoice Code: CBINV1796286269799465\n'
            'Invoice Date: 03-Dec-2026 08:15:10 AM\n'
            '[PDF_TABLE_ROW]\t6801\tKnorr Sinigang Original\t2\tCase\t326.31\t652.62\n'
            '[PDF_TABLE_ROW]\t\t\t4\tPiece\t13.60\t54.39\n'
            'Grand total = 707.01\n';

        final parsed = SfaInvoiceParser.parse(
          rawText: rawText,
          itemMasterLookup: lookup,
        );
        final tx = parsed.transaction;

        expect(tx.invoiceCode, 'CBINV1796286269799465');
        expect(tx.customerName, 'ALLYSA STORE');
        expect(tx.items.length, 2);

        expect(tx.items[0].code, '6801');
        expect(tx.items[0].description, 'Knorr Sinigang Sampalok 11g x 24');
        expect(tx.items[0].qty, 2);
        expect(tx.items[0].uom, 'CS');
        expect(tx.items[0].totalAmount, closeTo(652.62, 0.001));

        expect(tx.items[1].code, '6801');
        expect(tx.items[1].description, 'Knorr Sinigang Sampalok 11g x 24');
        expect(tx.items[1].qty, 4);
        expect(tx.items[1].uom, 'PC');
        expect(tx.items[1].totalAmount, closeTo(54.39, 0.001));

        expect(tx.csQty, 2);
        expect(tx.scQty, 0);
        expect(tx.pcQty, 4);
        expect(tx.totalAmount, closeTo(707.01, 0.001));
      },
    );

    test(
      'Plain-text fallback captures consecutive UOM lines belonging to one product',
      () {
        const rawText = '''
PROFORMA INVOICE
SalesRep Name: FERDINAND FERNANDO
SalesRep Code: kne0026
Customer Name: ALLYSA STORE
Customer Code: B3103C0011
Address: CABANATUAN CITY NUEVA ECIJA
Invoice Code: CBINV1796286269799465
Invoice Date: 03-Dec-2026 08:15:10 AM
PRODUCT CODE DESCRIPTION QTY UOM PRICE TOTAL
6801 Knorr Sinigang
2 Case 326.31 652.62
4 Piece 13.60 54.39
Grand total = 707.01
''';

        final parsed = SfaInvoiceParser.parse(
          rawText: rawText,
          itemMasterLookup: lookup,
        );
        final tx = parsed.transaction;

        expect(tx.items.length, 2);
        expect(tx.items[0].code, '6801');
        expect(tx.items[0].uom, 'CS');
        expect(tx.items[0].description, 'Knorr Sinigang Sampalok 11g x 24');
        expect(tx.items[1].code, '6801');
        expect(tx.items[1].uom, 'PC');
        expect(tx.items[1].description, 'Knorr Sinigang Sampalok 11g x 24');
        expect(tx.totalAmount, closeTo(707.01, 0.001));
      },
    );

    test(
      'MARY JOY STORE regression: captures all multi-UOM rows across multiple products and resolves descriptions via Masterdata',
      () {
        const rawText = 'PROFORMA INVOICE\n'
            'SalesRep Name: FERDINAND FERNANDO\n'
            'SalesRep Code: kne0026\n'
            'Customer Name: MARY JOY STORE\n'
            'Customer Code: B3103C0099\n'
            'Address: CABANATUAN CITY NUEVA ECIJA\n'
            'Invoice Code: CBINV1796286524377465\n'
            'Invoice Date: 03-Dec-2026 09:30:00 AM\n'
            '[PDF_TABLE_ROW]\t78107\tSUNSILK SMOOTH\t1\tCase\t1812.14\t1812.14\n'
            '[PDF_TABLE_ROW]\t78107\tSUNSILK SMOOTH\t1\tSubcase\t151.01\t151.01\n'
            '[PDF_TABLE_ROW]\t78107\tSUNSILK SMOOTH\t4\tPiece\t6.30\t25.20\n'
            '[PDF_TABLE_ROW]\t6801\tKNORR SINIGANG\t2\tCase\t326.31\t652.62\n'
            '[PDF_TABLE_ROW]\t6801\tKNORR SINIGANG\t12\tPiece\t13.60\t163.20\n'
            '[PDF_TABLE_ROW]\t67797\tDOVE PINK\t1\tSubcase\t410.00\t410.00\n'
            '[PDF_TABLE_ROW]\t67797\tDOVE PINK\t4\tPiece\t34.17\t136.68\n'
            'Grand total = 3350.85\n';

        final parsed = SfaInvoiceParser.parse(
          rawText: rawText,
          itemMasterLookup: lookup,
        );
        final tx = parsed.transaction;

        expect(tx.items.length, 7);
        expect(
          tx.items.where((i) => i.code == '78107').map((i) => i.uom),
          ['CS', 'SC', 'PC'],
        );
        expect(
          tx.items
              .where((i) => i.code == '78107')
              .every((i) => i.description == 'Sunsilk Smooth & Manageable 15ml'),
          isTrue,
        );
        expect(
          tx.items.where((i) => i.code == '6801').map((i) => i.uom),
          ['CS', 'PC'],
        );
        expect(
          tx.items.where((i) => i.code == '67797').map((i) => i.uom),
          ['SC', 'PC'],
        );
        expect(tx.csQty, 3);
        expect(tx.scQty, 2);
        expect(tx.pcQty, 20);
        expect(tx.totalAmount, closeTo(3350.85, 0.001));
      },
    );

    test(
      'End-to-end QC: verbatim 16-line MARY JOY STORE extraction paginates 9+7 with zero integrity warnings and intact descriptions',
      () {
        const verbatimExtracted = 'PROFORMA INVOICE\n'
            'SalesRep Name:MARK ALVIN RAZON .\n'
            'SalesRep Code:kne0025\n'
            'Customer Name:MARY JOY\n'
            'SUPER STORE\n'
            'Customer Code:MDIC1000650\n'
            'Address:DIONISIO S. GARCIA CABANATUAN CITY NUEVA\n'
            'ECIJA\n'
            'Invoice Code:CBINV1796286524377465\n'
            'Invoiced Date:03-Dec-2026 04:28:44 PM\n'
            '[PDF_TABLE_ROW]\t7524\tCream-O Choco Fudge 10s R. Pack 30g x 10 x 20\t1\tSubcase\t70.60\t70.60\n'
            '[PDF_TABLE_ROW]\t62727\tJnJ Pretzels Berry Knots 25 g\t5\tPiece\t7.71\t38.53\n'
            '[PDF_TABLE_ROW]\t62726\tJnJ Pretzels Choco Knots 25g\t5\tPiece\t7.71\t38.53\n'
            '[PDF_TABLE_ROW]\t62728\tJnJ Pretzels Milky Knots 25g\t5\tPiece\t7.71\t38.53\n'
            '[PDF_TABLE_ROW]\t7637\tPRESTO CREAMS PEANUT BUTTER 30g x 10x20\t2\tSubcase\t61.29\t122.57\n'
            '[PDF_TABLE_ROW]\t30401\tMAXX CHERRY 4g x 50 x 40\t2\tSubcase\t42.24\t84.47\n'
            '[PDF_TABLE_ROW]\t30308\tMAXX DALANDAN ORANGE 4g x 50 x 40\t2\tSubcase\t42.24\t84.47\n'
            '[PDF_TABLE_ROW]\t78107\tCLOUD 9 CLASSIC 28g x 12 x 12\t1\tCase\t1,186.56\t1,186.56\n'
            '[PDF_TABLE_ROW]\t78107\tCLOUD 9 CLASSIC 28g x 12 x 12\t1\tSubcase\t98.87\t98.87\n'
            '[PDF_TABLE_ROW]\t78107\tCLOUD 9 CLASSIC 28g x 12 x 12\t4\tPiece\t8.23\t32.93\n'
            '[PDF_TABLE_ROW]\t1984\tGT PREMIUM CLASSIC 1.9g x 36 x 20 STICKS\t2\tSubcase\t97.43\t194.86\n'
            '[PDF_TABLE_ROW]\t6801\tC2 SOLO APPLE SW 230ML x 24\t2\tCase\t326.31\t652.62\n'
            '[PDF_TABLE_ROW]\t6801\tC2 SOLO APPLE SW 230ML x 24\t12\tPiece\t13.60\t163.16\n'
            '[PDF_TABLE_ROW]\t11053\tCHICHARRON NI MANG JUAN PAOMBONG 26gx80\t3\tPiece\t7.44\t22.31\n'
            '[PDF_TABLE_ROW]\t67797\tPiattos Cheese Polybag 18g x 8 x 10\t1\tSubcase\t61.47\t61.47\n'
            '[PDF_TABLE_ROW]\t67797\tPiattos Cheese Polybag 18g x 8 x 10\t4\tPiece\t7.68\t30.73\n'
            'Vatable Sales = 2,608.23\n'
            '12% VAT = 312.99\n'
            'Grand total = 2,921.22\n';

        final parsed = SfaInvoiceParser.parse(rawText: verbatimExtracted);
        final tx = parsed.transaction;

        expect(parsed.hasIntegrityWarning, isFalse);
        expect(tx.salesRepName, 'MARK ALVIN RAZON');
        expect(tx.customerName, 'MARY JOY SUPER STORE');
        expect(tx.address, 'DIONISIO S. GARCIA CABANATUAN CITY NUEVA ECIJA');
        expect(tx.items.length, 16);
        expect(tx.pageCount, 2);
        expect(tx.csQty, 3);
        expect(tx.scQty, 11);
        expect(tx.pcQty, 38);
        expect(tx.totalAmount, closeTo(2921.21, 0.01));

        // Verify previously dropped middle-line words are fully intact
        expect(
          tx.items.firstWhere((e) => e.code == '7637').description,
          'PRESTO CREAMS PEANUT BUTTER 30g x 10x20',
        );
        expect(
          tx.items.firstWhere((e) => e.code == '11053').description,
          'CHICHARRON NI MANG JUAN PAOMBONG 26gx80',
        );

        // Page 1: rows 1-7 single items + rows 8-9 merged (78107 CS & SC)
        final p1Groups =
            InvoicePaginator.buildMergedRowGroups(parsed.pages[0].items);
        expect(p1Groups.fold<int>(0, (s, g) => s + g.rowCount), 9);
        expect(p1Groups.last.startRowNo, 8);
        expect(p1Groups.last.endRowNo, 9);
        expect(p1Groups.last.rowCount, 2);
        expect(p1Groups.last.items.map((e) => e.uom), ['CS', 'SC']);

        // Page 2: row 1 is 78107 PC (re-displays description), rows 3-4 merged 6801,
        // rows 6-7 merged 67797, rows 8-9 blank
        final p2Groups =
            InvoicePaginator.buildMergedRowGroups(parsed.pages[1].items);
        expect(p2Groups.fold<int>(0, (s, g) => s + g.rowCount), 9);
        expect(p2Groups[0].primaryItem?.code, '78107');
        expect(p2Groups[0].items.single.uom, 'PC');
        expect(p2Groups[2].primaryItem?.code, '6801');
        expect(p2Groups[2].rowCount, 2);
        expect(p2Groups[4].primaryItem?.code, '67797');
        expect(p2Groups[4].rowCount, 2);
      },
    );
  });

  group('Part A: Merged 9-Row Invoice Pagination, Viewer & PDF', () {
    InvoiceLineItem makeItem(
      int seq,
      String code,
      String desc,
      double qty,
      String uom,
      double unitPrice,
    ) {
      return InvoiceLineItem(
        sequence: seq,
        pageNo: ((seq - 1) ~/ 9) + 1,
        code: code,
        description: desc,
        qty: qty,
        uom: uom,
        unitPrice: unitPrice,
        totalAmount: double.parse((qty * unitPrice).toStringAsFixed(2)),
      );
    }

    test(
      'buildMergedRowGroups merges consecutive same-product UOM rows and pads to strictly 9 physical lines',
      () {
        final items = [
          makeItem(1, '78107', 'Sunsilk Smooth 15ml', 1, 'CS', 1812.14),
          makeItem(2, '78107', 'Sunsilk Smooth 15ml', 1, 'SC', 151.01),
          makeItem(3, '78107', 'Sunsilk Smooth 15ml', 4, 'PC', 6.30),
          makeItem(4, '6801', 'Knorr Sinigang 11g', 2, 'CS', 326.31),
          makeItem(5, '6801', 'Knorr Sinigang 11g', 12, 'PC', 13.60),
          makeItem(6, '67797', 'Dove Pink Bar 90g', 1, 'SC', 410.00),
          makeItem(7, '67797', 'Dove Pink Bar 90g', 4, 'PC', 34.17),
        ];

        final pages = InvoicePaginator.paginate(items);
        expect(pages.length, 1);

        final groups = InvoicePaginator.buildMergedRowGroups(pages.first.items);
        // 3 item groups (3 + 2 + 2 = 7 lines) + 2 empty padding rows = 5 groups, 9 lines total
        expect(groups.length, 5);
        expect(groups[0].rowCount, 3);
        expect(groups[0].startRowNo, 1);
        expect(groups[0].primaryItem?.description, 'Sunsilk Smooth 15ml');
        expect(groups[1].rowCount, 2);
        expect(groups[1].startRowNo, 4);
        expect(groups[2].rowCount, 2);
        expect(groups[2].startRowNo, 6);
        expect(groups[3].isEmpty, isTrue);
        expect(groups[3].startRowNo, 8);
        expect(groups[4].isEmpty, isTrue);
        expect(groups[4].startRowNo, 9);

        final totalPhysicalLines =
            groups.fold<int>(0, (sum, g) => sum + g.rowCount);
        expect(totalPhysicalLines, 9);
      },
    );

    test(
      'buildMergedRowGroups splits multi-UOM item cleanly across page boundary (Row 9 -> Page 2 Rows 1-2)',
      () {
        final items = <InvoiceLineItem>[
          for (var i = 1; i <= 8; i++)
            makeItem(i, 'ITEM$i', 'Single Item $i', 1, 'PC', 10.0),
          makeItem(9, '78107', 'Sunsilk Smooth 15ml', 1, 'CS', 1812.14),
          makeItem(10, '78107', 'Sunsilk Smooth 15ml', 1, 'SC', 151.01),
          makeItem(11, '78107', 'Sunsilk Smooth 15ml', 4, 'PC', 6.30),
        ];

        final pages = InvoicePaginator.paginate(items);
        expect(pages.length, 2);

        final page1Groups =
            InvoicePaginator.buildMergedRowGroups(pages[0].items);
        expect(page1Groups.length, 9);
        expect(page1Groups.last.rowCount, 1);
        expect(page1Groups.last.startRowNo, 9);
        expect(page1Groups.last.primaryItem?.description, 'Sunsilk Smooth 15ml');
        expect(page1Groups.last.items.single.uom, 'CS');

        final page2Groups =
            InvoicePaginator.buildMergedRowGroups(pages[1].items);
        expect(
          page2Groups.fold<int>(0, (s, g) => s + g.rowCount),
          9,
        );
        // First group on Page 2 re-displays description and merges SC + PC
        expect(page2Groups.first.rowCount, 2);
        expect(page2Groups.first.startRowNo, 1);
        expect(
          page2Groups.first.primaryItem?.description,
          'Sunsilk Smooth 15ml',
        );
        expect(page2Groups.first.items.map((e) => e.uom), ['SC', 'PC']);
      },
    );

    test(
      'groupItemsByProductAndUom groups same product together ordered CS -> SC -> PC',
      () {
        final unsorted = [
          makeItem(1, '6801', 'Knorr Sinigang', 4, 'PC', 13.60),
          makeItem(2, '78107', 'Sunsilk', 1, 'SC', 151.01),
          makeItem(3, '6801', 'Knorr Sinigang', 2, 'CS', 326.31),
          makeItem(4, '78107', 'Sunsilk', 4, 'PC', 6.30),
          makeItem(5, '78107', 'Sunsilk', 1, 'CS', 1812.14),
        ];

        final grouped = InvoicePaginator.groupItemsByProductAndUom(unsorted);
        expect(
          grouped.map((e) => '${e.code}:${e.uom}').toList(),
          ['6801:CS', '6801:PC', '78107:CS', '78107:SC', '78107:PC'],
        );
        final paginated = InvoicePaginator.paginate(grouped);
        expect(
          paginated.first.items.map((e) => e.sequence).toList(),
          [1, 2, 3, 4, 5],
        );
      },
    );

    testWidgets(
      'SalesInvoiceViewer renders merged Item Description once across 3 UOMs and shows lines 1-9',
      (tester) async {
        final items = [
          makeItem(1, '78107', 'Sunsilk Smooth 15ml', 1, 'CS', 1812.14),
          makeItem(2, '78107', 'Sunsilk Smooth 15ml', 1, 'SC', 151.01),
          makeItem(3, '78107', 'Sunsilk Smooth 15ml', 4, 'PC', 6.30),
        ];
        final tx = RouteTransaction(
          transactionId: '2026-12-03_TESTMERGED',
          routeDate: '2026-12-03',
          salesRepName: 'FERDINAND FERNANDO',
          salesRepCode: 'kne0026',
          customerName: 'MARY JOY STORE',
          customerCode: 'B3103C0099',
          address: 'CABANATUAN CITY',
          invoiceCode: 'CBINVTESTMERGED',
          invoiceDate: '03-Dec-2026 09:30:00 AM',
          items: items,
          csQty: 1,
          scQty: 1,
          pcQty: 4,
          totalAmount: 1988.35,
          pageCount: 1,
          lat: 15.48,
          lon: 120.97,
          capturedAt: DateTime(2026, 12, 3, 9, 30),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 820,
                width: 900,
                child: SalesInvoiceViewer(
                  transaction: tx,
                  showCloseButton: false,
                ),
              ),
            ),
          ),
        );

        // Merged item description appears only ONCE across all 3 UOM rows
        expect(find.textContaining('Sunsilk Smooth 15ml'), findsOneWidget);
        // Separate QTY / UOM rows appear
        expect(find.text('1 CS'), findsOneWidget);
        expect(find.text('1 SC'), findsOneWidget);
        expect(find.text('4 PC'), findsOneWidget);
        // All 9 physical row numbers 1..9 are rendered
        for (var n = 1; n <= 9; n++) {
          expect(find.text('$n'), findsOneWidget);
        }
      },
    );

    test(
      'DailyInvoicePdfService generates valid PDF bytes for multi-UOM merged multi-page invoice',
      () async {
        final items = <InvoiceLineItem>[
          for (var i = 1; i <= 8; i++)
            makeItem(i, 'ITEM$i', 'Single Item $i', 1, 'PC', 10.0),
          makeItem(9, '78107', 'Sunsilk Smooth 15ml', 1, 'CS', 1812.14),
          makeItem(10, '78107', 'Sunsilk Smooth 15ml', 1, 'SC', 151.01),
          makeItem(11, '78107', 'Sunsilk Smooth 15ml', 4, 'PC', 6.30),
        ];
        final tx = RouteTransaction(
          transactionId: '2026-12-03_PDFMERGED',
          routeDate: '2026-12-03',
          salesRepName: 'FERDINAND FERNANDO',
          salesRepCode: 'kne0026',
          customerName: 'MARY JOY STORE',
          customerCode: 'B3103C0099',
          address: 'CABANATUAN CITY',
          invoiceCode: 'CBINVPDFMERGED',
          invoiceDate: '03-Dec-2026 09:30:00 AM',
          items: items,
          csQty: 1,
          scQty: 1,
          pcQty: 12,
          totalAmount: 2068.35,
          pageCount: 2,
          lat: 15.48,
          lon: 120.97,
          capturedAt: DateTime(2026, 12, 3, 9, 30),
        );

        final bytes = await DailyInvoicePdfService.buildPdfBytes([tx]);
        expect(bytes.length, greaterThan(1000));
        // PDF header magic "%PDF-"
        expect(utf8.decode(bytes.sublist(0, 5)), '%PDF-');
      },
    );
  });

  group('Part B: 5-Column Item Masterdata (CS, SC, PC) & Manual Transactions', () {
    test('5-column .xlsx template round-trips CS, SC, PC prices accurately', () {
      final templateBytes = ItemMasterdata.buildTemplateWorkbookBytes();
      final parsed = ItemMasterdata.parseFileBytes(
        bytes: Uint8List.fromList(templateBytes),
        fileName: 'item_masterdata_template.xlsx',
      );

      expect(parsed.headerSkipped, isTrue);
      expect(parsed.items.length, 1);
      final item = parsed.items.first;
      expect(item.code, '10001');
      expect(item.description, 'SAMPLE PRODUCT DESCRIPTION 100G X 24');
      expect(item.csPrice, closeTo(612.90, 0.001));
      expect(item.scPrice, closeTo(61.29, 0.001));
      expect(item.pcPrice, closeTo(6.13, 0.001));
      expect(item.availableUoms, ['CS', 'SC', 'PC']);
      expect(item.priceForUom('CS'), closeTo(612.90, 0.001));
      expect(item.priceForUom('SC'), closeTo(61.29, 0.001));
      expect(item.priceForUom('PC'), closeTo(6.13, 0.001));
    });

    test(
      'CSV parsing supports reordered CS/SC/PC headers, currency symbols, blanks, and zero/dash suppression',
      () {
        const csv = 'Item Code,Item Description,PC,CS,SC\r\n'
            '6801,KNORR SINIGANG 11G,"₱13.60","₱326.31",-\r\n'
            '67797,DOVE PINK 90G,34.17,0,410.00\r\n'
            '99999,UNPRICED ITEM,,,\r\n';

        final parsed = ItemMasterdata.parseFileBytes(
          bytes: Uint8List.fromList(utf8.encode(csv)),
          fileName: 'master_prices.csv',
        );

        expect(parsed.headerSkipped, isTrue);
        expect(parsed.items.length, 3);
        final byCode = {for (final item in parsed.items) item.code: item};

        final i1 = byCode['6801']!;
        expect(i1.csPrice, closeTo(326.31, 0.001));
        expect(i1.scPrice, isNull);
        expect(i1.pcPrice, closeTo(13.60, 0.001));
        expect(i1.availableUoms, ['CS', 'PC']);

        final i2 = byCode['67797']!;
        expect(i2.csPrice, isNull); // 0 treated as unavailable
        expect(i2.scPrice, closeTo(410.00, 0.001));
        expect(i2.pcPrice, closeTo(34.17, 0.001));
        expect(i2.availableUoms, ['SC', 'PC']);

        final i3 = byCode['99999']!;
        expect(i3.hasAnyPrice, isFalse);
        expect(i3.availableUoms, isEmpty);
      },
    );

    test(
      'Compact single-doc storage stays backward-compatible with 2-column and 5-column rows',
      () {
        final legacy = ItemMasterEntry.fromCompactRow('6801\tLEGACY ITEM');
        expect(legacy, isNotNull);
        expect(legacy!.code, '6801');
        expect(legacy.description, 'LEGACY ITEM');
        expect(legacy.hasAnyPrice, isFalse);
        expect(legacy.toCompactRow(), '6801\tLEGACY ITEM');

        const priced = ItemMasterEntry(
          code: '78107',
          description: 'SUNSILK 15ML',
          csPrice: 1812.14,
          scPrice: null,
          pcPrice: 6.30,
        );
        final encoded = priced.toCompactRow();
        final decoded = ItemMasterEntry.fromCompactRow(encoded);
        expect(decoded, isNotNull);
        expect(decoded!.code, '78107');
        expect(decoded.description, 'SUNSILK 15ML');
        expect(decoded.csPrice, closeTo(1812.14, 0.001));
        expect(decoded.scPrice, isNull);
        expect(decoded.pcPrice, closeTo(6.30, 0.001));
      },
    );

    test(
      'RouteTransaction manual metadata round-trips cleanly and SI release returns SI to salesman booklet',
      () {
        final now = DateTime(2026, 12, 3, 14, 20);
        final manualTx = RouteTransaction(
          transactionId: '2026-12-03_MANUAL-20261203-142000',
          routeDate: '2026-12-03',
          salesRepName: 'FERDINAND FERNANDO',
          salesRepCode: 'kne0026',
          customerName: 'NEW UNAPPROVED STORE',
          customerCode: 'NEW',
          address: 'CABANATUAN CITY',
          invoiceCode: 'MANUAL-20261203-142000',
          invoiceDate: '03-Dec-2026 02:20:00 PM',
          items: const [
            InvoiceLineItem(
              sequence: 1,
              pageNo: 1,
              code: '6801',
              description: 'KNORR SINIGANG 11G',
              qty: 2,
              uom: 'CS',
              unitPrice: 326.31,
              totalAmount: 652.62,
            ),
          ],
          csQty: 2,
          scQty: 0,
          pcQty: 0,
          totalAmount: 652.62,
          pageCount: 1,
          lat: 0,
          lon: 0,
          capturedAt: now,
          isManual: true,
          createdBy: 'encoder_uid_1',
          createdByName: 'Maria Encoder',
        );

        final roundTrip = RouteTransaction.fromMap(manualTx.toFirestoreMap());
        expect(roundTrip.isManual, isTrue);
        expect(roundTrip.createdBy, 'encoder_uid_1');
        expect(roundTrip.createdByName, 'Maria Encoder');

        // Assign SI manually from salesman's active booklet
        final initialState = SalesmanSiBookletState(
          salesmanId: 's1',
          companyId: 'COMP1',
          updatedAt: now,
          booklets: [
            SiBooklet(
              id: 'b1',
              startNumber: 1001,
              endNumber: 1050,
              padWidth: 4,
              nextNumber: 1001,
              createdAt: now,
            ),
          ],
        );

        final assigned = SiSeriesEngine.adjustTransactionSiManually(
          state: initialState,
          transaction: roundTrip,
          newPageSiNumbers: const ['1001'],
          allSalesmanTransactions: const [],
          now: now,
        );
        expect(assigned.updatedTransaction.pageSiNumbers, ['1001']);
        expect(assigned.updatedState.booklets.first.nextNumber, 1002);

        // Delete manual tx -> release SI back to salesman booklet pool
        final released = SiSeriesEngine.removeSiFromTransaction(
          state: assigned.updatedState,
          transaction: assigned.updatedTransaction,
          now: now,
        );
        final availableAfterDelete = SiSeriesEngine.getAvailableSiOptions(
          state: released.updatedState,
          targetTransaction: released.updatedTransaction,
          allSalesmanTransactions: const [],
        );
        expect(
          availableAfterDelete.map((o) => o.formatted),
          contains('1001'),
        );
      },
    );
  });
}
