import 'dart:io';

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

  test('creates only the confectioner and MoySklad support tables', () async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final names = rows.map((row) => row['name']).toSet();

    expect(
      names,
      containsAll([
        'app_settings',
        'production_templates',
        'production_template_items',
        'production_records',
        'production_record_items',
        'production_reports',
        'moysklad_api_logs',
      ]),
    );
    expect(names, isNot(contains('purchases')));
    expect(names, isNot(contains('products')));
    expect(names, isNot(contains('suppliers')));
    expect(names, isNot(contains('warehouses')));
  });

  test('indexes support pending synchronization and report status queries', () async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    final names = rows.map((row) => row['name']).toSet();

    expect(
      names,
      containsAll([
        'idx_production_record_items_sync_status',
        'idx_production_reports_status',
      ]),
    );
  });

  test('migrates a version 4 database to version 5 indexes', () async {
    final directory =
        await Directory.systemTemp.createTemp('confectioner_migration_');
    final path = '${directory.path}/confectioner.db';
    final oldDatabase = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (database, version) async {
          await database.execute(
            'CREATE TABLE production_record_items (id INTEGER PRIMARY KEY, sync_status TEXT, record_id INTEGER)',
          );
          await database.execute(
            'CREATE TABLE production_reports (id INTEGER PRIMARY KEY, status TEXT, record_id INTEGER)',
          );
        },
      ),
    );
    await oldDatabase.close();

    final migratedHelper = DatabaseHelper.forTesting(databasePath: path);
    final migrated = await migratedHelper.database;
    final indexes = await migrated.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    final names = indexes.map((row) => row['name']).toSet();

    expect(
      names,
      containsAll([
        'idx_production_record_items_sync_status',
        'idx_production_reports_status',
      ]),
    );

    await migratedHelper.close();
    await directory.delete(recursive: true);
  });

  test('production templates support default quantities', () async {
    final columns = await db.rawQuery(
      'PRAGMA table_info(production_template_items)',
    );
    expect(
      columns.map((column) => column['name']),
      contains('default_quantity'),
    );
  });

  test('enables SQLite foreign key enforcement', () async {
    final rows = await db.rawQuery('PRAGMA foreign_keys');
    expect(rows.single['foreign_keys'], 1);
  });

  test('deleting a template cascades to its items', () async {
    final now = DateTime.now().toIso8601String();
    final templateId = await db.insert('production_templates', {
      'name': 'Тестовая подборка',
      'template_type': 'production',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('production_template_items', {
      'template_id': templateId,
      'sort_order': 0,
      'item_name': 'Тестовая техкарта',
    });

    await db.delete(
      'production_templates',
      where: 'id = ?',
      whereArgs: [templateId],
    );

    expect(
      await db.query(
        'production_template_items',
        where: 'template_id = ?',
        whereArgs: [templateId],
      ),
      isEmpty,
    );
  });
}
