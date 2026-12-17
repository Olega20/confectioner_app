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

  test('marks only matching linked production and write-off documents found in trash', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Работа с удалёнными документами',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'moysklad_plan_id': 'plan-napoleon',
          'quantity': 8,
          'quantity_unit': 'шт',
          'config': {'needsMoySklad': true},
        },
        {
          'item_type': 'production',
          'item_name': 'Киш с лососем',
          'moysklad_plan_id': 'plan-quiche',
          'quantity': 1,
          'quantity_unit': 'шт',
          'config': {'needsMoySklad': true},
        },
        writeoffItems().first,
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();
    final productionItems = items
        .where((item) => item['item_type'] == 'production')
        .toList();
    final production = productionItems[0];
    final activeProduction = productionItems[1];
    final writeoff = items.firstWhere(
      (item) => item['item_type'] == 'writeoff',
    );
    await repository.updateRecordItemSyncStatus(
      itemId: production['id'] as int,
      status: 'synced',
      documentId: 'trashed-processing',
    );
    await repository.updateRecordItemSyncStatus(
      itemId: activeProduction['id'] as int,
      status: 'synced',
      documentId: 'still-active-processing',
    );
    await repository.updateRecordItemSyncStatus(
      itemId: writeoff['id'] as int,
      status: 'synced',
      documentId: 'trashed-loss',
    );

    final productionCode = 'lzakup-workplace-item-${production['sync_uuid']}';
    final writeoffCode =
        'lzakup-workplace-record-${record['sync_uuid']}-writeoff';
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
            expect(method, 'GET');
            expect(
              uri.queryParameters['filter'],
              startsWith('isDeleted=true;externalCode='),
            );
            final code = uri.queryParameters['filter']!
                .split('externalCode=')
                .last;
            if (uri.path.endsWith('/entity/processing')) {
              return jsonResponse(
                200,
                jsonEncode({
                  'rows': [
                    {
                      'id': 'another-document',
                      'externalCode': 'another-workplace-record',
                    },
                    {
                      'id': 'trashed-processing',
                      'externalCode': productionCode,
                    },
                  ],
                }),
              );
            }
            if (uri.path.endsWith('/entity/loss')) {
              return jsonResponse(
                200,
                jsonEncode({
                  'rows': code == writeoffCode
                      ? [
                          {'id': 'trashed-loss', 'externalCode': writeoffCode},
                        ]
                      : <Map<String, dynamic>>[],
                }),
              );
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    // Reload after updating the linked document IDs; the earlier record map
    // is only a snapshot and does not reflect repository updates.
    final recordWithLinks = (await repository.getRecordById(recordId))!;
    final changed = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).reconcileTrashedDocuments([recordWithLinks]);

    final refreshed = (await repository.getRecordById(recordId))!;
    final refreshedItems = (refreshed['items'] as List).cast<Map>();
    expect(changed, 2);
    expect(
      refreshedItems.firstWhere(
        (item) => item['item_name'] == 'Наполеон',
      )['sync_status'],
      'deleted',
    );
    expect(
      refreshedItems.firstWhere(
        (item) => item['item_name'] == 'Сахар',
      )['sync_status'],
      'deleted',
    );
    expect(
      refreshedItems.firstWhere(
        (item) => item['item_name'] == 'Киш с лососем',
      )['sync_status'],
      'synced',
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
              return jsonResponse(200, jsonEncode(rows));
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
    expect(completedItems.map((item) => item['moysklad_document_id']).toSet(), {
      'loss-main',
      'loss-second',
    });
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

  test(
    'item deletion treats an already missing remote write-off as complete',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'writeoff',
        title: 'Тестовое списание',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            ...writeoffItems().first,
            'moysklad_document_id': 'already-removed-loss',
            'sync_status': 'synced',
          },
        ],
      );
      final record = (await repository.getRecordById(recordId))!;
      final item = Map<String, dynamic>.from(
        (record['items'] as List).first as Map,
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
              if (method == 'GET' &&
                  uri.path.endsWith('/entity/loss/already-removed-loss')) {
                return jsonResponse(404, '{"message":"Not found"}');
              }
              throw StateError('Unexpected request: $method $uri');
            },
      );

      await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).deleteRecordItemDocument(recordId: recordId, item: item);
      await repository.deleteRecordItemLocally(item['id'] as int, recordId);

      expect(requestCount, 1);
    },
  );

  test('remote item deletion cannot overlap an active global sync', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Удаление под общей блокировкой',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          ...writeoffItems().first,
          'moysklad_document_id': 'locked-loss',
          'sync_status': 'synced',
        },
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final item = Map<String, dynamic>.from(
      (record['items'] as List).first as Map,
    );
    expect(await repository.tryAcquireGlobalSyncLock('active-sync'), isTrue);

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
              'Remote request must not start while sync is locked',
            );
          },
    );

    await expectLater(
      ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).deleteRecordItemDocument(recordId: recordId, item: item),
      throwsStateError,
    );
    expect(requestCount, 0);
    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    await repository.releaseGlobalSyncLock('active-sync');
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

  test(
    'manual sync cannot start while remote item deletion holds the lease',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Параллельное удаление и отправка',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'quantity': 1,
            'quantity_unit': 'шт',
            'moysklad_plan_id': 'plan-1',
            'moysklad_document_id': 'processing-being-deleted',
            'sync_status': 'synced',
          },
        ],
      );
      final record = (await repository.getRecordById(recordId))!;
      final item = Map<String, dynamic>.from(
        (record['items'] as List).single as Map,
      );
      final requestStarted = Completer<void>();
      final releaseResponse = Completer<void>();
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
              if (method == 'GET' &&
                  uri.path.endsWith(
                    '/entity/processing/processing-being-deleted',
                  )) {
                if (!requestStarted.isCompleted) requestStarted.complete();
                await releaseResponse.future;
                return jsonResponse(404, '{"message":"Not found"}');
              }
              if (method == 'POST') postCount++;
              throw StateError('Unexpected request: $method $uri');
            },
      );
      final service = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
        wait: (_) async {},
      );
      final deleting = service.deleteRecordItemDocument(
        recordId: recordId,
        item: item,
      );
      await requestStarted.future;

      final overlappingSync = await service.syncRecord(recordId);
      expect(overlappingSync.success, isFalse);
      expect(overlappingSync.skippedCount, 1);
      expect(overlappingSync.sentCount, 0);
      expect(postCount, 0);

      releaseResponse.complete();
      await deleting;
      expect(
        await repository.getPendingRemoteOperationJournals(),
        hasLength(1),
      );

      // The remote delete has finished, but the caller has not yet removed the
      // local item. Its durable journal must still prevent a new sync.
      final retryBeforeLocalCleanup = await service.syncRecord(recordId);
      expect(retryBeforeLocalCleanup.success, isFalse);
      expect(retryBeforeLocalCleanup.queueStopped, isTrue);
      expect(retryBeforeLocalCleanup.skippedCount, 1);
      expect(postCount, 0);
    },
  );

  test(
    'record deletion is blocked while its manual sync lease is active',
    () async {
      final recordId = await createWriteoffRecord();
      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'delete-active-sync',
          syncScope: 'writeoff',
        ),
        isTrue,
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
              throw StateError('No remote request is expected');
            },
      );

      await expectLater(
        ProductionWorkplaceSyncService(
          repository: repository,
          api: api,
        ).deleteRecordDocuments(recordId),
        throwsStateError,
      );

      final preserved = (await repository.getRecordById(recordId))!;
      expect(preserved['deletion_state'], 'active');
      expect(
        ((preserved['items'] as List).cast<Map>().first)['sync_status'],
        'local',
      );
      expect(requestCount, 0);
    },
  );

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
                  'id': 'loss-independent',
