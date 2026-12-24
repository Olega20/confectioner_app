import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Provides local operational diagnostics and durable remote-operation markers.
class ProductionWorkplaceDiagnosticsRepository {
  ProductionWorkplaceDiagnosticsRepository({DatabaseHelper? databaseHelper})
    : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  String _now() => DateTime.now().toUtc().toIso8601String();

  Future<Map<String, int>> getStatusCounts() async {
    final db = await _databaseHelper.database;
    final pendingSync =
        Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM production_record_items WHERE sync_status IN ('local', 'pending', 'pending_update', 'pending_check', 'sending', 'checking', 'error', 'deleted')",
          ),
        ) ??
        0;
    final pendingReports =
        Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM production_records WHERE report_status IN ('not_sent', 'prepared', 'handoff_requested', 'error')",
          ),
        ) ??
        0;
    return {'pending_sync': pendingSync, 'pending_reports': pendingReports};
  }

  /// Returns recent per-item synchronization issues for local diagnostics.
  Future<List<Map<String, dynamic>>> getSyncIssues({int limit = 100}) async {
    final db = await _databaseHelper.database;
    final safeLimit = limit.clamp(1, 500).toInt();
    return db.rawQuery(
      '''
      SELECT
        r.id AS record_id,
        r.title AS record_title,
        r.work_date AS work_date,
        i.id AS item_id,
        i.item_name AS item_name,
        i.item_type AS item_type,
        i.config_json AS config_json,
        i.sync_status AS sync_status,
        i.sync_error AS sync_error,
        r.updated_at AS updated_at
      FROM production_record_items i
      INNER JOIN production_records r ON r.id = i.record_id
      WHERE (
          i.sync_status IN ('error', 'pending_check', 'pending_update',
                            'pending', 'sending', 'checking')
          OR (i.sync_error IS NOT NULL AND TRIM(i.sync_error) != '')
        )
      ORDER BY r.updated_at DESC, i.id DESC
      LIMIT ?
      ''',
      [safeLimit],
    );
  }

  /// Returns record IDs whose remote deletion was started but not completed.
  Future<List<int>> getPendingRecordDeletions() async {
    final db = await _databaseHelper.database;
    final rows = await db.query(
      'production_records',
      columns: ['id'],
      where: "deletion_state = 'pending'",
      orderBy: 'updated_at, id',
    );
    return rows.map((row) => row['id'] as int).toList();
  }

  /// Stores a durable intent for a remote mutation before the request is sent.
  /// Journal rows live in app_settings so this can be added without discarding
  /// existing local databases or requiring a schema migration.
  String remoteOperationJournalKey(int recordId, int itemId) =>
      'production_remote_operation_${recordId.toString()}_${itemId.toString()}';

  Future<void> saveRemoteOperationJournal({
    required int recordId,
    required int itemId,
    required Map<String, dynamic> operation,
  }) async {
    final db = await _databaseHelper.database;
    await db.insert('app_settings', {
      'setting_key': remoteOperationJournalKey(recordId, itemId),
      'setting_value': jsonEncode({
        ...operation,
        'record_id': recordId,
        'item_id': itemId,
        'updated_at': _now(),
      }),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, dynamic>>> getPendingRemoteOperationJournals() async {
    final db = await _databaseHelper.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_key', 'setting_value'],
      where: "setting_key GLOB 'production_remote_operation_*'",
      orderBy: 'setting_key',
    );
    final operations = <Map<String, dynamic>>[];
    for (final row in rows) {
      try {
        final decoded = jsonDecode(row['setting_value']?.toString() ?? '');
        if (decoded is! Map ||
            decoded['record_id'] is! int || decoded['item_id'] is! int ||
            remoteOperationJournalKey(decoded['record_id'] as int, decoded['item_id'] as int) !=
                row['setting_key']) {
          throw const FormatException('Invalid journal identity');
        }
        operations.add({
          ...Map<String, dynamic>.from(decoded),
          'journal_key': row['setting_key'],
        });
      } on FormatException {
        // Keep malformed journal rows visible for manual diagnosis.
        operations.add({'journal_key': row['setting_key'], 'invalid': true});
      }
    }
    return operations;
  }

  Future<void> clearRemoteOperationJournal({
    required int recordId,
    required int itemId,
  }) async {
    final db = await _databaseHelper.database;
    await db.delete(
      'app_settings',
      where: 'setting_key = ?',
      whereArgs: [remoteOperationJournalKey(recordId, itemId)],
    );
  }
}
