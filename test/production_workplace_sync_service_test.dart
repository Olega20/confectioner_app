import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_save_coordinator.dart';
import 'package:confectioner_app/features/production_workplace/production_item_sync_status.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_payload_builder.dart';

class _FailFirstDocumentIdRepository extends ProductionWorkplaceRepository {
  _FailFirstDocumentIdRepository({required super.databaseHelper});

  bool failNextDocumentIdWrite = true;

  @override
  Future<void> updateRecordItemSyncStatus({
    required int itemId,
    required String status,
    String? error,
    String? documentId,
    String? documentHref,
    bool clearDocumentLink = false,
  }) async {
    if (failNextDocumentIdWrite && status == 'sending' && documentId != null) {
      failNextDocumentIdWrite = false;
      throw StateError('Simulated local ID persistence failure');
    }
    await super.updateRecordItemSyncStatus(
      itemId: itemId,
      status: status,
      error: error,
      documentId: documentId,
      documentHref: documentHref,
      clearDocumentLink: clearDocumentLink,
    );
  }
}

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

  List<Map<String, dynamic>> writeoffItems() => [
    {
      'item_type': 'writeoff',
      'item_name': 'Сахар',
      'moysklad_plan_id': 'product-sugar',
      'quantity': 2,
      'quantity_unit': 'кг',
      'config': {
        'needsMoySklad': true,
        'piecesPerWhole': 1,
        'productsStoreId': 'store-main',
        'sourceMeta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
          'type': 'product',
          'mediaType': 'application/json',
        },
      },
    },
    {
      'item_type': 'writeoff',
      'item_name': 'Мука',
      'moysklad_plan_id': 'product-flour',
      'quantity': 3,
      'quantity_unit': 'кг',
      'config': {
        'needsMoySklad': true,
        'piecesPerWhole': 1,
        'productsStoreId': 'store-main',
        'sourceMeta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-flour',
          'type': 'product',
          'mediaType': 'application/json',
        },
      },
    },
  ];

  List<Map<String, dynamic>> snapshotWriteoffItems({
    String defaultOrganizationId = 'organization-main',
  }) => writeoffItems().map((raw) {
    final item = Map<String, dynamic>.from(raw);
    final config = Map<String, dynamic>.from(item['config'] as Map);
    config['_writeoffSnapshot'] =
        ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
          item: item,
          config: config,
          defaultOrganizationId: defaultOrganizationId,
        );
    item['config'] = config;
    return item;
  }).toList();

  Future<String> writeoffExternalCode(
    int recordId, {
    String storeId = 'store-main',
    String organizationId = 'organization-main',
  }) async {
    final record = (await repository.getRecordById(recordId))!;
    final uuid = record['sync_uuid']?.toString() ?? '';
    final correlationKey = uuid.isNotEmpty ? 'record-$uuid' : '$recordId';
    return 'lzakup-workplace-$correlationKey-writeoff-store-$storeId-org-$organizationId';
  }

  Future<int> createWriteoffRecord() async {
    final ids = await ProductionEntrySaveCoordinator(repository: repository)
        .save(
          workDate: '2026-11-10',
          recordType: 'writeoff',
          templateTitle: 'Тестовое списание',
          employeeName: 'Тест',
          employeeRole: 'Кондитер',
          items: writeoffItems(),
          hasMoySkladItems: true,
          defaultOrganizationId: 'organization-main',
        );
    return ids.single;
  }

  MoySkladTransportResponse jsonResponse(int statusCode, String body) =>
      MoySkladTransportResponse(
        statusCode: statusCode,
        headers: const {'content-type': 'application/json'},
        body: body,
      );

  group('calendar document commands', () {
    const id = '12345678-1234-1234-1234-123456789abc';
    late int recordId;
    late Map<String, dynamic> document;
    late ProductionWorkplaceSyncService service;
    final calls = <String>[];
    var loseResponse = false;
    var rejectDelete = false;
    var missingAfterDelete = false;

    setUp(() async {
      calls.clear();
      loseResponse = rejectDelete = missingAfterDelete = false;
      recordId = await repository.createRecord(
        workDate: '2026-12-24', title: 'Списание', employeeName: 'А',
        employeeRole: '', recordType: 'writeoff', syncStatus: 'synced',
        items: [for (final item in writeoffItems())
          {...item, 'moysklad_document_id': id, 'sync_status': 'synced'}],
      );
      final record = (await repository.getRecordById(recordId))!;
      document = {
        'id': id, 'meta': {'type': 'loss'}, 'updated': 'v1', 'applicable': true,
        'externalCode': 'lzakup-workplace-record-${record["sync_uuid"]}-writeoff',
        'positions': {
          'meta': {'size': 2},
          'rows': [for (final item in writeoffItems().reversed) {
            'id': item['moysklad_plan_id'], 'quantity': item['quantity'],
            'assortment': {'meta': item['config']['sourceMeta']},
          }],
        },
      };
      service = ProductionWorkplaceSyncService(repository: repository,
        api: MoySkladApiClient(databaseHelper: helper, tokenReader: () async => 'token',
          transport: ({required method, required uri, required headers, body,
              required connectionTimeout, required requestTimeout}) async {
            calls.add(method);
            if (!uri.path.endsWith('/loss/$id')) return jsonResponse(400, '{}');
            if (method == 'GET' && missingAfterDelete && document['isDeleted'] == true) {
              return jsonResponse(404, '{}');
            }
            if (method == 'PUT') {
              final patch = jsonDecode(body as String);
              document['positions']['rows'] = patch['positions'];
              document['description'] = patch['description'];
            }
            if (method == 'DELETE' && !rejectDelete) document['isDeleted'] = true;
            if (method != 'GET' && loseResponse) throw TimeoutException('lost reply');
            return jsonResponse(200, jsonEncode(document));
          }),
      );
    });

    test('one PUT for grouped loss, confirmed even after lost response', () async {
      final review = await service.calendarDocuments.prepare(recordId);
      final doc = review.documents.single;
      final key = doc.items.first['id'] as int;
      expect(doc.quantities[key], 2);
      doc.quantities[key] = 4;
      doc.description = 'Проверка';
      loseResponse = true;
      final result = await service.changeCalendarDocuments(review, delete: false);
      expect(result, contains('Сверено'));
      expect(calls, ['GET', 'GET', 'PUT', 'GET']);
      final item = (await repository.getRecordById(recordId))!['items'][0];
      expect(item['quantity'], 4);
      expect(item['moysklad_document_id'], id);
      expect(item['sync_status'], 'synced');
    });

    test('a confirmed edit updates the stored write-off snapshot', () async {
      final work = await repository.createRecord(
        workDate: '2026-12-24', title: 'Списание', employeeName: 'А',
        employeeRole: '', recordType: 'writeoff', syncStatus: 'synced',
        items: [for (final item in snapshotWriteoffItems())
          {...item, 'moysklad_document_id': id, 'sync_status': 'synced'}],
      );
      document['externalCode'] = await writeoffExternalCode(work);
      final review = await service.calendarDocuments.prepare(work);
      final doc = review.documents.single;
      doc.quantities[doc.items.first['id'] as int] = 4;
      expect(await service.changeCalendarDocuments(review, delete: false), contains('Сверено'));
      final item = (await repository.getRecordById(work))!['items'][0];
      final config = jsonDecode(item['config_json'] as String);
      expect(config['_writeoffSnapshot']['quantity'], 4);
      expect(item['quantity'], 4);
      expect(calls, ['GET', 'GET', 'PUT', 'GET']);
    });

    test('deleted group remains local and cannot be sent again', () async {
      final review = await service.calendarDocuments.prepare(recordId);
      loseResponse = true;
      await service.changeCalendarDocuments(review, delete: true);
      expect(calls, ['GET', 'GET', 'DELETE', 'GET']);
      final record = (await repository.getRecordById(recordId))!;
      expect(record['items'], hasLength(2));
      expect(record['items'][0]['sync_status'], 'remote_deleted');
      await expectLater(repository.updateRecordItemSyncStatus(
          itemId: record['items'][0]['id'] as int, status: 'local'), throwsStateError);
      expect(await repository.getPendingItemCount(), 0);
      calls.clear();
      await service.syncRecord(recordId);
      await service.deleteRecordDocuments(recordId);
      expect(calls, isEmpty);
      expect(await repository.getRecordById(recordId), isNull);
    });

    test('acknowledged deletion and subsequent 404 finish without a second write', () async {
      missingAfterDelete = true;
      final review = await service.calendarDocuments.prepare(recordId);
      await service.changeCalendarDocuments(review, delete: true);
      expect(calls, ['GET', 'GET', 'DELETE', 'GET']);
      final record = (await repository.getRecordById(recordId))!;
      expect(record['items'][0]['sync_status'], 'remote_deleted');
    });

    test('lost DELETE response and 404 alone never confirm removal', () async {
      missingAfterDelete = loseResponse = true;
      final review = await service.calendarDocuments.prepare(recordId);
      await service.changeCalendarDocuments(review, delete: true);
      expect(calls.where((method) => method != 'GET'), ['DELETE']);
      final record = (await repository.getRecordById(recordId))!;
      expect(record['items'][0]['sync_status'], 'remote_delete_check');
    });

    test('refused delete stays visible for manual verification without replay', () async {
      rejectDelete = true;
      final review = await service.calendarDocuments.prepare(recordId);
      await service.changeCalendarDocuments(review, delete: true);
      final record = (await repository.getRecordById(recordId))!;
      expect(record['items'][0]['sync_status'], 'remote_delete_check');
      await service.syncRecord(recordId);
      expect(calls, ['GET', 'GET', 'DELETE', 'GET']);
    });

    test('mismatched code blocks all mutations', () async {
      document['externalCode'] = 'another-record';
      await expectLater(service.calendarDocuments.prepare(recordId), throwsFormatException);
      expect(calls, ['GET']);
    });

    test('concurrent modification blocks deletion and releases locks', () async {
      final review = await service.calendarDocuments.prepare(recordId);
      document['updated'] = 'v2';
      final result = await service.changeCalendarDocuments(review, delete: true);
      expect(result, contains('изменились'));
      expect(calls, ['GET', 'GET']);
      await repository.deleteRecordLocally(recordId);
    });

    test('processing edits scale existing rows without inserting a document', () async {
      final work = await repository.createRecord(
        workDate: '2026-12-24', recordType: 'production', title: 'Выпечка',
        employeeName: 'А', employeeRole: '', syncStatus: 'synced',
        items: [
          {'item_type': 'production', 'quantity': 1, 'item_name': 'Пироги',
           'moysklad_plan_id': 'plan', 'moysklad_document_id': id,
           'sync_status': 'synced', 'config': {'piecesPerWhole': 2}},
        ],
      );
      final item = (await repository.getRecordById(work))!['items'][0];
      final data = <String, dynamic>{
        'id': id, 'meta': {'type': 'processing'}, 'updated': 'v1',
        'externalCode': 'lzakup-workplace-item-${item["sync_uuid"]}',
        'processingPlan': {'meta': {'href': 'https://api.moysklad.ru/entity/processingplan/plan'}},
        'quantity': 2, 'applicable': true,
        for (final field in ['products', 'materials'])
          field: {
            'meta': {'size': 1},
            'rows': [
              {'id': field, 'quantity': 3,
               'assortment': {'meta': {'href': 'https://api.moysklad.ru/entity/product/$field'}}},
            ],
          },
      };
      final production = ProductionWorkplaceSyncService(repository: repository,
        api: MoySkladApiClient(databaseHelper: helper, tokenReader: () async => 'token',
          transport: ({required method, required uri, required headers, body,
              required connectionTimeout, required requestTimeout}) async {
            calls.add(method);
            if (!uri.path.endsWith('/processing/$id')) return jsonResponse(400, '{}');
            if (method == 'PUT') {
              final patch = jsonDecode(body as String);
              data['quantity'] = patch['quantity'];
              for (final field in ['products', 'materials']) {
                data[field]['rows'] = patch[field];
              }
            }
            return jsonResponse(200, jsonEncode(data));
          }),
      );
      final review = await production.calendarDocuments.prepare(work);
      review.documents.single.quantities[item['id'] as int] = 2;
      expect(await production.changeCalendarDocuments(review, delete: false), contains('Сверено'));
      expect(calls, ['GET', 'GET', 'PUT', 'GET']);
      expect(data['quantity'], 4);
      expect(data['materials']['rows'][0]['quantity'], 6);
      expect(data['products']['rows'][0]['quantity'], 6);
      final saved = (await repository.getRecordById(work))!['items'][0];
      expect(saved['quantity'], 2);
      expect(saved['moysklad_document_id'], id);
    });

    test('partial or ambiguous position sets fail before writing', () async {
      document['positions']['meta']['size'] = 3;
      await expectLater(service.calendarDocuments.prepare(recordId), throwsFormatException);
      expect(calls, ['GET']);
    });

    test('stale draft cannot replace a confirmed record', () async {
      await expectLater(repository.saveCalendarDraft(recordId, '2026-12-24', 'X', {}),
          throwsStateError);
      expect(calls, isEmpty);
    });
  });

  test('confirmed MoySklad documents are not polled after creation', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Независимая локальная запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_document_id': 'confirmed-processing',
          'sync_status': 'synced',
        },
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    var requestCount = 0;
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
        requestCount++;
        return jsonResponse(200, '{"rows":[]}');
      },
    );
    final changed = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).reconcileTrashedDocuments([record]);

    expect(changed, 0);
    expect(requestCount, 0);
    expect(
      ((await repository.getRecordById(recordId))!['items'] as List)
          .single['moysklad_document_id'],
      'confirmed-processing',
    );
  });


  test('batch-creates one write-off document per warehouse without verification GETs', () async {
    await repository.saveSetting(
      'production_workplace_default_organization_id',
      'organization-main',
    );
    final items = writeoffItems();
    final thirdItem = Map<String, dynamic>.from(items.first);
    thirdItem
      ..['item_name'] = 'Масло'
      ..['moysklad_plan_id'] = 'product-oil'
      ..['quantity'] = 4;
    final thirdConfig = Map<String, dynamic>.from(thirdItem['config'] as Map);
    thirdConfig
      ..['productsStoreId'] = 'store-second'
      ..['sourceMeta'] = {
        'href':
            'https://api.moysklad.ru/api/remap/1.2/entity/product/product-oil',
        'type': 'product',
        'mediaType': 'application/json',
      };
    thirdItem['config'] = thirdConfig;
    items.add(thirdItem);
    final recordIds =
        await ProductionEntrySaveCoordinator(repository: repository).save(
          workDate: '2026-11-10',
          recordType: 'writeoff',
          templateTitle: 'Списание со складов',
          employeeName: 'Тест',
          employeeRole: 'Кондитер',
          items: items,
          hasMoySkladItems: true,
          defaultOrganizationId: 'organization-main',
        );
    expect(recordIds, hasLength(1));
    final recordId = recordIds.single;
    final savedRecord = (await repository.getRecordById(recordId))!;
    final savedItems = (savedRecord['items'] as List).cast<Map>();
    expect(savedItems, hasLength(3));
    expect(
      savedItems.map(
        (item) =>
            (jsonDecode(item['config_json'] as String)
                as Map)['_writeoffSnapshot'],
      ),
      everyElement(isA<Map>()),
    );

    final created = <String, Map<String, dynamic>>{};
    var createBatchRequests = 0;
    var documentReads = 0;
    List<Map>? sentPayloads;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
              createBatchRequests++;
              sentPayloads = (jsonDecode(body as String) as List).cast<Map>();
              final rows = <Map<String, dynamic>>[];
              for (final payload in sentPayloads!) {
                final storeHref =
                    ((payload['store'] as Map)['meta'] as Map)['href']
                        as String;
                final id = storeHref.endsWith('store-main')
                    ? 'loss-main'
                    : 'loss-second';
                created[id] = Map<String, dynamic>.from(payload);
                rows.add({
                  'id': id,
                  'externalCode': payload['externalCode'],
                  'applicable': true,
                  'meta': {
                    'href':
                        'https://api.moysklad.ru/api/remap/1.2/entity/loss/$id',
                    'type': 'loss',
                    'mediaType': 'application/json',
                  },
                });
              }
              return jsonResponse(200, jsonEncode(rows.reversed.toList()));
            }
            if (method == 'GET') {
              documentReads++;
              throw StateError(
                'A successful collection response must not trigger verification GETs',
              );
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncWriteoffRecord(recordId);

    expect(result.success, isTrue);
    expect(result.sentCount, 2);
    expect(result.verifiedWriteoffPositionCount, 3);
    expect(createBatchRequests, 1);
    expect(sentPayloads, hasLength(2));
    expect(documentReads, 0);
    expect(created, hasLength(2));
    expect(created['loss-main']!['positions'], hasLength(2));
    expect(created['loss-second']!['positions'], hasLength(1));
    final saved = (await repository.getRecordById(recordId))!;
    final completedItems = (saved['items'] as List).cast<Map>();
    expect(
      completedItems.map((item) => item['sync_status']),
      everyElement('synced'),
    );
    expect(
      completedItems.map((item) => item['moysklad_document_id']),
      ['loss-main', 'loss-main', 'loss-second'],
    );
  });

  test('blocks write-off sync when a saved item differs from its immutable snapshot', () async {
    final item = writeoffItems().first;
    final config = Map<String, dynamic>.from(item['config'] as Map);
    config['_writeoffSnapshot'] =
        ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
          item: item,
          config: config,
          defaultOrganizationId: '',
        );
    final changedItem = {...item, 'quantity': 99, 'config': config};
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Изменённое списание',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [changedItem],
    );
    var requestCount = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            requestCount++;
            throw StateError(
              'Snapshot mismatch must block all remote requests',
            );
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncWriteoffRecord(recordId);

    expect(result.success, isFalse);
    expect(requestCount, 0);
    expect(result.errors.join(' '), contains('Состав списания изменился'));
  });

  test('new document visibility wait defaults to five seconds', () {
    expect(
      ProductionWorkplaceSyncService.defaultCreationVisibilityDelay,
      const Duration(seconds: 5),
    );
  });

  test('does not sync a record after its deletion has started', () async {
    final recordId = await createWriteoffRecord();
    await repository.beginRecordDeletion(recordId);
    var requestCount = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            requestCount++;
            throw StateError(
              'No remote request is expected for a deleting record',
            );
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).syncRecord(recordId);

    expect(result.success, isTrue);
    expect(result.skippedCount, 1);
    expect(result.sentCount, 0);
    expect(requestCount, 0);
    expect(
      (await repository.getRecordById(recordId))?['deletion_state'],
      'pending',
    );
  });

  test('typed sync scopes select only their own item types', () {
    expect(
      ProductionSyncScope.production.includesItemType('production'),
      isTrue,
    );
    expect(
      ProductionSyncScope.production.includesItemType('writeoff'),
      isFalse,
    );
    expect(ProductionSyncScope.writeoff.includesItemType('writeoff'), isTrue);
    expect(
      ProductionSyncScope.writeoff.includesItemType('processing'),
      isFalse,
    );
    expect(ProductionSyncScope.all.includesItemType('writeoff'), isTrue);
  });

  test('typed item sync statuses preserve persisted values and semantics', () {
    expect(
      ProductionItemSyncStatus.fromStorage('pending_update'),
      ProductionItemSyncStatus.pendingUpdate,
    );
    expect(ProductionItemSyncStatus.pendingCheck.storageValue, 'pending_check');
    expect(ProductionItemSyncStatus.pendingCheck.isInFlight, isFalse);
    expect(ProductionItemSyncStatus.sending.isInFlight, isFalse);
    expect(ProductionItemSyncStatus.synced.needsSync, isFalse);
    expect(ProductionItemSyncStatus.error.isTerminalFailure, isTrue);
    expect(
      ProductionItemSyncStatus.fromStorage('future_status'),
      ProductionItemSyncStatus.unknown,
    );
  });

  test('sync status transition policy allows recovery and rejects terminal regressions', () {
    expect(
      ProductionItemSyncStatus.local.canTransitionTo(
        ProductionItemSyncStatus.sending,
      ),
      isTrue,
    );
    expect(
      ProductionItemSyncStatus.pendingCheck.canTransitionTo(
        ProductionItemSyncStatus.local,
      ),
      isTrue,
    );
    expect(
      ProductionItemSyncStatus.error.canTransitionTo(
        ProductionItemSyncStatus.pending,
      ),
      isTrue,
    );
    expect(
      ProductionItemSyncStatus.synced.canTransitionTo(
        ProductionItemSyncStatus.sending,
      ),
      isFalse,
    );
    expect(
      () => ProductionItemSyncStatus.synced.transitionTo(
        ProductionItemSyncStatus.sending,
      ),
      throwsStateError,
    );
    expect(
      ProductionItemSyncStatus.unknown.transitionTo(
        ProductionItemSyncStatus.local,
      ),
      ProductionItemSyncStatus.local,
    );
  });

  test('write-off queue failure does not prevent production queue from syncing the same record', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Смешанная работа',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 8,
          'quantity_unit': 'шт',
          'config': {
            'needsMoySklad': true,
            'piecesPerWhole': 1,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
        ...snapshotWriteoffItems(),
      ],
    );
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (uri.path.endsWith('/entity/loss') && method == 'POST') {
              return jsonResponse(503, '{"message":"loss endpoint down"}');
            }
            if (uri.path.endsWith('/entity/processing') && method == 'POST') {
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'processing-independent',
                  'externalCode': (jsonDecode(body as String) as List).single['externalCode'],
                  'applicable': true,
                  'meta': {
                    'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-independent',
                    'type': 'processing',
                    'mediaType': 'application/json',
                  },
                }),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith(
                  '/entity/processing/processing-independent',
                )) {
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'processing-independent',
                  'externalCode':
                      'lzakup-workplace-item-${((await repository.getRecordById(recordId))!['items'] as List).cast<Map>().firstWhere((x) => x['item_type'] == 'production')['sync_uuid']}',
                  'applicable': true,
                }),
              );
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );
    final service = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    );

    final failedWriteoff = await service.syncWriteoffRecord(recordId);
    final successfulProduction = await service.syncProductionRecord(recordId);
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();

    expect(failedWriteoff.success, isFalse);
    expect(failedWriteoff.retryable, isFalse);
    expect(successfulProduction.success, isTrue);
    expect(
      items.firstWhere(
        (item) => item['item_type'] == 'production',
      )['sync_status'],
      'synced',
    );
    expect(
      items
          .where((item) => item['item_type'] == 'writeoff')
          .map((item) => item['sync_status']),
      everyElement('error'),
    );
  });

  test('production queue failure does not prevent write-off queue from syncing the same record', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Смешанная работа',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_plan_id': '',
          'quantity': 8,
          'quantity_unit': 'шт',
          'config': {
            'needsMoySklad': true,
            'piecesPerWhole': 1,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
        ...snapshotWriteoffItems(),
      ],
    );
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (uri.path.endsWith('/entity/loss') && method == 'POST') {
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'loss-independent',
                  'externalCode': (jsonDecode(body as String) as List).single['externalCode'],
                  'applicable': true,
                  'meta': {
                    'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-independent',
                    'type': 'loss',
                    'mediaType': 'application/json',
                  },
                }),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith('/entity/loss/loss-independent/positions')) {
              return jsonResponse(
                200,
                jsonEncode({
                  'rows': [
                    {
                      'assortment': {
                        'meta': {
                          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
                        },
                      },
                      'quantity': 2,
                    },
                    {
                      'assortment': {
                        'meta': {
                          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-flour',
                        },
                      },
                      'quantity': 3,
                    },
                  ],
                }),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith('/entity/loss/loss-independent')) {
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'loss-independent',                  'externalCode': await writeoffExternalCode(recordId),
                  'store': {
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/store-main',
                    },
                  },
                  'organization': {
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/organization/organization-main',
                    },
                  },
                  'applicable': true,
                }),
              );
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );
    final service = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    );

    final failedProduction = await service.syncProductionRecord(recordId);
    final successfulWriteoff = await service.syncWriteoffRecord(recordId);
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();

    expect(failedProduction.success, isFalse);
    expect(successfulWriteoff.success, isTrue);
    expect(
      items.firstWhere(
        (item) => item['item_type'] == 'production',
      )['sync_status'],
      'error',
    );
    expect(
      items
          .where((item) => item['item_type'] == 'writeoff')
          .map((item) => item['sync_status']),
      everyElement('synced'),
    );
    expect(record['sync_status'], 'error');
  });

  test(
    'global emergency stop blocks manual sync before any API request',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Остановленная работа',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'moysklad_plan_id': 'plan-napoleon',
            'quantity': 1,
            'quantity_unit': 'шт',
            'config': {'needsMoySklad': true},
          },
        ],
      );
      await repository.stopAllSync(reason: 'test');
      var requests = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              requests++;
              throw StateError('The emergency stop must block every request');
            },
      );

      final result = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).syncRecord(recordId);

      expect(result.success, isFalse);
      expect(result.emergencyStopped, isTrue);
      expect(requests, 0);
    },
  );

  test(
    'automatic sync is disabled and never sends without a manual action',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Приостановленная очередь',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'moysklad_plan_id': 'plan-napoleon',
            'quantity': 1,
            'quantity_unit': 'шт',
            'config': {'needsMoySklad': true},
          },
        ],
      );
      var requests = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              requests++;
              throw StateError('Manual sync transport failure');
            },
      );

      final result = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).syncProductionRecord(recordId, automatic: true);

      expect(result.success, isFalse);
      expect(result.queueStopped, isFalse);
      expect(result.message, contains('Автоматическая отправка отключена'));
      expect(requests, 0);
    },
  );

  test('stops a multi-warehouse write-off after partial success', () async {
    final items = snapshotWriteoffItems();
    final secondWarehouseItem = Map<String, dynamic>.from(items.first);
    secondWarehouseItem
      ..['item_name'] = 'Масло'
      ..['moysklad_plan_id'] = 'product-oil'
      ..['quantity'] = 4;
    final secondConfig = Map<String, dynamic>.from(
      secondWarehouseItem['config'] as Map,
    );
    secondConfig
      ..['productsStoreId'] = 'store-second'
      ..['sourceMeta'] = {
        'href':
            'https://api.moysklad.ru/api/remap/1.2/entity/product/product-oil',
        'type': 'product',
        'mediaType': 'application/json',
      };
    secondConfig['_writeoffSnapshot'] =
        ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
          item: secondWarehouseItem,
          config: secondConfig,
          defaultOrganizationId: 'organization-main',
        );
    secondWarehouseItem['config'] = secondConfig;

    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Списание с двух складов',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [...items, secondWarehouseItem],
    );
    final created = <String, Map<String, dynamic>>{};
    var postCount = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
              postCount++;
              final payloads = (jsonDecode(body as String) as List).cast<Map>();
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'loss-main',
                    'externalCode': payloads[0]['externalCode'],
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-main',
                      'type': 'loss',
                      'mediaType': 'application/json',
                    },
                  },
                  {
                    'errors': [
                      {'error': 'second warehouse unavailable'},
                    ],
                  },
                ]),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith('/entity/loss/loss-main/positions')) {
              final positions = (created['loss-main']!['positions'] as List)
                  .cast<Map>();
              return jsonResponse(
                200,
                jsonEncode({
                  'rows': positions
                      .map(
                        (position) => {
                          'assortment': position['assortment'],
                          'quantity': position['quantity'],
                        },
                      )
                      .toList(),
                }),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith('/entity/loss/loss-main')) {
              final payload = created['loss-main']!;
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'loss-main',
                  'externalCode': payload['externalCode'],
                  'store': payload['store'],
                  'organization': payload['organization'],
                  'applicable': true,
                  'meta': {
                    'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-main',
                    'type': 'loss',
                    'mediaType': 'application/json',
                  },
                }),
              );
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncWriteoffRecord(recordId);
    final saved = (await repository.getRecordById(recordId))!;
    final savedItems = (saved['items'] as List).cast<Map>();

    expect(result.success, isFalse);
    expect(result.queueStopped, isTrue);
    expect(result.sentCount, 1);
    expect(postCount, 1);
    expect(
      savedItems
          .where(
            (item) =>
                (jsonDecode(item['config_json'] as String)
                    as Map)['productsStoreId'] ==
                'store-main',
          )
          .map((item) => item['sync_status']),
      everyElement('synced'),
    );
    expect(
      savedItems
          .where(
            (item) =>
                (jsonDecode(item['config_json'] as String)
                    as Map)['productsStoreId'] ==
                'store-second',
          )
          .map((item) => item['sync_status']),
      everyElement('error'),
    );
  });

  test('creates a production document from the saved local record', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Тестовое производство',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 8,
          'quantity_unit': 'шт',
          'config': {
            'needsMoySklad': true,
            'piecesPerWhole': 1,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
      ],
    );
    var createRequests = 0;
    Map<String, dynamic>? postedPayload;
    final requestOrder = <String>[];

    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            requestOrder.add('$method ${uri.path}');
            if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
              createRequests++;
              final payloads = (jsonDecode(body!) as List).cast<Map>();
              postedPayload = Map<String, dynamic>.from(payloads.single);
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'processing-1',
                    'externalCode': postedPayload?['externalCode'],
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-1',
                      'type': 'processing',
                      'mediaType': 'application/json',
                    },
                  },
                ]),
              );
            }
            if (method == 'GET' &&
                uri.path.endsWith('/entity/processing/processing-1')) {
              return jsonResponse(
                200,
                jsonEncode({
                  'id': 'processing-1',
                  'externalCode': postedPayload?['externalCode'],
                  'applicable': true,
                  'meta': {
                    'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-1',
                  },
                }),
              );
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncRecord(recordId);

    expect(result.success, isTrue);
    expect(result.sentCount, 1);
    expect(createRequests, 1);
    expect(requestOrder, hasLength(1));
    expect(requestOrder.single, startsWith('POST '));
    expect(
      postedPayload?['processingPlan']['meta']['href'],
      contains('/entity/processingplan/plan-napoleon'),
    );
    expect(
      postedPayload?['productsStore']['meta']['href'],
      contains('/entity/store/store-products'),
    );
    expect(
      postedPayload?['materialsStore']['meta']['href'],
      contains('/entity/store/store-materials'),
    );
  });

  test('a journal for another record does not block a safe independent send', () async {
    const config = {
      'needsMoySklad': true,
      'piecesPerWhole': 1,
      'organizationId': 'organization-main',
      'productsStoreId': 'store-products',
      'materialsStoreId': 'store-materials',
    };
    Future<int> createRecord(String title) => repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: title,
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': title,
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 1,
          'quantity_unit': 'шт',
          'config': config,
        },
      ],
    );

    final targetRecordId = await createRecord('Независимая запись');
    final otherRecordId = await createRecord('Запись с неопределённым результатом');
    final otherRecord = (await repository.getRecordById(otherRecordId))!;
    final otherItem = (otherRecord['items'] as List).single as Map;
    await repository.saveRemoteOperationJournal(
      recordId: otherRecordId,
      itemId: otherItem['id'] as int,
      operation: const {
        'operation': 'sync_document',
        'action': 'create',
        'phase': 'request_sent',
        'item_type': 'production',
        'external_code': 'other-record-external-code',
        'payload_snapshot': {},
      },
    );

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
        if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
          final payload = (jsonDecode(body as String) as List).single as Map;
          return jsonResponse(200, jsonEncode([
            {
              'id': 'independent-processing',
              'externalCode': payload['externalCode'],
              'applicable': true,
              'meta': {
                'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/independent-processing',
                'type': 'processing',
                'mediaType': 'application/json',
              },
            },
          ]));
        }
        throw StateError('Unexpected request: $method $uri');
      },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncRecord(targetRecordId);

    expect(result.success, isTrue, reason: result.message);
    final target = (await repository.getRecordById(targetRecordId))!;
    final targetItem = (target['items'] as List).single as Map;
    expect(targetItem['sync_status'], 'synced');
    expect(targetItem['moysklad_document_id'], 'independent-processing');
  });

  test('rejects duplicate and different-record sends while a manual send is active', () async {
    final config = {
      'needsMoySklad': true,
      'piecesPerWhole': 1,
      'organizationId': 'organization-main',
      'productsStoreId': 'store-products',
      'materialsStoreId': 'store-materials',
    };
    Future<int> createRecord(String title) => repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: title,
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': title,
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 1,
          'quantity_unit': 'шт',
          'config': config,
        },
      ],
    );
    final firstRecordId = await createRecord('Первая');
    final secondRecordId = await createRecord('Вторая');
    final releaseFirst = Completer<void>();
    final firstRequestStarted = Completer<void>();
    var requests = 0;
    var activeRequests = 0;
    var maxActiveRequests = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
              requests++;
              activeRequests++;
              if (activeRequests > maxActiveRequests) {
                maxActiveRequests = activeRequests;
              }
              final requestNumber = requests;
              if (requestNumber == 1) {
                if (!firstRequestStarted.isCompleted) {
                  firstRequestStarted.complete();
                }
                await releaseFirst.future;
              }
              activeRequests--;
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'processing-$requestNumber',
                    'externalCode': (jsonDecode(body as String) as List).single['externalCode'],
                    'applicable': true,
                    'meta': {
                      'href':
                          'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-$requestNumber',
                    },
                  },
                ]),
              );
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );
    final service = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    );

    final first = service.syncProductionRecord(firstRecordId);
    final duplicateTap = service.syncProductionRecord(firstRecordId);
    final second = service.syncProductionRecord(secondRecordId);
    await firstRequestStarted.future.timeout(const Duration(seconds: 5));

    expect(requests, 1);
    expect(maxActiveRequests, 1);
    final duplicateResult = await duplicateTap;
    final secondResult = await second;

    expect(duplicateResult.success, isFalse);
    expect(
      duplicateResult.message,
      'Предыдущий документ ещё не отправлен. Дождитесь завершения отправки.',
    );
    expect(secondResult.success, isFalse);
    expect(secondResult.message, duplicateResult.message);
    expect(requests, 1);
    expect(maxActiveRequests, 1);

    releaseFirst.complete();
    final firstResult = await first;
    expect(firstResult.success, isTrue);
    expect(requests, 1);
    expect(maxActiveRequests, 1);

    // A fresh manual tap after completion starts normally; the rejected
    // second request was not silently queued for later execution.
    final retryAfterCompletion = await service.syncProductionRecord(
      secondRecordId,
    );
    expect(retryAfterCompletion.success, isTrue);
    expect(requests, 2);
    expect(maxActiveRequests, 1);
  });

  for (final scenario in ['reversed', 'missing', 'duplicate code', 'duplicate id',
      'wrong plan', 'wrong quantity', 'foreign', 'no code']) {
    test('bind cookie and tube by identity: $scenario', () async {
      final recordId = await repository.createRecord(
        workDate: '2026-12-24',
        recordType: 'production',
        title: 'Выпечка',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          for (final cookie in [true, false])
            {
              'item_type': 'production',
              'item_name': cookie ? 'Печенье шоколадное' : 'Трубочки',
              'moysklad_plan_id': cookie ? 'cookie' : 'tube',
              'quantity': cookie ? 210 : 1220,
              'quantity_unit': 'шт',
              'config': {
                'needsMoySklad': true,
                'organizationId': 'org',
                'productsStoreId': 'products',
                'materialsStoreId': 'materials',
              },
            },
        ],
      );
      final calls = <String>[];
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method, required uri, required headers, body,
          required connectionTimeout, required requestTimeout,
        }) async {
          calls.add(method);
          if (method == 'GET') return jsonResponse(200, '{"rows":[]}');
          final sent = (jsonDecode(body as String) as List).cast<Map>();
          final cookie = <String, dynamic>{
            ...sent.first, 'id': 'cookie-id', 'applicable': true,
          };
          final tube = <String, dynamic>{
            ...sent.last, 'id': 'tube-id', 'applicable': true,
          };
          if (scenario == 'duplicate code') cookie['externalCode'] = tube['externalCode'];
          if (scenario == 'duplicate id') cookie['id'] = tube['id'];
          if (scenario == 'wrong plan') cookie['processingPlan'] = tube['processingPlan'];
          if (scenario == 'wrong quantity') cookie['quantity'] = 1220;
          if (scenario == 'foreign') cookie['externalCode'] = 'other';
          if (scenario == 'no code') cookie.remove('externalCode');
          return jsonResponse(200, jsonEncode([tube, if (scenario != 'missing') cookie]));
        },
      );
      final service = ProductionWorkplaceSyncService(
        repository: repository, api: api, wait: (_) async {},
      );
      final result = await service.syncProductionRecord(recordId);
      final saved = (await repository.getRecordById(recordId))!;
      final items = (saved['items'] as List).cast<Map>();
      expect(calls, ['POST']);
      expect(items.first['quantity'], 210);
      expect(items.last['quantity'], 1220);
      expect(result.success, scenario == 'reversed');
      expect(items.first['moysklad_document_id'], scenario == 'reversed' ? 'cookie-id' : null);
      expect(items.last['moysklad_document_id'], scenario.startsWith('duplicate') ? null : 'tube-id');
      if (scenario != 'reversed') {
        expect(await repository.getPendingRemoteOperationJournals(), isNotEmpty);
        await service.syncProductionRecord(recordId);
        expect(calls.where((method) => method == 'POST'), hasLength(1));
      }
    });
  }

  test('sends multiple production works in one request and stores partial results per item', () async {
    final config = {
      'needsMoySklad': true,
      'piecesPerWhole': 1,
      'organizationId': 'organization-main',
      'productsStoreId': 'store-products',
      'materialsStoreId': 'store-materials',
    };
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Пакет производства',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 8,
          'quantity_unit': 'шт',
          'config': config,
        },
        {
          'item_type': 'production',
          'item_name': 'Медовик',
          'moysklad_plan_id': 'plan-medovik',
          'quantity': 5,
          'quantity_unit': 'шт',
          'config': config,
        },
      ],
    );
    var createRequests = 0;
    List<Map>? sentPayloads;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
              createRequests++;
              sentPayloads = (jsonDecode(body as String) as List).cast<Map>();
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'processing-first',
                    'externalCode': sentPayloads![0]['externalCode'],
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-first',
                    },
                  },
                  {
                    'errors': [
                      {'error': 'Неверная технологическая карта'},
                    ],
                  },
                ]),
              );
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).syncProductionRecord(recordId);
    final saved = (await repository.getRecordById(recordId))!;
    final savedItems = (saved['items'] as List).cast<Map>();

    expect(createRequests, 1);
    expect(sentPayloads, hasLength(2));
    expect(result.success, isFalse);
    expect(result.sentCount, 1);
    expect(savedItems.map((item) => item['sync_status']), ['synced', 'error']);
    expect(savedItems.first['moysklad_document_id'], 'processing-first');
    expect(savedItems.last['moysklad_document_id'], isNull);
  });

  test('a successful batch create response marks the write-off sent without verification GETs', () async {
    final recordId = await createWriteoffRecord();
    var createRequests = 0;
    var documentReads = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
              createRequests++;
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'loss-created-once',
                    'externalCode': await writeoffExternalCode(recordId),
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-created-once',
                      'type': 'loss',
                      'mediaType': 'application/json',
                    },
                  },
                ]),
              );
            }
            if (method == 'GET' && uri.path.contains('/entity/loss/')) {
              documentReads++;
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncWriteoffRecord(recordId);

    expect(result.success, isTrue);
    expect(createRequests, 1);
    expect(documentReads, 0);
    final saved = (await repository.getRecordById(recordId))!;
    final savedItems = (saved['items'] as List).cast<Map>();
    expect(
      savedItems.map((item) => item['sync_status']),
      everyElement('synced'),
    );
    expect(
      savedItems.map((item) => item['moysklad_document_id']),
      everyElement('loss-created-once'),
    );
  });

  test(
    'does not repeat a batch POST when the previous result is ambiguous',
    () async {
      final recordId = await createWriteoffRecord();
      var createRequests = 0;

      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              if (method == 'GET' && uri.path.endsWith('/entity/loss')) {
                return jsonResponse(200, '{"rows":[]}');
              }
              if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
                createRequests++;
                return jsonResponse(
                  503,
                  '{"message":"Temporary server failure"}',
                );
              }
              throw StateError('Unexpected MoySklad request: $method $uri');
            },
      );
      final sync = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      );

      final firstAttempt = await sync.syncRecord(recordId);
      final restartedSync = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      );
      final secondAttempt = await restartedSync.syncRecord(recordId);

      expect(firstAttempt.success, isFalse);
      expect(firstAttempt.retryable, isFalse);
      expect(secondAttempt.success, isFalse);
      expect(secondAttempt.retryable, isFalse);
      expect(createRequests, 1);
      final record = await repository.getRecordById(recordId);
      expect(
        (record!['items'] as List).cast<Map>().map(
          (item) => item['sync_status'],
        ),
        everyElement('error'),
      );
      final journals = await repository.getPendingRemoteOperationJournals();
      expect(
        journals.where(
          (operation) =>
              operation['record_id'] == recordId &&
              operation['action'] == 'create',
        ),
        hasLength(2),
      );
    },
  );
  test(
    'recovers a write-off batch accepted by MoySklad when its response is lost',
    () async {
      final recordId = await createWriteoffRecord();
      final externalCode = await writeoffExternalCode(recordId);
      var createRequests = 0;
      var remoteCreated = false;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
                createRequests++;
                remoteCreated = true;
                return jsonResponse(
                  503,
                  '{"message":"Response lost after remote commit"}',
                );
              }
              if (method == 'GET' && uri.path.endsWith('/entity/loss')) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'rows': remoteCreated
                        ? [
                            {
                              'id': 'loss-accepted-before-timeout',
                              'externalCode': externalCode,
                              'applicable': true,
                              'meta': {
                                'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-accepted-before-timeout',
                                'type': 'loss',
                                'mediaType': 'application/json',
                              },
                            },
                          ]
                        : <Map<String, dynamic>>[],
                  }),
                );
              }
              if (method == 'GET' &&
                  uri.path.endsWith(
                    '/entity/loss/loss-accepted-before-timeout/positions',
                  )) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'rows': [
                      {
                        'assortment': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
                          },
                        },
                        'quantity': 2,
                      },
                      {
                        'assortment': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-flour',
                          },
                        },
                        'quantity': 3,
                      },
                    ],
                  }),
                );
              }
              throw StateError('Unexpected MoySklad request: $method $uri');
            },
      );

      final first = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      ).syncWriteoffRecord(recordId);
      expect(first.success, isFalse);
      expect(createRequests, 1);
      expect(
        await repository.getPendingRemoteOperationJournals(),
        hasLength(2),
      );

      final restarted = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      );
      final second = await restarted.syncWriteoffRecord(recordId);

      expect(second.success, isTrue);
      expect(createRequests, 1);
      final saved = (await repository.getRecordById(recordId))!;
      final savedItems = (saved['items'] as List).cast<Map>();
      expect(
        savedItems.map((item) => item['sync_status']),
        everyElement('synced'),
      );
      expect(
        savedItems.map((item) => item['moysklad_document_id']),
        everyElement('loss-accepted-before-timeout'),
      );
      expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    },
  );

  test(
    'recovers a legacy in-flight write-off instead of creating another batch',
    () async {
      final recordId = await createWriteoffRecord();
      final record = (await repository.getRecordById(recordId))!;
      final items = (record['items'] as List).cast<Map>();
      for (final item in items) {
        await repository.updateRecordItemSyncStatus(
          itemId: item['id'] as int,
          status: ProductionItemSyncStatus.sending.storageValue,
        );
      }

      var createRequests = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              if (method == 'GET' &&
                  uri.path.endsWith('/entity/loss/recovered-loss/positions')) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'rows': [
                      {
                        'assortment': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
                          },
                        },
                        'quantity': 2,
                      },
                      {
                        'assortment': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-flour',
                          },
                        },
                        'quantity': 3,
                      },
                    ],
                  }),
                );
              }
              if (method == 'GET' && uri.path.endsWith('/entity/loss')) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'rows': [
                      {
                        'id': 'recovered-loss',
                        'applicable': true,
                        'externalCode': await writeoffExternalCode(recordId),
                        'store': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/store-main',
                          },
                        },
                        'organization': {
                          'meta': {
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/organization/organization-main',
                          },
                        },
                        'meta': {
                          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/recovered-loss',
                          'type': 'loss',
                          'mediaType': 'application/json',
                        },
                      },
                    ],
                  }),
                );
              }
              if (method == 'POST' && uri.path.endsWith('/entity/loss')) {
                createRequests++;
                return jsonResponse(
                  200,
                  jsonEncode([
                    {
                      'id': 'recovered-loss',
                      'applicable': true,
                      'externalCode': await writeoffExternalCode(recordId),
                      'meta': {
                        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/recovered-loss',
                        'type': 'loss',
                        'mediaType': 'application/json',
                      },
                    },
                  ]),
                );
              }
              throw StateError('Unexpected MoySklad request: $method $uri');
            },
      );

      final result = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      ).syncWriteoffRecord(recordId);

      expect(result.success, isTrue);
      expect(result.sentCount, 1);
      expect(createRequests, 0);
      final recovered = (await repository.getRecordById(recordId))!;
      expect(
        (recovered['items'] as List).cast<Map>().map(
          (item) => item['sync_status'],
        ),
        everyElement('synced'),
      );
      expect(
        (recovered['items'] as List).cast<Map>().map(
          (item) => item['moysklad_document_id'],
        ),
        everyElement('recovered-loss'),
      );
    },
  );

  test(
    'repository rejects invalid transitions from synced to sending',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'writeoff',
        title: 'Проверка статуса',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: writeoffItems(),
      );
      final record = (await repository.getRecordById(recordId))!;
      final itemId = ((record['items'] as List).first as Map)['id'] as int;
      await repository.updateRecordItemSyncStatus(
        itemId: itemId,
        status: ProductionItemSyncStatus.synced.storageValue,
      );

      await expectLater(
        repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: ProductionItemSyncStatus.sending.storageValue,
        ),
        throwsStateError,
      );
      final unchanged = (await repository.getRecordById(recordId))!;
      expect(
        ((unchanged['items'] as List).first as Map)['sync_status'],
        'synced',
      );
    },
  );

  test('legacy remote deletion journals are retired without MoySklad mutations', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Старая операция удаления',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_document_id': 'confirmed-processing',
          'sync_status': 'synced',
        },
      ],
    );
    final item = ((await repository.getRecordById(recordId))!['items'] as List)
        .single as Map;
    await repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: item['id'] as int,
      operation: const {
        'operation': 'delete_item_document',
        'document_id': 'confirmed-processing',
        'phase': 'requested',
      },
    );
    var requestCount = 0;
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
        requestCount++;
        return jsonResponse(200, '{}');
      },
    );

    await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).resumePendingRemoteOperations();

    expect(requestCount, 0);
    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    expect(await repository.getRecordById(recordId), isNotNull);
  });

  test('whole-record deletion is local-only even with confirmed document links', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'writeoff',
      title: 'Локальное удаление',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'moysklad_document_id': 'already-confirmed-loss',
          'sync_status': 'synced',
        },
      ],
    );
    var requestCount = 0;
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
        requestCount++;
        return jsonResponse(200, '{}');
      },
    );

    await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).deleteRecordDocuments(recordId);

    expect(await repository.getRecordById(recordId), isNull);
    expect(requestCount, 0);
  });

  test(
    'uses the edited work date and journals the exact payload before POST',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Дата после редактирования',
        employeeName: 'Тест',        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'moysklad_plan_id': 'plan-napoleon',
            'quantity': 8,
            'quantity_unit': 'шт',
            'config': {
              'needsMoySklad': true,
              'piecesPerWhole': 1,
              'organizationId': 'organization-main',
              'productsStoreId': 'store-products',
              'materialsStoreId': 'store-materials',
            },
          },
        ],
      );
      await repository.updateRecord(
        recordId: recordId,
        workDate: '2026-11-14',
        title: 'Дата после редактирования',
      );
      String? sentMoment;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
                final payload = Map<String, dynamic>.from(
                  (jsonDecode(body!) as List).single as Map,
                );
                sentMoment = payload['moment']?.toString();
                final journals = await repository
                    .getPendingRemoteOperationJournals();
                expect(journals, hasLength(1));
                expect(journals.single['action'], 'create');
                expect(journals.single['phase'], 'request_sent');
                expect(journals.single['payload_snapshot'], isA<Map>());
                return jsonResponse(
                  200,
                  jsonEncode([
                    {
                      'id': 'processing-edited-date',
                      'externalCode': payload['externalCode'],
                      'applicable': true,
                      'meta': {
                        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-edited-date',
                        'type': 'processing',
                        'mediaType': 'application/json',
                      },
                    },
                  ]),
                );
              }
              if (method == 'GET' &&
                  uri.path.endsWith(
                    '/entity/processing/processing-edited-date',
                  )) {
                final item =
                    ((await repository.getRecordById(recordId))!['items']
                            as List)
                        .cast<Map>()
                        .single;
                return jsonResponse(
                  200,
                  jsonEncode({
                    'id': 'processing-edited-date',
                    'externalCode':
                        'lzakup-workplace-item-${item['sync_uuid']}',
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-edited-date',
                    },
                  }),
                );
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
      expect(sentMoment, startsWith('2026-11-14'));
      expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    },
  );

  test(
    'recovers a created document if its returned ID could not be persisted',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Сбой сохранения ID',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'moysklad_plan_id': 'plan-napoleon',
            'quantity': 8,
            'quantity_unit': 'шт',
            'config': {
              'needsMoySklad': true,
              'piecesPerWhole': 1,
              'organizationId': 'organization-main',
              'productsStoreId': 'store-products',
              'materialsStoreId': 'store-materials',
            },
          },
        ],
      );
      final guardedRepository = _FailFirstDocumentIdRepository(
        databaseHelper: helper,
      );
      var createRequests = 0;
      var recoverySearches = 0;
      String? expectedExternalCode;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport:
            ({
              required method,
              required uri,
              required headers,
              body,
              required connectionTimeout,
              required requestTimeout,
            }) async {
              if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
                createRequests++;
                final payload = Map<String, dynamic>.from(
                  (jsonDecode(body!) as List).single as Map,
                );
                expectedExternalCode = payload['externalCode']?.toString();
                return jsonResponse(
                  200,
                  jsonEncode([
                    {
                      'id': null,
                      'externalCode': expectedExternalCode,
                      'applicable': true,
                      'meta': {
                        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-id-persist-failed',
                        'type': 'processing',
                        'mediaType': 'application/json',
                      },
                    },
                  ]),
                );
              }
              if (method == 'GET' && uri.path.endsWith('/entity/processing')) {
                recoverySearches++;
                return jsonResponse(
                  200,
                  jsonEncode({
                    'rows': [
                      {
                        'id': 'processing-id-persist-failed',
                        'externalCode': expectedExternalCode,
                        'applicable': true,
                        'meta': {
                          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/processing-id-persist-failed',
                          'type': 'processing',
                          'mediaType': 'application/json',
                        },
                      },
                    ],
                  }),
                );
              }
              throw StateError('Unexpected MoySklad request: $method $uri');
            },
      );
      final service = ProductionWorkplaceSyncService(
        repository: guardedRepository,
        api: api,
        wait: (_) async {},
      );

      final first = await service.syncProductionRecord(recordId);
      final afterFirst = (await guardedRepository.getRecordById(recordId))!;
      final firstItem = ((afterFirst['items'] as List).single as Map);
      expect(first.success, isFalse);
      expect(firstItem['sync_status'], 'error');
      expect(firstItem['moysklad_document_id'], isNull);
      expect(
        (await guardedRepository.getPendingRemoteOperationJournals()),
        hasLength(1),
      );

      final second = await service.syncProductionRecord(recordId);
      final afterSecond = (await guardedRepository.getRecordById(recordId))!;
      final secondItem = ((afterSecond['items'] as List).single as Map);
      expect(second.success, isTrue);
      expect(createRequests, 1);
      expect(recoverySearches, 1);
      expect(secondItem['sync_status'], 'synced');
      expect(secondItem['moysklad_document_id'], 'processing-id-persist-failed');
      expect(
        await guardedRepository.getPendingRemoteOperationJournals(),
        isEmpty,
      );
    },
  );

  test('single-item retry sends only the selected failed production work', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-18',
      recordType: 'production',
      title: 'Частичная отправка',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Уже отправленная работа',
          'moysklad_plan_id': 'plan-sent',
          'quantity': 1,
          'quantity_unit': 'шт',
          'config': {
            'needsMoySklad': true,
            'piecesPerWhole': 1,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
        {
          'item_type': 'production',
          'item_name': 'Работа с ошибкой',
          'moysklad_plan_id': 'plan-failed',
          'quantity': 2,
          'quantity_unit': 'шт',
          'sync_status': 'error',
          'sync_error': 'МойСклад отклонил строку',
          'config': {
            'needsMoySklad': true,
            'piecesPerWhole': 1,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
      ],
    );
    final initial = (await repository.getRecordById(recordId))!;
    final initialItems = (initial['items'] as List).cast<Map>();
    final sentItemId = initialItems.first['id'] as int;
    final failedItemId = initialItems.last['id'] as int;
    await repository.updateRecordItemSyncStatus(
      itemId: sentItemId,
      status: 'synced',
      documentId: null,
    );

    List<Map>? postedPayloads;
    var createRequests = 0;
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport:
          ({
            required method,
            required uri,
            required headers,
            body,
            required connectionTimeout,
            required requestTimeout,
          }) async {
            if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
              createRequests++;
              postedPayloads = (jsonDecode(body as String) as List).cast<Map>();
              return jsonResponse(
                200,
                jsonEncode([
                  {
                    'id': 'retried-processing',
                    'externalCode': postedPayloads!.single['externalCode'],
                    'applicable': true,
                    'meta': {
                      'href': 'https://api.moysklad.ru/api/remap/1.2/entity/processing/retried-processing',
                      'type': 'processing',
                      'mediaType': 'application/json',
                    },
                  },
                ]),
              );
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
      wait: (_) async {},
    ).syncRecordItem(recordId, failedItemId);

    final refreshed = (await repository.getRecordById(recordId))!;
    final refreshedItems = (refreshed['items'] as List).cast<Map>();
    expect(result.success, isTrue);
    expect(createRequests, 1);
    expect(postedPayloads, hasLength(1));
    expect(jsonEncode(postedPayloads!.single), contains('plan-failed'));
    expect(jsonEncode(postedPayloads!.single), isNot(contains('plan-sent')));
    expect(
      refreshedItems.firstWhere((item) => item['id'] == sentItemId)['moysklad_document_id'],
      isNull,
    );
    expect(
      refreshedItems.firstWhere((item) => item['id'] == failedItemId)['sync_status'],
      'synced',
    );
    expect(
      refreshedItems.firstWhere((item) => item['id'] == failedItemId)['moysklad_document_id'],
      'retried-processing',
    );
  });


}
