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
    'partial remote deletion resumes safely without losing the local record',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'writeoff',
        title: 'Списание с двумя документами',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'writeoff',
            'item_name': 'Сахар',
            'moysklad_document_id': 'loss-first',
            'sync_status': 'synced',
          },
          {
            'item_type': 'writeoff',
            'item_name': 'Мука',
            'moysklad_document_id': 'loss-second',
            'sync_status': 'synced',
          },
        ],
      );      final record = (await repository.getRecordById(recordId))!;
      final items = (record['items'] as List).cast<Map>();
      final firstExternalCode =
          'lzakup-workplace-item-${items[0]['sync_uuid']}';
      final secondExternalCode =
          'lzakup-workplace-item-${items[1]['sync_uuid']}';
      var firstGetCount = 0;
      var firstDeleteCount = 0;
      var secondDeleteCount = 0;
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
                  uri.path.endsWith('/entity/loss/loss-first')) {
                firstGetCount++;
                if (firstGetCount == 3) {
                  return jsonResponse(404, '{"message":"not found"}');
                }
                return jsonResponse(
                  200,
                  jsonEncode({
                    'id': 'loss-first',
                    'applicable': false,
                    'externalCode': firstExternalCode,
                  }),
                );
              }
              if (method == 'GET' &&
                  uri.path.endsWith('/entity/loss/loss-second')) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'id': 'loss-second',
                    'applicable': false,
                    'externalCode': secondExternalCode,
                  }),
                );
              }
              if (method == 'DELETE' &&
                  uri.path.endsWith('/entity/loss/loss-first')) {
                firstDeleteCount++;
                return jsonResponse(200, '');
              }
              if (method == 'DELETE' &&
                  uri.path.endsWith('/entity/loss/loss-second')) {
                secondDeleteCount++;
                return jsonResponse(secondDeleteCount == 1 ? 503 : 200, '');
              }
              throw StateError('Unexpected MoySklad request: $method $uri');
            },
      );
      final service = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      );

      await expectLater(
        service.deleteRecordDocuments(recordId),
        throwsA(isA<MoySkladApiException>()),
      );
      expect(
        (await repository.getRecordById(recordId))?['deletion_state'],
        'pending',
      );
      expect(await repository.getRecordById(recordId), isNotNull);

      // Simulate process death: a new service instance must discover the
      // durable deletion_state marker and finish both remote and local cleanup.
      final restartedService = ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      );
      expect(await restartedService.resumePendingRemoteOperations(), 1);
      expect(firstGetCount, 3);
      expect(firstDeleteCount, 1);
      expect(secondDeleteCount, 2);
      expect(await repository.getRecordById(recordId), isNull);
    },
  );

  test(
    'grouped write-off deletion refuses ambiguous duplicate product positions',
    () async {
      final duplicateItems =
          [
                writeoffItems().first,
                {
                  ...writeoffItems().first,
                  'item_name': 'Сахар, вторая строка',
                  'quantity': 5,
                },
              ]
              .map(
                (item) => {
                  ...item,
                  'moysklad_document_id': 'duplicate-loss',
                  'sync_status': 'synced',
                },
              )
              .toList();
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'writeoff',
        title: 'Дублирующееся списание',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: duplicateItems,
      );
      final record = (await repository.getRecordById(recordId))!;
      final target = Map<String, dynamic>.from(
        (record['items'] as List).first as Map,
      );
      var mutationRequests = 0;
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
                  uri.path.endsWith('/entity/loss/duplicate-loss')) {
                return jsonResponse(
                  200,
                  jsonEncode({
                    'id': 'duplicate-loss',
                    'applicable': true,
                    'positions': [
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
                            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
                          },
                        },
                        'quantity': 5,
                      },
                    ],
                  }),
                );
              }
              mutationRequests++;
              throw StateError('Ambiguous deletion must not mutate MoySklad');
            },
      );

      await expectLater(
        ProductionWorkplaceSyncService(
          repository: repository,
          api: api,
        ).deleteRecordItemDocument(recordId: recordId, item: target),
        throwsA(isA<FormatException>()),
      );

      expect(mutationRequests, 0);
    },
  );

  test('successful grouped write-off item deletion reposts the remaining positions', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Групповое списание',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: writeoffItems()
          .map(
            (item) => {
              ...item,
              'moysklad_document_id': 'loss-delete-success',
              'sync_status': 'synced',
            },
          )
          .toList(),
    );
    final record = (await repository.getRecordById(recordId))!;
    final target = Map<String, dynamic>.from(
      (record['items'] as List).first as Map,
    );
    final other = Map<String, dynamic>.from(
      (record['items'] as List).last as Map,
    );
    var applicable = true;
    var positions = <Map<String, dynamic>>[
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
    ];
    var unpostCount = 0;
    var updateCount = 0;
    var postCount = 0;
    String documentBody() => jsonEncode({
      'id': 'loss-delete-success',
      'externalCode': 'lzakup-workplace-record-${record['sync_uuid']}-writeoff',
      'applicable': applicable,
      'positions': positions,
      'meta': {
        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-delete-success',
        'type': 'loss',
        'mediaType': 'application/json',
      },
    });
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
            if (uri.path.endsWith('/entity/loss/loss-delete-success') &&
                method == 'GET') {
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith(
                  '/entity/loss/loss-delete-success/unapplicable',
                ) &&
                method == 'POST') {
              unpostCount++;
              applicable = false;
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith('/entity/loss/loss-delete-success') &&
                method == 'PUT') {
              updateCount++;
              positions = (jsonDecode(body!) as Map)['positions']
                  .cast<Map<String, dynamic>>();
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith(
                  '/entity/loss/loss-delete-success/applicable',
                ) &&
                method == 'POST') {
              postCount++;
              applicable = true;
              return jsonResponse(200, documentBody());
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );

    await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).deleteRecordItemDocument(recordId: recordId, item: target);
    final completedJournal = await repository
        .getPendingRemoteOperationJournals();
    expect(completedJournal.single['phase'], 'remote_complete');

    // Simulate a process crash after MoySklad completed the mutation but
    // before the edit page removed the local item.
    expect(
      await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).resumePendingRemoteOperations(),
      1,
    );
    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    final remainingRecord = (await repository.getRecordById(recordId))!;
    expect(
      (remainingRecord['items'] as List).cast<Map>().map((row) => row['id']),
      [other['id']],
    );

    expect(unpostCount, 1);
    expect(updateCount, 1);
    expect(postCount, 1);
    expect(applicable, isTrue);
    expect(positions, hasLength(1));
    expect(
      positions.single['assortment']['meta']['href'],
      contains('product-flour'),
    );
  });

  test('grouped write-off item deletion recovers after update succeeded but response failed', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Групповое списание',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: writeoffItems()
          .map(
            (item) => {
              ...item,
              'moysklad_document_id': 'loss-delete-recovery',
              'sync_status': 'synced',
            },
          )
          .toList(),
    );
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();
    final target = Map<String, dynamic>.from(items.first);
    final other = Map<String, dynamic>.from(items.last);
    var applicable = true;
    var positions = <Map<String, dynamic>>[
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
    ];
    var failAfterUpdate = true;
    var unpostCount = 0;
    var updateCount = 0;
    var postCount = 0;
    String documentBody() => jsonEncode({
      'id': 'loss-delete-recovery',
      'externalCode': 'lzakup-workplace-record-${record['sync_uuid']}-writeoff',
      'applicable': applicable,
      'positions': positions,
      'meta': {
        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/loss/loss-delete-recovery',
        'type': 'loss',
        'mediaType': 'application/json',
      },
    });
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
            if (uri.path.endsWith('/entity/loss/loss-delete-recovery') &&
                method == 'GET') {
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith(
                  '/entity/loss/loss-delete-recovery/unapplicable',
                ) &&
                method == 'POST') {
              unpostCount++;
              applicable = false;
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith('/entity/loss/loss-delete-recovery') &&
                method == 'PUT') {
              updateCount++;
              final payload = jsonDecode(body!) as Map;
              positions = (payload['positions'] as List)
                  .cast<Map<String, dynamic>>();
              if (failAfterUpdate) {
                failAfterUpdate = false;
                return jsonResponse(
                  503,
                  '{"message":"response lost after update"}',
                );
              }
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith(
                  '/entity/loss/loss-delete-recovery/applicable',
                ) &&
                method == 'POST') {
              postCount++;
              applicable = true;
              return jsonResponse(200, documentBody());
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );
    final service = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    );

    await expectLater(
      service.deleteRecordItemDocument(recordId: recordId, item: target),
      throwsA(isA<MoySkladApiException>()),
    );
    expect(applicable, isFalse);
    expect(positions, hasLength(1));
    expect(unpostCount, 1);
    expect(updateCount, 1);
    expect(postCount, 0);
    final journalAfterInterruption = await repository
        .getPendingRemoteOperationJournals();
    expect(journalAfterInterruption, hasLength(1));
    expect(journalAfterInterruption.single['phase'], 'unposted');

    // Recreate the service to model an application restart. Startup recovery
    // discovers the durable journal and reconciles the remote document.
    final restartedService = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    );
    expect(await restartedService.resumePendingRemoteOperations(), 1);
    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    expect(applicable, isTrue);
    expect(positions, hasLength(1));
    expect(unpostCount, 1);
    expect(updateCount, 1);
    expect(postCount, 1);
    expect(
      positions.single['assortment']['meta']['href'],
      contains('product-flour'),
    );
    expect(other['moysklad_plan_id'], isNotEmpty);
  });

  test('blocks a second write-off update when the first result is ambiguous', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Групповое списание',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: snapshotWriteoffItems()
          .map(
            (item) => {
              ...item,
              'moysklad_document_id': 'existing-loss',
              'sync_status': 'pending_update',
            },
          )
          .toList(),
    );
    final record = (await repository.getRecordById(recordId))!;
    var applicable = true;
    var failFirstUpdate = true;
    var unpostCount = 0;
    var updateCount = 0;
    var postCount = 0;
    String documentBody() => jsonEncode({
      'id': 'existing-loss',
      'externalCode':
          'lzakup-workplace-record-${record['sync_uuid']}-writeoff-store-store-main-org-organization-main',
      'store': {
        'meta': {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/store/store-main',
        },
      },
      'organization': {
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/organization/organization-main',
        },
      },
      'applicable': applicable,
      'name': 'Списание рабочего места',
      'meta': {
        'href':
            'https://api.moysklad.ru/api/remap/1.2/entity/loss/existing-loss',
        'type': 'loss',
        'mediaType': 'application/json',
      },
    });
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
            if (uri.path.endsWith('/entity/loss/existing-loss/positions') &&
                method == 'GET') {
              return jsonResponse(200, '{"rows":[]}');
            }
            if (uri.path.endsWith('/entity/loss/existing-loss') &&
                method == 'GET') {
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith('/entity/loss/existing-loss') &&
                method == 'PUT') {
              updateCount++;
              if (failFirstUpdate) {
                failFirstUpdate = false;
                return jsonResponse(
                  503,
                  '{"message":"interrupted after unpost"}',
                );
              }
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith('/entity/loss/existing-loss/unapplicable') &&
                method == 'POST') {
              unpostCount++;
              applicable = false;
              return jsonResponse(200, documentBody());
            }
            if (uri.path.endsWith('/entity/loss/existing-loss/applicable') &&
                method == 'POST') {
              postCount++;
              applicable = true;
              return jsonResponse(200, documentBody());
            }
            throw StateError('Unexpected MoySklad request: $method $uri');
          },
    );
    final service = ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    );

    final first = await service.syncWriteoffRecord(recordId);
    expect(first.success, isFalse);
    expect(first.retryable, isFalse);
    expect(applicable, isFalse);
    final interrupted = (await repository.getRecordById(recordId))!;
    expect(
      (interrupted['items'] as List).cast<Map>().map(
        (item) => item['sync_status'],
      ),
      everyElement('error'),
    );

    final second = await service.syncWriteoffRecord(recordId);
    expect(second.success, isFalse);
    expect(second.retryable, isFalse);
    expect(applicable, isFalse);
    expect(unpostCount, 1);
    expect(updateCount, 1);
    expect(postCount, 0);
    final unresolvedJournals = await repository
        .getPendingRemoteOperationJournals();
    expect(
      unresolvedJournals.any(
        (operation) =>
            operation['record_id'] == recordId &&
            operation['operation'] == 'sync_document' &&
            operation['action'] == 'update' &&
            operation['phase'] == 'request_sent',
      ),
      isTrue,
    );
    final recovered = (await repository.getRecordById(recordId))!;
    expect(
      (recovered['items'] as List).cast<Map>().map(
        (item) => item['sync_status'],
      ),
      everyElement('error'),
    );
  });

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

  test('temporary 404 for a known linked document stays pending and preserves its ID', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Отложенное подтверждение',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Кукис болл',
          'moysklad_plan_id': 'plan-cookie',
          'quantity': 90,
          'quantity_unit': 'шт',
          'moysklad_document_id': 'delayed-processing',
          'sync_status': 'checking',
          'config': {
            'needsMoySklad': true,
            'organizationId': 'organization-main',
            'productsStoreId': 'store-products',
            'materialsStoreId': 'store-materials',
          },
        },
      ],
    );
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
                uri.path.endsWith('/entity/processing/delayed-processing')) {
              return jsonResponse(404, '{"message":"temporarily not visible"}');
            }
            if (method == 'POST' && uri.path.endsWith('/entity/processing')) {
              createRequests++;
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    final result = await ProductionWorkplaceSyncService(
      repository: repository,
      api: api,
    ).syncProductionRecord(recordId);

    final saved = (await repository.getRecordById(recordId))!;
    final item = ((saved['items'] as List).single as Map);
    expect(result.success, isFalse);
    expect(item['sync_status'], 'error');
    expect(item['moysklad_document_id'], 'delayed-processing');
    expect(createRequests, 0);
  });

  test(
    'temporary 404 for a linked grouped write-off remains pending',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'writeoff',
        title: 'Отложенное групповое списание',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: writeoffItems()
            .map(
              (item) => {
                ...item,
                'moysklad_document_id': 'delayed-loss',
                'sync_status': 'pending_update',
              },
            )
            .toList(),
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
              if (method == 'GET' &&
                  uri.path.endsWith('/entity/loss/delayed-loss')) {
                return jsonResponse(
                  404,
                  '{"message":"temporarily not visible"}',
                );
              }
              throw StateError('Unexpected request: $method $uri');
            },
      );

      final result = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).syncWriteoffRecord(recordId);

      final saved = (await repository.getRecordById(recordId))!;
      final items = (saved['items'] as List).cast<Map>();
      expect(result.success, isFalse);
      expect(items.map((item) => item['sync_status']), everyElement('error'));
      expect(
        items.map((item) => item['moysklad_document_id']),
        everyElement('delayed-loss'),
      );
    },
  );

  test('item deletion refuses a foreign processing document', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Чужая техоперация',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Кукис болл',
          'moysklad_plan_id': 'plan-cookie',
          'quantity': 10,
          'quantity_unit': 'шт',
          'moysklad_document_id': 'foreign-processing',
          'sync_status': 'synced',
          'config': {'needsMoySklad': true},
        },
      ],
    );
    final saved = (await repository.getRecordById(recordId))!;
    final item = Map<String, dynamic>.from(
      (saved['items'] as List).single as Map,
    );
    var mutations = 0;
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
                uri.path.endsWith('/entity/processing/foreign-processing')) {
              return jsonResponse(
                200,
                '{"id":"foreign-processing","externalCode":"another-work","applicable":true}',
              );
            }
            if (method == 'DELETE' ||
                (method == 'POST' && uri.path.contains('/applicable'))) {
              mutations++;
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    await expectLater(
      ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).deleteRecordItemDocument(recordId: recordId, item: item),
      throwsA(isA<FormatException>()),
    );
    expect(mutations, 0);
  });

  test('whole-record deletion refuses a foreign linked document', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Чужая техоперация',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': 'Кукис болл',
          'moysklad_plan_id': 'plan-cookie',
          'quantity': 10,
          'quantity_unit': 'шт',
          'moysklad_document_id': 'foreign-processing',
          'sync_status': 'synced',
          'config': {'needsMoySklad': true},
        },
      ],
    );
    var mutations = 0;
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
                uri.path.endsWith('/entity/processing/foreign-processing')) {
              return jsonResponse(
                200,
                '{"id":"foreign-processing","externalCode":"another-work","applicable":true}',
              );
            }
            if (method == 'DELETE' ||
                (method == 'POST' && uri.path.contains('/applicable'))) {
              mutations++;
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    await expectLater(
      ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).deleteRecordDocuments(recordId),
      throwsA(isA<FormatException>()),
    );
    expect(mutations, 0);
  });

  test(
    'grouped write-off sync refuses a foreign linked loss document',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'writeoff',
        title: 'Списание',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: snapshotWriteoffItems()
            .map(
              (item) => {
                ...item,
                'moysklad_document_id': 'foreign-loss',
                'sync_status': 'pending_update',
              },
            )
            .toList(),
      );
      var mutations = 0;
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
                  uri.path.endsWith('/entity/loss/foreign-loss')) {
                return jsonResponse(
                  200,
                  '{"id":"foreign-loss","externalCode":"another-work","applicable":true,"positions":[]}',
                );
              }
              if (method == 'PUT' ||
                  method == 'DELETE' ||
                  (method == 'POST' && uri.path.contains('/applicable'))) {
                mutations++;
              }
              throw StateError('Unexpected request: $method $uri');
            },
      );

      final result = await ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).syncWriteoffRecord(recordId);

      expect(result.success, isFalse);
      expect(mutations, 0);
      final saved = (await repository.getRecordById(recordId))!;
      expect(
        (saved['items'] as List).cast<Map>().map(
          (item) => item['moysklad_document_id'],
        ),
        everyElement('foreign-loss'),
      );
    },
  );

  test('write-off item deletion refuses a foreign loss document', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'writeoff',
      title: 'Чужое списание',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          ...writeoffItems().first,
          'moysklad_document_id': 'foreign-loss',
          'sync_status': 'synced',
        },
      ],
    );
    final saved = (await repository.getRecordById(recordId))!;
    final item = Map<String, dynamic>.from(
      (saved['items'] as List).single as Map,
    );
    var mutations = 0;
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
                uri.path.endsWith('/entity/loss/foreign-loss')) {
              return jsonResponse(
                200,
                '{"id":"foreign-loss","externalCode":"another-work","applicable":true,"positions":[]}',
              );
            }
            if (method == 'PUT' ||
                method == 'DELETE' ||
                (method == 'POST' && uri.path.contains('/applicable'))) {
              mutations++;
            }
            throw StateError('Unexpected request: $method $uri');
          },
    );

    await expectLater(
      ProductionWorkplaceSyncService(
        repository: repository,
        api: api,
      ).deleteRecordItemDocument(recordId: recordId, item: item),
      throwsA(isA<FormatException>()),
    );
    expect(mutations, 0);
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
                      'id': 'processing-id-persist-failed',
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
      expect(
        secondItem['moysklad_document_id'],
        'processing-id-persist-failed',
      );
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
      documentId: 'already-sent-document',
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
      'already-sent-document',
    );
    expect(
      refreshedItems.firstWhere((item) => item['id'] == failedItemId)['sync_status'],
      'synced',
    );
  });


}
