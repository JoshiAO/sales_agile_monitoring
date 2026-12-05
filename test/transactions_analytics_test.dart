import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/ph_address_parser.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_export_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_pdf_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';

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
  });
}
