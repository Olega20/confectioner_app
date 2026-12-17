import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Owns SQLite lease acquisition, renewal and release for sync operations.
class ProductionSyncLockRepository {
  ProductionSyncLockRepository({DatabaseHelper? databaseHelper})
    : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  String _now() => DateTime.now().toUtc().toIso8601String();

  Future<bool> tryAcquireSyncOperationLocks({
    required int recordId,
    required String globalOwnerToken,
    required String recordOwnerToken,
    String syncScope = 'all',
    Duration staleAfter = const Duration(minutes: 2),
  }) async {
    if (staleAfter < Duration.zero) {
      throw ArgumentError.value(staleAfter, 'staleAfter', 'Must be positive.');
    }
    final db = await _databaseHelper.database;
    return db.transaction((txn) async {
      final now = DateTime.now().toUtc();
      final globalRows = await txn.query(
        'production_global_sync_lock',
        where: 'id = 1',
        limit: 1,
      );
      if (globalRows.isNotEmpty) {
        final row = globalRows.single;
        final acquiredAt = DateTime.tryParse(
          row['acquired_at']?.toString() ?? '',
        );
        final owner = row['owner_token']?.toString() ?? '';
        final isActive =
            acquiredAt == null ||
            now.difference(acquiredAt.toUtc()) < staleAfter;
        if (isActive && owner != globalOwnerToken) return false;
      }

      final recordRows = await txn.query(
        'production_sync_locks',
        columns: ['sync_scope', 'acquired_at', 'owner_token'],
        where: "record_id = ? AND (sync_scope = 'all' OR ? = 'all' OR sync_scope = ?)",
        whereArgs: [recordId, syncScope, syncScope],
      );
      for (final row in recordRows) {
        final acquiredAt = DateTime.tryParse(
          row['acquired_at']?.toString() ?? '',
        );
        final owner = row['owner_token']?.toString() ?? '';
        final isActive =
            acquiredAt == null ||
            now.difference(acquiredAt.toUtc()) < staleAfter;
        if (isActive && owner != recordOwnerToken) return false;
      }

      await txn.insert('production_global_sync_lock', {
        'id': 1,
        'acquired_at': _now(),
        'owner_token': globalOwnerToken,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (recordRows.isNotEmpty) {
        await txn.delete(
          'production_sync_locks',
          where: "record_id = ? AND (sync_scope = 'all' OR ? = 'all' OR sync_scope = ?)",
          whereArgs: [recordId, syncScope, syncScope],
        );
      }
      await txn.insert('production_sync_locks', {
        'record_id': recordId,
        'sync_scope': syncScope,
        'acquired_at': _now(),
        'owner_token': recordOwnerToken,
      });
      return true;
    });
  }

  /// Legacy global-only acquisition retained for lock-management callers.
  Future<bool> tryAcquireGlobalSyncLock(
    String ownerToken, {
    Duration staleAfter = const Duration(minutes: 2),
  }) async {
    if (staleAfter < Duration.zero) {
      throw ArgumentError.value(staleAfter, 'staleAfter', 'Must be positive.');
    }
    final db = await _databaseHelper.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'production_global_sync_lock',
        where: 'id = 1',
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final row = rows.single;
        final acquiredAt = DateTime.tryParse(
          row['acquired_at']?.toString() ?? '',
        );
        final owner = row['owner_token']?.toString() ?? '';
        final active =
            acquiredAt == null ||
            DateTime.now().toUtc().difference(acquiredAt.toUtc()) < staleAfter;
        if (active && owner != ownerToken) return false;
      }
      await txn.insert('production_global_sync_lock', {
        'id': 1,
        'acquired_at': _now(),
        'owner_token': ownerToken,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    });
  }

  /// Renews both leases atomically and only while both exact owner tokens
  /// still match. A partially owned lock pair is treated as lost.
  Future<bool> renewSyncOperationLocks({
    required int recordId,
    required String globalOwnerToken,
    required String recordOwnerToken,
    String syncScope = 'all',
  }) async {
    final db = await _databaseHelper.database;
    return db.transaction((txn) async {
      final globalRows = await txn.query(
        'production_global_sync_lock',
        columns: ['id'],
        where: 'id = 1 AND owner_token = ?',
        whereArgs: [globalOwnerToken],
        limit: 1,
      );
      if (globalRows.length != 1) return false;
      final recordRows = await txn.query(
        'production_sync_locks',
        columns: ['record_id'],
        where: 'record_id = ? AND sync_scope = ? AND owner_token = ?',
        whereArgs: [recordId, syncScope, recordOwnerToken],
        limit: 1,
      );
      if (recordRows.length != 1) return false;

      final now = _now();
      final globalChanged = await txn.update(
        'production_global_sync_lock',
        {'acquired_at': now},
        where: 'id = 1 AND owner_token = ?',
        whereArgs: [globalOwnerToken],
      );
      final recordChanged = await txn.update(
        'production_sync_locks',
        {'acquired_at': now},
        where: 'record_id = ? AND sync_scope = ? AND owner_token = ?',
        whereArgs: [recordId, syncScope, recordOwnerToken],
      );
      return globalChanged == 1 && recordChanged == 1;
    });
  }

  Future<bool> renewGlobalSyncLock(String ownerToken) async {
    final db = await _databaseHelper.database;
    final changed = await db.update(
      'production_global_sync_lock',
      {'acquired_at': _now()},
      where: 'id = 1 AND owner_token = ?',
      whereArgs: [ownerToken],
    );
    return changed == 1;
  }

  Future<void> releaseGlobalSyncLock(String ownerToken) async {
    final db = await _databaseHelper.database;
    await db.delete(
      'production_global_sync_lock',
      where: 'id = 1 AND owner_token = ?',
      whereArgs: [ownerToken],
    );
  }

  Future<bool> tryAcquireSyncLock(
    int recordId, {
    required String ownerToken,
    String syncScope = 'all',
    Duration staleAfter = const Duration(minutes: 2),
  }) async {
    if (staleAfter < Duration.zero) {
      throw ArgumentError.value(staleAfter, 'staleAfter', 'Must be positive.');
    }
    final db = await _databaseHelper.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'production_sync_locks',
        columns: ['sync_scope', 'acquired_at', 'owner_token'],
        where: "record_id = ? AND (sync_scope = 'all' OR ? = 'all' OR sync_scope = ?)",
        whereArgs: [recordId, syncScope, syncScope],
      );
      final now = DateTime.now().toUtc();
      for (final row in rows) {
        final acquiredAt = DateTime.tryParse(
          row['acquired_at']?.toString() ?? '',
        );
        final owner = row['owner_token']?.toString() ?? '';
        final isActive =
            acquiredAt == null ||
            now.difference(acquiredAt.toUtc()) < staleAfter;
        if (isActive && owner != ownerToken) return false;
      }
      if (rows.isNotEmpty) {
        await txn.delete(
          'production_sync_locks',
          where: "record_id = ? AND (sync_scope = 'all' OR ? = 'all' OR sync_scope = ?)",
          whereArgs: [recordId, syncScope, syncScope],
        );
      }
      await txn.insert('production_sync_locks', {
        'record_id': recordId,
        'sync_scope': syncScope,
        'acquired_at': _now(),
        'owner_token': ownerToken,
      });
      return true;
    });
  }

  Future<bool> renewSyncLock(
    int recordId,
    String ownerToken, {
    String syncScope = 'all',
  }) async {
    final db = await _databaseHelper.database;
    final changed = await db.update(
      'production_sync_locks',
      {'acquired_at': _now()},
      where: 'record_id = ? AND sync_scope = ? AND owner_token = ?',
      whereArgs: [recordId, syncScope, ownerToken],
    );
    return changed == 1;
  }

  Future<void> releaseSyncLock(
    int recordId,
    String ownerToken, {
    String syncScope = 'all',
  }) async {
    final db = await _databaseHelper.database;
    await db.delete(
      'production_sync_locks',
      where: 'record_id = ? AND sync_scope = ? AND owner_token = ?',
      whereArgs: [recordId, syncScope, ownerToken],
    );
  }
}
