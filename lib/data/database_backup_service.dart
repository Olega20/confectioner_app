import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';

/// Creates a transactionally consistent SQLite snapshot for export.
class DatabaseBackupService {
  DatabaseBackupService({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  static const _tableOrder = <String>[
    'app_settings',
    'production_templates',
    'production_records',
    'production_template_items',
    'production_record_items',
    'production_sync_locks',
    'production_reports',
    'moysklad_api_logs',
  ];

  Future<Uint8List> createBackupBytes() async {
    final database = await _databaseHelper.database;
    final temporaryDirectory =
        await Directory.systemTemp.createTemp('confectioner_backup_');
    final snapshot = File(p.join(temporaryDirectory.path, 'snapshot.db'));

    try {
      final escapedPath = snapshot.path.replaceAll("'", "''");
      await database.execute("VACUUM INTO '$escapedPath'");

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
        if (userVersion.isEmpty || userVersion.single.values.single != 9) {
          throw const FormatException('The generated SQLite backup has an unsupported schema version.');
        }
      } finally {
        await verification.close();
      }

      return await snapshot.readAsBytes();
    } finally {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    }
  }

  /// Replaces local data from a validated version-9 backup in one transaction.
  ///
  /// The current database is never closed or renamed. If any table copy fails,
  /// SQLite rolls back the transaction and the previous data remains intact.
  /// Restore is refused while a sync lease or record deletion is in progress.
  Future<void> restoreBackupBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      throw const FormatException('Файл резервной копии пуст.');
    }

    final database = await _databaseHelper.database;
    final temporaryDirectory =
        await Directory.systemTemp.createTemp('confectioner_restore_');
    final snapshot = File(p.join(temporaryDirectory.path, 'restore.db'));
    var attached = false;

    try {
      await snapshot.writeAsBytes(bytes, flush: true);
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
        if (userVersion.isEmpty || userVersion.single.values.single != 9) {
          throw const FormatException(
            'Поддерживаются только резервные копии со схемой SQLite версии 9.',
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
        final locks = await transaction.rawQuery(
          'SELECT COUNT(*) AS count FROM production_sync_locks',
        );
        if ((locks.single['count'] as int? ?? 0) > 0) {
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

        // A backup can contain abandoned leases from the previous install.
        // No live lease was present at the start of this transaction.
        await transaction.delete('production_sync_locks');
      });
    } finally {
      if (attached) {
        await database.execute('DETACH DATABASE restore_source');
      }
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    }
  }
}
