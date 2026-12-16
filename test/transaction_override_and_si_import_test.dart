import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';

SalesmanSiBookletState _makeBookletState({
  String salesmanId = 'salesman_1',
  int start = 1001,
  int end = 1050,
  int next = 1004,
}) {
  final now = DateTime(2026, 12, 16, 8, 0);
  return SalesmanSiBookletState(
    salesmanId: salesmanId,
    companyId: 'COMP1',
    revision: 1,
    booklets: [
      SiBooklet(
        id: 'bk_1',
        startNumber: start,
        endNumber: end,
        padWidth: 6,
        nextNumber: next,
        createdAt: now,
        updatedAt: now,
      ),
    ],
    updatedAt: now,
  );
}

RouteTransaction _makeExistingTx({
  required String id,
  required String routeDate,
  required String invoiceCode,
  required List<String?> pageSis,
  int pageCount = 1,
  double lat = 15.486,
  double lon = 120.967,
}) {
  return RouteTransaction(
    transactionId: id,
    routeDate: routeDate,
    salesRepName: 'GALO TINGSON',
    salesRepCode: 'KNE0016',
    customerName: 'ORIGINAL STORE $invoiceCode',
    customerCode: 'CUST1',
    address: 'CABANATUAN CITY',
    invoiceCode: invoiceCode,
    invoiceDate: '16-Dec-2026 08:30:00 AM',
    items: const [
      InvoiceLineItem(
        sequence: 1,
        pageNo: 1,
        code: '6801',
        description: 'C2 APPLE',
        qty: 2,
        uom: 'CS',
        unitPrice: 300,
        totalAmount: 600,
      ),
    ],
    csQty: 2,
    scQty: 0,
    pcQty: 0,
    totalAmount: 600,
    pageCount: pageCount,
    linesPerPage: 9,
    lat: lat,
    lon: lon,
    capturedAt: DateTime(2026, 12, 16, 8, 30),
    pageSiNumbers: pageSis,
    siRevision: 1,
  );
}

