import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';

void main() {
  late DatabaseHelper helper;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    helper = DatabaseHelper.forTesting(databasePath: ':memory:');
    db = await helper.database;
  });

  tearDown(() async {
    await helper.close();
  });

  group('DatabaseHelper: isolated schema', () {
    test('creates all core catalog, purchase, and settings tables', () async {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final names = rows.map((row) => row['name']).toSet();

      expect(
        names,
        containsAll([
          'app_info',
          'warehouses',
          'storage_locations',
          'custom_units',
          'suppliers',
          'products',
          'product_warehouses',
          'product_suppliers',
          'product_warehouse_suppliers',
          'purchases',
          'purchase_warehouses',
          'purchase_items',
          'supplier_request_status',
          'app_settings',
          'production_templates',
          'production_template_items',
          'production_records',
          'production_record_items',
          'production_reports',
          'moysklad_slot_placement_lines',
          'moysklad_product_warehouse_locations',
          'moysklad_hidden_products',
        ]),
      );
    });

    test('MoySklad hidden products can be saved and restored', () async {
      await db.insert('moysklad_hidden_products', {
        'product_id': 'product-hidden',
        'product_name': 'Архивный товар',
        'hidden_at': DateTime.now().toIso8601String(),
      });

      expect(
        await db.query(
          'moysklad_hidden_products',
          where: 'product_id = ?',
          whereArgs: ['product-hidden'],
        ),
        hasLength(1),
      );

      await db.delete(
        'moysklad_hidden_products',
        where: 'product_id = ?',
        whereArgs: ['product-hidden'],
      );
      expect(await db.query('moysklad_hidden_products'), isEmpty);
    });

    test('MoySklad products can be assigned to multiple warehouses', () async {
      final now = DateTime.now().toIso8601String();
      await db.insert('moysklad_product_warehouse_locations', {
        'product_id': 'product-1',
        'product_name': 'Лосось',
        'warehouse_id': 1,
        'warehouse_name': 'Основной склад',
        'storage_location_id': 10,
        'storage_location_name': 'Холодильник 1',
        'updated_at': now,
      });
      await db.insert('moysklad_product_warehouse_locations', {
        'product_id': 'product-1',
        'product_name': 'Лосось',
        'warehouse_id': 2,
        'warehouse_name': 'Склад кухни',
        'storage_location_id': 20,
        'storage_location_name': 'Холодильник 2',
        'updated_at': now,
      });

      final rows = await db.query(
        'moysklad_product_warehouse_locations',
        where: 'product_id = ?',
        whereArgs: ['product-1'],
      );
      expect(rows, hasLength(2));
      expect(
        rows.map((row) => row['warehouse_id']).toSet(),
        {1, 2},
      );
    });

    test('production templates support preconfigured default quantities', () async {
      final columns = await db.rawQuery(
        'PRAGMA table_info(production_template_items)',
      );
      expect(
        columns.map((column) => column['name']),
        contains('default_quantity'),
      );
    });

    test('enables SQLite foreign key enforcement on every connection', () async {
      final rows = await db.rawQuery('PRAGMA foreign_keys');
      expect(rows.single['foreign_keys'], 1);
    });

    test('creates purchase indexes', () async {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final names = rows.map((row) => row['name']).toSet();

      expect(names, contains('idx_purchases_status'));
      expect(names, contains('idx_purchase_items_purchase'));
    });


  });

  group('DatabaseHelper: unique catalog values', () {
    test('warehouse names are unique regardless of letter case', () async {
      await db.insert('warehouses', {'name': 'Warehouse A'});

      await expectLater(
        db.insert('warehouses', {'name': 'warehouse a'}),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('supplier names are unique regardless of letter case', () async {
      await db.insert('suppliers', {'name': 'Supplier A'});

      await expectLater(
        db.insert('suppliers', {'name': 'supplier a'}),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('custom units ignore case-insensitive duplicates safely', () async {
      await db.insert('custom_units', {'name': 'Box'});
      await db.insert(
        'custom_units',
        {'name': 'box'},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );

      final rows = await db.query('custom_units');
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Box');
    });

    test('location names are unique per warehouse, not globally', () async {
      final firstWarehouse =
          await db.insert('warehouses', {'name': 'Склад 1'});
      final secondWarehouse =
          await db.insert('warehouses', {'name': 'Склад 2'});

      await db.insert('storage_locations', {
        'warehouse_id': firstWarehouse,
        'name': 'Rack',
      });
      await db.insert('storage_locations', {
        'warehouse_id': secondWarehouse,
        'name': 'Стеллаж',
      });

      expect(await db.query('storage_locations'), hasLength(2));
      await expectLater(
        db.insert('storage_locations', {
          'warehouse_id': firstWarehouse,
          'name': 'rack',
        }),
        throwsA(isA<DatabaseException>()),
      );
    });
  });

  group('DatabaseHelper: relationships and transactions', () {
    test('prevents duplicate product-to-warehouse links', () async {
      final warehouseId =
          await db.insert('warehouses', {'name': 'Основной'});
      final productId = await db.insert('products', {'name': 'Молоко'});

      await db.insert('product_warehouses', {
        'product_id': productId,
        'warehouse_id': warehouseId,
      });

      await expectLater(
        db.insert('product_warehouses', {
          'product_id': productId,
          'warehouse_id': warehouseId,
        }),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('deleting a product removes its catalog links', () async {
      final warehouseId =
          await db.insert('warehouses', {'name': 'Основной'});
      final productId = await db.insert('products', {'name': 'Молоко'});
      await db.insert('product_warehouses', {
        'product_id': productId,
        'warehouse_id': warehouseId,
      });

      await db.delete('products', where: 'id = ?', whereArgs: [productId]);

      expect(await db.query('product_warehouses'), isEmpty);
    });

    test('deleting a purchase cascades to its items and warehouse rows',
        () async {
      final warehouseId =
          await db.insert('warehouses', {'name': 'Основной'});
      final now = DateTime(2026, 1, 1).toIso8601String();
      final purchaseId = await db.insert('purchases', {
        'status': 'draft',
        'created_at': now,
        'updated_at': now,
      });

      await db.insert('purchase_warehouses', {
        'purchase_id': purchaseId,
        'warehouse_id': warehouseId,
        'warehouse_name': 'Основной',
        'warehouse_order': 0,
      });
      await db.insert('purchase_items', {
        'purchase_id': purchaseId,
        'warehouse_id': warehouseId,
        'product_name': 'Молоко',
        'warehouse_name': 'Основной',
        'quantity': 2,
        'unit': 'л',
      });

      await db.delete('purchases', where: 'id = ?', whereArgs: [purchaseId]);

      expect(await db.query('purchase_items'), isEmpty);
      expect(await db.query('purchase_warehouses'), isEmpty);
    });

    test('failed transaction rolls back all writes', () async {
      await expectLater(
        db.transaction((txn) async {
          await txn.insert('suppliers', {'name': 'Временный поставщик'});
          throw StateError('simulate failure');
        }),
        throwsA(isA<StateError>()),
      );

      expect(await db.query('suppliers'), isEmpty);
    });

    test('settings keep one value per key and replace cleanly', () async {
      await db.insert('app_settings', {
        'setting_key': 'theme',
        'setting_value': 'dark',
      });
      await db.insert(
        'app_settings',
        {'setting_key': 'theme', 'setting_value': 'light'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      final rows = await db.query('app_settings');
      expect(rows, hasLength(1));
      expect(rows.single['setting_value'], 'light');
    });
  });
}
