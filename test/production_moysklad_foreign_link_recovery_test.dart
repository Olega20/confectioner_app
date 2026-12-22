import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_remote_operation_service.dart';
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

  test('detaches a foreign linked processing document and creates the correct one', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Кукис болл',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Кукис болл',
          'moysklad_plan_id': 'plan-cookie',
          'quantity': 90,
          'quantity_unit': 'шт',
          'moysklad_document_id': 'foreign-processing',
          'sync_status': 'synced',
          'config': {
            'needsMoySklad': true,
            'organizationId': 'organization-1',
            'productsStoreId': 'products-store',
            'materialsStoreId': 'materials-store',
          },
        },
      ],
    );

    var foreignMutations = 0;
    var createCount = 0;
    var createdExternalCode = '';
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        if (method == 'GET' &&
            uri.path.endsWith('/entity/processing/foreign-processing')) {
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"id":"foreign-processing","externalCode":"another-work","applicable":true}',
          );
        }
        if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
          createCount++;
          final payload = jsonDecode(body!) as Map<String, dynamic>;
          createdExternalCode = payload['externalCode']?.toString() ?? '';
          return MoySkladTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({
              'id': 'correct-processing',
              'externalCode': createdExternalCode,
              'applicable': true,
            }),
          );
        }
        if (method == 'GET' &&
            uri.path.endsWith('/entity/processing/correct-processing')) {
          return MoySkladTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({
              'id': 'correct-processing',
              'externalCode': createdExternalCode,
              'applicable': true,
            }),
          );
        }
        if (uri.path.contains('/entity/processing/foreign-processing') &&
            method != 'GET') {
          foreignMutations++;
        }
        throw StateError('Unexpected MoySklad request: $method $uri');
      },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncProductionRecord(recordId);

    expect(result.success, isTrue);
    expect(createCount, 1);
    expect(foreignMutations, 0);
    final saved = (await repository.getRecordById(recordId))!;
    final item = ((saved['items'] as List).single as Map);
    expect(createdExternalCode, 'lzakup-workplace-item-${item['sync_uuid']}');
    expect(item['moysklad_document_id'], 'correct-processing');
    expect(item['sync_status'], 'synced');
  });

  test('recovers an orphaned item journal while its parent record still exists', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Частично удалённая запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_type': 'production', 'item_name': 'Удаляемая строка', 'quantity': 1},
        {'item_type': 'manual', 'item_name': 'Оставшаяся строка', 'quantity': 1},
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();
    final orphanItemId = items.first['id'] as int;
    const externalCode = 'lzakup-workplace-item-orphan-test';
    await repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: orphanItemId,
      operation: const {
        'operation': 'sync_document',
        'action': 'create',
        'phase': 'request_sent',
        'item_type': 'production',
        'external_code': externalCode,
      },
    );

    await repository.deleteRecordItemLocally(orphanItemId, recordId);
    expect(await repository.getRecordById(recordId), isNotNull);

    var remoteMutations = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        if (method == 'GET' && uri.path == '/api/remap/1.2/entity/processing') {
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[{"id":"orphan-processing","externalCode":"lzakup-workplace-item-orphan-test"}]}',
          );
        }
        if (method != 'GET') remoteMutations++;
        throw StateError('Unexpected recovery request: $method $uri');
      },
    );

    await ProductionRemoteOperationService(
      repository: repository,
      api: api,
    ).resumePendingRemoteOperations();

    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    expect(remoteMutations, 0);
    expect(await repository.getRecordById(recordId), isNotNull);
  });

}
