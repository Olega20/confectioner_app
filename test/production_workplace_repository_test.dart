import 'dart:convert';
import 'dart:io';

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

  test('clears all local work without touching templates or unrelated settings', () async {
    Future<int> createWork(String title) => repository.createRecord(
      workDate: '2026-12-22',
      recordType: 'production',
      title: title,
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: [
        {
          'item_type': 'production',
          'item_name': title,
          'quantity': 1,
          'quantity_unit': 'шт',
        },
      ],
    );

    final firstId = await createWork('Первая работа');
    final secondId = await createWork('Вторая работа');
    expect(await repository.getRecordById(secondId), isNotNull);
    final first = (await repository.getRecordById(firstId))!;
    final firstItem = (first['items'] as List).single as Map;
    await repository.saveReport(
      recordId: firstId,
      channel: 'share',
      recipient: '',
      messageText: 'Локальный отчёт',
    );
    await repository.saveRemoteOperationJournal(
      recordId: firstId,
      itemId: firstItem['id'] as int,
      operation: const {
        'operation': 'sync_document',
        'action': 'create',
        'phase': 'request_sent',
      },
    );
    final templateId = await repository.saveTemplate(
      name: 'Шаблон остаётся',
      templateType: 'production',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'quantity_multiplier': 1,
          'default_quantity': 1,
          'quantity_unit': 'шт',
        },
      ],
    );
    await repository.saveSetting('unrelated_setting', 'keep-me');

    final deletedCount = await repository.clearAllLocalWorkRecords();

    expect(deletedCount, 2);
    expect(await repository.getRecordsPage(), isEmpty);
    expect(await repository.getPendingRemoteOperationJournals(), isEmpty);
    expect(await repository.getTemplates(), hasLength(1));
    expect((await repository.getTemplates()).single['id'], templateId);
    expect(await repository.loadSetting('unrelated_setting'), 'keep-me');
  });

  test('refuses bulk local cleanup while a remote sync lease is active', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-12-22',
      recordType: 'production',
      title: 'Не удалять во время отправки',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Торт',
          'quantity': 1,
          'quantity_unit': 'шт',
        },
      ],
    );
    expect(await repository.tryAcquireGlobalSyncLock('active-cleanup-test'), isTrue);

    await expectLater(
      repository.clearAllLocalWorkRecords(),
      throwsA(isA<StateError>()),
    );
    expect(await repository.getRecordById(recordId), isNotNull);

    await repository.releaseGlobalSyncLock('active-cleanup-test');
  });

  test('refuses bulk cleanup while a record-scoped sync lease is active', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-12-22',
      recordType: 'production',
      title: 'Активная блокировка записи',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_type': 'production', 'item_name': 'Торт', 'quantity': 1},
      ],
    );
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'active-record-cleanup-test',
        syncScope: 'production',
      ),
      isTrue,
    );

    await expectLater(
      repository.clearAllLocalWorkRecords(),
      throwsA(isA<StateError>()),
    );
    expect(await repository.getRecordById(recordId), isNotNull);
    await repository.releaseSyncLock(
      recordId,
      'active-record-cleanup-test',
      syncScope: 'production',
    );
  });

  test('blocks new work while a sync lease or unresolved journal exists', () async {
    expect(await repository.hasUnresolvedRemoteSync(), isFalse);

    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Пакетная отправка',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Торт',
          'quantity': 1,
          'quantity_unit': 'шт',
        },
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final item = (record['items'] as List).single as Map;
    final itemId = item['id'] as int;

    expect(
      await repository.tryAcquireSyncOperationLocks(
        recordId: recordId,
        globalOwnerToken: 'global-active',
        recordOwnerToken: 'record-active',
      ),
      isTrue,
    );
    expect(await repository.hasUnresolvedRemoteSync(), isTrue);

    await repository.releaseSyncLock(recordId, 'record-active');
    await repository.releaseGlobalSyncLock('global-active');
    expect(await repository.hasUnresolvedRemoteSync(), isFalse);

    await repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
      operation: const {
        'operation': 'sync_document',
        'action': 'create',
        'phase': 'request_sent',
      },
    );
    expect(await repository.hasUnresolvedRemoteSync(), isTrue);

    await repository.clearRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
    );
    expect(await repository.hasUnresolvedRemoteSync(), isFalse);

    await repository.saveSetting(
      'production_remote_operation_malformed',
      '{not-json',
    );
    expect(await repository.hasUnresolvedRemoteSync(), isTrue);
  });

  test('persists the emergency stop across a database reopen', () async {
    final directory = await Directory.systemTemp.createTemp('rmk-sync-stop-');
    final databasePath = '${directory.path}/production.db';
    final firstHelper = DatabaseHelper.forTesting(databasePath: databasePath);
    final firstRepository = ProductionWorkplaceRepository(
      databaseHelper: firstHelper,
    );

    expect(await firstRepository.isSyncEmergencyStopped(), isFalse);
    await firstRepository.stopAllSync(reason: 'test');
    expect(await firstRepository.isSyncEmergencyStopped(), isTrue);
    await firstHelper.close();

    final reopenedHelper = DatabaseHelper.forTesting(
      databasePath: databasePath,
    );
    final reopenedRepository = ProductionWorkplaceRepository(
      databaseHelper: reopenedHelper,
    );
    expect(await reopenedRepository.isSyncEmergencyStopped(), isTrue);

    await reopenedRepository.resumeSyncAfterReview();
    expect(await reopenedRepository.isSyncEmergencyStopped(), isFalse);
    await reopenedHelper.close();
    await directory.delete(recursive: true);
  });

  test(
    'global sync lock blocks different record types and releases atomically',
    () async {
      expect(await repository.tryAcquireGlobalSyncLock('foreground'), isTrue);
      expect(await repository.tryAcquireGlobalSyncLock('background'), isFalse);

      expect(await repository.renewGlobalSyncLock('foreground'), isTrue);
      expect(await repository.renewGlobalSyncLock('background'), isFalse);
      await repository.releaseGlobalSyncLock('foreground');
      expect(await repository.renewGlobalSyncLock('foreground'), isFalse);

      expect(await repository.tryAcquireGlobalSyncLock('background'), isTrue);
      await repository.releaseGlobalSyncLock('background');
    },
  );

  test('acquires global and record leases atomically', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-12',
      recordType: 'production',
      title: 'Атомарная блокировка',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [],
    );

    // A conflicting record lease must not leave a global lease behind.
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'record-owner',
        syncScope: 'production',
      ),
      isTrue,
    );
    expect(
      await repository.tryAcquireSyncOperationLocks(
        recordId: recordId,
        globalOwnerToken: 'global-owner',
        recordOwnerToken: 'combined-owner',
        syncScope: 'production',
      ),
      isFalse,
    );
    final db = await helper.database;
    expect(await db.query('production_global_sync_lock'), isEmpty);

    await repository.releaseSyncLock(
      recordId,
      'record-owner',
      syncScope: 'production',
    );
    expect(
      await repository.tryAcquireSyncOperationLocks(
        recordId: recordId,
        globalOwnerToken: 'global-owner',
        recordOwnerToken: 'combined-owner',
        syncScope: 'production',
      ),
      isTrue,
    );
    expect(await db.query('production_global_sync_lock'), hasLength(1));
    expect(await db.query('production_sync_locks'), hasLength(1));
    expect(
      await repository.tryAcquireSyncOperationLocks(
        recordId: recordId,
        globalOwnerToken: 'other-global',
        recordOwnerToken: 'other-record',
        syncScope: 'production',
      ),
      isFalse,
    );
    await repository.releaseSyncLock(
      recordId,
      'combined-owner',
      syncScope: 'production',
    );
    await repository.releaseGlobalSyncLock('global-owner');
  });

  test(
    'concurrent lock-pair acquisition grants ownership to only one caller',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'production',
        title: 'Гонка захвата блокировки',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [],
      );
      final results = await Future.wait([
        repository.tryAcquireSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'global-a',
          recordOwnerToken: 'record-a',
        ),
        repository.tryAcquireSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'global-b',
          recordOwnerToken: 'record-b',
        ),
      ]);

      expect(results.where((value) => value).length, 1);
      expect(results.where((value) => !value).length, 1);
      final db = await helper.database;
      final global = (await db.query('production_global_sync_lock')).single;
      final record = (await db.query(
        'production_sync_locks',
        where: 'record_id = ?',
        whereArgs: [recordId],
      )).single;
      expect(
        global['owner_token'],
        record['owner_token'] == 'record-a' ? 'global-a' : 'global-b',
      );
      expect(record['owner_token'], anyOf('record-a', 'record-b'));

      final winner = record['owner_token'] as String;
      await repository.releaseSyncLock(recordId, winner);
      await repository.releaseGlobalSyncLock(
        winner == 'record-a' ? 'global-a' : 'global-b',
      );
    },
  );

  test(
    'lease renewal confirms exact ownership and never refreshes another owner',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'production',
        title: 'Проверка владельца',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [],
      );
      expect(
        await repository.tryAcquireSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'global-owner',
          recordOwnerToken: 'record-owner',
        ),
        isTrue,
      );

      expect(await repository.renewGlobalSyncLock('wrong-global'), isFalse);
      expect(await repository.renewSyncLock(recordId, 'wrong-record'), isFalse);
      expect(
        await repository.renewSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'wrong-global',
          recordOwnerToken: 'record-owner',
        ),
        isFalse,
      );
      expect(
        await repository.renewSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'global-owner',
          recordOwnerToken: 'record-owner',
        ),
        isTrue,
      );

      final db = await helper.database;
      await db.delete('production_global_sync_lock');
      final beforeFailedRenewal = (await db.query(
        'production_sync_locks',
        where: 'record_id = ?',
        whereArgs: [recordId],
      )).single['acquired_at'];
      expect(
        await repository.renewSyncOperationLocks(
          recordId: recordId,
          globalOwnerToken: 'global-owner',
          recordOwnerToken: 'record-owner',
        ),
        isFalse,
      );
      final afterFailedRenewal = (await db.query(
        'production_sync_locks',
        where: 'record_id = ?',
        whereArgs: [recordId],
      )).single['acquired_at'];
      expect(afterFailedRenewal, beforeFailedRenewal);

      await repository.releaseSyncLock(recordId, 'record-owner');
      await repository.releaseGlobalSyncLock('global-owner');
      expect(await repository.renewGlobalSyncLock('global-owner'), isFalse);
      expect(await repository.renewSyncLock(recordId, 'record-owner'), isFalse);
    },
  );

  test(
    'malformed lock timestamps fail closed instead of being stolen',
    () async {
      final db = await helper.database;
      await db.insert('production_global_sync_lock', {
        'id': 1,
        'owner_token': 'unknown-owner',
        'acquired_at': 'not-a-date',
      });

      expect(await repository.tryAcquireGlobalSyncLock('new-owner'), isFalse);
      expect(await repository.renewGlobalSyncLock('unknown-owner'), isTrue);

      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'production',
        title: 'Неизвестная дата блокировки',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [],
      );
      await db.insert('production_sync_locks', {
        'record_id': recordId,
        'sync_scope': 'all',
        'owner_token': 'unknown-record-owner',
        'acquired_at': 'not-a-date',
      });
      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'new-record-owner',
        ),
        isFalse,
      );
    },
  );

  test(
    'pending record selection includes errors and result-review states',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-12',
        recordType: 'production',
        title: 'Требует проверки',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {
            'item_type': 'production',
            'item_name': 'Первая позиция',
            'moysklad_plan_id': 'plan-1',
            'quantity': 1,
            'quantity_unit': 'шт',
          },
          {
            'item_type': 'production',
            'item_name': 'Вторая позиция',
            'moysklad_plan_id': 'plan-2',
            'quantity': 1,
            'quantity_unit': 'шт',
          },
        ],
      );
      final record = (await repository.getRecordById(recordId))!;
      final items = (record['items'] as List).cast<Map>();
      await repository.updateRecordItemSyncStatus(
        itemId: items[0]['id'] as int,
        status: 'pending_check',
        error: 'Результат запроса не подтверждён',
      );
      await repository.updateRecordItemSyncStatus(
        itemId: items[1]['id'] as int,
        status: 'error',
        error: 'Неверные настройки',
      );

      final pendingRecords = await repository.getPendingRecords(
        syncScope: 'production',
      );
      expect(pendingRecords, hasLength(1));
      expect(
        (pendingRecords.single['items'] as List)
            .map((item) => (item as Map)['sync_status'])
            .toSet(),
        {'pending_check', 'error'},
      );
      expect(await repository.getPendingItemCount(syncScope: 'production'), 2);
    },
  );

  test('stores employee profile locally', () async {
    await repository.saveProfile({
      'firstName': 'Вера',
      'lastName': 'Фёдоровна',
      'role': 'Кондитер',
    });

    expect(await repository.loadProfile(), {
      'firstName': 'Вера',
      'lastName': 'Фёдоровна',
      'role': 'Кондитер',
    });
  });

  test('loads multiple settings with missing keys omitted', () async {
    await repository.saveSetting('setting_a', 'alpha');
    await repository.saveSetting('setting_b', 'beta');

    expect(
      await repository.loadSettings(const [
        'setting_a',
        'setting_b',
        'missing',
      ]),
      {'setting_a': 'alpha', 'setting_b': 'beta'},
    );
    expect(await repository.loadSettings(const []), isEmpty);
  });

  test(
    'rejects duplicate template names case-insensitively within the same type',
    () async {
      await repository.saveTemplate(
        name: 'Списание смены',
        templateType: 'writeoff',
        items: const [],
      );

      await expectLater(
        repository.saveTemplate(
          name: 'списание СМЕНЫ',
          templateType: 'writeoff',
          items: const [],
        ),
        throwsA(isA<DuplicateProductionTemplateNameException>()),
      );

      // The same name is valid for another template category.
      await repository.saveTemplate(
        name: 'Списание смены',
        templateType: 'production',
        items: const [],
      );
    },
  );

  test('allows a template to keep its own name when edited', () async {
    final id = await repository.saveTemplate(
      name: 'Списание смены',
      templateType: 'writeoff',
      items: const [],
    );

    await repository.saveTemplate(
      id: id,
      name: 'Списание смены',
      templateType: 'writeoff',
      items: const [],
    );
  });

  test('template edits do not rewrite historical records', () async {
    final templateId = await repository.saveTemplate(
      name: 'Понедельник и пятница',
      templateType: 'production',
      items: const [
        {
          'item_type': 'production',
          'moysklad_plan_id': 'plan-1',
          'moysklad_plan_name': 'Наполеон',
          'quantity_multiplier': 12.0,
          'quantity_unit': 'кус.',
        },
      ],
    );

    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'production',
      title: 'Понедельник и пятница',
      employeeName: 'Вера Фёдоровна',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_name': 'Наполеон',
          'moysklad_plan_id': 'plan-1',
          'quantity': 10,
          'quantity_unit': 'торт',
          'config': {'piecesPerWhole': 12},
        },
      ],
    );

    await repository.saveTemplate(
      id: templateId,
      name: 'Понедельник и пятница',
      templateType: 'production',
      items: const [
        {
          'item_type': 'production',
          'moysklad_plan_id': 'plan-2',
          'moysklad_plan_name': 'Медовик',
          'quantity_multiplier': 8.0,
          'quantity_unit': 'кус.',
        },
      ],
    );

    final records = await repository.getRecordsForDate('2026-10-27');
    expect(records, hasLength(1));
    expect(records.single['id'], recordId);
    final items = records.single['items'] as List<Map<String, Object?>>;
    expect(items.single['item_name'], 'Наполеон');
    expect(items.single['quantity'], 10);
    expect(items.single['config_json'], contains('12'));
  });

  test('editing a saved list persists its name, order and per-card required fields', () async {
    final templateId = await repository.saveTemplate(
      name: 'Утренний выпуск',
      templateType: 'production',
      items: const [
        {
          'item_type': 'production',
          'moysklad_plan_id': 'plan-sandwich',
          'moysklad_plan_name': 'Сэндвич с курицей',
          'quantity_multiplier': 1.0,
          'default_quantity': 4.0,
          'quantity_unit': 'шт',
          'products_store_id': 'store-finished',
          'products_store_name': 'Готовая продукция',
          'materials_store_id': 'store-materials',
          'materials_store_name': 'Сырьё',
          'config': {
            'piecesPerWhole': 1.0,
            'defaultQuantity': 4.0,
            'outputUnit': 'шт',
            'productsStoreId': 'store-finished',
            'productsStoreName': 'Готовая продукция',
            'materialsStoreId': 'store-materials',
            'materialsStoreName': 'Сырьё',
            'organizationId': 'org-1',
            'organizationName': 'Основная организация',
          },
        },
      ],
    );

    await repository.saveTemplate(
      id: templateId,
      name: 'Утренний выпуск — обновлённый',
      templateType: 'production',
      items: const [
        {
          'item_type': 'production',
          'moysklad_plan_id': 'plan-sandwich',
          'moysklad_plan_name': 'Сэндвич с курицей',
          'quantity_multiplier': 2.0,
          'default_quantity': 6.0,
          'quantity_unit': 'шт',
          'products_store_id': 'store-new',
          'products_store_name': 'Новый склад',
          'config': {
            'piecesPerWhole': 2.0,
            'defaultQuantity': 6.0,
            'outputUnit': 'шт',
            'productsStoreId': 'store-new',
            'productsStoreName': 'Новый склад',
            'organizationId': 'org-1',
            'organizationName': 'Основная организация',
          },
        },
      ],
    );

    final updated = (await repository.getTemplates(templateType: 'production'))
        .singleWhere((template) => template['id'] == templateId);
    expect(updated['name'], 'Утренний выпуск — обновлённый');
    final item = (updated['items'] as List).single as Map;
    expect(item['moysklad_plan_name'], 'Сэндвич с курицей');
    expect(item['quantity_multiplier'], 2.0);
    expect(item['default_quantity'], 6.0);
    expect(item['products_store_id'], 'store-new');
    expect(item['config_json'], contains('Основная организация'));
  });

  test(
    'persists employee-specific warehouse settings for a tech card',
    () async {
      const employeeKey = 'vera|fedorovna|кондитер';
      const configs = {
        'plan-1': {
          'techCardName': 'Наполеон',
          'productsStoreId': 'finished-store-id',
          'productsStoreName': 'Готовая продукция',
          'materialsStoreId': 'materials-store-id',
          'materialsStoreName': 'Сырьё',
          'piecesPerWhole': 12.0,
        },
      };

      await repository.saveEmployeeTechCardConfigs(employeeKey, configs);

      expect(
        await repository.loadEmployeeTechCardConfigs(employeeKey),
        configs,
      );
    },
  );

  test('new records and items remain local until sync is confirmed', () async {
    await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'production',
      title: 'Разовая работа',
      employeeName: 'Вера Фёдоровна',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Коржи', 'quantity': 6, 'quantity_unit': 'замес'},
      ],
    );

    final counts = await repository.getStatusCounts();
    expect(counts['pending_sync'], 1);
    expect(counts['pending_reports'], 0);
  });
  test(
    'deleting a single report preserves the record and updates its status',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-10-27',
        recordType: 'manual',
        title: 'Коржи Наполеон',
        employeeName: 'Вера Фёдоровна',
        employeeRole: 'Кондитер',
        items: const [
          {
            'item_name': 'Коржи Наполеон',
            'quantity': 1,
            'quantity_unit': 'работа',
          },
        ],
      );
      final firstReport = await repository.saveReport(
        recordId: recordId,
        channel: 'share',
        recipient: '',
        messageText: 'Первый отчёт',
      );
      await repository.saveReport(
        recordId: recordId,
        channel: 'telegram',
        recipient: '',
        messageText: 'Второй отчёт',
      );

      await repository.deleteReport(firstReport, recordId);

      expect(await repository.getReportsForRecord(recordId), hasLength(1));
      expect(
        (await repository.getRecordById(recordId))?['report_status'],
        'prepared',
      );
    },
  );

  test('lists durable pending record deletions for startup recovery', () async {
    final pendingId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'writeoff',
      title: 'Незавершённое удаление',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_name': 'Сахар',
          'quantity': 1,
          'quantity_unit': 'кг',
          'moysklad_document_id': 'loss-pending',
          'sync_status': 'synced',
        },
      ],
    );
    final activeId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'writeoff',
      title: 'Активная запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Мука', 'quantity': 1, 'quantity_unit': 'кг'},
      ],
    );

    await repository.beginRecordDeletion(pendingId);

    expect(await repository.getPendingRecordDeletions(), [pendingId]);
    expect(
      await repository.getPendingRecordDeletions(),
      isNot(contains(activeId)),
    );
  });

  test('deleting a local record also deletes its report history', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'manual',
      title: 'Коржи Наполеон',
      employeeName: 'Вера Фёдоровна',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_name': 'Коржи Наполеон',
          'quantity': 1,
          'quantity_unit': 'работа',
        },
      ],
    );
    await repository.saveReport(
      recordId: recordId,
      channel: 'share',
      recipient: '',
      messageText: 'Коржи Наполеон',
    );

    await repository.deleteRecordLocally(recordId);

    expect(await repository.getRecordById(recordId), isNull);
    final counts = await repository.getStatusCounts();
    expect(counts['pending_reports'], 0);
  });

  test('editing confirmed work preserves MoySklad links and correlation IDs', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'production',
      title: 'Редактирование подтверждённых работ',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Наполеон',
          'quantity': 2,
          'quantity_unit': 'шт',
          'moysklad_document_id': 'confirmed-processing',
          'moysklad_document_href': 'https://example.test/confirmed-processing',
          'sync_status': 'synced',
        },
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'quantity': 3,
          'quantity_unit': 'кг',
          'moysklad_document_id': 'confirmed-loss',
          'moysklad_document_href': 'https://example.test/confirmed-loss',
          'sync_status': 'synced',
        },
      ],
    );
    final before = (await repository.getRecordById(recordId))!;
    final oldRecordUuid = before['sync_uuid'];
    final beforeItems = (before['items'] as List).cast<Map>();
    final oldItemUuids = beforeItems
        .map((item) => item['sync_uuid'])
        .toList();

    for (final item in beforeItems) {
      await repository.updateRecordItem(
        itemId: item['id'] as int,
        quantity: (item['quantity'] as num).toDouble() + 1,
        quantityUnit: item['quantity_unit']?.toString() ?? '',
        config: jsonDecode(item['config_json'] as String) as Map<String, dynamic>,
        syncStatus: 'pending_update',
      );
    }

    final after = (await repository.getRecordById(recordId))!;
    final afterItems = (after['items'] as List).cast<Map>();
    expect(after['sync_uuid'], oldRecordUuid);
    expect(
      afterItems.map((item) => item['sync_uuid']).toList(),
      oldItemUuids,
    );
    expect(
      afterItems.map((item) => item['moysklad_document_id']),
      ['confirmed-processing', 'confirmed-loss'],
    );
    expect(
      afterItems.map((item) => item['moysklad_document_href']),
      [
        'https://example.test/confirmed-processing',
        'https://example.test/confirmed-loss',
      ],
    );
    expect(
      afterItems.map((item) => item['sync_status']),
      everyElement('pending_update'),
    );
  });

  test('local record deletion refuses active sync leases and preserves unresolved journals', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'writeoff',
      title: 'Локальное удаление',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'quantity': 2,
          'quantity_unit': 'кг',
          'moysklad_document_id': 'already-confirmed-loss',
          'sync_status': 'synced',
        },
      ],
    );
    final item = ((await repository.getRecordById(recordId))!['items'] as List)
        .single as Map;
    final itemId = item['id'] as int;
    await repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
      operation: const {
        'operation': 'delete_item_document',
        'document_id': 'already-confirmed-loss',
        'phase': 'requested',
      },
    );
    await repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
      operation: const {
        'operation': 'sync_document',
        'action': 'create',
        'phase': 'request_sent',
      },
    );
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'active-sync-test',
      ),
      isTrue,
    );

    await expectLater(
      repository.deleteRecordLocally(recordId),
      throwsA(isA<StateError>()),
    );
    expect(await repository.getRecordById(recordId), isNotNull);
    expect(await repository.renewSyncLock(recordId, 'active-sync-test'), isTrue);
    await repository.releaseSyncLock(recordId, 'active-sync-test');

    await repository.deleteRecordLocally(recordId);
    expect(await repository.getRecordById(recordId), isNull);
    final remainingJournals = await repository.getPendingRemoteOperationJournals();
    expect(remainingJournals, hasLength(1));
    expect(remainingJournals.single['operation'], 'sync_document');
  });



  test('local item deletion refuses active sync leases', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'production',
      title: 'Локальное удаление позиции',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'production',
          'item_name': 'Коржи',
          'quantity': 1,
          'quantity_unit': 'работа',
          'moysklad_document_id': 'confirmed-processing',
          'sync_status': 'synced',
        },
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final itemId = ((record['items'] as List).single['id'] as int);
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'delete-during-sync',
      ),
      isTrue,
    );

    await expectLater(
      repository.deleteRecordItemLocally(itemId, recordId),
      throwsA(isA<StateError>()),
    );
    expect(await repository.getRecordById(recordId), isNotNull);
    expect(await repository.renewSyncLock(recordId, 'delete-during-sync'), isTrue);
    await repository.releaseSyncLock(recordId, 'delete-during-sync');

    await repository.deleteRecordItemLocally(itemId, recordId);
    expect(await repository.getRecordById(recordId), isNull);
  });

  test(
    'local-only records can still be deleted without a remote marker',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-10-27',
        recordType: 'manual',
        title: 'Локальная запись',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {'item_name': 'Коржи', 'quantity': 1, 'quantity_unit': 'работа'},
        ],
      );

      await repository.deleteRecordLocally(recordId);
      expect(await repository.getRecordById(recordId), isNull);
    },
  );

  test('loads only requested calendar records with their items', () async {
    final firstId = await repository.createRecord(
      workDate: '2026-11-09',
      recordType: 'production',
      title: 'Первая запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Наполеон', 'quantity': 1, 'quantity_unit': 'шт'},
      ],
    );
    final secondId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'writeoff',
      title: 'Вторая запись',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Сахар', 'quantity': 2, 'quantity_unit': 'кг'},
      ],
    );

    final selected = await repository.getRecordsByIds([secondId]);

    expect(selected, hasLength(1));
    expect(selected.single['id'], secondId);
    expect((selected.single['items'] as List).single['item_name'], 'Сахар');
    expect(await repository.getRecordsByIds([]), isEmpty);
    expect(await repository.getRecordById(firstId), isNotNull);
  });

  test(
    'cursor history pagination is stable when a newer record is inserted',
    () async {
      Future<int> addRecord(String date, String title) =>
          repository.createRecord(
            workDate: date,
            recordType: 'production',
            title: title,
            employeeName: 'Тест',
            employeeRole: 'Кондитер',
            items: const [
              {'item_name': 'Позиция', 'quantity': 1, 'quantity_unit': 'шт'},
            ],
          );

      await addRecord('2026-11-08', 'Старая запись');
      await addRecord('2026-11-09', 'Средняя запись');
      await addRecord('2026-11-10', 'Новая запись');

      final firstPage = await repository.getRecordsPage(limit: 2);
      expect(firstPage.map((row) => row['title']).toList(), [
        'Новая запись',
        'Средняя запись',
      ]);

      final cursor = firstPage.last;
      await addRecord('2026-11-11', 'Добавлена во время прокрутки');

      final secondPage = await repository.getRecordsPageAfter(
        workDate: cursor['work_date'].toString(),
        createdAt: cursor['created_at'].toString(),
        id: cursor['id'] as int,
        limit: 2,
      );

      expect(secondPage.map((row) => row['title']).toList(), ['Старая запись']);
      expect(
        firstPage
            .map((row) => row['id'])
            .toSet()
            .intersection(secondPage.map((row) => row['id']).toSet()),
        isEmpty,
      );
    },
  );

  test(
    'sync lock is owner-safe and can be released after lease expiry',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Проверка блокировки',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {
            'item_name': 'Тестовая позиция',
            'quantity': 1,
            'quantity_unit': 'шт',
          },
        ],
      );

      expect(
        await repository.tryAcquireSyncLock(recordId, ownerToken: 'worker-a'),
        isTrue,
      );
      expect(
        await repository.tryAcquireSyncLock(recordId, ownerToken: 'worker-b'),
        isFalse,
      );

      // A process that does not own the lease must not release it.
      await repository.releaseSyncLock(recordId, 'worker-b');
      expect(
        await repository.tryAcquireSyncLock(recordId, ownerToken: 'worker-b'),
        isFalse,
      );

      // A stale lease is recoverable, preventing a killed worker from
      // blocking this record indefinitely.
      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'worker-b',
          staleAfter: Duration.zero,
        ),
        isTrue,
      );
      await repository.releaseSyncLock(recordId, 'worker-a');
      await repository.releaseSyncLock(recordId, 'worker-b');
    },
  );

  test('production and write-off locks are independent but legacy all-lock blocks both', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Независимые очереди',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_type': 'production', 'item_name': 'Работа', 'quantity': 1},
        {'item_type': 'writeoff', 'item_name': 'Списание', 'quantity': 1},
      ],
    );

    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'production-worker',
        syncScope: 'production',
      ),
      isTrue,
    );
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'writeoff-worker',
        syncScope: 'writeoff',
      ),
      isTrue,
    );    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'second-production-worker',
        syncScope: 'production',
      ),
      isFalse,
    );
    expect(
      await repository.tryAcquireSyncLock(recordId, ownerToken: 'all-worker'),
      isFalse,
    );

    await repository.releaseSyncLock(
      recordId,
      'production-worker',
      syncScope: 'production',
    );
    await repository.releaseSyncLock(
      recordId,
      'writeoff-worker',
      syncScope: 'writeoff',
    );
    expect(
      await repository.tryAcquireSyncLock(recordId, ownerToken: 'legacy-all'),
      isTrue,
    );
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'production-worker',
        syncScope: 'production',
      ),
      isFalse,
    );
    expect(
      await repository.tryAcquireSyncLock(
        recordId,
        ownerToken: 'writeoff-worker',
        syncScope: 'writeoff',
      ),
      isFalse,
    );
  });

  test('aggregate record status retains errors from either independent queue', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-11-10',
      recordType: 'production',
      title: 'Сводный статус',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_type': 'production', 'item_name': 'Работа', 'quantity': 1},
        {'item_type': 'writeoff', 'item_name': 'Списание', 'quantity': 1},
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final items = (record['items'] as List).cast<Map>();
    final productionId =
        items.firstWhere((item) => item['item_type'] == 'production')['id']
            as int;
    final writeoffId =
        items.firstWhere((item) => item['item_type'] == 'writeoff')['id']
            as int;

    await repository.updateRecordItemSyncStatus(
      itemId: productionId,
      status: 'error',
      error: 'Ошибка production API',
    );
    await repository.updateRecordItemSyncStatus(
      itemId: writeoffId,
      status: 'sending',
    );
    await repository.refreshRecordSyncStatus(recordId);
    expect((await repository.getRecordById(recordId))?['sync_status'], 'error');

    // Completing or starting the other queue must not hide the existing error.
    await repository.updateRecordItemSyncStatus(
      itemId: writeoffId,
      status: 'synced',
    );
    await repository.refreshRecordSyncStatus(recordId);
    expect((await repository.getRecordById(recordId))?['sync_status'], 'error');

    await repository.updateRecordItemSyncStatus(
      itemId: productionId,
      status: 'synced',
    );
    await repository.refreshRecordSyncStatus(recordId);
    expect(
      (await repository.getRecordById(recordId))?['sync_status'],
      'synced',
    );
  });

  test(
    'pending queues exclude records whose remote deletion is pending',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Запись ожидает удаления',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {'item_type': 'production', 'item_name': 'Работа', 'quantity': 1},
          {'item_type': 'writeoff', 'item_name': 'Списание', 'quantity': 1},
        ],
      );

      expect(await repository.getPendingItemCount(), 2);
      expect(await repository.getPendingRecords(), hasLength(1));

      await repository.beginRecordDeletion(recordId);

      expect(await repository.getPendingItemCount(), 0);
      expect(await repository.getPendingItemCount(syncScope: 'production'), 0);
      expect(await repository.getPendingItemCount(syncScope: 'writeoff'), 0);
      expect(await repository.getPendingRecords(), isEmpty);
      expect(
        await repository.getPendingRecords(syncScope: 'production'),
        isEmpty,
      );
      expect(
        await repository.getPendingRecords(syncScope: 'writeoff'),
        isEmpty,
      );
      expect(await repository.getRecordById(recordId), isNotNull);
    },
  );

  test(
    'pending record queries isolate production and write-off item types',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Смешанная запись',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {'item_type': 'production', 'item_name': 'Работа', 'quantity': 1},
          {'item_type': 'writeoff', 'item_name': 'Списание', 'quantity': 1},
        ],
      );

      var record = (await repository.getRecordById(recordId))!;
      var items = (record['items'] as List).cast<Map>();
      expect(await repository.getPendingItemCount(), 2);
      expect(await repository.getPendingItemCount(syncScope: 'production'), 1);
      expect(await repository.getPendingItemCount(syncScope: 'writeoff'), 1);
      await repository.updateRecordItemSyncStatus(
        itemId:
            items.firstWhere((item) => item['item_type'] == 'production')['id']
                as int,
        status: 'synced',
      );

      expect(await repository.getPendingItemCount(syncScope: 'production'), 0);
      expect(await repository.getPendingItemCount(syncScope: 'writeoff'), 1);
      var production = await repository.getPendingRecords(
        syncScope: 'production',
      );
      var writeoff = await repository.getPendingRecords(syncScope: 'writeoff');
      expect(production.map((row) => row['id']), isNot(contains(recordId)));
      expect(writeoff.map((row) => row['id']), contains(recordId));

      record = (await repository.getRecordById(recordId))!;
      items = (record['items'] as List).cast<Map>();
      await repository.updateRecordItemSyncStatus(
        itemId:
            items.firstWhere((item) => item['item_type'] == 'writeoff')['id']
                as int,
        status: 'synced',
      );
      production = await repository.getPendingRecords(syncScope: 'production');
      writeoff = await repository.getPendingRecords(syncScope: 'writeoff');
      expect(production.map((row) => row['id']), isNot(contains(recordId)));
      expect(writeoff.map((row) => row['id']), isNot(contains(recordId)));
      expect(await repository.getPendingItemCount(), 0);
      expect(await repository.getPendingItemCount(syncScope: 'unknown'), 0);
      expect(await repository.getPendingRecords(syncScope: 'unknown'), isEmpty);
    },
  );

  test('cursor pagination uses id as a stable tie-breaker for identical timestamps', () async {
    final ids = <int>[];
    for (var index = 0; index < 4; index++) {
      ids.add(
        await repository.createRecord(
          workDate: '2026-11-10',
          recordType: 'production',
          title: 'Одинаковое время $index',
          employeeName: 'Тест',
          employeeRole: 'Кондитер',
          items: const [
            {'item_name': 'Позиция', 'quantity': 1, 'quantity_unit': 'шт'},
          ],
        ),
      );
    }

    final db = await helper.database;
    await db.update('production_records', {
      'created_at': '2026-11-10T12:00:00.000000Z',
    });

    final first = await repository.getRecordsPage(limit: 2);
    expect(first.map((row) => row['id']).toList(), [ids[3], ids[2]]);
    final cursor = first.last;
    final second = await repository.getRecordsPageAfter(
      workDate: cursor['work_date'].toString(),
      createdAt: cursor['created_at'].toString(),
      id: cursor['id'] as int,
      limit: 2,
    );
    expect(second.map((row) => row['id']).toList(), [ids[1], ids[0]]);
    expect(
      first
          .map((row) => row['id'])
          .toSet()
          .intersection(second.map((row) => row['id']).toSet()),
      isEmpty,
    );
  });

  test('cursor page limits are clamped to a safe non-empty range', () async {
    for (var index = 0; index < 3; index++) {
      await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Запись $index',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [],
      );
    }

    expect(await repository.getRecordsPage(limit: 0), hasLength(1));
    expect(await repository.getRecordsPage(limit: 999), hasLength(3));
  });

  test(
    'remote operation journal survives closing and reopening SQLite',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'confectioner-operation-journal-',
      );
      final path = '${directory.path}/confectioner.db';
      final firstHelper = DatabaseHelper.forTesting(databasePath: path);
      final firstRepository = ProductionWorkplaceRepository(
        databaseHelper: firstHelper,
      );

      await firstRepository.saveRemoteOperationJournal(
        recordId: 41,
        itemId: 7,
        operation: {
          'operation': 'delete_item_document',
          'document_id': 'loss-41',
          'item_type': 'writeoff',
          'phase': 'unposted',
        },
      );
      await firstHelper.close();

      final reopenedHelper = DatabaseHelper.forTesting(databasePath: path);
      final reopenedRepository = ProductionWorkplaceRepository(
        databaseHelper: reopenedHelper,
      );
      final pending = await reopenedRepository
          .getPendingRemoteOperationJournals();

      expect(pending, hasLength(1));
      expect(pending.single['record_id'], 41);
      expect(pending.single['item_id'], 7);
      expect(pending.single['document_id'], 'loss-41');
      expect(pending.single['phase'], 'unposted');

      await reopenedRepository.clearRemoteOperationJournal(
        recordId: 41,
        itemId: 7,
      );
      expect(
        await reopenedRepository.getPendingRemoteOperationJournals(),
        isEmpty,
      );

      await reopenedHelper.close();
      await directory.delete(recursive: true);
    },
  );

  test('saves related workplace settings as one atomic batch', () async {
    await repository.saveSettings({
      'production_workplace_default_organization_id': 'org-1',
      'production_workplace_default_counterparty_id': 'counterparty-1',
      'production_workplace_default_products_store_id': 'store-1',
    });

    expect(
      await repository.loadSettings(const [
        'production_workplace_default_organization_id',
        'production_workplace_default_counterparty_id',
        'production_workplace_default_products_store_id',
      ]),
      {
        'production_workplace_default_organization_id': 'org-1',
        'production_workplace_default_counterparty_id': 'counterparty-1',
        'production_workplace_default_products_store_id': 'store-1',
      },
    );
  });

  test(
    'record edits are blocked while its manual sync lease is active',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Неопределённое создание',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'quantity': 8,
            'quantity_unit': 'шт',
            'sync_status': 'local',
          },
        ],
      );
      final before = (await repository.getRecordById(recordId))!;
      final item = ((before['items'] as List).single as Map);
      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'edit-unlinked-create',
          syncScope: 'production',
        ),
        isTrue,
      );
      await expectLater(
        repository.updateRecord(
          recordId: recordId,
          workDate: '2026-11-14',
          title: 'Изменённая дата',
        ),
        throwsStateError,
      );
      await expectLater(
        repository.updateRecordItem(
          itemId: item['id'] as int,
          quantity: 9,
          quantityUnit: 'шт',
          config: const {},
          syncStatus: 'local',
        ),
        throwsStateError,
      );
      final after = (await repository.getRecordById(recordId))!;
      expect(after['work_date'], '2026-11-10');
      expect(((after['items'] as List).single as Map)['quantity'], 8);
      expect(((after['items'] as List).single as Map)['sync_status'], 'local');
    },
  );

  test(
    'legacy transient status labels do not replace an active sync lease',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Старая метка отправки',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'quantity': 8,
            'quantity_unit': 'шт',
            'sync_status': 'pending_check',
          },
        ],
      );
      final before = (await repository.getRecordById(recordId))!;
      final item = ((before['items'] as List).single as Map);

      await repository.updateRecord(
        recordId: recordId,
        workDate: '2026-11-14',
        title: 'Изменённая дата',
      );
      await repository.updateRecordItem(
        itemId: item['id'] as int,
        quantity: 9,
        quantityUnit: 'шт',
        config: const {},
        syncStatus: 'local',
      );

      final after = (await repository.getRecordById(recordId))!;
      expect(after['work_date'], '2026-11-14');
      expect(((after['items'] as List).single as Map)['quantity'], 9);
    },
  );

  test(
    'linked record edits are blocked while its manual sync lease is active',
    () async {
      final recordId = await repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Незавершённое обновление',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_type': 'production',
            'item_name': 'Наполеон',
            'quantity': 8,
            'quantity_unit': 'шт',
            'moysklad_document_id': 'processing-linked',
            'sync_status': 'pending_check',
          },
        ],
      );
      final before = (await repository.getRecordById(recordId))!;
      final item = ((before['items'] as List).single as Map);
      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'edit-linked-update',
          syncScope: 'production',
        ),
        isTrue,
      );

      await expectLater(
        repository.updateRecord(
          recordId: recordId,
          workDate: '2026-11-14',
          title: 'Новая дата',
        ),
        throwsStateError,
      );
      await expectLater(
        repository.updateRecordItem(
          itemId: item['id'] as int,
          quantity: 9,
          quantityUnit: 'шт',
          config: const {},
          syncStatus: 'pending_update',
        ),
        throwsStateError,
      );

      final after = (await repository.getRecordById(recordId))!;
      expect(after['work_date'], '2026-11-10');
      expect(((after['items'] as List).single as Map)['quantity'], 8);
      expect(
        ((after['items'] as List).single as Map)['moysklad_document_id'],
        'processing-linked',
      );
    },
  );

  test(
    'creates globally unique sync UUIDs for records and their items',
    () async {
      Future<int> create() => repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'UUID test',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {'item_type': 'production', 'item_name': 'Одинаковая позиция'},
          {'item_type': 'production', 'item_name': 'Одинаковая позиция'},
        ],
      );

      final firstId = await create();
      final secondId = await create();
      final first = (await repository.getRecordById(firstId))!;
      final second = (await repository.getRecordById(secondId))!;
      final firstItems = (first['items'] as List).cast<Map>();
      final secondItems = (second['items'] as List).cast<Map>();
      final uuids = [
        first['sync_uuid'],
        second['sync_uuid'],
        firstItems[0]['sync_uuid'],
        firstItems[1]['sync_uuid'],
        secondItems[0]['sync_uuid'],
        secondItems[1]['sync_uuid'],
      ].map((value) => value?.toString() ?? '').toList();

      expect(
        uuids.every(
          (value) => RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ).hasMatch(value),
        ),
        isTrue,
      );
      expect(uuids.toSet(), hasLength(uuids.length));
    },
  );

  test(
    'upgrades only definitely unsent legacy records to UUID correlation',
    () async {
      final db = await helper.database;
      Future<int> create() => repository.createRecord(
        workDate: '2026-11-10',
        recordType: 'production',
        title: 'Legacy record',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {'item_type': 'production', 'item_name': 'Позиция A'},
          {'item_type': 'production', 'item_name': 'Позиция B'},
        ],
      );
      final safeId = await create();
      await db.update(
        'production_records',
        {'sync_uuid': ''},
        where: 'id = ?',
        whereArgs: [safeId],
      );
      await db.update(
        'production_record_items',
        {'sync_uuid': ''},
        where: 'record_id = ?',
        whereArgs: [safeId],
      );
      await repository.ensureSyncUuidsForUnsentRecord(safeId);
      final upgraded = (await repository.getRecordById(safeId))!;
      expect(upgraded['sync_uuid'], isNotEmpty);
      final upgradedItems = (upgraded['items'] as List).cast<Map>();
      expect(
        upgradedItems.every((item) => (item['sync_uuid'] as String).isNotEmpty),
        isTrue,
      );

      final uncertainId = await create();
      await db.update(
        'production_records',
        {'sync_uuid': ''},
        where: 'id = ?',
        whereArgs: [uncertainId],
      );
      await db.update(
        'production_record_items',
        {'sync_uuid': '', 'sync_status': 'pending_check'},
        where: 'record_id = ?',
        whereArgs: [uncertainId],
      );
      await repository.ensureSyncUuidsForUnsentRecord(uncertainId);
      final uncertain = (await repository.getRecordById(uncertainId))!;
      expect(uncertain['sync_uuid'], '');
      final uncertainItems = (uncertain['items'] as List).cast<Map>();
      expect(uncertainItems.every((item) => item['sync_uuid'] == ''), isTrue);
    },
  );
}
