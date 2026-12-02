import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/widgets/salesman_daily_target_card.dart';

void main() {
  group('SalesmanDailyTargetCard', () {
    testWidgets('renders Productive Calls and STT targets for Booking salesman', (
      tester,
    ) async {
      const target = AgileTarget(
        salesmanId: 's1',
        supervisorId: 'sup1',
        date: '2026-12-02',
        productiveCallsTarget: 15,
        sttTarget: 25000.50,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: SalesmanDailyTargetCard(target: target),
            ),
          ),
        ),
      );

      expect(find.text("TODAY'S TARGET"), findsOneWidget);
      expect(find.text('Productive Calls'), findsOneWidget);
      expect(find.text('STT Target'), findsOneWidget);
      expect(find.text('15'), findsOneWidget);
      expect(find.text('₱25,000.50'), findsOneWidget);
    });

    testWidgets('renders live actual vs target progress for Van Ex-Truck salesman', (
      tester,
    ) async {
      const target = AgileTarget(
        salesmanId: 'van1',
        supervisorId: 'sup1',
        date: '2026-12-02',
        productiveCallsTarget: 10,
        sttTarget: 20000.0,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: SalesmanDailyTargetCard(
                target: target,
                actualProductiveCalls: 5,
                actualStt: 15000.0,
              ),
            ),
          ),
        ),
      );

      expect(find.text('5 / 10'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('₱15,000.00 / ₱20,000.00'), findsOneWidget);
      expect(find.text('75%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    });

    testWidgets('renders empty state gracefully when supervisor has not set a target yet', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: SalesmanDailyTargetCard(target: null),
            ),
          ),
        ),
      );

      expect(find.text('Not Set'), findsOneWidget);
      expect(
        find.text('No target set for today by your supervisor yet.'),
        findsOneWidget,
      );
    });
  });
}

