import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/si_booklet_export_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/sfa_invoice_parser.dart';

RouteTransaction _makeTx({
  required String id,
  required String invoiceCode,
  required int pageCount,
  List<String?> pageSiNumbers = const [],
  List<SiVoidEntry> voidedSiEntries = const [],
  bool siConflict = false,
  String routeDate = '2026-12-02',
}) {
  final items = List.generate(
    pageCount * 9,
    (i) => InvoiceLineItem(
      sequence: i + 1,
      pageNo: (i ~/ 9) + 1,
      code: 'ITEM${i + 1}',
      description: 'Test Item ${i + 1}',
      qty: 1,
      uom: 'PC',
      unitPrice: 10.0,
      totalAmount: 10.0,
    ),
  );
  return RouteTransaction(
    transactionId: id,
    routeDate: routeDate,
    salesRepName: 'Rep One',
    salesRepCode: 'R01',
    customerName: 'Store $invoiceCode',
    customerCode: 'C01',
    address: 'Manila',
    invoiceCode: invoiceCode,
    invoiceDate: '02-Dec-2026 09:00:00 AM',
    items: items,
    csQty: 0,
    scQty: 0,
    pcQty: items.length.toDouble(),
    totalAmount: items.length * 10.0,
    pageCount: pageCount,
    lat: 14.5,
    lon: 121.0,
    capturedAt: DateTime(2026, 12, 2, 9, 0),
    pageSiNumbers: pageSiNumbers,
    voidedSiEntries: voidedSiEntries,
    siConflict: siConflict,
  );
}

