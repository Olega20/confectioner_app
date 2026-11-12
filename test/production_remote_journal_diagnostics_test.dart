import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';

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

  test('journal diagnostics include valid and malformed durable markers',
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
      operation: const {
        'action': 'delete_document',
        'phase': 'request_sent',
      },
    );
    await repository.saveSetting(
      'production_remote_operation_corrupt',
      '{not-json',
    );

    final journals = await repository.getPendingRemoteOperationJournals();

    expect(journals, hasLength(2));
    expect(journals.any((row) => row['record_id'] == recordId), isTrue);
    expect(journals.any((row) => row['invalid'] == true), isTrue);
    expect(journals.every((row) => row['journal_key'] != null), isTrue);
  });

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
}
