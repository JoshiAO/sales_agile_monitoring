import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/agile_target_template_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/widgets/agile_target_manager_dialog.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';

AppUser _makeUser({
  required String uid,
  required String name,
  required String code,
  UserRole role = UserRole.salesman,
  String? supervisorId,
}) {
  return AppUser(
    uid: uid,
    email: '$code@example.com',
    name: name,
    salesmanRefCode: code,
    role: role,
    active: true,
    supervisorId: supervisorId,
    logoutRequestPending: false,
    logoutRequestApproved: false,
  );
}

void main() {
  final supervisor = _makeUser(
    uid: 'sup-1',
    name: 'Supervisor One',
    code: 'SUP01',
    role: UserRole.supervisor,
  );
  final team = [
    _makeUser(uid: 'sm-1', name: 'Galo Tingson', code: 'KNE0016'),
    _makeUser(uid: 'sm-2', name: 'Jessie Publico', code: 'KNE0029'),
  ];
  final service = AgileTargetTemplateService();

  group('AgileTargetTemplateService — Monthly Matrix', () {
    test(
      'generates 2-sheet Monthly Matrix pre-filled with existing targets, skips blank cells on import, honors explicit 0, and preserves untouched metric',
      () {
        final existing = <String, AgileTarget>{
          '2026-12-01_sm-1': const AgileTarget(
            salesmanId: 'sm-1',
            supervisorId: 'sup-1',
            date: '2026-12-01',
            productiveCallsTarget: 25,
            sttTarget: 27629.0,
          ),
          '2026-12-02_sm-1': const AgileTarget(
            salesmanId: 'sm-1',
            supervisorId: 'sup-1',
            date: '2026-12-02',
            productiveCallsTarget: 20,
            sttTarget: 15000.0,
          ),
        };

        final bytes = service.buildMonthlyTemplateBytes(
          supervisor: supervisor,
          team: team,
          year: 2026,
          month: 12,
          existingTargetsByKey: existing,
        );

        // Inspect period metadata before decoding.
        final periodMeta = service.inspectTemplatePeriod(bytes);
        expect(periodMeta.templateType, AgileTargetTemplateType.monthlyMatrix);
        expect(periodMeta.startDate, '2026-12-01');
        expect(periodMeta.endDate, '2026-12-31');

        // Simulate supervisor editing in Excel:
        // - Clear Dec 01 for sm-1 (blank = leave unchanged)
        // - Explicitly set Dec 02 Prod Calls = 0 for sm-1, leave STT blank (preserve 15000.00!)
        // - Set Dec 03 Prod Calls = 30 and STT = 18500.50 for sm-2
        // - Convert Dec 03 header to an Excel DateCellValue (like MS Excel does)
        final excel = Excel.decodeBytes(bytes);
        final prodSheet = excel[AgileTargetTemplateService.monthlyProdSheetName];
        final sttSheet = excel[AgileTargetTemplateService.monthlySttSheetName];

        // Row 2 is sm-1 (index 2: row0=banner, row1=headers, row2=sm-1, row3=sm-2)
        // Col 2 = 2026-12-01, Col 3 = 2026-12-02, Col 4 = 2026-12-03
        prodSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 2))
            .value = null;
        sttSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 2))
            .value = null;

        prodSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 2))
            .value = const IntCellValue(0);
        sttSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 2))
            .value = null;

        prodSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 1))
            .value = const DateCellValue(year: 2026, month: 12, day: 3);
        sttSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 1))
            .value = const DateCellValue(year: 2026, month: 12, day: 3);

        prodSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 3))
            .value = const IntCellValue(30);
        sttSheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 3))
            .value = TextCellValue('₱18,500.50');

        final editedBytes = Uint8List.fromList(excel.encode()!);
        final preview = service.parseTemplateBytes(
          bytes: editedBytes,
          fileName: 'Monthly_Dec_2026.xlsx',
          supervisor: supervisor,
          team: team,
          existingTargetsByKey: existing,
        );

        expect(preview.warnings, isEmpty);
        expect(preview.matchedSalesmanCount, 2);
        expect(preview.totalTargetEntries, 2);
        expect(preview.affectedDates, {'2026-12-02', '2026-12-03'});

        final sm1Dec2 = preview.targetsToSave.firstWhere(
          (t) => t.salesmanId == 'sm-1' && t.date == '2026-12-02',
        );
        expect(sm1Dec2.productiveCallsTarget, 0);
        expect(sm1Dec2.sttTarget, 15000.0); // preserved from existing!

        final sm2Dec3 = preview.targetsToSave.firstWhere(
          (t) => t.salesmanId == 'sm-2' && t.date == '2026-12-03',
        );
        expect(sm2Dec3.productiveCallsTarget, 30);
        expect(sm2Dec3.sttTarget, 18500.50);
      },
    );
  });

  group('AgileTargetTemplateService — Single-Day & Strict Validation', () {
    test(
      'parses Single-Day template, flags invalid values & unknown salesman codes cleanly',
      () {
        final date = DateTime(2026, 12, 15);
        final bytes = service.buildSingleDayTemplateBytes(
          supervisor: supervisor,
          team: team,
          date: date,
        );

        final excel = Excel.decodeBytes(bytes);
        final sheet = excel[AgileTargetTemplateService.singleDaySheetName];

        // Row 2 (sm-1): valid values
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 2))
            .value = const IntCellValue(25);
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 2))
            .value = const DoubleCellValue(21065.0);

        // Row 3 (sm-2): out-of-range Prod Calls (150 > 100), valid STT
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 3))
            .value = const IntCellValue(150);
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 3))
            .value = const DoubleCellValue(19410.0);

        // Row 4: unknown salesman
        sheet.appendRow([
          TextCellValue('UNKNOWN99'),
          TextCellValue('Ghost Rep'),
          const IntCellValue(10),
          const DoubleCellValue(5000.0),
        ]);

        final editedBytes = Uint8List.fromList(excel.encode()!);
        final preview = service.parseTemplateBytes(
          bytes: editedBytes,
          fileName: 'Daily_2026-12-15.xlsx',
          supervisor: supervisor,
          team: team,
        );

        expect(preview.templateType, AgileTargetTemplateType.singleDay);
        expect(preview.period, '2026-12-15');
        expect(preview.totalTargetEntries, 2);
        expect(preview.warnings.length, 2);
        expect(preview.warnings.any((w) => w.contains('150')), isTrue);
        expect(preview.warnings.any((w) => w.contains('UNKNOWN99')), isTrue);
      },
    );

    test('strictly rejects non-template Excel workbooks', () {
      final rogue = Excel.createExcel();
      rogue['Sheet1'].appendRow([
        TextCellValue('Salesman Code'),
        TextCellValue('Salesman Name'),
        TextCellValue('Prod. Calls Target'),
        TextCellValue('STT Target'),
      ]);
      final rogueBytes = Uint8List.fromList(rogue.encode()!);

      expect(
        () => service.parseTemplateBytes(
          bytes: rogueBytes,
          fileName: 'RandomFile.xlsx',
          supervisor: supervisor,
          team: team,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Strict Template Check Failed'),
          ),
        ),
      );
    });
  });

  group('Clipboard numeric sanitization helpers', () {
    test('sanitizes currency symbols, commas, and whitespace cleanly', () {
      expect(AgileTargetTemplateService.parseProductiveTargetText(' 25 '), 25);
      expect(AgileTargetTemplateService.parseProductiveTargetText('25.00'), 25);
      expect(AgileTargetTemplateService.parseProductiveTargetText('25.5'), isNull);
      expect(AgileTargetTemplateService.parseProductiveTargetText('abc'), isNull);

      expect(
        AgileTargetTemplateService.parseSttTargetText('₱8,570.18'),
        8570.18,
      );
      expect(
        AgileTargetTemplateService.parseSttTargetText('PHP 27,629'),
        27629.0,
      );
      expect(
        AgileTargetTemplateService.parseSttTargetText('12345.678'),
        12345.68,
      );
      expect(AgileTargetTemplateService.parseSttTargetText('invalid'), isNull);
    });
  });

  group('Widget tests — Metric tile trailing action & Target Manager modal', () {
    testWidgets('DashboardMetricTile renders trailing copy action cleanly', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 220,
              child: DashboardMetricTile(
                icon: Icons.payments_outlined,
                label: 'STT (Actual / Target)',
                value: '8,570.18 / 27,629.00',
                subtitle: '0.31x • 31.0%',
                progressPercent: 31.0,
                trailingAction: InkWell(
                  key: const Key('copy-btn'),
                  onTap: () => tapped = true,
                  child: const Icon(Icons.content_copy_rounded, size: 13),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('copy-btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('copy-btn')));
      expect(tapped, isTrue);
    });

    testWidgets(
      'AgileTargetManagerDialog renders 2-column Target Setting (75%) and Export Agile Report (25%)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AgileTargetManagerDialog(
                supervisor: supervisor,
                team: team,
                initialSelectedDate: DateTime(2026, 12, 15),
                scopeLabel: 'All My Branches (2)',
                onTargetsImported: () {},
              ),
            ),
          ),
        );

        expect(find.text('Target Manager'), findsOneWidget);
        expect(find.text('Target Setting'), findsOneWidget);
        expect(find.text('Export Agile Report'), findsOneWidget);
        expect(find.text('Monthly Daily Breakdown'), findsNWidgets(2));
        expect(find.text('Single-Day Snapshot'), findsNWidgets(2));
        expect(find.text('Custom Date Range'), findsOneWidget);
        expect(find.text('Download Target Template'), findsOneWidget);
        expect(find.textContaining('Strict Template Policy'), findsOneWidget);
      },
    );
    test(
      'multi-team import by Manager/Admin/Superuser preserves each salesman actual supervisorId',
      () {
        final manager = _makeUser(
          uid: 'mgr-1',
          name: 'Manager One',
          code: 'MGR01',
          role: UserRole.manager,
        );
        final multiTeam = [
          _makeUser(
            uid: 'sm-a',
            name: 'Alpha Rep',
            code: 'KNE0001',
            supervisorId: 'sup-alpha',
          ),
          _makeUser(
            uid: 'sm-b',
            name: 'Beta Rep',
            code: 'KEA0002',
            supervisorId: 'sup-beta',
          ),
        ];

        final bytes = service.buildSingleDayTemplateBytes(
          supervisor: manager,
          team: multiTeam,
          date: DateTime(2026, 12, 15),
        );
        final excel = Excel.decodeBytes(bytes);
        final sheet = excel[AgileTargetTemplateService.singleDaySheetName];

        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 2))
            .value = const IntCellValue(20);
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 2))
            .value = const DoubleCellValue(15000.0);
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 3))
            .value = const IntCellValue(30);
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 3))
            .value = const DoubleCellValue(22000.0);

        final preview = service.parseTemplateBytes(
          bytes: Uint8List.fromList(excel.encode()!),
          fileName: 'Manager_Daily_2026-12-15.xlsx',
          supervisor: manager,
          team: multiTeam,
        );

        expect(preview.totalTargetEntries, 2);
        final targetA = preview.targetsToSave.firstWhere(
          (t) => t.salesmanId == 'sm-a',
        );
        final targetB = preview.targetsToSave.firstWhere(
          (t) => t.salesmanId == 'sm-b',
        );
        expect(targetA.supervisorId, 'sup-alpha');
        expect(targetB.supervisorId, 'sup-beta');
      },
    );

    testWidgets(
      'AgileTargetManagerDialog renders multi-team ZIP mode cleanly for Manager/Admin/Superuser',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final superuser = _makeUser(
          uid: 'su-1',
          name: 'Superuser',
          code: 'SU01',
          role: UserRole.superuser,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AgileTargetManagerDialog(
                supervisor: superuser,
                team: team,
                initialSelectedDate: DateTime(2026, 12, 15),
                scopeLabel: 'All Branches (2)',
                multiTeamMode: true,
                allowedSupervisorIds: const {'sup-1'},
                onTargetsImported: () {},
              ),
            ),
          ),
        );

        expect(find.text('Target Manager'), findsOneWidget);
        expect(
          find.text('Download per-supervisor reports (.zip).'),
          findsOneWidget,
        );
      },
    );

    test(
      'FirestoreService.chunkAgileTargetsForBatches caps distinct salesmen per WriteBatch to <= 6 for security-rule safety',
      () {
        // 10 salesmen x 31 days = 310 targets (interleaved by date like a monthly import)
        final targets = <AgileTarget>[];
        for (var day = 1; day <= 31; day++) {
          final dateStr = '2026-12-${day.toString().padLeft(2, '0')}';
          for (var s = 1; s <= 10; s++) {
            targets.add(
              AgileTarget(
                salesmanId: 'sm-$s',
                supervisorId: 'sup-1',
                date: dateStr,
                productiveCallsTarget: 25,
                sttTarget: 20000.0,
              ),
            );
          }
        }

        final chunks = FirestoreService.chunkAgileTargetsForBatches(targets);
        expect(chunks.length, 2); // 6 salesmen (186 docs) + 4 salesmen (124 docs)
        final totalDocs = chunks.fold<int>(0, (sum, c) => sum + c.length);
        expect(totalDocs, 310);

        for (final chunk in chunks) {
          final uniqueSalesmen = chunk.map((t) => t.salesmanId).toSet();
          expect(uniqueSalesmen.length, lessThanOrEqualTo(6));
          expect(chunk.length, lessThanOrEqualTo(400));
        }
      },
    );
  });
}
