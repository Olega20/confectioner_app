import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_report_handoff_service.dart';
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

  test('persists handoff state and marks sent only after explicit confirmation',
      () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Отчёт',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [],
    );
    await repository.saveSettings({
      'production_workplace_report_channel': 'share',
      'production_workplace_report_phone': '',
    });
    var sharedMessage = '';

    final service = ProductionReportHandoffService(
      repository: repository,
      launchExternal: (_) async => false,
      shareMessage: (message) async {
        sharedMessage = message;
      },
    );
    final references = await service.handoff(
      recordIds: [recordId],
      message: 'Отчёт за день',
    );

    expect(sharedMessage, 'Отчёт за день');
    expect(references, hasLength(1));
    var record = await repository.getRecordById(recordId);
    expect(record!['report_status'], 'handoff_requested');

    await service.markConfirmedSent(references);
    record = await repository.getRecordById(recordId);
    expect(record!['report_status'], 'confirmed_sent');
  });

  test('returns an empty handoff for an empty record set', () async {
    final service = ProductionReportHandoffService(
      repository: repository,
      launchExternal: (_) async => false,
      shareMessage: (_) async {},
    );

    expect(
      await service.handoff(recordIds: const [], message: 'Пусто'),
      isEmpty,
    );
  });
}
