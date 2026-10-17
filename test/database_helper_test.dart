import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zakupki_app/data/database_helper.dart';

void main() {
  late DatabaseHelper helper;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    helper = DatabaseHelper.forTesting(databasePath: inMemoryDatabasePath);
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
        ]),
      );
    });

    test('creates purchase indexes', () async {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final names = rows.map((row) => row['name']).toSet();

      expect(names, contains('idx_purchases_status'));
      expect(names, contains('idx_purchase_items_purchase'));
    });

    test('each in-memory helper has isolated data', () async {
      final anotherHelper =
          DatabaseHelper.forTesting(databasePath: inMemoryDatabasePath);
      addTearDown(anotherHelper.close);
      final anotherDb = await anotherHelper.database;

      await db.insert('warehouses', {'name': 'Тестовый склад'});

      expect(await anotherDb.query('warehouses'), isEmpty);
    });
  });

  group('DatabaseHelper: unique catalog values', () {
    test('warehouse names are unique regardless of letter case', () async {
      await db.insert('warehouses', {'name': 'Склад А'});

      expect(
        () => db.insert('warehouses', {'name': 'склад а'}),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('supplier names are unique regardless of letter case', () async {
      await db.insert('suppliers', {'name': 'Поставщик А'});

      expect(
        () => db.insert('suppliers', {'name': 'поставщик а'}),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('custom units ignore case-insensitive duplicates safely', () async {
      await db.insert('custom_units', {'name': 'Короб'});
      await db.insert(
        'custom_units',
        {'name': 'короб'},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );

      final rows = await db.query('custom_units');
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Короб');
    });

    test('location names are unique per warehouse, not globally', () async {
      final firstWarehouse =
          await db.insert('warehouses', {'name': 'Склад 1'});
      final secondWarehouse =
          await db.insert('warehouses', {'name': 'Склад 2'});

      await db.insert('storage_locations', {
        'warehouse_id': firstWarehouse,
        'name': 'Стеллаж',
      });
      await db.insert('storage_locations', {
        'warehouse_id': secondWarehouse,
        'name': 'Стеллаж',
      });

      expect(await db.query('storage_locations'), hasLength(2));
      expect(
        () => db.insert('storage_locations', {
          'warehouse_id': firstWarehouse,
          'name': 'стеллаж',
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

      expect(
        () => db.insert('product_warehouses', {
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
