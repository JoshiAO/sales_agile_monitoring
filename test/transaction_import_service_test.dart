import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';

void main() {
  final sampleMasterdata = ItemMasterdata(
    companyId: 'COMP1',
    version: 3,
    updatedAt: DateTime(2026, 12, 4),
    items: const [
      ItemMasterEntry(
        code: '6801',
        description: 'C2 SOLO APPLE SW 230ML x 24 (MASTER)',
        csPrice: 326.31,
        pcPrice: 13.60,
      ),
      ItemMasterEntry(
        code: '10001',
        description: 'SAMPLE PRODUCT DESCRIPTION 100G X 24',
        csPrice: 612.90,
        scPrice: 61.29,
        pcPrice: 6.13,
      ),
    ],
  );

  SalesmanSiBookletState buildBookletState(DateTime now) {
    return SalesmanSiBookletState(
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
  }

  group('TransactionImportService', () {
    test(
      'downloadable .xlsx template round-trips cleanly with exact SFA pricing and Item Masterdata auto-fill',
      () {
        final templateBytes = TransactionImportService.buildTemplateWorkbookBytes(
          sampleDate: '2026-12-03',
        );

        final parsed = TransactionImportService.parseImportBytes(
          bytes: Uint8List.fromList(templateBytes),
          fileName: TransactionImportService.templateFileName,
          defaultRouteDate: '2026-12-04',
          salesRepName: 'FERDINAND FERNANDO',
          salesRepCode: 'kne0026',
          actorUid: 'enc1',
          actorName: 'Maria Encoder',
          itemMasterdata: sampleMasterdata,
        );

        expect(parsed.headerDetected, isTrue);
        expect(parsed.errors, isEmpty);
        expect(parsed.skippedDuplicates, isEmpty);
        expect(parsed.totalReadyInvoices, 2);
        expect(parsed.totalReadyLineItems, 3);
        expect(parsed.affectedDates, {'2026-12-03'});
        expect(parsed.updatedBookletState, isNull); // SI left blank

        // Invoice 1: multi-UOM 6801 preserving exact SFA rounding (652.62 + 54.39 = 707.01)
        final inv1 = parsed.readyInvoices[0].transaction;
        expect(inv1.invoiceCode, 'CBINV-SAMPLE-001');
        expect(inv1.isImported, isTrue);
        expect(inv1.isManual, isFalse);
        expect(inv1.isEditableOnWeb, isTrue);
        expect(inv1.items.length, 2);
        expect(inv1.items[0].uom, 'CS');
        expect(inv1.items[1].uom, 'PC');
        expect(
          inv1.items[0].description,
          'C2 SOLO APPLE SW 230ML x 24 (MASTER)',
        );
        expect(inv1.totalAmount, closeTo(707.01, 0.001));
        expect(inv1.hasAnySiAssigned, isFalse);

        // Invoice 2: blank description & prices auto-filled from Item Masterdata (5 PC @ 6.13 = 30.65)
        final inv2Preview = parsed.readyInvoices[1];
        final inv2 = inv2Preview.transaction;
        expect(inv2.invoiceCode, 'CBINV-SAMPLE-002');
        expect(inv2.items.single.description, 'SAMPLE PRODUCT DESCRIPTION 100G X 24');
        expect(inv2.items.single.unitPrice, closeTo(6.13, 0.001));
        expect(inv2.totalAmount, closeTo(30.65, 0.001));
        expect(inv2Preview.masterdataDescriptionsUsed, 1);
        expect(inv2Preview.masterdataPricesUsed, 1);
      },
    );

    test(
      'skips duplicate Invoice Codes on same date, falls back blank dates, and flags invalid rows',
      () {
        const csv =
            'Invoice Date,Invoice Code,Customer Code,Customer Name,Address,TIN,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount,SI No.\r\n'
            '2026-12-03,INV-EXISTING,C1,EXISTING STORE,CITY,,6801,,2,CS,,,\r\n'
            ',INV-NEW-1,C2,BLANK DATE STORE,CITY,,6801,,4,PC,,,\r\n'
            ',INV-NEW-1,C2,BLANK DATE STORE,CITY,,6801,,1,CS,,,\r\n'
            '2026-12-03,INV-BAD,C3,UNPRICED STORE,CITY,,99999,UNLISTED ITEM,2,PC,,,\r\n';

        final existingTx = RouteTransaction(
          transactionId: '2026-12-03_INV-EXISTING',
          routeDate: '2026-12-03',
          salesRepName: 'REP',
          salesRepCode: 'r1',
          customerName: 'EXISTING STORE',
          customerCode: 'C1',
          address: 'CITY',
          invoiceCode: 'INV-EXISTING',
          invoiceDate: '03-Dec-2026 09:00:00 AM',
          items: const [],
          csQty: 2,
          scQty: 0,
          pcQty: 0,
          totalAmount: 652.62,
          pageCount: 1,
          lat: 15.0,
          lon: 120.0,
          capturedAt: DateTime(2026, 12, 3, 9, 0),
        );

        final dates = TransactionImportService.extractAffectedDates(
          bytes: Uint8List.fromList(utf8.encode(csv)),
          fileName: 'import.csv',
          defaultRouteDate: '2026-12-04',
        );
        expect(dates, {'2026-12-03', '2026-12-04'});

        final parsed = TransactionImportService.parseImportBytes(
          bytes: Uint8List.fromList(utf8.encode(csv)),
          fileName: 'import.csv',
          defaultRouteDate: '2026-12-04',
          salesRepName: 'REP',
          salesRepCode: 'r1',
          itemMasterdata: sampleMasterdata,
          existingTransactions: [existingTx],
        );

        // 1 duplicate skipped, 1 row error (missing price), 1 new invoice ready
        expect(parsed.skippedDuplicates.length, 1);
        expect(parsed.skippedDuplicates.first.invoiceCode, 'INV-EXISTING');
        expect(parsed.errors.length, 1);
        expect(parsed.errors.first.invoiceCode, 'INV-BAD');
        expect(parsed.totalReadyInvoices, 1);

        final newTx = parsed.readyInvoices.first.transaction;
        expect(newTx.routeDate, '2026-12-04');
        // Auto-grouped CS -> PC even though PC came first in CSV
        expect(newTx.items.map((e) => e.uom).toList(), ['CS', 'PC']);
        expect(newTx.totalAmount, closeTo(326.31 + 4 * 13.60, 0.01));
      },
    );

    test(
      'parses optional SI No. (single, comma, short range), validates against booklets, and blocks cross-invoice duplicates',
      () {
        expect(
          TransactionImportService.parseSiSeriesCell('168892'),
          ['168892'],
        );
        expect(
          TransactionImportService.parseSiSeriesCell('168886, 168887'),
          ['168886', '168887'],
        );
        expect(
          TransactionImportService.parseSiSeriesCell('168886-888'),
          ['168886', '168887', '168888'],
        );

        // Build 2-page invoice (10 items) with SI range 1001-002 + 2nd invoice trying to reuse 1002
        final buf = StringBuffer()
          ..writeln(
            'Invoice Date,Invoice Code,Customer Code,Customer Name,Address,TIN,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount,SI No.',
          );
        for (var i = 1; i <= 10; i++) {
          buf.writeln(
            '2026-12-04,INV-2PG,C1,BIG STORE,CITY,,SKU$i,Item $i,1,PC,10.00,10.00,${i == 1 ? '1001-002' : ''}',
          );
        }
        buf.writeln(
          '2026-12-04,INV-COLLIDE,C2,DUP SI STORE,CITY,,SKU1,Item 1,1,PC,10.00,10.00,1002',
        );
        buf.writeln(
          '2026-12-04,INV-OK-2,C3,GOOD STORE,CITY,,SKU1,Item 1,1,PC,10.00,10.00,1003',
        );

        final now = DateTime(2026, 12, 4, 10, 0);
        final parsed = TransactionImportService.parseImportBytes(
          bytes: Uint8List.fromList(utf8.encode(buf.toString())),
          fileName: 'with_si.csv',
          defaultRouteDate: '2026-12-04',
          salesRepName: 'REP',
          salesRepCode: 'r1',
          bookletState: buildBookletState(now),
          now: now,
        );

        expect(parsed.totalReadyInvoices, 2);
        expect(parsed.readyInvoices[0].transaction.invoiceCode, 'INV-2PG');
        expect(parsed.readyInvoices[0].transaction.pageCount, 2);
        expect(
          parsed.readyInvoices[0].transaction.pageSiNumbers,
          ['1001', '1002'],
        );
        expect(parsed.readyInvoices[1].transaction.invoiceCode, 'INV-OK-2');
        expect(parsed.readyInvoices[1].transaction.pageSiNumbers, ['1003']);

        // INV-COLLIDE must be rejected because 1002 was already claimed by INV-2PG
        expect(parsed.errors.length, 1);
        expect(parsed.errors.first.invoiceCode, 'INV-COLLIDE');

        // Booklet nextNumber should have advanced to 1004
        expect(parsed.updatedBookletState, isNotNull);
        expect(parsed.updatedBookletState!.booklets.first.nextNumber, 1004);
      },
    );

    test('RouteTransaction isImported round-trips cleanly', () {
      final tx = RouteTransaction(
        transactionId: '2026-12-04_INV01',
        routeDate: '2026-12-04',
        salesRepName: 'REP',
        salesRepCode: 'r1',
        customerName: 'STORE',
        customerCode: 'C1',
        address: 'ADDR',
        invoiceCode: 'INV01',
        invoiceDate: '04-Dec-2026 09:00:00 AM',
        items: const [],
        csQty: 0,
        scQty: 0,
        pcQty: 1,
        totalAmount: 10.0,
        pageCount: 1,
        lat: 0,
        lon: 0,
        capturedAt: DateTime(2026, 12, 4, 9, 0),
        isImported: true,
        createdBy: 'u1',
        createdByName: 'Encoder One',
      );

      final roundTrip = RouteTransaction.fromMap(tx.toFirestoreMap());
      expect(roundTrip.isImported, isTrue);
      expect(roundTrip.isManual, isFalse);
      expect(roundTrip.isEditableOnWeb, isTrue);
      expect(roundTrip.createdBy, 'u1');
      expect(roundTrip.createdByName, 'Encoder One');
    });
  });

  group('TransactionImportService Bulk Multi-Salesman Import', () {
    final salesmen = <AppUser>[
      AppUser(
        uid: 's1',
        name: 'Mark Gil Calderon',
        email: 'kea0004@kenea.com',
        role: UserRole.salesman,
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
        salesmanRefCode: 'DMS-004',
        branchId: 'b_kea',
        companyId: 'COMP1',
      ),
      AppUser(
        uid: 's2',
        name: 'Ronald Dellosa',
        email: 'kea0005@kenea.com',
        role: UserRole.salesman,
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
        // No explicit salesmanRefCode -> falls back to email prefix KEA0005
        branchId: 'b_kea',
        companyId: 'COMP1',
      ),
    ];

    test(
      'bulk .xlsx template round-trips across multiple salesmen and dates using Salesman Code',
      () {
        final bytes = TransactionImportService.buildBulkTemplateWorkbookBytes(
          sampleDate: '2026-12-09',
          sampleSalesmanCodes: const ['DMS-004', 'KEA0005'],
        );

        final affected =
            TransactionImportService.extractBulkAffectedSalesmenAndDates(
          bytes: Uint8List.fromList(bytes),
          fileName: TransactionImportService.bulkTemplateFileName,
          defaultRouteDate: '2026-12-10',
          salesmen: salesmen,
        );
        expect(affected.keys, containsAll(['s1', 's2']));
        expect(affected['s1'], {'2026-12-09'});
        expect(affected['s2'], {'2026-12-09'});

        final parsed = TransactionImportService.parseBulkImportBytes(
          bytes: Uint8List.fromList(bytes),
          fileName: TransactionImportService.bulkTemplateFileName,
          defaultRouteDate: '2026-12-10',
          salesmen: salesmen,
          itemMasterdata: sampleMasterdata,
          actorUid: 'admin1',
          actorName: 'Admin User',
        );

        expect(parsed.globalErrors, isEmpty);
        expect(parsed.totalErrors, 0);
        expect(parsed.matchedSalesmanCount, 2);
        expect(parsed.readySalesmanCount, 2);
        expect(parsed.totalReadyInvoices, 2);

        final s1Bucket =
            parsed.buckets.firstWhere((b) => b.salesman.uid == 's1');
        final s2Bucket =
            parsed.buckets.firstWhere((b) => b.salesman.uid == 's2');

        expect(s1Bucket.salesman.displaySalesmanCode, 'DMS-004');
        expect(s1Bucket.result.readyInvoices.length, 1);
        expect(
          s1Bucket.result.readyInvoices.first.transaction.invoiceCode,
          'CBINV-BULK-001',
        );
        expect(
          s1Bucket.result.readyInvoices.first.transaction.routeDate,
          '2026-12-09',
        );
        expect(
          s1Bucket.result.readyInvoices.first.transaction.items.first.description,
          'C2 SOLO APPLE SW 230ML x 24 (MASTER)',
        );

        expect(s2Bucket.salesman.displaySalesmanCode, 'KEA0005');
        expect(s2Bucket.result.readyInvoices.length, 1);
        expect(
          s2Bucket.result.readyInvoices.first.transaction.invoiceCode,
          'CBINV-BULK-002',
        );
      },
    );

    test(
      'bulk CSV routes multi-date invoices, skips per-salesman duplicates, and flags unknown codes without blocking valid salesmen',
      () {
        const csv = '''
Salesman Code,Invoice Date,Invoice Code,Customer Code,Customer Name,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount
dms-004,2026-12-08,INV-DUP,C01,ALPHA STORE,6801,,1,CS,326.31,326.31
DMS-004,2026-12-09,INV-NEW-1,C02,BETA STORE,6801,,2,CS,326.31,652.62
kea0005,2026-12-08,INV-DUP,C03,GAMMA STORE,10001,,1,CS,612.90,612.90
UNKNOWN-999,2026-12-09,INV-BAD,C04,DELTA STORE,6801,,1,CS,326.31,326.31
,2026-12-09,INV-EMPTY,C05,EPSILON STORE,6801,,1,CS,326.31,326.31
''';

        final existingBySalesman = <String, List<RouteTransaction>>{
          's1': [
            RouteTransaction(
              transactionId: '2026-12-08_INV-DUP',
              routeDate: '2026-12-08',
              salesRepName: 'Mark Gil Calderon',
              salesRepCode: 'DMS-004',
              customerCode: 'C01',
              customerName: 'ALPHA STORE',
              address: 'ADDR',
              invoiceCode: 'INV-DUP',
              invoiceDate: '08-Dec-2026 10:00:00 AM',
              items: const [],
              csQty: 1,
              scQty: 0,
              pcQty: 0,
              totalAmount: 326.31,
              pageCount: 1,
              lat: 0,
              lon: 0,
              capturedAt: DateTime(2026, 12, 8, 10, 0),
            ),
          ],
          's2': const [],
        };

        final parsed = TransactionImportService.parseBulkImportBytes(
          bytes: Uint8List.fromList(utf8.encode(csv)),
          fileName: 'dms_missing.csv',
          defaultRouteDate: '2026-12-10',
          salesmen: salesmen,
          existingTransactionsBySalesman: existingBySalesman,
          itemMasterdata: sampleMasterdata,
        );

        // Two global errors: unknown code on row 5 and blank code on row 6
        expect(parsed.globalErrors.length, 2);
        expect(parsed.globalErrors[0].rowNumber, 5);
        expect(parsed.globalErrors[0].message, contains('UNKNOWN-999'));
        expect(parsed.globalErrors[1].rowNumber, 6);
        expect(parsed.globalErrors[1].message, contains('Missing Salesman Code'));

        // s1 had INV-DUP skipped on 2026-12-08 and INV-NEW-1 ready on 2026-12-09
        final s1Bucket =
            parsed.buckets.firstWhere((b) => b.salesman.uid == 's1');
        expect(s1Bucket.result.skippedDuplicates.length, 1);
        expect(s1Bucket.result.readyInvoices.length, 1);
        expect(
          s1Bucket.result.readyInvoices.first.transaction.invoiceCode,
          'INV-NEW-1',
        );
        expect(
          s1Bucket.result.readyInvoices.first.transaction.routeDate,
          '2026-12-09',
        );

        // s2 also had INV-DUP on 2026-12-08, NOT skipped because duplicate check is per salesman
        final s2Bucket =
            parsed.buckets.firstWhere((b) => b.salesman.uid == 's2');
        expect(s2Bucket.result.skippedDuplicates, isEmpty);
        expect(s2Bucket.result.readyInvoices.length, 1);
        expect(
          s2Bucket.result.readyInvoices.first.transaction.invoiceCode,
          'INV-DUP',
        );

        expect(parsed.totalReadyInvoices, 2);
        expect(parsed.totalSkippedDuplicates, 1);
      },
    );

    test(
      'bulk CSV without Salesman Code column returns clear actionable error',
      () {
        const csv = '''
Invoice Date,Invoice Code,Customer Code,Customer Name,Item Code,Qty,UOM,Unit Price,Line Amount
2026-12-09,INV-1,C01,ALPHA STORE,6801,1,CS,326.31,326.31
''';
        final parsed = TransactionImportService.parseBulkImportBytes(
          bytes: Uint8List.fromList(utf8.encode(csv)),
          fileName: 'no_salesman_col.csv',
          defaultRouteDate: '2026-12-10',
          salesmen: salesmen,
        );

        expect(parsed.buckets, isEmpty);
        expect(parsed.globalErrors.length, 1);
        expect(parsed.globalErrors.first.message, contains('Salesman Code'));
      },
    );
  });
}

