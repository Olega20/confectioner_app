import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';

class _DelayedCalendarRepository extends ProductionWorkplaceRepository {
  _DelayedCalendarRepository({required super.databaseHelper});

  final firstDay = Completer<List<Map<String, dynamic>>>();

  @override
  Future<List<Map<String, dynamic>>> getRecordsForDate(String workDate) {
    if (workDate == '2026-11-11') return firstDay.future;
    return super.getRecordsForDate(workDate);
  }
}

void main() {
  late DatabaseHelper helper;
  late ProductionWorkplaceRepository repository;
  late Directory testDirectory;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    // Use a real file-backed SQLite database, matching the app's storage
    // lifecycle and avoiding an in-memory FFI connection as a test variable.
    testDirectory =
        await Directory.systemTemp.createTemp('confectioner_calendar_test_');
    helper = DatabaseHelper.forTesting(
      databasePath: '${testDirectory.path}/calendar.db',
    );
    repository = ProductionWorkplaceRepository(databaseHelper: helper);
  });

  tearDown(() async {
    await helper.close();
    if (await testDirectory.exists()) {
      await testDirectory.delete(recursive: true);
    }
  });

  Future<void> runStage(String name, Future<void> Function() action) async {
    await action().timeout(
      const Duration(seconds: 20),
      onTimeout: () => throw TimeoutException(
        'Calendar test stage timed out: $name',
        const Duration(seconds: 20),
      ),
    );
  }

  Future<void> addRecord(String date, String title) async {
    await repository.createRecord(
      workDate: date,
      recordType: 'writeoff',
      title: title,
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'quantity': 1,
          'quantity_unit': 'кг',
          'config': {'needsMoySklad': false},
        },
      ],
    );
  }

  Future<void> pumpUntilCalendarUpdates(
    WidgetTester tester, {
    String? expectedText,
  }) async {
    // Never wait for the periodic status timer or indeterminate animations
    // to settle. Advance bounded frames and yield to file-backed SQLite I/O.
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (expectedText == null ||
          find.text(expectedText).evaluate().isNotEmpty) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
    if (expectedText != null) {
      expect(find.text(expectedText), findsOneWidget);
    }
  }

  Future<void> pumpCalendar(
    WidgetTester tester,
    DateTime date, {
    required String expectedTitle,
  }) async {
    await runStage('mount calendar page', () async {
      await tester.pumpWidget(MaterialApp(
        home: ProductionCalendarPage(
          initialDate: date,
          repository: repository,
          syncService: ProductionWorkplaceSyncService(repository: repository),
        ),
      ));
    });
    await runStage('wait for the file-backed calendar query', () async {
      final dateKey = '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
      final loadedRecords = await tester.runAsync(
        () => repository.getRecordsForDate(dateKey),
      );
      expect(loadedRecords, isNotEmpty);
    });
    await runStage('initial calendar frames', () async {
      await pumpUntilCalendarUpdates(tester, expectedText: expectedTitle);
    });
  }

  testWidgets('a late day query cannot replace the selected day', (tester) async {
    final delayed = _DelayedCalendarRepository(databaseHelper: helper);
    await tester.runAsync(() => addRecord('2026-11-10', 'Актуальный день'));
    await tester.pumpWidget(MaterialApp(
      home: ProductionCalendarPage(
        initialDate: DateTime(2026, 11, 11),
        repository: delayed,
      ),
    ));
    await tester.tap(find.text('10').first);
    await pumpUntilCalendarUpdates(tester, expectedText: 'Актуальный день');
    delayed.firstDay.complete([]);
    await tester.pump();
    await tester.pump();
    expect(find.text('Актуальный день'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'selected date filters calendar records while history shows all dates',
    (tester) async {
      // Keep sequential SQLite setup in one real-async bridge. Re-entering
      // tester.runAsync for the second write was the common point at which
      // the CI calendar tests stalled.
      await tester.runAsync(() async {
        await runStage(
          'create selected-date record',
          () => addRecord('2026-11-11', 'Работа за выбранный день'),
        );
      });

      await pumpCalendar(
        tester,
        DateTime(2026, 11, 11),
        expectedTitle: 'Работа за выбранный день',
      );

      expect(find.text('Работа за выбранный день'), findsOneWidget);
      expect(find.text('Работа за предыдущий день'), findsNothing);

      await tester.runAsync(() async {
        await runStage(
          'create previous-date record',
          () => addRecord('2026-11-10', 'Работа за предыдущий день'),
        );
      });

      await runStage('open history view', () async {
        await tester.tap(find.byTooltip('Показать список'));
        await pumpUntilCalendarUpdates(
          tester,
          expectedText: 'Работа за выбранный день',
        );
      });

      expect(find.text('История работ'), findsOneWidget);
      expect(find.text('Работа за выбранный день'), findsOneWidget);
      expect(find.text('Работа за предыдущий день'), findsOneWidget);

      await runStage('return to calendar view', () async {
        await tester.tap(find.byTooltip('Показать календарь'));
        await pumpUntilCalendarUpdates(
          tester,
          expectedText: 'Работа за выбранный день',
        );
      });

      expect(find.text('Календарь цеха'), findsOneWidget);
      expect(find.text('Работа за выбранный день'), findsOneWidget);
      expect(find.text('Работа за предыдущий день'), findsNothing);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'selecting a different day updates the calendar filter',
    (tester) async {
      await tester.runAsync(() async {
        await runStage(
          'create eleventh-date record',
          () => addRecord('2026-11-11', 'Работа за одиннадцатое'),
        );
        await runStage(
          'create tenth-date record',
          () => addRecord('2026-11-10', 'Работа за десятое'),
        );
      });

      await pumpCalendar(
        tester,
        DateTime(2026, 11, 11),
        expectedTitle: 'Работа за одиннадцатое',
      );

      expect(find.text('Работа за одиннадцатое'), findsOneWidget);
      expect(find.text('Работа за десятое'), findsNothing);

      await runStage('select tenth day', () async {
        await tester.tap(find.text('10').first);
        await pumpUntilCalendarUpdates(
          tester,
          expectedText: 'Работа за десятое',
        );
      });

      expect(find.text('Работа за десятое'), findsOneWidget);
      expect(find.text('Работа за одиннадцатое'), findsNothing);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
