import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/excel_si_editor_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/widgets/salesman_call_booklet_card.dart';
import 'package:compact_sales_monitoring/widgets/salesman_si_wheel_overlay.dart';

SalesmanSiBookletState _makeBooklets({
  int revision = 3,
  int start = 1001,
  int end = 1050,
  int next = 1001,
  List<int> released = const [],
  bool retrieved = false,
  bool hasPendingSync = false,
}) {
  final now = DateTime(2026, 12, 17, 8, 0);
  return SalesmanSiBookletState(
    salesmanId: 's1',
    companyId: 'COMP1',
    revision: revision,
    hasPendingSync: hasPendingSync,
    booklets: [
      SiBooklet(
        id: 'bk_1',
        startNumber: start,
        endNumber: end,
        padWidth: 6,
        nextNumber: next,
        releasedNumbers: released,
        subRanges: retrieved
            ? [
                SiBookletSubRange(
                  id: 'sr_1',
                  startNumber: start,
                  endNumber: next > start ? next - 1 : null,
                  releasedDate: now.subtract(const Duration(days: 5)),
                  retrievedDate: now.subtract(const Duration(days: 1)),
                ),
              ]
            : const [],
        createdAt: now,
        updatedAt: now,
      ),
    ],
    updatedAt: now,
  );
}

RouteTransaction _makeTx({
  required String id,
  String routeDate = '2026-12-17',
  required String invoiceCode,
  int pageCount = 1,
  List<String?> pageSis = const [],
  bool uploaded = true,
  bool siConflict = false,
}) {
  return RouteTransaction(
    transactionId: id,
    routeDate: routeDate,
    salesRepName: 'GALO TINGSON',
    salesRepCode: 'KNE0016',
    customerName: 'STORE $invoiceCode',
    customerCode: 'C1',
    address: 'CABANATUAN',
    invoiceCode: invoiceCode,
    invoiceDate: '17-Dec-2026 09:00:00 AM',
    items: const [
      InvoiceLineItem(
        sequence: 1,
        pageNo: 1,
        code: '6801',
        description: 'C2 APPLE',
        qty: 1,
        uom: 'CS',
        unitPrice: 300,
        totalAmount: 300,
      ),
    ],
    csQty: 1,
    scQty: 0,
    pcQty: 0,
    totalAmount: 300,
    pageCount: pageCount,
    linesPerPage: 9,
    lat: 15.48,
    lon: 120.96,
    capturedAt: DateTime(2026, 12, 17, 9, 0),
    pageSiNumbers: pageSis,
    siConflict: siConflict,
    uploadStatus: uploaded
        ? TransactionUploadStatus.uploaded
        : TransactionUploadStatus.pending,
  );
}