void main() {
  group('Item Masterdata & Invoice Description Lookup', () {
    test('parses CSV with header, quoted commas, duplicates, and skipped rows', () {
      const csv = 'Item Code,Item Description\r\n'
          '00101,"CORNED BEEF 150G, EASY OPEN"\r\n'
          '00102,SARDINES TOMATO 155G\r\n'
          '00101,"CORNED BEEF 150G, UPDATED"\r\n'
          'ONLYCODE,\r\n'
          ' , \r\n';
      final parsed = ItemMasterdata.parseFileBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'items.csv',
      );

      expect(parsed.headerSkipped, isTrue);
      expect(parsed.items.length, 2);
      expect(parsed.duplicateCodesReplaced, 1);
      expect(parsed.skippedRows, 1);

      final master = ItemMasterdata(
        companyId: 'COMP1',
        version: 1,
        updatedAt: DateTime(2026, 12, 2),
        items: parsed.items,
      );
      final lookup = master.toLookupMap();
      expect(
        ItemMasterdata.resolveDescription('00101', lookup),
        'CORNED BEEF 150G, UPDATED',
      );
      // Numeric fallback strips leading zeros cleanly
      expect(
        ItemMasterdata.resolveDescription('101', lookup),
        'CORNED BEEF 150G, UPDATED',
      );
      expect(
        ItemMasterdata.resolveDescription('00102', lookup),
        'SARDINES TOMATO 155G',
      );
    });

    test('parses generated .xlsx template round-trip', () {
      final templateBytes = ItemMasterdata.buildTemplateWorkbookBytes();
      final parsed = ItemMasterdata.parseFileBytes(
        bytes: Uint8List.fromList(templateBytes),
        fileName: 'item_masterdata_template.xlsx',
      );
      expect(parsed.headerSkipped, isTrue);
      expect(parsed.items.length, 1);
      expect(parsed.items.first.code, '10001');
      expect(parsed.items.first.description, 'SAMPLE PRODUCT DESCRIPTION 100G X 24');
    });

    test('SfaInvoiceParser overrides matched codes and falls back for unlisted codes', () {
      const rawInvoice = '''
PROFORMA INVOICE
SalesRep Name: JUAN DELA CRUZ
SalesRep Code: REP01
Customer Name: SARI SARI STORE
Customer Code: CUST01
Address: QUEZON CITY
Invoice Code: INV-2026-001
Invoiced Date: 02-Dec-2026 09:30:00 AM
[PDF_TABLE_ROW]\t10001\tGARBLED MIXED DESC FROM NEXT LINE\t2\tCS\t500.00\t1,000.00
[PDF_TABLE_ROW]\t99999\tUNLISTED NEW ITEM 50G\t1\tPC\t25.00\t25.00
Vatable Sales = 915.18
12% VAT = 109.82
Grand total = 1,025.00
''';

      final master = ItemMasterdata(
        companyId: 'COMP1',
        version: 2,
        updatedAt: DateTime(2026, 12, 2),
        items: const [
          ItemMasterEntry(
            code: '10001',
            description: 'CLEAN MASTERDATA ITEM DESCRIPTION',
          ),
        ],
      );

      final parsed = SfaInvoiceParser.parse(
        rawText: rawInvoice,
        itemMasterLookup: master.toLookupMap(),
      );

      expect(parsed.transaction.items.length, 2);
      expect(
        parsed.transaction.items[0].description,
        'CLEAN MASTERDATA ITEM DESCRIPTION',
      );
      expect(
        parsed.transaction.items[1].description,
        'UNLISTED NEW ITEM 50G',
      );
    });
  });

  group('SI Overwrite (Remove SI & Manual Adjust)', () {
    SalesmanSiBookletState makeState({
      int nextNumber = 1010,
      List<int> releasedNumbers = const [],
      List<SiBookletSubRange> subRanges = const [],
      List<SiVoidEntry> recentVoids = const [],
    }) {
      return SalesmanSiBookletState(
        salesmanId: 's1',
        companyId: 'c1',
        revision: 1,
        booklets: [
          SiBooklet(
            id: 'b1',
            startNumber: 1001,
            endNumber: 1050,
            padWidth: 7,
            nextNumber: nextNumber,
            releasedNumbers: releasedNumbers,
            subRanges: subRanges,
            createdAt: DateTime(2026, 12, 1),
          ),
        ],
        recentVoids: recentVoids,
        updatedAt: DateTime(2026, 12, 2),
      );
    }

    test('Remove SI rolls back nextNumber for tail transaction and keeps voids intact', () {
      final voidEntry = SiVoidEntry(
        siNumber: '0001007',
        numericValue: 1007,
        bookletId: 'b1',
        pageNo: 1,
        transactionId: 'tx2',
        invoiceCode: 'INV2',
        voidedAt: DateTime(2026, 12, 2, 10, 0),
      );
      final state = makeState(nextNumber: 1010, recentVoids: [voidEntry]);
      final tx = _makeTx(
        id: 'tx2',
        invoiceCode: 'INV2',
        pageCount: 2,
        pageSiNumbers: ['0001008', '0001009'],
        voidedSiEntries: [voidEntry],
        siConflict: true,
      );

      final res = SiSeriesEngine.removeSiFromTransaction(
        state: state,
        transaction: tx,
      );

      expect(res.updatedTransaction.pageSiNumbers, [null, null]);
      expect(res.updatedTransaction.hasAnySiAssigned, isFalse);
      expect(res.updatedTransaction.siConflict, isFalse);
      expect(res.updatedTransaction.voidedSiEntries.length, 1);
      expect(res.releasedSiNumbers, ['0001008', '0001009']);
      // Tail compacted back from 1010 -> 1008
      expect(res.updatedState.booklets.first.nextNumber, 1008);
      expect(res.updatedState.booklets.first.releasedNumbers, isEmpty);
    });

    test('Remove SI on mid-sequence transaction adds to releasedNumbers without moving nextNumber', () {
      final state = makeState(nextNumber: 1010);
      final tx = _makeTx(
        id: 'tx1',
        invoiceCode: 'INV1',
        pageCount: 2,
        pageSiNumbers: ['0001003', '0001004'],
      );

      final res = SiSeriesEngine.removeSiFromTransaction(
        state: state,
        transaction: tx,
      );

      expect(res.updatedState.booklets.first.nextNumber, 1010);
      expect(res.updatedState.booklets.first.releasedNumbers, [1003, 1004]);

      // Salesman live allocation still pulls 0001010 (does NOT jump backwards)
      final nextAlloc = SiSeriesEngine.allocatePages(res.updatedState, 1);
      expect(nextAlloc.pageSiNumbers, ['0001010']);
    });

    test('Manual Adjust consumes released gap, handles jumping ahead, and blocks voided/used SIs', () {
      final voidEntry = SiVoidEntry(
        siNumber: '0001005',
        numericValue: 1005,
        bookletId: 'b1',
        pageNo: 1,
        transactionId: 'tx_other',
        invoiceCode: 'INV_OTHER',
        voidedAt: DateTime(2026, 12, 2, 10, 0),
      );
      final state = makeState(
        nextNumber: 1010,
        releasedNumbers: [1003, 1004],
        recentVoids: [voidEntry],
      );
      final otherTx = _makeTx(
        id: 'tx_other',
        invoiceCode: 'INV_OTHER',
        pageCount: 1,
        pageSiNumbers: ['0001006'],
        voidedSiEntries: [voidEntry],
      );
      final targetTx = _makeTx(
        id: 'tx_target',
        invoiceCode: 'INV_TARGET',
        pageCount: 2,
        pageSiNumbers: [null, null],
      );

      // Blocked: voided SI 0001005
      expect(
        () => SiSeriesEngine.adjustTransactionSiManually(
          state: state,
          transaction: targetTx,
          newPageSiNumbers: ['0001005', '0001010'],
          allSalesmanTransactions: [otherTx, targetTx],
        ),
        throwsStateError,
      );

      // Blocked: already used SI 0001006
      expect(
        () => SiSeriesEngine.adjustTransactionSiManually(
          state: state,
          transaction: targetTx,
          newPageSiNumbers: ['0001006', '0001010'],
          allSalesmanTransactions: [otherTx, targetTx],
        ),
        throwsStateError,
      );

      // Valid: page 1 takes released gap 0001003, page 2 jumps to 0001012 (recording 1010, 1011 as released)
      final adjusted = SiSeriesEngine.adjustTransactionSiManually(
        state: state,
        transaction: targetTx,
        newPageSiNumbers: ['0001003', '0001012'],
        allSalesmanTransactions: [otherTx, targetTx],
      );

      expect(adjusted.updatedTransaction.pageSiNumbers, ['0001003', '0001012']);
      final b = adjusted.updatedState.booklets.first;
      expect(b.nextNumber, 1013);
      expect(b.releasedNumbers, [1004, 1010, 1011]);
    });
  });

  group('Booklet Release, Retrieval, Re-Release & Sub-Ranges', () {
    test('Retrieve pauses live allocation and Re-Release resumes from nextNumber', () {
      final initialState = SalesmanSiBookletState(
        salesmanId: 's1',
        companyId: 'c1',
        revision: 1,
        booklets: [
          SiBooklet(
            id: 'b1',
            startNumber: 1001,
            endNumber: 1050,
            padWidth: 7,
            nextNumber: 1011, // used 1001..1010
            subRanges: [
              SiBookletSubRange(
                id: 'sr1',
                startNumber: 1001,
                releasedDate: DateTime(2026, 12, 1),
              ),
            ],
            createdAt: DateTime(2026, 12, 1),
          ),
        ],
        updatedAt: DateTime(2026, 12, 1),
      );

      // Retrieve on Dec 2, overriding end to 1015 (offline paper usage)
      final retrieved = SiSeriesEngine.recordBookletRetrieval(
        state: initialState,
        bookletId: 'b1',
        retrievalDate: DateTime(2026, 12, 2),
        customEndNumber: 1015,
        newSubRangeId: 'sr_fallback',
      );

      final bRet = retrieved.booklets.first;
      expect(bRet.isRetrieved, isTrue);
      expect(bRet.canAutoAllocate, isFalse);
      expect(bRet.nextNumber, 1016);
      expect(bRet.subRanges.length, 1);
      expect(bRet.subRanges.first.endNumber, 1015);
      expect(bRet.subRanges.first.usedPagesCount(bRet.nextNumber, bRet.endNumber), 15);

      // Live salesman allocation skips retrieved booklet!
      final pausedAlloc = SiSeriesEngine.allocatePages(retrieved, 1);
      expect(pausedAlloc.exhausted, isTrue);
      expect(pausedAlloc.pageSiNumbers, [null]);

      // Re-Release on Dec 4 opens Cycle 2 starting at 1016
      final reReleased = SiSeriesEngine.recordBookletReRelease(
        state: retrieved,
        bookletId: 'b1',
        reReleaseDate: DateTime(2026, 12, 4),
        newSubRangeId: 'sr2',
      );

      final bRe = reReleased.booklets.first;
      expect(bRe.isRetrieved, isFalse);
      expect(bRe.canAutoAllocate, isTrue);
      expect(bRe.subRanges.length, 2);
      expect(bRe.subRanges.last.startNumber, 1016);
      expect(bRe.subRanges.last.isOpen, isTrue);

      final resumedAlloc = SiSeriesEngine.allocatePages(reReleased, 2);
      expect(resumedAlloc.exhausted, isFalse);
      expect(resumedAlloc.pageSiNumbers, ['0001016', '0001017']);
    });
  });

  group('SI Booklet Excel Export (3 Sheets)', () {
    test('builds Sub-Ranges, Booklet Summary, and Voided SIs sheets with date filtering', () {
      final salesman = AppUser(
        uid: 's1',
        email: 'rep@test.com',
        name: 'Juan Dela Cruz',
        role: UserRole.salesman,
        companyId: 'c1',
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
      );
      final state = SalesmanSiBookletState(
        salesmanId: 's1',
        companyId: 'c1',
        revision: 3,
        booklets: [
          SiBooklet(
            id: 'b1',
            startNumber: 1001,
            endNumber: 1050,
            padWidth: 7,
            nextNumber: 1020,
            releasedNumbers: [1005],
            subRanges: [
              SiBookletSubRange(
                id: 'sr1',
                startNumber: 1001,
                endNumber: 1015,
                releasedDate: DateTime(2026, 12, 1),
                retrievedDate: DateTime(2026, 12, 2),
                releasedByName: 'Encoder A',
                retrievedByName: 'Encoder A',
              ),
              SiBookletSubRange(
                id: 'sr2',
                startNumber: 1016,
                releasedDate: DateTime(2026, 12, 4),
                releasedByName: 'Encoder A',
              ),
            ],
            createdAt: DateTime(2026, 12, 1),
          ),
        ],
        recentVoids: [
          SiVoidEntry(
            siNumber: '0001008',
            numericValue: 1008,
            bookletId: 'b1',
            pageNo: 1,
            invoiceCode: 'INV-8',
            reason: 'Torn sheet',
            voidedAt: DateTime(2026, 12, 2, 11, 0),
            voidedByName: 'Juan Dela Cruz',
            voidedByRole: 'salesman',
          ),
        ],
        updatedAt: DateTime(2026, 12, 4),
      );

      final service = SiBookletExportService();
      final built = service.buildWorkbook(
        records: [SalesmanSiBookletExportRecord(salesman: salesman, state: state)],
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 5),
      );

      expect(built.subRangeCount, 2);
      expect(built.bookletCount, 1);
      expect(built.voidCount, 1);

      final decoded = Excel.decodeBytes(built.bytes);
      expect(decoded.tables.keys, containsAll(['Sub-Ranges', 'Booklet Summary', 'Voided SIs']));
      expect(decoded.tables['Sub-Ranges']!.rows.length, 3); // header + 2 cycles
      expect(decoded.tables['Booklet Summary']!.rows.length, 2); // header + 1 booklet
      expect(decoded.tables['Voided SIs']!.rows.length, 2); // header + 1 void
    });
  });

  group('Bulk Edit SI Re-Sequencing (Oldest -> Newest)', () {
    test('re-sequences oldest-to-newest across booklets with per-tx voids and skip', () {
      final state = SalesmanSiBookletState(
        salesmanId: 's1',
        companyId: 'c1',
        revision: 1,
        booklets: [
          SiBooklet(
            id: 'b1',
            startNumber: 1001,
            endNumber: 1004,
            padWidth: 7,
            nextNumber: 1005, // 1001..1004 previously used
            createdAt: DateTime(2026, 12, 1),
          ),
          SiBooklet(
            id: 'b2',
            startNumber: 2001,
            endNumber: 2050,
            padWidth: 7,
            nextNumber: 2001,
            createdAt: DateTime(2026, 12, 1),
          ),
        ],
        updatedAt: DateTime(2026, 12, 2),
      );

      // Passed out of order intentionally to verify oldest-first sorting.
      final txNewest = _makeTx(
        id: 'tx3',
        invoiceCode: 'INV3',
        pageCount: 1,
        pageSiNumbers: ['0001004'],
      ).copyWith(capturedAt: DateTime(2026, 12, 2, 11, 0));

      final txOldest = _makeTx(
        id: 'tx1',
        invoiceCode: 'INV1',
        pageCount: 1,
        pageSiNumbers: ['0001001'],
      ).copyWith(capturedAt: DateTime(2026, 12, 2, 8, 30));

      final txMiddle = _makeTx(
        id: 'tx2',
        invoiceCode: 'INV2',
        pageCount: 2,
        pageSiNumbers: ['0001002', '0001003'],
      ).copyWith(capturedAt: DateTime(2026, 12, 2, 9, 45));

      // Add a void on tx2 Page 1 -> should void 0001002, shift tx2 to 0001003 & 0001004,
      // and roll tx3 cleanly over into booklet 2 (0002001)!
      final preview = SiSeriesEngine.previewBulkReSequence(
        state: state,
        batchTransactions: [txNewest, txOldest, txMiddle],
        allSalesmanTransactions: [txNewest, txOldest, txMiddle],
        startingSiNumeric: 1001,
        voidsByTransactionId: {
          'tx2': [
            const BulkVoidSpec(
              id: 'v1',
              pageNo: 1,
              reason: 'Torn sheet',
            ),
          ],
        },
        actorUid: 'enc1',
        actorName: 'Encoder One',
      );

      expect(preview.rows.map((r) => r.before.transactionId).toList(), ['tx1', 'tx2', 'tx3']);
      expect(preview.rows[0].after.pageSiNumbers, ['0001001']);
      expect(preview.rows[0].hasChanged, isFalse);

      expect(preview.rows[1].after.pageSiNumbers, ['0001003', '0001004']);
      expect(preview.rows[1].after.voidedSiEntries.length, 1);
      expect(preview.rows[1].after.voidedSiEntries.first.siNumber, '0001002');
      expect(preview.rows[1].after.voidedSiEntries.first.reason, 'Torn sheet');

      expect(preview.rows[2].after.pageSiNumbers, ['0002001']);
      expect(preview.changedTransactionsCount, 2);
      expect(preview.totalVoidsCount, 1);
      expect(preview.updatedState.booklets[1].nextNumber, 2002);

      // Now skip tx2 and keep starting SI 1001 -> tx1=1001, tx2=null, tx3=1002;
      // 1003 & 1004 roll nextNumber back to 1003!
      final skippedPreview = SiSeriesEngine.previewBulkReSequence(
        state: state,
        batchTransactions: [txNewest, txOldest, txMiddle],
        allSalesmanTransactions: [txNewest, txOldest, txMiddle],
        startingSiNumeric: 1001,
        skippedTransactionIds: {'tx2'},
      );
      expect(skippedPreview.rows[0].after.pageSiNumbers, ['0001001']);
      expect(skippedPreview.rows[1].after.pageSiNumbers, [null, null]);
      expect(skippedPreview.rows[2].after.pageSiNumbers, ['0001002']);
      expect(skippedPreview.updatedState.booklets[0].nextNumber, 1003);
      expect(skippedPreview.updatedState.booklets[0].releasedNumbers, isEmpty);
    });
  });
}

