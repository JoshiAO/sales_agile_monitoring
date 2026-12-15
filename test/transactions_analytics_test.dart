import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/customer_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/geo_hierarchy_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/ph_address_parser.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_export_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_pdf_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';
import 'package:compact_sales_monitoring/widgets/analytics_scope_selector_dialog.dart';

void main() {
  group('PhAddressParser', () {
    test('extracts City and Barangay accurately from real SFA addresses', () {
      final a1 = PhAddressParser.parse(
        'ZONE 1 BRGY. CAMPO TINIO CABANATUAN CITY N.E.',
      );
      expect(a1.city, 'Cabanatuan City');
      expect(a1.barangay, 'Campo Tinio');

      final a2 = PhAddressParser.parse(
        'PUROK 2 KALIKID SUR CABANATUAN CITY NUEVA ECIJA',
      );
      expect(a2.city, 'Cabanatuan City');
      expect(a2.barangay, 'Kalikid Sur');

      final a3 = PhAddressParser.parse(
        'DIONISIO S. GARCIA CABANATUAN CITY NUEVA ECIJA',
      );
      expect(a3.city, 'Cabanatuan City');
      expect(a3.barangay, 'Dionisio S Garcia');

      final a4 = PhAddressParser.parse('SAN JOSEF PENARANDA NUEVA ECIJA');
      expect(a4.city, 'Penaranda');
      expect(a4.barangay, 'San Josef');

      final a5 = PhAddressParser.parse(
        'BRGY. SAN GREGORIO, SANTA ROSA, NUEVA ECIJA',
      );
      expect(a5.city, 'Santa Rosa');
      expect(a5.barangay, 'San Gregorio');

      final empty = PhAddressParser.parse('');
      expect(empty.city, 'Unspecified');
      expect(empty.barangay, 'Unspecified');
    });
  });

  group('TransactionsAnalyticsService & Excel Export', () {
    test('Sun..Sat week math matches Calls View (Dec 2026 Week 1 = Nov 29 - Dec 5)', () {
      final dec2026 = DateTime(2026, 12, 1);
      final week1 = TransactionsAnalyticsService.daysInSelectedWeek(dec2026, 1);
      expect(week1.length, 7);
      expect(week1.first, DateTime(2026, 11, 29));
      expect(week1.last, DateTime(2026, 12, 5));
      expect(
        TransactionsAnalyticsService.formatWeekLabel(dec2026, 1),
        'Week 1 (Nov 29 - Dec 5)',
      );
    });

    test(
      'computes KPIs, active-day averages, SI booklets/pages, hotspots, and 3-sheet Excel + PDF export',
      () async {
        final s1 = AppUser(
          uid: 's1',
          email: 'kne0025@kenea.com',
          name: 'Mark Alvin Razon',
          role: UserRole.salesman,
          salesmanClassification: SalesmanClassification.vanExTruck,
          companyId: 'COMP1',
          supervisorId: 'sup1',
          active: true,
          logoutRequestPending: false,
          logoutRequestApproved: false,
        );

        final weekDays = TransactionsAnalyticsService.daysInSelectedWeek(
          DateTime(2026, 12, 1),
          1,
        );

        final tx1 = RouteTransaction(
          transactionId: '2026-12-01_INV1',
          routeDate: '2026-12-01',
          salesRepName: 'Mark Alvin Razon',
          salesRepCode: 'kne0025',
          customerName: 'ALLYSA STORE',
          customerCode: 'C1',
          address: 'PUROK 2 KALIKID SUR CABANATUAN CITY NUEVA ECIJA',
          invoiceCode: 'INV1',
          invoiceDate: '01-Dec-2026 09:00:00 AM',
          items: const [],
          csQty: 2,
          scQty: 0,
          pcQty: 4,
          totalAmount: 1000.0,
          pageCount: 2,
          lat: 15.490,
          lon: 120.970,
          capturedAt: DateTime(2026, 12, 1, 9, 0),
          pageSiNumbers: const ['168801', '168802'],
          voidedSiEntries: [
            SiVoidEntry(
              siNumber: '168800',
              numericValue: 168800,
              bookletId: 'bk1',
              pageNo: 1,
              transactionId: '2026-12-01_INV1',
              invoiceCode: 'INV1',
              voidedAt: DateTime(2026, 12, 1, 8, 55),
            ),
          ],
        );

        final tx2 = RouteTransaction(
          transactionId: '2026-12-01_INV2',
          routeDate: '2026-12-01',
          salesRepName: 'Mark Alvin Razon',
          salesRepCode: 'kne0025',
          customerName: 'MARY JOY STORE',
          customerCode: 'C2',
          address: 'PUROK 3 KALIKID SUR CABANATUAN CITY NUEVA ECIJA',
          invoiceCode: 'INV2',
          invoiceDate: '01-Dec-2026 10:00:00 AM',
          items: const [],
          csQty: 1,
          scQty: 0,
          pcQty: 0,
          totalAmount: 500.0,
          pageCount: 1,
          lat: 15.492,
          lon: 120.972,
          capturedAt: DateTime(2026, 12, 1, 10, 0),
          pageSiNumbers: const ['168803'],
        );

        final tx3 = RouteTransaction(
          transactionId: '2026-12-02_INV3',
          routeDate: '2026-12-02',
          salesRepName: 'Mark Alvin Razon',
          salesRepCode: 'kne0025',
          customerName: 'ALLYSA STORE',
          customerCode: 'C1',
          address: 'SAN JOSEF PENARANDA NUEVA ECIJA',
          invoiceCode: 'INV3',
          invoiceDate: '02-Dec-2026 11:00:00 AM',
          items: const [],
          csQty: 3,
          scQty: 0,
          pcQty: 0,
          totalAmount: 1500.0,
          pageCount: 1,
          lat: 15.350,
          lon: 121.000,
          capturedAt: DateTime(2026, 12, 2, 11, 0),
          pageSiNumbers: const ['168901'],
        );

        final routes = [
          SalesRoute(
            routeId: 'r1',
            salesmanId: 's1',
            supervisorId: 'sup1',
            date: '2026-12-01',
            hasFirstCall: true,
            hasLastCall: true,
            first: RoutePoint(
              lat: 15.49,
              lon: 120.97,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 1, 8, 15),
            ),
            last: RoutePoint(
              lat: 15.49,
              lon: 120.97,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 1, 17, 10),
            ),
            transactions: [tx1, tx2],
          ),
          SalesRoute(
            routeId: 'r2',
            salesmanId: 's1',
            supervisorId: 'sup1',
            date: '2026-12-02',
            hasFirstCall: true,
            hasLastCall: false,
            first: RoutePoint(
              lat: 15.35,
              lon: 121.00,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 2, 8, 30),
            ),
            last: RoutePoint(
              lat: 0,
              lon: 0,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 2, 8, 30),
            ),
            transactions: [tx3],
          ),
        ];

        const targets = [
          AgileTarget(
            salesmanId: 's1',
            supervisorId: 'sup1',
            date: '2026-12-01',
            productiveCallsTarget: 2,
            sttTarget: 1200.0,
          ),
          AgileTarget(
            salesmanId: 's1',
            supervisorId: 'sup1',
            date: '2026-12-02',
            productiveCallsTarget: 2,
            sttTarget: 2000.0,
          ),
        ];

        const registry = CompanySiRegistry(
          companyId: 'COMP1',
          entries: {
            'bk1': SiRegistryEntry(
              bookletId: 'bk1',
              salesmanId: 's1',
              salesmanName: 'Mark Alvin Razon',
              startNumber: 168800,
              endNumber: 168850,
              padWidth: 6,
              nextNumber: 168804,
            ),
            'bk2': SiRegistryEntry(
              bookletId: 'bk2',
              salesmanId: 's1',
              salesmanName: 'Mark Alvin Razon',
              startNumber: 168901,
              endNumber: 168950,
              padWidth: 6,
              nextNumber: 168902,
            ),
          },
        );

        final snap = TransactionsAnalyticsService.compute(
          salesmen: [s1],
          weekDays: weekDays,
          routes: routes,
          targets: targets,
          bookletRegistry: registry,
          scopeTitle: 'Mark Alvin Razon',
          scopeSubtitle: 'kne0025@kenea.com',
          referenceToday: DateTime(2026, 12, 5),
        );

        // KPI checks
        expect(snap.totalWeeklySales, closeTo(3000.0, 0.01));
        expect(snap.activeSellingDays, 2); // Dec 1 & Dec 2
        expect(snap.averageDailySales, closeTo(1500.0, 0.01));
        expect(snap.totalWeeklyCustomers, 3); // 2 on Dec 1 + 1 on Dec 2
        expect(snap.averageDailyCustomers, closeTo(1.5, 0.01));
        expect(snap.totalSiBookletsUsed, 2); // bk1 + bk2
        expect(snap.assignedSiPages, 4); // 168801, 168802, 168803, 168901
        expect(snap.voidedSiPages, 1); // 168800
        expect(snap.totalSiPagesUsed, 5);

        // Highlights & Hotspots
        expect(snap.highestCity?.city, 'Cabanatuan City');
        expect(snap.highestCity?.totalSales, closeTo(1500.0, 0.01));
        expect(snap.highestBarangay?.barangay, 'Kalikid Sur');
        expect(snap.highestBarangay?.productiveCalls, 2);
        expect(snap.highestBarangay?.centroidLat, closeTo(15.491, 0.001));
        expect(snap.highestCustomer?.customerName, 'ALLYSA STORE');
        expect(snap.highestCustomer?.totalSales, closeTo(2500.0, 0.01));
        expect(snap.geoPins.length, 3);

        // Bottom Weekly Grid check
        expect(snap.salesmanRows.length, 1);
        final row = snap.salesmanRows.first;
        expect(row.completedCallDays, 1); // Only Dec 1 had both FC & LC
        expect(row.totalActualStt, closeTo(3000.0, 0.01));
        expect(row.totalTargetStt, closeTo(3200.0, 0.01));
        expect(row.totalActualProdCalls, 3);
        expect(row.totalTargetProdCalls, 4);

        // 3-sheet Excel Export check
        final bytes = TransactionsAnalyticsExportService.buildWorkbookBytes(
          snapshot: snap,
          weekLabel: 'Week 1 (Nov 29 - Dec 5)',
        );
        final workbook = Excel.decodeBytes(bytes);
        expect(
          workbook.tables.keys,
          containsAll(['BI Summary', 'Weekly Grids', 'Barangay Breakdown']),
        );

        // GC-ready PDF Export check
        final pdfBytes = await TransactionsAnalyticsPdfService.buildPdfBytes(
          snapshot: snap,
          weekLabel: 'Week 1 (Nov 29 - Dec 5)',
          companyTag: 'KENEA',
          generatedAt: DateTime(2026, 12, 5, 11, 30),
        );
        expect(pdfBytes.length, greaterThan(1000));
        expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
      },
    );

    test(
      'caps working-day denominator at 6 even when Sunday overtime is recorded',
      () {
        final s1 = AppUser(
          uid: 's1',
          email: 'kne0025@kenea.com',
          name: 'Mark Alvin Razon',
          role: UserRole.salesman,
          salesmanClassification: SalesmanClassification.vanExTruck,
          companyId: 'COMP1',
          supervisorId: 'sup1',
          active: true,
          logoutRequestPending: false,
          logoutRequestApproved: false,
        );

        final weekDays = TransactionsAnalyticsService.daysInSelectedWeek(
          DateTime(2026, 12, 1),
          1,
        );
        // Create 7 consecutive daily routes (Sun Nov 29 .. Sat Dec 5)
        final routes = <SalesRoute>[];
        for (var i = 0; i < 7; i++) {
          final d = weekDays[i];
          final dateKey =
              '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
          routes.add(
            SalesRoute(
              routeId: 'r_$i',
              salesmanId: 's1',
              supervisorId: 'sup1',
              date: dateKey,
              hasFirstCall: true,
              hasLastCall: true,
              first: RoutePoint(
                lat: 15.49,
                lon: 120.97,
                imageUrl: '',
                timestamp: DateTime(d.year, d.month, d.day, 8, 0),
              ),
              last: RoutePoint(
                lat: 15.49,
                lon: 120.97,
                imageUrl: '',
                timestamp: DateTime(d.year, d.month, d.day, 17, 0),
              ),
              transactions: [
                RouteTransaction(
                  transactionId: '${dateKey}_INV$i',
                  routeDate: dateKey,
                  salesRepName: 'Mark Alvin Razon',
                  salesRepCode: 'kne0025',
                  customerName: 'STORE $i',
                  customerCode: 'C$i',
                  address: 'BRGY. KALIKID SUR CABANATUAN CITY',
                  invoiceCode: 'INV$i',
                  invoiceDate: dateKey,
                  totalAmount: 600.0,
                  csQty: 1,
                  scQty: 0,
                  pcQty: 0,
                  pageCount: 1,
                  lat: 15.49,
                  lon: 120.97,
                  items: const [],
                  capturedAt: DateTime(d.year, d.month, d.day, 10, 0),
                ),
              ],
            ),
          );
        }

        final snap = TransactionsAnalyticsService.compute(
          salesmen: [s1],
          weekDays: weekDays,
          routes: routes,
          targets: const [],
          scopeTitle: 'Mark Alvin Razon',
          scopeSubtitle: 'kne0025@kenea.com',
          referenceToday: DateTime(2026, 12, 5),
        );

        expect(snap.activeSellingDays, 7);
        expect(snap.effectiveWorkingDays, 6);
        expect(snap.totalWeeklySales, closeTo(4200.0, 0.01));
        // 4200 / 6 = 700 (not 4200 / 7 = 600)
        expect(snap.averageDailySales, closeTo(700.0, 0.01));
        expect(snap.totalWeeklyCustomers, 7);
        expect(snap.averageDailyCustomers, closeTo(7 / 6, 0.01));
      },
    );

    test(
      'Customer Reference + Geo Hierarchy template round-trips and unifies dirty SFA/manual addresses into City->Barangay->Customer drill-down',
      () {
        // 1. Template round-trip for Customer Reference Data
        final custTemplate = CustomerMasterdata.buildTemplateWorkbookBytes();
        final custParsed = CustomerMasterdata.parseFileBytes(
          bytes: Uint8List.fromList(custTemplate),
          fileName: 'customer_masterdata_template.xlsx',
        );
        expect(custParsed.entries.length, 2);
        expect(custParsed.entries.first.customerCode, 'CUST0001');
        expect(custParsed.entries.first.barangay, 'San Isidro');
        expect(custParsed.entries.first.city, 'Zaragoza');
        expect(custParsed.entries.first.province, 'Nueva Ecija');
        expect(custParsed.entries.first.tin, '123-456-789-000');

        // 2. Template round-trip for Geo Hierarchy Data
        final geoTemplate = GeoHierarchyData.buildTemplateWorkbookBytes();
        final geoParsed = GeoHierarchyData.parseFileBytes(
          bytes: Uint8List.fromList(geoTemplate),
          fileName: 'geo_hierarchy_template.xlsx',
        );
        expect(geoParsed.entries.length, 3);
        expect(geoParsed.entries[1].barangay, 'Soledad');
        expect(geoParsed.entries[1].city, 'Santa Rosa');
        expect(geoParsed.entries[1].zipCode, '3101');

        final customerData = CustomerMasterdata(
          companyId: 'COMP1',
          version: 1,
          updatedAt: DateTime(2026, 12, 5),
          entries: custParsed.entries,
        );
        final geoData = GeoHierarchyData(
          companyId: 'COMP1',
          version: 1,
          updatedAt: DateTime(2026, 12, 5),
          entries: geoParsed.entries,
        );

        final s1 = AppUser(
          uid: 's1',
          email: 'kne0019@kenea.com',
          name: 'Herminigildo Roniel Jr.',
          role: UserRole.salesman,
          salesmanClassification: SalesmanClassification.vanExTruck,
          companyId: 'COMP1',
          supervisorId: 'sup1',
          active: true,
          logoutRequestPending: false,
          logoutRequestApproved: false,
        );

        final weekDays = TransactionsAnalyticsService.daysInSelectedWeek(
          DateTime(2026, 12, 1),
          1,
        );

        // Tx A: Existing customer matched by Customer Code -> resolves straight
        // to San Isidro, Zaragoza (Nueva Ecija) + TIN even if raw address is blank!
        final txExisting = RouteTransaction(
          transactionId: '2026-12-01_INV10',
          routeDate: '2026-12-01',
          salesRepName: 'Herminigildo Roniel Jr.',
          salesRepCode: 'kne0019',
          customerName: 'JENNIE STORE',
          customerCode: 'CUST0001',
          address: 'MESSY RAW ADDRESS',
          invoiceCode: 'INV10',
          invoiceDate: '2026-12-01',
          totalAmount: 4000.0,
          csQty: 2,
          scQty: 0,
          pcQty: 0,
          pageCount: 1,
          lat: 15.44,
          lon: 120.79,
          items: const [],
          capturedAt: DateTime(2026, 12, 1, 9, 0),
        );

        // Tx B: Manual customer with dirty "SITE SOLEDAD SANTA ROSA" address ->
        // Geo Hierarchy normalizes it to canonical "Soledad, Santa Rosa"!
        final txManualDirty = RouteTransaction(
          transactionId: '2026-12-01_INV11',
          routeDate: '2026-12-01',
          salesRepName: 'Herminigildo Roniel Jr.',
          salesRepCode: 'kne0019',
          customerName: 'NEW WALKIN STORE',
          customerCode: 'MANUAL',
          address: 'SITE SOLEDAD SANTA ROSA N.E.',
          invoiceCode: 'INV11',
          invoiceDate: '2026-12-01',
          totalAmount: 2500.0,
          csQty: 1,
          scQty: 0,
          pcQty: 0,
          pageCount: 1,
          lat: 15.42,
          lon: 120.94,
          items: const [],
          capturedAt: DateTime(2026, 12, 1, 10, 0),
        );

        // Tx C: Another manual customer in Soledad, Santa Rosa (via ZIP 3101!)
        final txManualSoledad = RouteTransaction(
          transactionId: '2026-12-01_INV12',
          routeDate: '2026-12-01',
          salesRepName: 'Herminigildo Roniel Jr.',
          salesRepCode: 'kne0019',
          customerName: 'SOLEDAD MINI MART',
          customerCode: '',
          address: 'PUROK 4 SOLEDAD 3101',
          invoiceCode: 'INV12',
          invoiceDate: '2026-12-01',
          totalAmount: 1500.0,
          csQty: 1,
          scQty: 0,
          pcQty: 0,
          pageCount: 1,
          lat: 15.421,
          lon: 120.941,
          items: const [],
          capturedAt: DateTime(2026, 12, 1, 11, 0),
        );

        final route = SalesRoute(
          routeId: 'r_ref',
          salesmanId: 's1',
          supervisorId: 'sup1',
          date: '2026-12-01',
          hasFirstCall: true,
          hasLastCall: true,
          first: RoutePoint(
            lat: 15.44,
            lon: 120.79,
            imageUrl: '',
            timestamp: DateTime(2026, 12, 1, 8, 0),
          ),
          last: RoutePoint(
            lat: 15.42,
            lon: 120.94,
            imageUrl: '',
            timestamp: DateTime(2026, 12, 1, 16, 0),
          ),
          transactions: [txExisting, txManualDirty, txManualSoledad],
        );

        final snap = TransactionsAnalyticsService.compute(
          salesmen: [s1],
          weekDays: weekDays,
          routes: [route],
          targets: const [],
          customerMasterdata: customerData,
          geoHierarchy: geoData,
          scopeTitle: 'Herminigildo Roniel Jr.',
          scopeSubtitle: 'kne0019@kenea.com',
          referenceToday: DateTime(2026, 12, 5),
        );

        // Both Santa Rosa customers unified cleanly into a single "Soledad" barangay!
        final santaRosa = snap.cityRankings.firstWhere(
          (c) => c.city == 'Santa Rosa',
        );
        expect(santaRosa.province, 'Nueva Ecija');
        expect(santaRosa.totalSales, closeTo(4000.0, 0.01));
        expect(santaRosa.barangays.length, 1);
        expect(santaRosa.barangays.first.barangay, 'Soledad');
        expect(santaRosa.barangays.first.customers.length, 2);
        expect(
          santaRosa.barangays.first.customers.map((c) => c.customerName),
          containsAll(['NEW WALKIN STORE', 'SOLEDAD MINI MART']),
        );
        expect(
          santaRosa.barangays.first.customers.first.geoSource,
          AnalyticsGeoSource.geoRef,
        );

        // Existing customer resolved straight from Customer Reference Data with TIN
        final zaragoza = snap.cityRankings.firstWhere(
          (c) => c.city == 'Zaragoza',
        );
        expect(zaragoza.customers.length, 1);
        final jennie = zaragoza.customers.first;
        expect(jennie.customerName, 'JENNIE STORE');
        expect(jennie.customerCode, 'CUST0001');
        expect(jennie.barangay, 'San Isidro');
        expect(jennie.province, 'Nueva Ecija');
        expect(jennie.tin, '123-456-789-000');
        expect(jennie.geoSource, AnalyticsGeoSource.customerRef);
      },
    );

    test(
      'deduplicates identical invoices within a route doc and across duplicate route docs, preferring higher siRevision',
      () {
        final rawOld = RouteTransaction(
          transactionId: '2026-12-02_CBINV1796196324395327',
          routeDate: '2026-12-02',
          salesRepName: 'Galo Tingson',
          salesRepCode: 'kne0016',
          customerName: 'J S STORE SJC',
          customerCode: 'C100',
          address: 'SANTO TOMAS SAN JOSE CITY NUEVA ECIJA',
          invoiceCode: 'CBINV1796196324395327',
          invoiceDate: '2026-12-02',
          totalAmount: 513.18,
          csQty: 0,
          scQty: 1,
          pcQty: 26,
          pageCount: 1,
          lat: 15.79,
          lon: 120.99,
          items: const [],
          capturedAt: DateTime(2026, 12, 2, 15, 25),
          pageSiNumbers: const [],
          siRevision: 0,
        );
        final rawEdited = rawOld.copyWith(
          pageSiNumbers: const ['166345'],
          siRevision: 2,
        );

        // 1. Inside a single Firestore route doc
        final routeFromFirestore = SalesRoute.fromMap(
          {
            'salesmanId': 's_galo',
            'supervisorId': 'sup1',
            'date': '2026-12-02',
            'hasFirstCall': true,
            'hasLastCall': true,
            'first': {
              'lat': 15.79,
              'lon': 120.99,
              'imageUrl': '',
            },
            'last': {
              'lat': 15.79,
              'lon': 120.99,
              'imageUrl': '',
            },
            'transactions': [
              rawOld.toFirestoreMap(),
              rawEdited.toFirestoreMap(),
              rawEdited.toFirestoreMap(),
            ],
          },
          routeId: 'route_galo_1',
        );

        expect(routeFromFirestore.transactions.length, 1);
        expect(routeFromFirestore.rawDuplicateTransactionCount, 2);
        expect(
          routeFromFirestore.transactions.first.pageSiNumbers,
          ['166345'],
        );

        // 2. Across two separate route docs on the same date
        final route2 = SalesRoute(
          routeId: 'route_galo_2',
          salesmanId: 's_galo',
          supervisorId: 'sup1',
          date: '2026-12-02',
          hasFirstCall: false,
          hasLastCall: false,
          first: RoutePoint(
            lat: 0,
            lon: 0,
            imageUrl: '',
            timestamp: DateTime(2026, 12, 2, 15, 25),
          ),
          last: RoutePoint(
            lat: 0,
            lon: 0,
            imageUrl: '',
            timestamp: DateTime(2026, 12, 2, 15, 25),
          ),
          transactions: [rawEdited],
        );

        final galo = AppUser(
          uid: 's_galo',
          email: 'kne0016@kenea.com',
          name: 'Galo Tingson',
          role: UserRole.salesman,
          salesmanClassification: SalesmanClassification.vanExTruck,
          companyId: 'COMP1',
          supervisorId: 'sup1',
          active: true,
          logoutRequestPending: false,
          logoutRequestApproved: false,
        );

        final snap = TransactionsAnalyticsService.compute(
          salesmen: [galo],
          weekDays: TransactionsAnalyticsService.daysInSelectedWeek(
            DateTime(2026, 12, 1),
            1,
          ),
          routes: [routeFromFirestore, route2],
          targets: const [],
          scopeTitle: 'Galo Tingson',
          scopeSubtitle: 'kne0016@kenea.com',
          referenceToday: DateTime(2026, 12, 5),
        );

        expect(snap.totalInvoices, 1);
        expect(snap.totalWeeklySales, closeTo(513.18, 0.01));
        expect(snap.assignedSiPages, 1);
      },
    );

    test(
      'AnalyticsSalesmanQuickStat filters and sorts salesmen accurately for the Selector Modal',
      () {
        AppUser makeRep(String uid, String name) => AppUser(
              uid: uid,
              email: '$uid@kenea.com',
              name: name,
              role: UserRole.salesman,
              salesmanClassification: SalesmanClassification.vanExTruck,
              companyId: 'COMP1',
              supervisorId: 'sup1',
              active: true,
              logoutRequestPending: false,
              logoutRequestApproved: false,
            );

        final stats = [
          AnalyticsSalesmanQuickStat(
            salesman: makeRep('s1', 'Alpha'),
            weeklySales: 15000,
            weeklyTargetStt: 10000, // Hit (>=100%)
            weeklyProdCalls: 12,
            invoiceCount: 14,
          ),
          AnalyticsSalesmanQuickStat(
            salesman: makeRep('s2', 'Beta'),
            weeklySales: 4000,
            weeklyTargetStt: 10000, // Below target
            weeklyProdCalls: 25,
            invoiceCount: 25,
          ),
          AnalyticsSalesmanQuickStat(
            salesman: makeRep('s3', 'Gamma'),
            weeklySales: 0,
            weeklyTargetStt: 5000, // No sales & below target
            weeklyProdCalls: 0,
            invoiceCount: 0,
          ),
        ];

        expect(
          stats
              .where((s) => s.matchesFilter(AnalyticsSalesmanFilter.withSales))
              .map((s) => s.salesman.uid),
          ['s1', 's2'],
        );
        expect(
          stats
              .where(
                (s) => s.matchesFilter(AnalyticsSalesmanFilter.withNoSales),
              )
              .map((s) => s.salesman.uid),
          ['s3'],
        );
        expect(
          stats
              .where(
                (s) => s.matchesFilter(AnalyticsSalesmanFilter.hitSttTarget),
              )
              .map((s) => s.salesman.uid),
          ['s1'],
        );
        expect(
          stats
              .where(
                (s) => s.matchesFilter(AnalyticsSalesmanFilter.belowSttTarget),
              )
              .map((s) => s.salesman.uid),
          ['s2', 's3'],
        );

        final bySalesDesc = List.of(stats)
          ..sort(
            (a, b) => AnalyticsSalesmanQuickStat.compare(
              a,
              b,
              AnalyticsSalesmanSort.salesDesc,
            ),
          );
        expect(bySalesDesc.map((s) => s.salesman.uid), ['s1', 's2', 's3']);

        final bySalesAsc = List.of(stats)
          ..sort(
            (a, b) => AnalyticsSalesmanQuickStat.compare(
              a,
              b,
              AnalyticsSalesmanSort.salesAsc,
            ),
          );
        expect(bySalesAsc.map((s) => s.salesman.uid), ['s3', 's2', 's1']);

        final byProdDesc = List.of(stats)
          ..sort(
            (a, b) => AnalyticsSalesmanQuickStat.compare(
              a,
              b,
              AnalyticsSalesmanSort.prodCallsDesc,
            ),
          );
        expect(byProdDesc.map((s) => s.salesman.uid), ['s2', 's1', 's3']);

        final byProdAsc = List.of(stats)
          ..sort(
            (a, b) => AnalyticsSalesmanQuickStat.compare(
              a,
              b,
              AnalyticsSalesmanSort.prodCallsAsc,
            ),
          );
        expect(byProdAsc.map((s) => s.salesman.uid), ['s3', 's1', 's2']);
      },
    );

    test(
      'Daily single-day Analytics snapshot filters strictly to selected date and exports Daily Excel & PDF',
      () async {
        final sm = AppUser(
          uid: 's_daily',
          email: 'kne0099@kenea.com',
          name: 'Daily Rep',
          role: UserRole.salesman,
          salesmanClassification: SalesmanClassification.vanExTruck,
          companyId: 'COMP1',
          supervisorId: 'sup1',
          active: true,
          logoutRequestPending: false,
          logoutRequestApproved: false,
        );

        final day15 = DateTime(2026, 12, 15);
        final txDay14 = RouteTransaction(
          transactionId: 'tx_14',
          routeDate: '2026-12-14',
          salesRepName: 'Daily Rep',
          salesRepCode: 'KNE0099',
          customerName: 'OLD STORE',
          customerCode: 'C1',
          address: 'BRGY. SAN JOSE, CABANATUAN CITY',
          invoiceCode: 'INV-14',
          invoiceDate: '2026-12-14',
          items: const [],
          csQty: 1,
          scQty: 0,
          pcQty: 0,
          totalAmount: 9999.0,
          pageCount: 1,
          lat: 15.48,
          lon: 120.96,
          capturedAt: DateTime(2026, 12, 14, 10, 0),
        );
        final txDay15 = RouteTransaction(
          transactionId: 'tx_15',
          routeDate: '2026-12-15',
          salesRepName: 'Daily Rep',
          salesRepCode: 'KNE0099',
          customerName: 'TODAY STORE',
          customerCode: 'C2',
          address: 'BRGY. SUCLAYIN, BALER',
          invoiceCode: 'INV-15',
          invoiceDate: '2026-12-15',
          items: const [],
          csQty: 2,
          scQty: 0,
          pcQty: 0,
          totalAmount: 2500.0,
          pageCount: 1,
          lat: 15.76,
          lon: 121.56,
          capturedAt: DateTime(2026, 12, 15, 11, 0),
        );

        final routes = [
          SalesRoute(
            routeId: 'r14',
            salesmanId: 's_daily',
            supervisorId: 'sup1',
            date: '2026-12-14',
            hasFirstCall: true,
            hasLastCall: true,
            first: RoutePoint(
              lat: 15.48,
              lon: 120.96,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 14, 8, 0),
            ),
            last: RoutePoint(
              lat: 15.48,
              lon: 120.96,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 14, 16, 0),
            ),
            transactions: [txDay14],
          ),
          SalesRoute(
            routeId: 'r15',
            salesmanId: 's_daily',
            supervisorId: 'sup1',
            date: '2026-12-15',
            hasFirstCall: true,
            hasLastCall: true,
            first: RoutePoint(
              lat: 15.76,
              lon: 121.56,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 15, 8, 15),
            ),
            last: RoutePoint(
              lat: 15.76,
              lon: 121.56,
              imageUrl: '',
              timestamp: DateTime(2026, 12, 15, 15, 45),
            ),
            transactions: [txDay15],
          ),
        ];

        const targets = [
          AgileTarget(
            salesmanId: 's_daily',
            supervisorId: 'sup1',
            date: '2026-12-15',
            productiveCallsTarget: 4,
            sttTarget: 5000.0,
          ),
        ];

        final snap = TransactionsAnalyticsService.compute(
          salesmen: [sm],
          weekDays: [day15],
          routes: routes,
          targets: targets,
          scopeTitle: 'Daily Rep',
          scopeSubtitle: TransactionsAnalyticsService.formatSingleDayLabel(day15),
          referenceToday: day15,
        );

        expect(snap.isSingleDay, isTrue);
        expect(snap.totalInvoices, 1);
        expect(snap.totalWeeklySales, closeTo(2500.0, 0.01));
        expect(snap.grandSttPct, closeTo(50.0, 0.01));
        expect(snap.grandProdCallsPct, closeTo(25.0, 0.01));

        final dayLabel = TransactionsAnalyticsService.formatSingleDayLabel(day15);
        expect(dayLabel, 'Tue, Dec 15, 2026');

        // Daily Excel export uses "Daily Performance" sheet
        final excelBytes = TransactionsAnalyticsExportService.buildWorkbookBytes(
          snapshot: snap,
          weekLabel: dayLabel,
        );
        final workbook = Excel.decodeBytes(excelBytes);
        expect(
          workbook.tables.keys,
          containsAll(['BI Summary', 'Daily Performance', 'Barangay Breakdown']),
        );

        // Daily PDF export succeeds with valid PDF header
        final pdfBytes = await TransactionsAnalyticsPdfService.buildPdfBytes(
          snapshot: snap,
          weekLabel: dayLabel,
          generatedAt: DateTime(2026, 12, 15, 16, 10),
        );
        expect(pdfBytes.length, greaterThan(1000));
        expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
      },
    );
  });
}
