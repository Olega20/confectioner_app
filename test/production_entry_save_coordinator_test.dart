import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_save_coordinator.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';

void main() {
  late DatabaseHelper helper;
  late ProductionWorkplaceRepository repository;
  late ProductionEntrySaveCoordinator coordinator;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    helper = DatabaseHelper.forTesting(databasePath: ':memory:');
    repository = ProductionWorkplaceRepository(databaseHelper: helper);
    coordinator = ProductionEntrySaveCoordinator(repository: repository);
  });

  tearDown(() async {
    await helper.close();
  });

  test('persists a production list as one calendar record with all items', () async {
    final ids = await coordinator.save(
      workDate: '2026-11-12',
      recordType: 'production',
      templateTitle: 'Смена',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      hasMoySkladItems: true,
      items: [
        {
          'item_type': 'production',
          'item_name': 'Торт',
          'quantity': 2,
          'quantity_unit': 'шт',
          'sync_status': 'local',
        },
        {
          'item_type': 'manual',
          'item_name': 'Украшение',
          'quantity': 1,
          'quantity_unit': 'шт',
          'sync_status': 'not_required',
        },
      ],
    );

    expect(ids, hasLength(1));
    final record = (await repository.getRecordById(ids.single))!;
    expect(record['title'], 'Смена');
    expect(record['sync_status'], 'local');
    final savedItems = (record['items'] as List).cast<Map>();
    expect(savedItems, hasLength(2));
    expect(savedItems.map((item) => item['item_name']), ['Торт', 'Украшение']);
    expect(
      savedItems.map((item) => item['sync_status']),
      ['local', 'not_required'],
    );
  });

  test('persists a write-off list as one calendar record with all item snapshots', () async {
    final ids = await coordinator.save(
      workDate: '2026-11-12',
      recordType: 'writeoff',
      templateTitle: 'Списание за смену',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      hasMoySkladItems: true,
      items: [
        {
          'item_type': 'writeoff',
          'item_name': 'Мука',
          'moysklad_plan_id': 'product-flour',
          'quantity': 3,
          'quantity_unit': 'кг',
          'sync_status': 'local',
          'config': {
            'needsMoySklad': true,
            'productsStoreId': 'store-main',
            'sourceMeta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-flour',
              'type': 'product',
              'mediaType': 'application/json',
            },
          },
        },
        {
          'item_type': 'writeoff',
          'item_name': 'Сахар',
          'moysklad_plan_id': 'product-sugar',
          'quantity': 2,
          'quantity_unit': 'кг',
          'sync_status': 'local',
          'config': {
            'needsMoySklad': true,
            'productsStoreId': 'store-main',
            'sourceMeta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/product-sugar',
              'type': 'product',
              'mediaType': 'application/json',
            },
          },
        },
      ],
    );

    expect(ids, hasLength(1));
    final record = (await repository.getRecordById(ids.single))!;
    expect(record['record_type'], 'writeoff');
    expect(record['title'], 'Списание за смену');
    final savedItems = (record['items'] as List).cast<Map>();
    expect(savedItems, hasLength(2));
    expect(savedItems.map((item) => item['item_name']), ['Мука', 'Сахар']);
    for (final item in savedItems) {
      final config = Map<String, dynamic>.from(
        (item['config_json'] as String).isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(item['config_json'] as String) as Map),
      );
      expect(config['_writeoffSnapshot'], isA<Map>());
      expect(config['_writeoffSnapshot']['version'], 1);
      expect(config['_writeoffSnapshot']['storeHref'], contains('store-main'));
    }
    expect(record['sync_status'], 'local');
  });

  test('keeps processing as one multi-output record', () async {
    final ids = await coordinator.save(
      workDate: '2026-11-12',
      recordType: 'processing',
      templateTitle: 'Переработка',
      employeeName: 'Тест',
      employeeRole: 'Кондитер',
      hasMoySkladItems: true,
      items: const [
        {
          'item_type': 'processing',
          'item_name': 'Переработка',
          'quantity': 2.5,
          'quantity_unit': 'кг',
          'sync_status': 'local',
        },
      ],
    );

    expect(ids, hasLength(1));
    final record = await repository.getRecordById(ids.single);
    expect(record!['record_type'], 'processing');
    expect((record['items'] as List), hasLength(1));
  });

  test('rejects empty payloads before writing', () async {
    await expectLater(
      coordinator.save(
        workDate: '2026-11-12',
        recordType: 'production',
        templateTitle: 'Смена',
        employeeName: 'Тест',
        employeeRole: 'Кондитер',
        items: const [],
        hasMoySkladItems: false,
      ),
      throwsArgumentError,
    );
  });
}
