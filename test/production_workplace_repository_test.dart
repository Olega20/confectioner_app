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
    'pending record selection excludes errors and result-review states',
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

      expect(
        await repository.getPendingRecords(syncScope: 'production'),
        isEmpty,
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

  test('record deletion cannot start while a sync lease is active', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'writeoff',
      title: 'Запись в синхронизации',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Сахар', 'quantity': 1, 'quantity_unit': 'кг'},
      ],
    );
    final acquired = await repository.tryAcquireSyncLock(
      recordId,
      ownerToken: 'active-sync-test',
    );
    expect(acquired, isTrue);

    await expectLater(
      repository.beginRecordDeletion(recordId),
      throwsStateError,
    );
    expect(
      (await repository.getRecordById(recordId))?['deletion_state'],
      'active',
    );

    await repository.releaseSyncLock(recordId, 'active-sync-test');
    await repository.beginRecordDeletion(recordId);
    expect(
      (await repository.getRecordById(recordId))?['deletion_state'],
      'pending',
    );
  });

  test('remote-linked records cannot be deleted locally before remote confirmation', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'writeoff',
      title: 'Списание с удалённым документом',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'quantity': 2,
          'quantity_unit': 'кг',
          'moysklad_document_id': 'remote-loss-1',
          'sync_status': 'synced',
        },
      ],
    );

    await expectLater(
      repository.deleteRecordLocally(recordId),
      throwsStateError,
    );
    final preserved = await repository.getRecordById(recordId);
    expect(preserved, isNotNull);
    final saved = preserved!;
    expect(
      (saved['items'] as List).single['moysklad_document_id'],
      'remote-loss-1',
    );
    final itemId = (saved['items'] as List).single['id'] as int;
    await expectLater(
      repository.deleteRecordItemLocally(itemId, recordId),
      throwsStateError,
    );
    expect(await repository.getRecordById(recordId), isNotNull);

    await repository.beginRecordDeletion(recordId);
    expect(
      (await repository.getRecordById(recordId))?['deletion_state'],
      'pending',
    );
    // Simulate process death after the intent is persisted but before all
    // remote requests are confirmed: local data must remain protected.
    await expectLater(
      repository.deleteRecordLocally(recordId),
      throwsStateError,
    );
    expect(await repository.getRecordById(recordId), isNotNull);
    await repository.completeRecordDeletion(recordId);
    expect(
      (await repository.getRecordById(recordId))?['deletion_state'],
      'remote_deleted',
    );
    await repository.deleteRecordLocally(recordId);
    expect(await repository.getRecordById(recordId), isNull);
  });

  test('items cannot be changed after record deletion has started', () async {
    final recordId = await repository.createRecord(
      workDate: '2026-10-27',
      recordType: 'production',
      title: 'Запись на удалении',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      items: const [
        {'item_name': 'Коржи', 'quantity': 1, 'quantity_unit': 'работа'},
      ],
    );
    final record = (await repository.getRecordById(recordId))!;
    final itemId = ((record['items'] as List).single['id'] as int);
    await repository.beginRecordDeletion(recordId);

    await expectLater(
      repository.deleteRecordItemLocally(itemId, recordId),
      throwsStateError,
    );
    expect(
      ((await repository.getRecordById(recordId))!['items'] as List),
      hasLength(1),
    );
  });

  test('active sync leases prevent item deletion regardless of legacy status labels', () async {
    for (final status in ['sending', 'checking', 'pending_check']) {
      final recordId = await repository.createRecord(
        workDate: '2026-10-27',
        recordType: 'production',
        title: 'Синхронизация $status',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: [
          {
            'item_name': 'Коржи',
            'quantity': 1,
            'quantity_unit': 'работа',
            'sync_status': status,
          },
        ],
      );
      final record = (await repository.getRecordById(recordId))!;
      final itemId = ((record['items'] as List).single['id'] as int);

      expect(
        await repository.tryAcquireSyncLock(
          recordId,
          ownerToken: 'delete-guard-$status',
          syncScope: 'production',
        ),
        isTrue,
      );
      await expectLater(
        repository.deleteRecordItemLocally(itemId, recordId),
        throwsStateError,
      );
      expect(await repository.getRecordById(recordId), isNotNull);
    }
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
    );
