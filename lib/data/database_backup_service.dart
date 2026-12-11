import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';

/// Creates a transactionally consistent SQLite snapshot for export.
class DatabaseBackupService {
  DatabaseBackupService({DatabaseHelper? databaseHelper})
      : this._(databaseHelper ?? DatabaseHelper.instance, false);

  /// Exercises the compatibility snapshot path in SQLite FFI tests.
  DatabaseBackupService.forTesting({required DatabaseHelper databaseHelper})
      : this._(databaseHelper, true);

  DatabaseBackupService._(this._databaseHelper, this._forcePortableSnapshot);

  final DatabaseHelper _databaseHelper;
  final bool _forcePortableSnapshot;

  static const _tableOrder = <String>[
    'app_settings',
    'production_templates',
    'production_records',
    'production_template_items',
    'production_record_items',
    'production_sync_locks',
    'production_global_sync_lock',
    'production_reports',
    'moysklad_api_logs',
  ];

  /// Creates a verified snapshot on disk without loading the database into RAM.
  /// The caller must delete it with [deleteBackupFile] after sharing/saving.
  Future<File> createBackupFile() async {
    final database = await _databaseHelper.database;
    final temporaryDirectory =
        await Directory.systemTemp.createTemp('confectioner_backup_');
    final snapshot = File(p.join(temporaryDirectory.path, 'snapshot.db'));

    var keepSnapshot = false;
    try {
      final sqliteVersionRows =
          await database.rawQuery('SELECT sqlite_version() AS version');
      final sqliteVersion =
          sqliteVersionRows.single['version']?.toString() ?? '0.0.0';
      if (!_forcePortableSnapshot && _supportsVacuumInto(sqliteVersion)) {
        final escapedPath = snapshot.path.replaceAll("'", "''");
        await database.execute("VACUUM INTO '$escapedPath'");
      } else {
        await _createPortableSnapshot(database, snapshot);
      }

      if (!await snapshot.exists() || await snapshot.length() == 0) {
        throw const FileSystemException('SQLite did not create a backup file.');
      }

      final verification = await databaseFactory.openDatabase(
        snapshot.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      try {
        final integrity = await verification.rawQuery('PRAGMA integrity_check');
        final userVersion = await verification.rawQuery('PRAGMA user_version');
        if (integrity.length != 1 || integrity.single.values.single != 'ok') {
          throw const FormatException('The generated SQLite backup failed integrity_check.');
        }
        if (userVersion.isEmpty || userVersion.single.values.single != 13) {
          throw const FormatException('The generated SQLite backup has an unsupported schema version.');
        }
      } finally {
        await verification.close();
      }

      keepSnapshot = true;
      return snapshot;
    } finally {
      if (!keepSnapshot && await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    }
  }

  Future<void> deleteBackupFile(File snapshot) async {
    final directory = snapshot.parent;
    if (p.basename(directory.path).startsWith('confectioner_backup_')) {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      return;
    }
    if (await snapshot.exists()) await snapshot.delete();
  }

  /// Compatibility helper for callers that explicitly require in-memory bytes.
  Future<Uint8List> createBackupBytes() async {
    final snapshot = await createBackupFile();
    try {
      return await snapshot.readAsBytes();
    } finally {
      await deleteBackupFile(snapshot);
    }
  }

  bool _supportsVacuumInto(String version) {
    final parts = version
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList(growable: false);
    if (parts.length < 2) return false;
    return parts[0] > 3 || (parts[0] == 3 && parts[1] >= 27);
  }

  /// Portable snapshot path for Android SQLite versions before 3.27.
  /// Reads the source schema and all rows in one transaction while writing
  /// into a separate attached database, preserving a consistent read view.
  Future<void> _createPortableSnapshot(Database database, File snapshot) async {
    await database.execute(
      'ATTACH DATABASE ? AS backup_snapshot',
      [snapshot.path],
    );
    try {
      // Read schema metadata and rows under the same SQLite read transaction.
      // This prevents a schema/data mismatch while a portable snapshot is built.
      await database.transaction((transaction) async {
        final schemaRows = await transaction.rawQuery(
          "SELECT type, name, sql FROM sqlite_master "
          "WHERE type IN ('table', 'index') AND sql IS NOT NULL "
          "AND name NOT LIKE 'sqlite_%' "
          "ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END, name",
        );
        final tableStatements = <String>[];
        final indexStatements = <String>[];
        final tableNames = schemaRows
            .where((row) => row['type'] == 'table')
            .map((row) => row['name'].toString())
            .toSet();
        if (tableNames.length != _tableOrder.length ||
            !_tableOrder.every(tableNames.contains)) {
          throw const FormatException(
            'Состав таблиц базы не поддерживается переносимым экспортом SQLite.',
          );
        }
        for (final row in schemaRows) {
          final type = row['type']?.toString();
          final sql = row['sql']?.toString().trim() ?? '';
          if (sql.isEmpty) continue;
          if (type == 'table') {
            final statement = sql.replaceFirst(
              RegExp(r'^CREATE TABLE\s+', caseSensitive: false),
              'CREATE TABLE backup_snapshot.',
            );
            if (statement == sql) {
              throw const FormatException(
                'Не удалось прочитать структуру таблицы SQLite.',
              );
            }
            tableStatements.add(statement);
          } else if (type == 'index') {
            final statement = sql.replaceFirstMapped(
              RegExp(r'^CREATE (UNIQUE )?INDEX\s+', caseSensitive: false),
              (match) => 'CREATE ${match.group(1) ?? ''}INDEX backup_snapshot.',
            );
            if (statement == sql) {
              throw const FormatException('Не удалось прочитать индекс SQLite.');
            }
            indexStatements.add(statement);
          }
        }
        for (final statement in tableStatements) {
          await transaction.execute(statement);
        }
        for (final table in _tableOrder) {
          await transaction.execute(
            'INSERT INTO backup_snapshot.$table SELECT * FROM main.$table',
          );
        }
        for (final statement in indexStatements) {
          await transaction.execute(statement);
        }
        await transaction.execute('PRAGMA backup_snapshot.user_version = 13');
      });
    } finally {
      await database.execute('DETACH DATABASE backup_snapshot');
    }
  }

  /// Replaces local data from a validated version-13 backup in one transaction.
  ///
  /// The current database is never closed or renamed. If any table copy fails,
  /// SQLite rolls back the transaction and the previous data remains intact.
  /// Restore is refused while a sync lease or record deletion is in progress.
  /// Restores directly from a selected file; no full-file byte buffer is made.
  Future<void> restoreBackupFile(File snapshot) async {
    if (!await snapshot.exists() || await snapshot.length() == 0) {
      throw const FormatException('Файл резервной копии пуст или недоступен.');
    }

    final database = await _databaseHelper.database;
    var attached = false;

    try {
      final verification = await databaseFactory.openDatabase(
        snapshot.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      final sourceColumns = <String, List<String>>{};
      try {
        final integrity = await verification.rawQuery('PRAGMA integrity_check');
        final userVersion = await verification.rawQuery('PRAGMA user_version');
        if (integrity.length != 1 || integrity.single.values.single != 'ok') {
          throw const FormatException(
            'Резервная копия повреждена: integrity_check не пройден.',
          );
        }
        if (userVersion.isEmpty || userVersion.single.values.single != 13) {
          throw const FormatException(
            'Поддерживаются только резервные копии со схемой SQLite версии 13.',
          );
        }
        final foreignKeyViolations =
            await verification.rawQuery('PRAGMA foreign_key_check');
        if (foreignKeyViolations.isNotEmpty) {
          throw const FormatException(
            'Резервная копия содержит нарушения внешних ключей SQLite.',
          );
        }
        final backupTables = await verification.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        );
        final backupTableNames =
            backupTables.map((row) => row['name'].toString()).toSet();
        if (backupTableNames.length != _tableOrder.length ||
            !_tableOrder.every(backupTableNames.contains)) {
          throw const FormatException(
            'Состав таблиц резервной копии не соответствует приложению.',
          );
        }

        for (final table in _tableOrder) {
          final exists = await verification.rawQuery(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
            [table],
          );
          if (exists.isEmpty) {
            throw FormatException(
              'В резервной копии отсутствует обязательная таблица $table.',
            );
          }
          final columns = await verification.rawQuery('PRAGMA table_info($table)');
          sourceColumns[table] = columns
              .map((row) => row['name'].toString())
              .toList(growable: false);
          if (sourceColumns[table]!.isEmpty) {
            throw FormatException('Не удалось прочитать структуру таблицы $table.');
          }
        }
      } finally {
        await verification.close();
      }

      await database.execute(
        'ATTACH DATABASE ? AS restore_source',
        [snapshot.path],
      );
      attached = true;

      await database.transaction((transaction) async {
        final now = DateTime.now().toUtc();
        bool isActiveLease(Map<String, Object?> row) {
          final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
          // Unknown timestamps fail closed, matching sync-lock acquisition.
          return acquiredAt == null ||
              now.difference(acquiredAt.toUtc()) < const Duration(minutes: 2);
        }

        final globalLocks = await transaction.query(
          'production_global_sync_lock',
          where: 'id = 1',
          limit: 1,
        );
        final recordLocks = await transaction.query('production_sync_locks');
        if (globalLocks.any(isActiveLease) || recordLocks.any(isActiveLease)) {
          throw StateError(
            'Нельзя восстановить базу во время синхронизации. Дождись завершения отправки документов и повтори импорт.',
          );
        }

        final deletingRecords = await transaction.rawQuery(
          "SELECT COUNT(*) AS count FROM production_records WHERE deletion_state != 'active'",
        );
        if ((deletingRecords.single['count'] as int? ?? 0) > 0) {
          throw StateError(
            'Нельзя восстановить базу во время удаления производственных записей.',
          );
        }

        for (final table in _tableOrder.reversed) {
          await transaction.delete(table);
        }

        for (final table in _tableOrder) {
          final targetColumns = await transaction.rawQuery(
            'PRAGMA table_info($table)',
          );
          final targetNames = targetColumns
              .map((row) => row['name'].toString())
              .toList(growable: false);
          final backupNames = sourceColumns[table]!;
          if (targetNames.length != backupNames.length ||
              targetNames.toSet().difference(backupNames.toSet()).isNotEmpty ||
              backupNames.toSet().difference(targetNames.toSet()).isNotEmpty) {
            throw FormatException(
              'Структура таблицы $table в резервной копии не соответствует приложению.',
            );
          }
          final columnList = targetNames.join(', ');
          await transaction.execute(
            'INSERT INTO main.$table ($columnList) '
            'SELECT $columnList FROM restore_source.$table',
          );
        }

        // Never import transient process ownership from a backup. Both lock
        // tables are cleared even when the snapshot contains stale leases.
        await transaction.delete('production_sync_locks');
        await transaction.delete('production_global_sync_lock');
      });
    } finally {
      if (attached) {
        await database.execute('DETACH DATABASE restore_source');
      }
    }
  }

  /// Compatibility helper for callers that already hold backup bytes.
  Future<void> restoreBackupBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      throw const FormatException('Файл резервной копии пуст.');
    }
    final temporaryDirectory =
        await Directory.systemTemp.createTemp('confectioner_restore_');
    final snapshot = File(p.join(temporaryDirectory.path, 'restore.db'));
    try {
      await snapshot.writeAsBytes(bytes, flush: true);
      await restoreBackupFile(snapshot);
    } finally {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    }
  }
}
