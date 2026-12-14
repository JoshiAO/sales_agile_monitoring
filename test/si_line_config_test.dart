import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/daily_invoice_pdf_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/sfa_invoice_parser.dart';
import 'package:compact_sales_monitoring/widgets/sales_invoice_viewer.dart';

void main() {
  List<InvoiceLineItem> buildItems(int count) {
    return List.generate(
      count,
      (i) => InvoiceLineItem(
        sequence: i + 1,
        pageNo: 1,
        code: 'SKU${i + 1}',
        description: 'PRODUCT ITEM ${i + 1}',
        qty: 1,
        uom: 'PC',
        unitPrice: 10.0,
        totalAmount: 10.0,
      ),
    );
  }

  group('SiLineConfig & Dynamic InvoicePaginator', () {
    test('SiLineConfig parses default and branch overrides with safe clamping', () {
      final cfg = SiLineConfig.fromAppConfigMap({
        'default_si_lines_per_page': 9,
        'branch_si_lines_per_page': {
          'branch_aurora_kea': 10,
          'branch_ne_kne': 9,
          'branch_extreme_low': 2,
          'branch_extreme_high': 99,
        },
      });

      expect(cfg.defaultLinesPerPage, 9);
      expect(cfg.linesPerPageForBranch('branch_aurora_kea'), 10);
      expect(cfg.linesPerPageForBranch('branch_ne_kne'), 9);
      expect(cfg.linesPerPageForBranch('branch_extreme_low'), 5);
      expect(cfg.linesPerPageForBranch('branch_extreme_high'), 25);
      expect(cfg.linesPerPageForBranch('branch_unconfigured'), 9);
      expect(cfg.linesPerPageForBranch(null), 9);

      final roundTrip = SiLineConfig.fromAppConfigMap(cfg.toAppConfigFields());
      expect(roundTrip.defaultLinesPerPage, 9);
      expect(roundTrip.linesPerPageForBranch('branch_aurora_kea'), 10);
      expect(roundTrip.linesPerPageForBranch('branch_ne_kne'), 9);
    });

    test('InvoicePaginator paginates 10 items into 1 page at 10 lines/page vs 2 pages at 9 lines/page', () {
      final items10 = buildItems(10);
      final pages9 = InvoicePaginator.paginate(items10, linesPerPage: 9);
      final pages10 = InvoicePaginator.paginate(items10, linesPerPage: 10);

      expect(pages9.length, 2);
      expect(pages9[0].items.length, 9);
      expect(pages9[1].items.length, 1);

      expect(pages10.length, 1);
      expect(pages10[0].items.length, 10);
      expect(pages10[0].items.last.sequence, 10);

      final pages11At10 = InvoicePaginator.paginate(buildItems(11), linesPerPage: 10);
      expect(pages11At10.length, 2);
      expect(pages11At10[0].items.length, 10);
      expect(pages11At10[1].items.length, 1);

      final merged10 = InvoicePaginator.buildMergedRowGroups(
        pages10[0].items.sublist(0, 3),
        linesPerPage: 10,
      );
      expect(merged10.last.endRowNo, 10);
      expect(merged10.length, 10);
    });

    test('RouteTransaction persists linesPerPage and preserves legacy 9-line fallback', () {
      final newAuroraTx = RouteTransaction(
        transactionId: '2026-12-14_INV10',
        routeDate: '2026-12-14',
        salesRepName: 'AURORA REP',
        salesRepCode: 'KEA0004',
        customerName: 'AURORA STORE',
        customerCode: 'C01',
        address: 'BALER AURORA',
        invoiceCode: 'INV10',
        invoiceDate: '14-Dec-2026 09:00:00 AM',
        items: InvoicePaginator.assignSequences(buildItems(10), linesPerPage: 10),
        csQty: 0,
        scQty: 0,
        pcQty: 10,
        totalAmount: 100.0,
        pageCount: 1,
        linesPerPage: 10,
        lat: 0,
        lon: 0,
        capturedAt: DateTime(2026, 12, 14, 9, 0),
      );

      final roundTrip = RouteTransaction.fromMap(newAuroraTx.toFirestoreMap());
      expect(roundTrip.linesPerPage, 10);
      expect(roundTrip.effectiveLinesPerPage, 10);
      expect(roundTrip.pageCount, 1);

      // Legacy map without `linesPerPage` (captured when 10 items split into 2 pages of 9+1)
      final legacyMap = newAuroraTx.toFirestoreMap()
        ..remove('linesPerPage')
        ..['pageCount'] = 2
        ..['items'] = InvoicePaginator.assignSequences(buildItems(10), linesPerPage: 9)
            .map((e) => e.toMap())
            .toList();
      final legacyTx = RouteTransaction.fromMap(legacyMap);
      expect(legacyTx.linesPerPage, isNull);
      expect(legacyTx.effectiveLinesPerPage, 9);
      expect(legacyTx.pageCount, 2);
    });

    test('SfaInvoiceParser respects branch linesPerPage (10 vs 9) on 10-item SFA invoice', () {
      final buf = StringBuffer()
        ..writeln('PROFORMA INVOICE')
        ..writeln('SalesRep Name: MARK GIL CALDERON')
        ..writeln('SalesRep Code: KEA0004')
        ..writeln('Customer Name: BALER MART')
        ..writeln('Customer Code: C100')
        ..writeln('Address: BALER AURORA')
        ..writeln('Invoice Code: INV-KEA-10')
        ..writeln('Invoice Date: 14-Dec-2026 10:15:00 AM')
        ..writeln('Item Code Description Qty UOM Unit Price Total');
      for (var i = 1; i <= 10; i++) {
        buf.writeln(
          '${SfaInvoiceParser.pdfRowPrefix}SKU$i\tITEM NUMBER $i\t1\tPC\t10.00\t10.00',
        );
      }
      buf.writeln('Grand total = 100.00');

      final parsed10 = SfaInvoiceParser.parse(
        rawText: buf.toString(),
        linesPerPage: 10,
      );
      expect(parsed10.pages.length, 1);
      expect(parsed10.transaction.pageCount, 1);
      expect(parsed10.transaction.linesPerPage, 10);

      final parsed9 = SfaInvoiceParser.parse(
        rawText: buf.toString(),
        linesPerPage: 9,
      );
      expect(parsed9.pages.length, 2);
      expect(parsed9.transaction.pageCount, 2);
      expect(parsed9.transaction.linesPerPage, 9);
    });

    test('Bulk Excel/CSV import applies 10 lines/page for Aurora (KEA) and 9 lines/page for Nueva Ecija (KNE) in the same file', () {
      final auroraRep = AppUser(
        uid: 'u_kea',
        name: 'Aurora Rep',
        email: 'kea0004@kenea.com',
        role: UserRole.salesman,
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
        branchId: 'branch_kea',
      );
      final neRep = AppUser(
        uid: 'u_kne',
        name: 'Nueva Ecija Rep',
        email: 'kne0019@kenea.com',
        role: UserRole.salesman,
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
        branchId: 'branch_kne',
      );

      const cfg = SiLineConfig(
        defaultLinesPerPage: 9,
        branchLinesPerPage: {
          'branch_kea': 10,
          'branch_kne': 9,
        },
      );

      final buf = StringBuffer()
        ..writeln(
          'Salesman Code,Invoice Date,Invoice Code,Customer Code,Customer Name,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount',
        );
      for (var i = 1; i <= 10; i++) {
        buf.writeln(
          'KEA0004,2026-12-14,INV-AUR-10,C1,AURORA STORE,SKU$i,ITEM $i,1,PC,10.00,10.00',
        );
      }
      for (var i = 1; i <= 10; i++) {
        buf.writeln(
          'KNE0019,2026-12-14,INV-NE-10,C2,NE STORE,SKU$i,ITEM $i,1,PC,10.00,10.00',
        );
      }

      final parsed = TransactionImportService.parseBulkImportBytes(
        bytes: Uint8List.fromList(utf8.encode(buf.toString())),
        fileName: 'mixed_branches.csv',
        defaultRouteDate: '2026-12-14',
        salesmen: [auroraRep, neRep],
        linesPerPageBySalesman: {
          auroraRep.uid: cfg.linesPerPageForBranch(auroraRep.branchId),
          neRep.uid: cfg.linesPerPageForBranch(neRep.branchId),
        },
        defaultLinesPerPage: cfg.defaultLinesPerPage,
      );

      expect(parsed.totalErrors, 0);
      final keaTx = parsed.buckets
          .firstWhere((b) => b.salesman.uid == 'u_kea')
          .result
          .readyInvoices
          .first
          .transaction;
      final kneTx = parsed.buckets
          .firstWhere((b) => b.salesman.uid == 'u_kne')
          .result
          .readyInvoices
          .first
          .transaction;

      expect(keaTx.pageCount, 1);
      expect(keaTx.linesPerPage, 10);

      expect(kneTx.pageCount, 2);
      expect(kneTx.linesPerPage, 9);
    });

    testWidgets('SalesInvoiceViewer renders 10 numbered rows for 10-line SI and generates valid PDF', (tester) async {
      final tx10 = RouteTransaction(
        transactionId: '2026-12-14_INV-10',
        routeDate: '2026-12-14',
        salesRepName: 'AURORA REP',
        salesRepCode: 'KEA0004',
        customerName: 'AURORA STORE',
        customerCode: 'C1',
        address: 'BALER AURORA',
        invoiceCode: 'INV-10',
        invoiceDate: '14-Dec-2026 09:00:00 AM',
        items: InvoicePaginator.assignSequences(buildItems(10), linesPerPage: 10),
        csQty: 0,
        scQty: 0,
        pcQty: 10,
        totalAmount: 100.0,
        pageCount: 1,
        linesPerPage: 10,
        pageSiNumbers: const ['50001'],
        lat: 0,
        lon: 0,
        capturedAt: DateTime(2026, 12, 14, 9, 0),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SalesInvoiceViewer(
              transaction: tx10,
              showCloseButton: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PAGE 1 OF 1'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
      expect(find.textContaining('PRODUCT ITEM 10'), findsOneWidget);

      final pdfBytes = await DailyInvoicePdfService.buildPdfBytes([tx10]);
      expect(pdfBytes.length, greaterThan(500));
    });
  });
}

