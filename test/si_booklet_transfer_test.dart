import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';

RouteTransaction _tx({
  required String id,
  required String date,
  required List<String?> pageSi,
  List<SiVoidEntry> voids = const [],
}) {
  return RouteTransaction(
    transactionId: id,
    routeDate: date,
    salesRepName: 'Salesman A',
    salesRepCode: 'sA',
    customerName: 'Store $id',
    customerCode: 'C1',
    address: 'City',
    invoiceCode: id,
    invoiceDate: '$date 09:00:00 AM',
    items: const [],
    csQty: 1,
    scQty: 0,
    pcQty: 0,
    totalAmount: 100.0,
    pageCount: pageSi.length,
    lat: 0,
    lon: 0,
    capturedAt: DateTime(2026, 12, 4, 9, 0),
    pageSiNumbers: pageSi,
    voidedSiEntries: voids,
  );
}

void main() {
  final now = DateTime(2026, 12, 4, 14, 0);

  group('SI Booklet Transfer, Custody Handoff & Force-Delete', () {
    test('Direct transfer of unused booklet moves full range and bumps revisions', () {
      final sourceState = SalesmanSiBookletState(
        salesmanId: 'sA',
        companyId: 'COMP1',
        revision: 2,
        updatedAt: now,
        booklets: [
          SiBooklet(
            id: 'b1',
            startNumber: 168801,
            endNumber: 168850,
            padWidth: 6,
            nextNumber: 168801,
            createdAt: now,
          ),
        ],
      );
      final targetState = SalesmanSiBookletState.empty('sB', companyId: 'COMP1');

      final res = SiSeriesEngine.planBookletTransfer(
        sourceState: sourceState,
        targetState: targetState,
        bookletId: 'b1',
        mode: SiBookletTransferMode.fullReassign,
        sourceTransactionsByRouteId: const {},
        sourceSalesmanLabel: 'Salesman A',
        targetSalesmanLabel: 'Salesman B',
        newBookletId: 'b1_moved',
        newSubRangeId: 'sr_moved',
        actorUid: 'enc1',
        actorName: 'Encoder One',
        now: now,
      );

      expect(res.updatedSourceState.booklets, isEmpty);
      expect(res.updatedSourceState.revision, 3);
      expect(res.removedSourceBookletId, 'b1');
      expect(res.strippedTransactions, isEmpty);

      expect(res.updatedTargetState, isNotNull);
      expect(res.updatedTargetState!.revision, 1);
      expect(res.updatedTargetState!.booklets.length, 1);
      expect(res.movedBooklet!.id, 'b1_moved');
      expect(res.movedBooklet!.rangeLabel, '168801 – 168850');
      expect(res.movedBooklet!.nextNumber, 168801);
      expect(res.movedBooklet!.subRanges.single.notes, contains('Reassigned from Salesman A'));
    });

    test(
      'Mode 1 (Full Reassign): strips wrong SIs & voids across dates while preserving pages from other booklets',
      () {
        final wrongBooklet = SiBooklet(
          id: 'b_wrong',
          startNumber: 2001,
          endNumber: 2050,
          padWidth: 4,
          nextNumber: 2004,
          createdAt: now,
        );
        final keepBooklet = SiBooklet(
          id: 'b_keep',
          startNumber: 1001,
          endNumber: 1050,
          padWidth: 4,
          nextNumber: 1002,
          createdAt: now,
        );
        final wrongVoid = SiVoidEntry(
          siNumber: '2002',
          numericValue: 2002,
          bookletId: 'b_wrong',
          pageNo: 1,
          transactionId: 'tx1',
          invoiceCode: 'INV1',
          voidedAt: now,
        );

        final sourceState = SalesmanSiBookletState(
          salesmanId: 'sA',
          companyId: 'COMP1',
          revision: 5,
          updatedAt: now,
          booklets: [keepBooklet, wrongBooklet],
          recentVoids: [wrongVoid],
        );
        final targetState = SalesmanSiBookletState.empty('sB', companyId: 'COMP1');

        final txByRoute = {
          'route_dec3': [
            // Mixed 2-page tx: page 1 from b_keep (1001), page 2 from b_wrong (2001) + void 2002
            _tx(
              id: 'tx1',
              date: '2026-12-03',
              pageSi: ['1001', '2001'],
              voids: [wrongVoid],
            ),
          ],
          'route_dec4': [
            _tx(id: 'tx2', date: '2026-12-04', pageSi: ['2003']),
          ],
        };

        final res = SiSeriesEngine.planBookletTransfer(
          sourceState: sourceState,
          targetState: targetState,
          bookletId: 'b_wrong',
          mode: SiBookletTransferMode.fullReassign,
          sourceTransactionsByRouteId: txByRoute,
          sourceSalesmanLabel: 'Salesman A',
          targetSalesmanLabel: 'Salesman B',
          newBookletId: 'b_new',
          newSubRangeId: 'sr_new',
          now: now,
        );

        expect(res.updatedSourceState.booklets.map((b) => b.id), ['b_keep']);
        expect(res.updatedSourceState.recentVoids, isEmpty);
        expect(res.strippedTransactions.length, 2);

        // tx1 keeps 1001 from b_keep, clears 2001 & void 2002
        final s1 = res.strippedTransactions[0];
        expect(s1.after.pageSiNumbers, ['1001', null]);
        expect(s1.after.voidedSiEntries, isEmpty);
        expect(s1.removedSiNumbers, ['2001']);
        expect(s1.removedVoidedSiNumbers, ['2002']);

        // tx2 clears 2003
        final s2 = res.strippedTransactions[1];
        expect(s2.after.pageSiNumbers, [null]);
        expect(s2.removedSiNumbers, ['2003']);

        // Destination receives completely reset full booklet 2001-2050
        expect(res.movedBooklet!.startNumber, 2001);
        expect(res.movedBooklet!.endNumber, 2050);
        expect(res.movedBooklet!.nextNumber, 2001);
      },
    );

    test(
      'Mode 2 (Remaining Handoff): caps source at lastUsed, keeps source transactions untouched, moves remaining range',
      () {
        final partialBooklet = SiBooklet(
          id: 'b_part',
          startNumber: 168801,
          endNumber: 168850,
          padWidth: 6,
          nextNumber: 168816,
          releasedNumbers: const [168809],
          subRanges: [
            SiBookletSubRange(
              id: 'sr1',
              startNumber: 168801,
              releasedDate: DateTime(2026, 12, 1),
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
        );

        final sourceState = SalesmanSiBookletState(
          salesmanId: 'sA',
          companyId: 'COMP1',
          revision: 3,
          updatedAt: now,
          booklets: [partialBooklet],
        );
        final targetState = SalesmanSiBookletState.empty('sB', companyId: 'COMP1');

        final res = SiSeriesEngine.planBookletTransfer(
          sourceState: sourceState,
          targetState: targetState,
          bookletId: 'b_part',
          mode: SiBookletTransferMode.remainingHandoff,
          sourceTransactionsByRouteId: const {},
          sourceSalesmanLabel: 'Salesman A',
          targetSalesmanLabel: 'Salesman B',
          newBookletId: 'b_target',
          newSubRangeId: 'sr_target',
          transferDate: now,
          now: now,
        );

        expect(res.strippedTransactions, isEmpty);
        expect(res.removedSourceBookletId, isNull);

        // Source booklet capped at 168801-168815, exhausted, sub-range closed, gap 168809 preserved
        final capped = res.cappedSourceBooklet!;
        expect(capped.startNumber, 168801);
        expect(capped.endNumber, 168815);
        expect(capped.nextNumber, 168816);
        expect(capped.isExhausted, isTrue);
        expect(capped.releasedNumbers, [168809]);
        expect(capped.subRanges.last.isRetrieved, isTrue);
        expect(capped.subRanges.last.endNumber, 168815);

        // Target booklet receives remaining 168816-168850 (35 unused pages)
        final moved = res.movedBooklet!;
        expect(moved.startNumber, 168816);
        expect(moved.endNumber, 168850);
        expect(moved.nextNumber, 168816);
        expect(moved.totalPages, 35);
      },
    );

    test(
      'Strip-and-Delete removes used booklet and strips affected SIs for cross-encoder or typo recovery',
      () {
        final typoBooklet = SiBooklet(
          id: 'b_typo',
          startNumber: 5001,
          endNumber: 5050,
          padWidth: 4,
          nextNumber: 5003,
          createdAt: now,
        );
        final sourceState = SalesmanSiBookletState(
          salesmanId: 'sA',
          companyId: 'COMP1',
          revision: 1,
          updatedAt: now,
          booklets: [typoBooklet],
        );

        final res = SiSeriesEngine.planBookletForceDelete(
          sourceState: sourceState,
          bookletId: 'b_typo',
          sourceTransactionsByRouteId: {
            'r1': [
              _tx(id: 'tx1', date: '2026-12-04', pageSi: ['5001', '5002']),
            ],
          },
          now: now,
        );

        expect(res.updatedTargetState, isNull);
        expect(res.removedSourceBookletId, 'b_typo');
        expect(res.updatedSourceState.booklets, isEmpty);
        expect(res.updatedSourceState.revision, 2);
        expect(res.strippedTransactions.length, 1);
        expect(res.strippedTransactions.single.after.pageSiNumbers, [null, null]);
      },
    );
  });
}

