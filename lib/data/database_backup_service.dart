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
}
