import 'dart:io';

import 'package:confectioner_app/data/database_backup_service.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';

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
        'production_sync_locks',
      ]),
    );
    expect(names, isNot(contains('purchases')));
    expect(names, isNot(contains('products')));
    expect(names, isNot(contains('suppliers')));
    expect(names, isNot(contains('warehouses')));
    final recordColumns = await db.rawQuery('PRAGMA table_info(production_records)');
    expect(recordColumns.map((row) => row['name']), contains('deletion_state'));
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
        'idx_production_record_items_scope_sync',
        'idx_production_reports_status',
        'idx_production_sync_locks_scope',
        'idx_production_records_calendar_order',
        'idx_production_record_items_plan_lookup',
      ]),
    );
  });

  test('migrates a version 4 database to version 12 indexed sync schema', () async {
    final directory =
        await Directory.systemTemp.createTemp('confectioner_migration_');
    final path = '${directory.path}/confectioner.db';
    final oldDatabase = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (database, version) async {
          await database.execute(
            'CREATE TABLE production_record_items (id INTEGER PRIMARY KEY, sync_status TEXT, item_type TEXT, record_id INTEGER, moysklad_plan_id TEXT)',
          );
          await database.execute(
            'CREATE TABLE production_reports (id INTEGER PRIMARY KEY, status TEXT, record_id INTEGER)',
          );
          await database.execute(
            'CREATE TABLE production_records (id INTEGER PRIMARY KEY, work_date TEXT, created_at TEXT)',
          );
          await database.execute('''
            CREATE TABLE production_sync_locks (
              record_id INTEGER PRIMARY KEY,
              acquired_at TEXT NOT NULL,
              owner_token TEXT NOT NULL DEFAULT '',
              FOREIGN KEY (record_id) REFERENCES production_records(id)
                ON DELETE CASCADE
            )
          ''');
          await database.insert('production_records', {'id': 7});
          await database.insert('production_record_items', {
            'id': 8,
            'record_id': 7,
            'sync_status': 'sending',
            'item_type': 'production',
            'moysklad_plan_id': 'legacy-plan',
          });
          await database.insert('production_sync_locks', {
            'record_id': 7,
            'acquired_at': DateTime.now().toUtc().toIso8601String(),
            'owner_token': 'legacy-worker',
          });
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
        'idx_production_record_items_scope_sync',
        'idx_production_reports_status',
        'idx_production_sync_locks_scope',
        'idx_production_records_calendar_order',
        'idx_production_record_items_plan_lookup',
      ]),
    );
    final recordColumns = await migrated.rawQuery(
      'PRAGMA table_info(production_records)',
    );
    expect(recordColumns.map((row) => row['name']), contains('deletion_state'));
    final lockColumns = await migrated.rawQuery(
      'PRAGMA table_info(production_sync_locks)',
    );
    expect(lockColumns.map((row) => row['name']), contains('sync_scope'));
    final legacyLocks = await migrated.query('production_sync_locks');
    expect(legacyLocks.single['sync_scope'], 'all');
    final legacyItem = await migrated.query(
      'production_record_items',
      where: 'id = ?',
      whereArgs: [8],
    );
    expect(legacyItem.single['sync_status'], 'error');
    final globalLock = await migrated.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'production_global_sync_lock'",
    );
    expect(globalLock, hasLength(1));
    expect(legacyLocks.single['owner_token'], 'legacy-worker');
    final migratedRepository = ProductionWorkplaceRepository(
      databaseHelper: migratedHelper,
    );
    expect(
      await migratedRepository.tryAcquireSyncLock(
        7,
        ownerToken: 'new-production-worker',
        syncScope: 'production',
      ),
      isFalse,
    );

    await migratedHelper.close();
    await directory.delete(recursive: true);
  });

  test('migrates a version 8 database to version 12 without losing records', () async {
    final directory =
        await Directory.systemTemp.createTemp('confectioner_migration_v8_');
    final path = '${directory.path}/confectioner.db';
    final oldDatabase = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 8,
        onCreate: (database, version) async {
          await database.execute('''
            CREATE TABLE production_records (
              id INTEGER PRIMARY KEY,
              work_date TEXT NOT NULL,
              original_work_date TEXT NOT NULL,
              record_type TEXT NOT NULL,
              title TEXT NOT NULL,
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            )
          ''');
          await database.insert('production_records', {
            'id': 42,
            'work_date': '2026-11-11',
            'original_work_date': '2026-11-11',
            'record_type': 'production',
            'title': 'Сохранённая запись',
            'created_at': '2026-11-11T08:00:00.000Z',
            'updated_at': '2026-11-11T08:00:00.000Z',
          });
        },
      ),
    );
    await oldDatabase.close();

    final migratedHelper = DatabaseHelper.forTesting(databasePath: path);
    try {
      final migrated = await migratedHelper.database;
      final rows = await migrated.query(
        'production_records',
        where: 'id = ?',
        whereArgs: [42],
      );
      expect(rows.single['title'], 'Сохранённая запись');
      expect(rows.single['deletion_state'], 'active');
      final version = await migrated.rawQuery('PRAGMA user_version');
      expect(version.single.values.single, 12);
    } finally {
      await migratedHelper.close();
      await directory.delete(recursive: true);
    }
  });

  test('migrates version 11 transient send states to manual errors', () async {
    final directory =
        await Directory.systemTemp.createTemp('confectioner_migration_v11_');
    final path = '${directory.path}/confectioner.db';
    final oldDatabase = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 11,
        onCreate: (database, version) async {
          await database.execute('''
            CREATE TABLE production_records (
              id INTEGER PRIMARY KEY,
              sync_status TEXT NOT NULL,
              sync_error TEXT
            )
          ''');
          await database.execute('''
            CREATE TABLE production_record_items (
              id INTEGER PRIMARY KEY,
              record_id INTEGER NOT NULL,
              sync_status TEXT NOT NULL,
              sync_error TEXT
            )
          ''');
          await database.execute('''
            CREATE TABLE production_global_sync_lock (
              id INTEGER PRIMARY KEY,
              acquired_at TEXT NOT NULL,
              owner_token TEXT NOT NULL
            )
          ''');
          await database.insert('production_records', {
            'id': 1,
            'sync_status': 'checking',
          });
          await database.insert('production_record_items', {
            'id': 2,
            'record_id': 1,
            'sync_status': 'pending_check',
          });
        },
      ),
    );
    await oldDatabase.close();

    final migratedHelper = DatabaseHelper.forTesting(databasePath: path);
    try {
      final migrated = await migratedHelper.database;
      final record = (await migrated.query('production_records')).single;
      final item = (await migrated.query('production_record_items')).single;
      expect(record['sync_status'], 'error');
      expect(record['sync_error'], contains('Проверь МойСклад'));
      expect(item['sync_status'], 'error');
      expect(item['sync_error'], contains('Проверь МойСклад'));
      final version = await migrated.rawQuery('PRAGMA user_version');
      expect(version.single.values.single, 12);
      expect(
        await migrated.rawQuery('PRAGMA integrity_check').then(
          (rows) => rows.single.values.single,
        ),
        'ok',
      );
    } finally {
      await migratedHelper.close();
      await directory.delete(recursive: true);
    }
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
  test('restores a valid backup and replaces local tables atomically', () async {
    final sourceDirectory =
        await Directory.systemTemp.createTemp('confectioner_restore_source_');
    final sourceHelper = DatabaseHelper.forTesting(
      databasePath: '${sourceDirectory.path}/source.db',
    );
    try {
      final sourceDb = await sourceHelper.database;
      await sourceDb.insert('app_settings', {
        'setting_key': 'restored_setting',
        'setting_value': 'from-backup',
      });
      final backupBytes = await DatabaseBackupService(
        databaseHelper: sourceHelper,
      ).createBackupBytes();

      await db.insert('app_settings', {
        'setting_key': 'local_only',
        'setting_value': 'must-be-replaced',
      });
      await DatabaseBackupService(
        databaseHelper: helper,
      ).restoreBackupBytes(backupBytes);

      final restoredRows = await db.query(
        'app_settings',
        where: 'setting_key = ?',
        whereArgs: ['restored_setting'],
      );
      expect(restoredRows.single['setting_value'], 'from-backup');
      expect(
        await db.query(
          'app_settings',
          where: 'setting_key = ?',
          whereArgs: ['local_only'],
        ),
        isEmpty,
      );
      final integrity = await db.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.single, 'ok');
    } finally {
      await sourceHelper.close();
      await sourceDirectory.delete(recursive: true);
    }
  });

  test('rolls back a failed restore and preserves current local data', () async {
    final sourceDirectory =
        await Directory.systemTemp.createTemp('confectioner_restore_invalid_');
    final sourceHelper = DatabaseHelper.forTesting(
      databasePath: '${sourceDirectory.path}/invalid.db',
    );
    try {
      final sourceDb = await sourceHelper.database;
      await sourceDb.execute('PRAGMA foreign_keys = OFF');
      await sourceDb.insert('production_template_items', {
        'template_id': 987654,
        'sort_order': 0,
      });
      final invalidBackup = await DatabaseBackupService(
        databaseHelper: sourceHelper,
      ).createBackupBytes();

      await db.insert('app_settings', {
        'setting_key': 'rollback_probe',
        'setting_value': 'keep-this-value',
      });
      await expectLater(
        DatabaseBackupService(databaseHelper: helper)
            .restoreBackupBytes(invalidBackup),
        throwsA(isA<Exception>()),
      );

      final preserved = await db.query(
        'app_settings',
        where: 'setting_key = ?',
        whereArgs: ['rollback_probe'],
      );
      expect(preserved.single['setting_value'], 'keep-this-value');
      final integrity = await db.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.single, 'ok');
    } finally {
      await sourceHelper.close();
      await sourceDirectory.delete(recursive: true);
    }
  });

  test('refuses restore while a synchronization lease is active', () async {
    final sourceDirectory =
        await Directory.systemTemp.createTemp('confectioner_restore_locked_');
    final sourceHelper = DatabaseHelper.forTesting(
      databasePath: '${sourceDirectory.path}/source.db',
    );
    try {
      final sourceBytes = await DatabaseBackupService(
        databaseHelper: sourceHelper,
      ).createBackupBytes();
      await db.insert('production_records', {
        'work_date': '2026-11-12',
        'original_work_date': '2026-11-12',
        'record_type': 'production',
        'title': 'Активная запись',
        'created_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      });
      await db.insert('production_sync_locks', {
        'record_id': 1,
        'sync_scope': 'production',
        'acquired_at': DateTime.now().toUtc().toIso8601String(),
        'owner_token': 'restore-test',
      });

      await expectLater(
        DatabaseBackupService(databaseHelper: helper)
            .restoreBackupBytes(sourceBytes),
        throwsA(isA<StateError>()),
      );
      final rows = await db.query('production_records');
      expect(rows.single['title'], 'Активная запись');
    } finally {
      await sourceHelper.close();
      await sourceDirectory.delete(recursive: true);
    }
  });

  test('creates a portable SQLite snapshot for older Android engines', () async {
    await db.insert('app_settings', {
      'setting_key': 'portable_backup_probe',
      'setting_value': 'portable-snapshot',
    });
    await db.insert('production_global_sync_lock', {
      'id': 1,
      'acquired_at': DateTime.now().toUtc().toIso8601String(),
      'owner_token': 'portable-backup-lock',
    });
    final backupBytes = await DatabaseBackupService.forTesting(
      databaseHelper: helper,
    ).createBackupBytes();
    final directory =
        await Directory.systemTemp.createTemp('confectioner_portable_backup_');
    final backupFile = File('${directory.path}/portable.db');
    await backupFile.writeAsBytes(backupBytes, flush: true);
    final portable = await databaseFactory.openDatabase(
      backupFile.path,
      options: OpenDatabaseOptions(readOnly: true),
    );
    try {
      final rows = await portable.query(
        'app_settings',
        where: 'setting_key = ?',
        whereArgs: ['portable_backup_probe'],
      );
      expect(rows.single['setting_value'], 'portable-snapshot');
      final integrity = await portable.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.single, 'ok');
      final copiedLock = await portable.query('production_global_sync_lock');
      expect(copiedLock.single['owner_token'], 'portable-backup-lock');
      final version = await portable.rawQuery('PRAGMA user_version');
      expect(version.single.values.single, 12);
    } finally {
      await portable.close();
      await directory.delete(recursive: true);
    }
  });

  test('creates a consistent SQLite backup that can be reopened', () async {
    await db.insert('app_settings', {
      'setting_key': 'backup_probe',
      'setting_value': 'saved-before-snapshot',
    });

    final backupBytes = await DatabaseBackupService(
      databaseHelper: helper,
    ).createBackupBytes();
    expect(backupBytes, isNotEmpty);
    expect(String.fromCharCodes(backupBytes.take(16)), 'SQLite format 3\u0000');

    final directory = await Directory.systemTemp.createTemp('confectioner_backup_test_');
    final backupFile = File('${directory.path}/restored.db');
    await backupFile.writeAsBytes(backupBytes, flush: true);
    final restored = await databaseFactory.openDatabase(
      backupFile.path,
      options: OpenDatabaseOptions(readOnly: true),
    );
    try {
      final rows = await restored.query(
        'app_settings',
        where: 'setting_key = ?',
        whereArgs: ['backup_probe'],
      );
      expect(rows.single['setting_value'], 'saved-before-snapshot');
      final integrity = await restored.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.single, 'ok');
      final version = await restored.rawQuery('PRAGMA user_version');
      expect(version.single.values.single, 12);
    } finally {
      await restored.close();
      await directory.delete(recursive: true);
    }
  });

  test('migrates a version 1 database through every supported schema step',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('confectioner_migration_v1_');
    final path = '${directory.path}/confectioner.db';
    final oldDatabase = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (database, version) async {
          await database.execute('''
            CREATE TABLE production_records (
              id INTEGER PRIMARY KEY,
              work_date TEXT NOT NULL,
              record_type TEXT NOT NULL,
              title TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
          await database.execute('''
            CREATE TABLE production_record_items (
              id INTEGER PRIMARY KEY,
              record_id INTEGER NOT NULL,
              sync_status TEXT NOT NULL,
              item_type TEXT NOT NULL,
              moysklad_plan_id TEXT
            )
          ''');
          await database.execute('''
            CREATE TABLE production_reports (
              id INTEGER PRIMARY KEY,
              record_id INTEGER NOT NULL,
              status TEXT NOT NULL
            )
          ''');
          await database.insert('production_records', {
            'id': 11,
            'work_date': '2026-11-12',
            'record_type': 'production',
            'title': 'Старая запись',
            'created_at': '2026-11-12T09:00:00.000Z',
          });
          await database.insert('production_record_items', {
            'id': 21,
            'record_id': 11,
            'sync_status': 'local',
            'item_type': 'production',
            'moysklad_plan_id': 'legacy-plan',
          });
          await database.insert('production_reports', {
            'id': 31,
            'record_id': 11,
            'status': 'prepared',
          });
        },
      ),
    );
    await oldDatabase.close();

    final migratedHelper = DatabaseHelper.forTesting(databasePath: path);
    try {
      final migrated = await migratedHelper.database;
      final records = await migrated.query(
        'production_records',
        where: 'id = ?',
        whereArgs: [11],
      );
      expect(records.single['title'], 'Старая запись');
      expect(records.single['original_work_date'], '2026-11-12');
      expect(records.single['deletion_state'], 'active');

      final items = await migrated.query(
        'production_record_items',
        where: 'id = ?',
        whereArgs: [21],
      );
      expect(items.single['moysklad_plan_id'], 'legacy-plan');
      final reports = await migrated.query(
        'production_reports',
        where: 'id = ?',
        whereArgs: [31],
      );
      expect(reports.single['status'], 'prepared');

      final locks = await migrated.rawQuery('PRAGMA table_info(production_sync_locks)');
      expect(locks.map((row) => row['name']), containsAll(['sync_scope', 'owner_token']));
      final version = await migrated.rawQuery('PRAGMA user_version');
      expect(version.single.values.single, 12);
      expect(await migrated.rawQuery('PRAGMA integrity_check').then(
        (rows) => rows.single.values.single,
      ), 'ok');
    } finally {
      await migratedHelper.close();
      await directory.delete(recursive: true);
    }
  });

}