void main() {
  group('SiSeriesEngine salesman wheel assignment & sync reconciliation', () {
    test(
        'assignTransactionSiAsSalesman preserves revision, records skipped gaps, and flags needsRemoteUpdate',
        () {
      final state = _makeBooklets(revision: 4, next: 1005);
      final tx = _makeTx(id: 'tx_1', invoiceCode: 'INV-1', uploaded: true);

      // Jump ahead from 1005 to 1007 -> 1005 & 1006 recorded as skipped/released
      final res = SiSeriesEngine.assignTransactionSiAsSalesman(
        state: state,
        transaction: tx,
        newPageSiNumbers: const ['001007'],
        allSalesmanTransactions: [tx],
      );

      expect(res.updatedState.revision, 4); // preserved for Firestore rules!
      expect(res.updatedState.hasPendingSync, isTrue);
      expect(res.updatedTransaction.pageSiNumbers, ['001007']);
      expect(res.updatedTransaction.needsRemoteUpdate, isTrue);
      expect(res.updatedState.booklets.first.nextNumber, 1008);
      expect(res.updatedState.booklets.first.releasedNumbers, [1005, 1006]);
    });

    test('assignTransactionSiAsSalesman blocks picking from retrieved booklet', () {
      final state = _makeBooklets(next: 1005, retrieved: true);
      final tx = _makeTx(id: 'tx_1', invoiceCode: 'INV-1');

      expect(
        () => SiSeriesEngine.assignTransactionSiAsSalesman(
          state: state,
          transaction: tx,
          newPageSiNumbers: const ['001005'],
          allSalesmanTransactions: [tx],
        ),
        throwsA(isA<StateError>()),
      );
    });

    test(
        'reconcileBookletStates preserves local releasedNumbers & Change-SI rollback when same revision with pending sync',
        () {
      final remote = _makeBooklets(
        revision: 3,
        next: 1008,
        released: const [1005],
      );
      // Local salesman changed SI from 1007 -> 1005 (rolled nextNumber back to 1007 and consumed 1005)
      final local = _makeBooklets(
        revision: 3,
        next: 1007,
        released: const [1006],
        hasPendingSync: true,
      );

      final merged = SiSeriesEngine.reconcileBookletStates(
        local: local,
        remote: remote,
      );
      expect(merged.booklets.first.nextNumber, 1007);
      expect(merged.booklets.first.releasedNumbers, [1006]);
      expect(merged.hasPendingSync, isTrue);

      // When Encoder bumps revision remotely -> remote wins cleanly
      final encoderRemote = _makeBooklets(revision: 4, next: 1010, released: const []);
      final adopted = SiSeriesEngine.reconcileBookletStates(
        local: local,
        remote: encoderRemote,
      );
      expect(adopted.revision, 4);
      expect(adopted.booklets.first.nextNumber, 1010);
      expect(adopted.booklets.first.releasedNumbers, isEmpty);
      expect(adopted.hasPendingSync, isFalse);
    });

    test('computeEncoderSiAudit flags missing SI, duplicate/conflict SI, and skipped gaps',
        () {
      final txs = [
        _makeTx(id: 't1', invoiceCode: 'INV-1', pageSis: const []),
        _makeTx(id: 't2', invoiceCode: 'INV-2', pageSis: const ['001002']),
        _makeTx(id: 't3', invoiceCode: 'INV-3', pageSis: const ['001002']),
      ];
      final booklets = _makeBooklets(next: 1006, released: const [1001, 1004]);

      final audit = SiSeriesEngine.computeEncoderSiAudit(
        transactions: txs,
        bookletState: booklets,
      );

      expect(audit.missingSiTxIds, {'t1'});
      expect(audit.conflictTxIds, {'t2', 't3'});
      expect(audit.totalSkippedGaps, 2);
      expect(audit.skippedGapGroups.first.skippedNumbers, ['001001', '001004']);
      expect(audit.hasAnyIssues, isTrue);
    });
  });

  group('ExcelSiEditorService (Single & Ranged Date SI Editing)', () {
    test('builds styled .xlsx worksheet and parses swap-safe ranged-date edits + CLEAR',
        () {
      final tx1 = _makeTx(
        id: 't1',
        routeDate: '2026-12-15',
        invoiceCode: 'INV-A',
        pageSis: const ['001001'],
      );
      final tx2 = _makeTx(
        id: 't2',
        routeDate: '2026-12-16',
        invoiceCode: 'INV-B',
        pageSis: const ['001002'],
      );
      final tx3 = _makeTx(
        id: 't3',
        routeDate: '2026-12-17',
        invoiceCode: 'INV-C',
        pageSis: const ['001003'],
      );
      final booklets = _makeBooklets(next: 1004);

      final xlsxBytes = ExcelSiEditorService.buildSiEditorWorkbookBytes(
        salesmanLabel: 'Galo Tingson',
        salesmanCode: 'KNE0016',
        dateRangeLabel: 'Dec 15 – Dec 17, 2026',
        transactions: [tx1, tx2, tx3],
        bookletState: booklets,
      );
      expect(xlsxBytes, isNotEmpty);

      // Parse an edited CSV: swap INV-A <-> INV-B, CLEAR INV-C
      final csv = [
        'Invoice Date,Invoice Code,Customer Name,Pages,Current SI No.,New SI No.,Total Sales',
        '2026-12-15,INV-A,STORE INV-A,1,001001,001002,300',
        '2026-12-16,INV-B,STORE INV-B,1,001002,001001,300',
        '2026-12-17,INV-C,STORE INV-C,1,001003,CLEAR,300',
      ].join('\n');

      final res = ExcelSiEditorService.parseSiEditorBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'edited.csv',
        scopedTransactions: [tx1, tx2, tx3],
        allSalesmanTransactions: [tx1, tx2, tx3],
        bookletState: booklets,
      );

      expect(res.errors, isEmpty);
      expect(res.updatedCount, 2);
      expect(res.clearedCount, 1);
      expect(res.unchangedCount, 0);
      expect(
        res.changes
            .firstWhere((c) => c.originalTransaction.invoiceCode == 'INV-A')
            .updatedTransaction
            .pageSiNumbers,
        ['001002'],
      );
      expect(
        res.changes
            .firstWhere((c) => c.originalTransaction.invoiceCode == 'INV-B')
            .updatedTransaction
            .pageSiNumbers,
        ['001001'],
      );
      expect(
        res.changes
            .firstWhere((c) => c.originalTransaction.invoiceCode == 'INV-C')
            .isRemoval,
        isTrue,
      );
    });
  });

  group('Mobile SI Wheel & Call Page Booklet Card Widgets', () {
    testWidgets('SalesmanSiWheelOverlay confirms pre-selected multi-page SI',
        (tester) async {
      List<String?>? confirmed;
      final tx = _makeTx(id: 'tx_mp', invoiceCode: 'INV-MP', pageCount: 2);
      final booklets = _makeBooklets(next: 1005);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                const Center(child: Text('Invoice Behind')),
                SalesmanSiWheelOverlay(
                  transaction: tx,
                  bookletState: booklets,
                  allSalesmanTransactions: [tx],
                  onConfirmSi: (picked) async {
                    confirmed = picked;
                  },
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Set Sales Invoice (SI) Number'), findsOneWidget);
      expect(find.text('Pg 1: 001005'), findsOneWidget);
      expect(find.text('Pg 2: 001006'), findsOneWidget);

      await tester.tap(find.text('Confirm SI (001005-006)'));
      await tester.pumpAndSettle();

      expect(confirmed, ['001005', '001006']);
    });

    testWidgets('SalesmanSiWheelOverlay shows fallback when no booklets exist',
        (tester) async {
      var continuedUnassigned = false;
      final tx = _makeTx(id: 'tx_1', invoiceCode: 'INV-1');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                SalesmanSiWheelOverlay(
                  transaction: tx,
                  bookletState: SalesmanSiBookletState.empty('s1'),
                  allSalesmanTransactions: [tx],
                  onConfirmSi: (_) async {},
                  onContinueUnassigned: () => continuedUnassigned = true,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('No SI Booklet Synced Yet'), findsOneWidget);
      await tester.tap(find.text('Continue Unassigned'));
      await tester.pump();
      expect(continuedUnassigned, isTrue);
    });

    testWidgets(
        'SalesmanCallBookletCard renders synced-today status and available booklets preview',
        (tester) async {
      final booklets = _makeBooklets(next: 1011, released: const [1005]);
      final now = DateTime.now();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: SalesmanCallBookletCard(
                bookletState: booklets,
                lastSyncedAt: now,
                isLoading: false,
                isSyncing: false,
                onSyncNow: () {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('SI Booklets'), findsOneWidget);
      expect(find.textContaining('Synced Today'), findsOneWidget);
      expect(find.text('001001 – 001050'), findsOneWidget);
      expect(find.text('Next SI: 001011'), findsOneWidget);
      expect(find.text('1 skipped'), findsOneWidget);
    });
  });
}

