import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Persists report handoff state independently from production records.
class ProductionReportRepository {
  ProductionReportRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  String _now() => DateTime.now().toUtc().toIso8601String();

  Future<int> saveReport({
    required int recordId,
    required String channel,
    required String recipient,
    required String messageText,
  }) async {
    final db = await _databaseHelper.database;
    final now = _now();
    return db.transaction((txn) async {
      final reportId = await txn.insert('production_reports', {
        'record_id': recordId,
        'channel': channel,
        'recipient': recipient,
        'message_text': messageText,
        'status': 'prepared',
        'created_at': now,
      });
      await txn.update(
        'production_records',
        {'report_status': 'prepared', 'updated_at': now},
        where: 'id = ?',
        whereArgs: [recordId],
      );
      return reportId;
    });
  }

  Future<List<Map<String, dynamic>>> getReportsForRecord(int recordId) async {
    final db = await _databaseHelper.database;
    return db.query(
      'production_reports',
      where: 'record_id = ?',
      whereArgs: [recordId],
      orderBy: 'created_at DESC, id DESC',
    );
  }

  Future<void> deleteReport(int reportId, int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await txn.delete(
        'production_reports',
        where: 'id = ? AND record_id = ?',
        whereArgs: [reportId, recordId],
      );
      final remaining = await txn.query(
        'production_reports',
        columns: ['status'],
        where: 'record_id = ?',
        whereArgs: [recordId],
        orderBy: 'created_at DESC, id DESC',
        limit: 1,
      );
      await txn.update(
        'production_records',
        {
          'report_status': remaining.isEmpty
              ? 'not_requested'
              : remaining.first['status']?.toString() ?? 'not_sent',
          'updated_at': _now(),
        },
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }

  Future<void> updateReportStatus({
    required int reportId,
    required int recordId,
    required String status,
    String? error,
    bool handedOff = false,
    bool confirmedSent = false,
  }) async {
    final now = _now();
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await txn.update(
        'production_reports',
        {
          'status': status,
          'last_error': error,
          if (handedOff) 'handed_off_at': now,
          if (confirmedSent) 'confirmed_sent_at': now,
        },
        where: 'id = ?',
        whereArgs: [reportId],
      );
      await txn.update(
        'production_records',
        {'report_status': status, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }
}
