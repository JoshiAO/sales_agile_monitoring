import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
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
}