void main() {
  group('TransactionImportService SI override on existing invoices', () {
    test('skips existing invoices by default when overrideExistingSi is false',
        () {
      final existing = [
        _makeExistingTx(
          id: 'tx_1',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-001',
          pageSis: const ['001001'],
        ),
      ];
      final csv = [
        'Invoice Date,Invoice Code,Customer Name,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount,SI No.',
        '2026-12-16,INV-001,STORE A,6801,C2 APPLE,2,CS,300,600,001010',
      ].join('\n');

      final res = TransactionImportService.parseImportBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'test.csv',
        defaultRouteDate: '2026-12-16',
        salesRepName: 'GALO TINGSON',
        salesRepCode: 'KNE0016',
        existingTransactions: existing,
        bookletState: _makeBookletState(),
        overrideExistingSi: false,
      );

      expect(res.readyInvoices, isEmpty);
      expect(res.siOverrides, isEmpty);
      expect(res.skippedDuplicates.length, 1);
      expect(res.errors, isEmpty);
    });

    test('supports minimal 3-column CSV and swap-safe SI renumbering', () {
      final existing = [
        _makeExistingTx(
          id: 'tx_1',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-001',
          pageSis: const ['001001'],
          lat: 15.111,
          lon: 120.222,
        ),
        _makeExistingTx(
          id: 'tx_2',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-002',
          pageSis: const ['001002'],
          lat: 15.333,
          lon: 120.444,
        ),
      ];

      // Swap 001001 <-> 001002 in a single upload with minimal columns
      final csv = [
        'Invoice Date,Invoice Code,SI No.',
        '2026-12-16,INV-001,001002',
        '2026-12-16,INV-002,001001',
      ].join('\n');

      final res = TransactionImportService.parseImportBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'swap.csv',
        defaultRouteDate: '2026-12-16',
        salesRepName: 'GALO TINGSON',
        salesRepCode: 'KNE0016',
        existingTransactions: existing,
        bookletState: _makeBookletState(next: 1003),
        overrideExistingSi: true,
      );

      expect(res.errors, isEmpty);
      expect(res.readyInvoices, isEmpty);
      expect(res.siOverrides.length, 2);
      expect(res.hasActionableChanges, isTrue);

      final ov1 = res.siOverrides.firstWhere(
        (o) => o.originalTransaction.invoiceCode == 'INV-001',
      );
      final ov2 = res.siOverrides.firstWhere(
        (o) => o.originalTransaction.invoiceCode == 'INV-002',
      );
      expect(ov1.updatedTransaction.pageSiNumbers, ['001002']);
      expect(ov2.updatedTransaction.pageSiNumbers, ['001001']);
      // Preserves original GPS and customer details untouched
      expect(ov1.updatedTransaction.lat, 15.111);
      expect(ov1.updatedTransaction.lon, 120.222);
      expect(ov1.updatedTransaction.customerName, 'ORIGINAL STORE INV-001');
      expect(ov1.updatedTransaction.siRevision, 2);
      expect(res.updatedBookletState, isNotNull);
    });

    test('rejects collisions against non-overridden invoices and duplicate file SIs',
        () {
      final existing = [
        _makeExistingTx(
          id: 'tx_1',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-001',
          pageSis: const ['001001'],
        ),
        _makeExistingTx(
          id: 'tx_2',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-002',
          pageSis: const ['001002'],
        ),
        _makeExistingTx(
          id: 'tx_3',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-003',
          pageSis: const ['001003'],
        ),
      ];

      // INV-001 tries to steal INV-003's SI (not overridden) -> error
      // INV-002 moves cleanly to unused 001010 -> succeeds
      final csv = [
        'Invoice Date,Invoice Code,SI No.',
        '2026-12-16,INV-001,001003',
        '2026-12-16,INV-002,001010',
      ].join('\n');

      final res = TransactionImportService.parseImportBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'collision.csv',
        defaultRouteDate: '2026-12-16',
        salesRepName: 'GALO TINGSON',
        salesRepCode: 'KNE0016',
        existingTransactions: existing,
        bookletState: _makeBookletState(next: 1004),
        overrideExistingSi: true,
      );

      expect(res.errors.length, 1);
      expect(res.errors.first.invoiceCode, 'INV-001');
      expect(res.siOverrides.length, 1);
      expect(res.siOverrides.first.originalTransaction.invoiceCode, 'INV-002');
      expect(res.siOverrides.first.updatedTransaction.pageSiNumbers, ['001010']);
    });

    test('bulk multi-salesman import supports SI overrides alongside new invoices',
        () {
      final salesman = AppUser(
        uid: 'u1',
        email: 'kne0016@kenea.com',
        name: 'Galo Tingson',
        role: UserRole.salesman,
        active: true,
        logoutRequestPending: false,
        logoutRequestApproved: false,
        companyId: 'COMP1',
        salesmanRefCode: 'KNE0016',
      );
      final existing = [
        _makeExistingTx(
          id: 'tx_1',
          routeDate: '2026-12-16',
          invoiceCode: 'INV-001',
          pageSis: const ['001001'],
        ),
      ];

      final csv = [
        'Salesman Code,Invoice Date,Invoice Code,Customer Name,Item Code,Item Description,Qty,UOM,Unit Price,Line Amount,SI No.',
        'KNE0016,2026-12-16,INV-001,ORIGINAL STORE INV-001,6801,C2 APPLE,2,CS,300,600,001005',
        'KNE0016,2026-12-16,INV-NEW,NEW STORE,6801,C2 APPLE,1,CS,300,300,001006',
      ].join('\n');

      final bulkRes = TransactionImportService.parseBulkImportBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        fileName: 'bulk.csv',
        defaultRouteDate: '2026-12-16',
        salesmen: [salesman],
        existingTransactionsBySalesman: {'u1': existing},
        bookletStatesBySalesman: {'u1': _makeBookletState(salesmanId: 'u1', next: 1002)},
        overrideExistingSi: true,
      );

      expect(bulkRes.totalErrors, 0);
      expect(bulkRes.totalSiOverrides, 1);
      expect(bulkRes.totalReadyInvoices, 1);
      expect(bulkRes.hasActionableChanges, isTrue);
      expect(bulkRes.actionableSalesmanCount, 1);
    });
  });

  group('FirestoreService.applyTransactionOverrideInPlace', () {
    test('updates invoiceCode and attributes in-place by transactionId without duplicating',
        () {
      final tx1 = _makeExistingTx(
        id: 'tx_1',
        routeDate: '2026-12-16',
        invoiceCode: 'OLD-INV-001',
        pageSis: const ['001001'],
      );
      final tx2 = _makeExistingTx(
        id: 'tx_2',
        routeDate: '2026-12-16',
        invoiceCode: 'INV-002',
        pageSis: const ['001002'],
      );
      final rawList = <dynamic>[tx1.toFirestoreMap(), tx2.toFirestoreMap()];

      final editedTx1 = tx1.copyWith(
        invoiceCode: 'FIXED-INV-001',
        customerName: 'CORRECTED STORE NAME',
        totalAmount: 750.0,
      );

      final result = FirestoreService.applyTransactionOverrideInPlace(
        rawList: rawList,
        originalTransaction: tx1,
        updatedTransaction: editedTx1,
        targetRouteId: 'route_abc',
      );

      expect(result.length, 2);
      final parsed = result
          .whereType<Map<String, dynamic>>()
          .map(RouteTransaction.fromMap)
          .toList();
      final updated = parsed.firstWhere((t) => t.transactionId == 'tx_1');
      expect(updated.invoiceCode, 'FIXED-INV-001');
      expect(updated.customerName, 'CORRECTED STORE NAME');
      expect(updated.totalAmount, 750.0);
      expect(parsed.any((t) => t.invoiceCode == 'OLD-INV-001'), isFalse);
    });

    test('throws StateError when overridden invoiceCode collides with another invoice on same route',
        () {
      final tx1 = _makeExistingTx(
        id: 'tx_1',
        routeDate: '2026-12-16',
        invoiceCode: 'INV-001',
        pageSis: const ['001001'],
      );
      final tx2 = _makeExistingTx(
        id: 'tx_2',
        routeDate: '2026-12-16',
        invoiceCode: 'INV-002',
        pageSis: const ['001002'],
      );
      final rawList = <dynamic>[tx1.toFirestoreMap(), tx2.toFirestoreMap()];

      expect(
        () => FirestoreService.applyTransactionOverrideInPlace(
          rawList: rawList,
          originalTransaction: tx1,
          updatedTransaction: tx1.copyWith(invoiceCode: 'inv-002'),
          targetRouteId: 'route_abc',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}

