import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_remote_journal_diagnostics_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';

void main() {
  late DatabaseHelper helper;
  late ProductionWorkplaceRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    helper = DatabaseHelper.forTesting(databasePath: ':memory:');
    repository = ProductionWorkplaceRepository(databaseHelper: helper);
  });

  tearDown(() async {
    await helper.close();
  });

  test(
    'journal diagnostics include valid and malformed durable markers',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'production',
        title: 'Тестовая запись',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Торт',
            'moysklad_plan_id': 'plan-1',
            'quantity': 1,
            'quantity_unit': 'шт',
            'sync_status': 'local',
          },
        ],
      );

      await repository.saveRemoteOperationJournal(
        recordId: recordId,
        itemId: 1,
        operation: const {'action': 'delete_document', 'phase': 'request_sent'},
      );
      await repository.saveSetting(
        'production_remote_operation_corrupt',
        '{not-json',
      );

      await repository.saveSetting('production_remote_operation_4_5', '[]');
      await repository.saveSetting('production_remote_operation_6_7',
          '{"record_id":6,"item_id":8}');
      final journals = await repository.getPendingRemoteOperationJournals();

      expect(journals, hasLength(4));
      expect(journals.where((row) => row['invalid'] == true), hasLength(3));
      expect(journals.any((row) => row['record_id'] == recordId), isTrue);
      expect(journals.any((row) => row['invalid'] == true), isTrue);
      expect(journals.every((row) => row['journal_key'] != null), isTrue);
    },
  );

  test('journal diagnostics report pending whole-record deletions', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Удаляемая запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [],
    );

    await repository.beginRecordDeletion(recordId);

    expect(await repository.getPendingRecordDeletions(), [recordId]);
  });

  testWidgets('renders durable deletion and operation journal diagnostics', (
    tester,
  ) async {
    // Keep this widget test independent from SQLite. sqflite_ffi dispatches
    // work outside Flutter's fake-async test clock; awaiting those operations
    // from initState can leave the widget test pending forever. Repository
    // persistence is covered by the two database tests above.
    final diagnosticsRepository = _DiagnosticsRepository(
      databaseHelper: helper,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProductionRemoteJournalDiagnosticsPage(
          repository: diagnosticsRepository,
          syncService: ProductionWorkplaceSyncService(
            repository: diagnosticsRepository,
          ),
        ),
      ),
    );
    // Use bounded pumps instead of pumpAndSettle: this page includes an
    // indeterminate progress indicator while its initial snapshot loads.
    await tester.pump();
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Локальный журнал операций'), findsOneWidget);
    expect(find.text('Удаления записей не завершены'), findsOneWidget);
    expect(find.text('Остановить все отправки'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Ошибки синхронизации'), 300);
    expect(find.text('Ошибки синхронизации'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Тестовая позиция'), 300);
    expect(find.textContaining('Запись #42:'), findsOneWidget);
    expect(find.text('Код: SYNC_TEMPORARY_NETWORK'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Незавершённые удаления'), 300);
    await tester.scrollUntilVisible(find.text('Запись #42'), 300);
    expect(find.text('Запись #42'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Журнал удалённых операций'),
      300,
    );
    expect(find.text('Журнал удалённых операций'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('delete document'), 300);
    expect(find.text('delete document'), findsOneWidget);
  });
}

class _DiagnosticsRepository extends ProductionWorkplaceRepository {
  _DiagnosticsRepository({required super.databaseHelper});

  bool emergencyStopped = false;

  @override
  Future<bool> isSyncEmergencyStopped() async => emergencyStopped;

  @override
  Future<void> stopAllSync({String reason = 'manual_emergency_stop'}) async {
    emergencyStopped = true;
  }

  @override
  Future<void> resumeSyncAfterReview() async {
    emergencyStopped = false;
  }

  @override
  Future<Map<String, int>> getStatusCounts() async => const {
    'pending_sync': 1,
    'pending_reports': 0,
  };

  @override
  Future<List<Map<String, dynamic>>>
  getPendingRemoteOperationJournals() async => [
    {
      'record_id': 42,
      'item_id': 9,
      'action': 'delete_document',
      'phase': 'request_sent',
      'journal_key': 'production_remote_operation_42_9',
    },
  ];

  @override
  Future<List<int>> getPendingRecordDeletions() async => [42];

  @override
  Future<List<Map<String, dynamic>>> getSyncIssues({int limit = 100}) async => [
    {
      'record_id': 42,
      'record_title': 'Диагностическая запись',
      'item_id': 7,
      'item_name': 'Тестовая позиция',
      'sync_status': 'error',
      'sync_error': 'HTTP 503: service unavailable',
    },
  ];
}
