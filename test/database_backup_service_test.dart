import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_backup_service.dart';
import 'package:confectioner_app/data/database_helper.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('DatabaseBackupService file-based backup', () {
    late DatabaseHelper sourceHelper;
    late Database sourceDb;
    late DatabaseBackupService sourceService;

    setUp(() async {
      sourceHelper = DatabaseHelper.forTesting(databasePath: ':memory:');
      sourceDb = await sourceHelper.database;
      sourceService = DatabaseBackupService.forTesting(
        databaseHelper: sourceHelper,
      );
    });

    tearDown(() async {
      await sourceHelper.close();
    });

    test('creates a verified snapshot on disk for a multi-megabyte database',
        () async {
      final payload = List.filled(4096, 'x').join();
      final batch = sourceDb.batch();
      for (var index = 0; index < 1500; index++) {
        batch.insert('moysklad_api_logs', {
          'created_at': DateTime.utc(2026, 1, 1).toIso8601String(),
          'method': 'POST',
          'path': '/entity/productiontask',
          'status_code': 200,
          'request_body': payload,
          'response_body': payload,
          'error': null,
        });
      }
      await batch.commit(noResult: true);

      final snapshot = await sourceService.createBackupFile();
      try {
        expect(await snapshot.exists(), isTrue);
        expect(await snapshot.length(), greaterThan(8 * 1024 * 1024));
      } finally {
        await sourceService.deleteBackupFile(snapshot);
      }
    });

    test('rejects active and malformed leases, then clears stale leases on restore',
        () async {
      await sourceDb.insert('app_settings', {
        'setting_key': 'backup_test_value',
        'setting_value': 'restored',
      });
      final stale = DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 10))
          .toIso8601String();
      final recordId = await sourceDb.insert('production_records', {
        'work_date': '2026-01-01',
        'original_work_date': '2026-01-01',
        'record_type': 'production',
        'title': 'Тестовая запись',
        'employee_name': 'Тест',
        'employee_role': 'Кондитер',
        'sync_status': 'local',
        'report_status': 'not_requested',
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
      await sourceDb.insert('production_sync_locks', {
        'record_id': recordId,
        'sync_scope': 'all',
        'acquired_at': stale,
        'owner_token': 'abandoned-record-owner',
      });
      await sourceDb.insert('production_global_sync_lock', {
        'id': 1,
        'acquired_at': stale,
        'owner_token': 'abandoned-owner',
      });

      final snapshot = await sourceService.createBackupFile();
      // Close the source before opening another :memory: database; the FFI
      // factory treats identical in-memory paths as a single instance.
      await sourceHelper.close();
      final targetHelper = DatabaseHelper.forTesting(databasePath: ':memory:');
      final targetDb = await targetHelper.database;
      final targetService = DatabaseBackupService.forTesting(
        databaseHelper: targetHelper,
      );
      try {
        await targetDb.insert('production_global_sync_lock', {
          'id': 1,
          'acquired_at': 'not-a-date',
          'owner_token': 'unknown-owner',
        });
        await expectLater(
          targetService.restoreBackupFile(snapshot),
          throwsA(isA<StateError>()),
        );

        await targetDb.update(
          'production_global_sync_lock',
          {'acquired_at': DateTime.now().toUtc().toIso8601String()},
          where: 'id = 1',
        );
        await expectLater(
          targetService.restoreBackupFile(snapshot),
          throwsA(isA<StateError>()),
        );

        await targetDb.update(
          'production_global_sync_lock',
          {'acquired_at': stale},
          where: 'id = 1',
        );
        final targetRecordId = await targetDb.insert('production_records', {
          'work_date': '2026-01-02',
          'original_work_date': '2026-01-02',
          'record_type': 'production',
          'title': 'Активная запись',
          'employee_name': 'Тест',
          'employee_role': 'Кондитер',
          'sync_status': 'local',
          'report_status': 'not_requested',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
        await targetDb.insert('production_sync_locks', {
          'record_id': targetRecordId,
          'sync_scope': 'all',
          'acquired_at': DateTime.now().toUtc().toIso8601String(),
          'owner_token': 'active-record-owner',
        });
        await expectLater(
          targetService.restoreBackupFile(snapshot),
          throwsA(isA<StateError>()),
        );
        await targetDb.delete('production_sync_locks');
        await targetService.restoreBackupFile(snapshot);

        final settings = await targetDb.query(
          'app_settings',
          where: 'setting_key = ?',
          whereArgs: ['backup_test_value'],
        );
        expect(settings.single['setting_value'], 'restored');
        expect(await targetDb.query('production_global_sync_lock'), isEmpty);
        expect(await targetDb.query('production_sync_locks'), isEmpty);
      } finally {
        await targetHelper.close();
        await sourceService.deleteBackupFile(snapshot);
      }
    });

    test('rejects an empty or missing backup file', () async {
      final directory = await Directory.systemTemp.createTemp('empty_backup_test_');
      final empty = File('${directory.path}/empty.db');
      await empty.writeAsBytes(const []);
      try {
        await expectLater(
          sourceService.restoreBackupFile(empty),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          sourceService.restoreBackupFile(File('${directory.path}/missing.db')),
          throwsA(isA<FormatException>()),
        );
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}
