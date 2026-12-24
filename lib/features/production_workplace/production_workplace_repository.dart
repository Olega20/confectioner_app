import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import 'production_item_sync_status.dart';
import 'production_workplace_settings_repository.dart';
import 'production_sync_lock_repository.dart';
import 'production_template_repository.dart';
import 'production_report_repository.dart';
import 'production_workplace_diagnostics_repository.dart';

export 'production_template_repository.dart'
    show DuplicateProductionTemplateNameException;

/// Local-first storage for the production workplace.
///
/// The template tables are deliberately separate from dated records. Updating
/// a reusable template must never rewrite historical production reports.
class ProductionWorkplaceRepository {
  ProductionWorkplaceRepository({DatabaseHelper? databaseHelper})
    : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
      _settingsRepository = ProductionWorkplaceSettingsRepository(
        databaseHelper: databaseHelper ?? DatabaseHelper.instance,
      ),
      _syncLockRepository = ProductionSyncLockRepository(
        databaseHelper: databaseHelper ?? DatabaseHelper.instance,
      ),
      _templateRepository = ProductionTemplateRepository(
        databaseHelper: databaseHelper ?? DatabaseHelper.instance,
      ),
      _reportRepository = ProductionReportRepository(
        databaseHelper: databaseHelper ?? DatabaseHelper.instance,
      ),
      _diagnosticsRepository = ProductionWorkplaceDiagnosticsRepository(
        databaseHelper: databaseHelper ?? DatabaseHelper.instance,
      );

  final DatabaseHelper _databaseHelper;
  final ProductionWorkplaceSettingsRepository _settingsRepository;
  final ProductionSyncLockRepository _syncLockRepository;
  final ProductionTemplateRepository _templateRepository;
  final ProductionReportRepository _reportRepository;
  final ProductionWorkplaceDiagnosticsRepository _diagnosticsRepository;

  static const profileSettingKey =
      ProductionWorkplaceSettingsRepository.profileSettingKey;

  String _now() => DateTime.now().toUtc().toIso8601String();

  String _newSyncUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  Future<Map<String, dynamic>> loadProfile() =>
      _settingsRepository.loadProfile();

  Future<void> saveProfile(Map<String, dynamic> profile) =>
      _settingsRepository.saveProfile(profile);

  Future<String?> loadSetting(String key) =>
      _settingsRepository.loadSetting(key);

  Future<Map<String, String>> loadSettings(Iterable<String> keys) =>
      _settingsRepository.loadSettings(keys);

  Future<void> saveSetting(String key, String value) =>
      _settingsRepository.saveSetting(key, value);

  Future<void> saveSettings(Map<String, String> settings) =>
      _settingsRepository.saveSettings(settings);

  String employeeProfileKey(Map<String, dynamic> profile) =>
      _settingsRepository.employeeProfileKey(profile);

  Future<Map<String, dynamic>> loadEmployeeTechCardConfigs(
    String employeeKey,
  ) => _settingsRepository.loadEmployeeTechCardConfigs(employeeKey);

  Future<void> saveEmployeeTechCardConfigs(
    String employeeKey,
    Map<String, dynamic> configs,
  ) => _settingsRepository.saveEmployeeTechCardConfigs(employeeKey, configs);
  Future<List<Map<String, dynamic>>> getTemplates({String? templateType}) =>
      _templateRepository.getTemplates(templateType: templateType);

  Future<int> saveTemplate({
    int? id,
    required String name,
    required String templateType,
    String description = '',
    required List<Map<String, dynamic>> items,
  }) => _templateRepository.saveTemplate(
    id: id,
    name: name,
    templateType: templateType,
    description: description,
    items: items,
  );

  Future<void> deleteTemplate(int id) => _templateRepository.deleteTemplate(id);

  Future<List<Map<String, dynamic>>> _attachItems(
    List<Map<String, dynamic>> records,
  ) async {
    if (records.isEmpty) return records;
    final db = await _databaseHelper.database;
    final grouped = <int, List<Map<String, dynamic>>>{};
    final ids = records.map((record) => record['id'] as int).toList();
    // Stay below SQLite's bind-parameter limit even for long calendar history.
    for (var offset = 0; offset < ids.length; offset += 400) {
      final chunk = ids.skip(offset).take(400).toList();
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final rows = await db.query(
        'production_record_items',
        where: 'record_id IN ($placeholders)',
        whereArgs: chunk,
        orderBy: 'record_id, sort_order, id',
      );
      for (final row in rows) {
        final recordId = row['record_id'] as int;
        (grouped[recordId] ??= <Map<String, dynamic>>[]).add(row);
      }
    }
    return records
        .map(
          (record) => {
            ...record,
            'items': grouped[record['id'] as int] ?? <Map<String, dynamic>>[],
          },
        )
        .toList();
  }

  /// Assign UUID correlation keys to legacy records only when no remote mutation
  /// could have started. Linked or in-flight records retain their old externalCode.
  Future<void> ensureSyncUuidsForUnsentRecord(int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final records = await txn.query(
        'production_records',
        columns: ['sync_uuid', 'sync_status', 'deletion_state'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (records.isEmpty) return;
      final record = records.single;
      final recordStatus = record['sync_status']?.toString() ?? 'local';
      if (!{'local', 'pending'}.contains(recordStatus) ||
          (record['deletion_state']?.toString() ?? 'active') != 'active') {
        return;
      }
      final items = await txn.query(
        'production_record_items',
        columns: ['id', 'sync_uuid', 'sync_status', 'moysklad_document_id'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      if (items.isEmpty) return;
      // Modern records already have all keys. Avoid a query per item while
      // holding a write transaction on the common path.
      if ((record['sync_uuid']?.toString().trim() ?? '').isNotEmpty &&
          items.every((i) => (i['sync_uuid']?.toString().trim() ?? '').isNotEmpty)) {
        return;
      }
      final allDefinitelyUnsent = items.every((item) {
        final status = item['sync_status']?.toString() ?? 'local';
        final documentId =
            item['moysklad_document_id']?.toString().trim() ?? '';
        return {'local', 'not_required'}.contains(status) && documentId.isEmpty;
      });
      if (!allDefinitelyUnsent) return;
      for (final item in items) {
        final journalKey = remoteOperationJournalKey(
          recordId,
          item['id'] as int,
        );
        final journals = await txn.query(
          'app_settings',
          columns: ['setting_key'],
          where: 'setting_key = ?',
          whereArgs: [journalKey],
          limit: 1,
        );
        if (journals.isNotEmpty) return;
      }
      if ((record['sync_uuid']?.toString().trim() ?? '').isEmpty) {
        await txn.update(
          'production_records',
          {'sync_uuid': _newSyncUuid()},
          where: 'id = ?',
          whereArgs: [recordId],
        );
      }
      for (final item in items) {
        if ((item['sync_uuid']?.toString().trim() ?? '').isNotEmpty) continue;
        await txn.update(
          'production_record_items',
          {'sync_uuid': _newSyncUuid()},
          where: 'id = ?',
          whereArgs: [item['id']],
        );
      }
    });
  }

  Future<int> createRecord({
    required String workDate,
    required String recordType,
    required String title,
    required String employeeName,
    required String employeeRole,
    required List<Map<String, dynamic>> items,
    String syncStatus = 'local',
    String reportStatus = 'not_requested',
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) async {
    final db = await _databaseHelper.database;
    final now = _now();
    return db.transaction((txn) async {
      final recordId = await txn.insert('production_records', {
        'sync_uuid': _newSyncUuid(),
        'work_date': workDate,
        'original_work_date': workDate,
        'record_type': recordType,
        'title': title,
        'employee_name': employeeName,
        'employee_role': employeeRole,
        'sync_status': syncStatus,
        'report_status': reportStatus,
        'payload_json': jsonEncode(payload),
        'created_at': now,
        'updated_at': now,
      });
      final batch = txn.batch();
      for (var index = 0; index < items.length; index++) {
        final item = items[index];
        batch.insert('production_record_items', {
          'record_id': recordId,
          'sync_uuid': _newSyncUuid(),
          'sort_order': index,
          'item_type': item['item_type'] ?? recordType,
          'item_name': item['item_name'] ?? '',
          'moysklad_plan_id': item['moysklad_plan_id'],
          'moysklad_plan_name': item['moysklad_plan_name'] ?? '',
          'quantity': item['quantity'] ?? 0,
          'quantity_unit': item['quantity_unit'] ?? '',
          'source_product_id': item['source_product_id'],
          'source_product_name': item['source_product_name'] ?? '',
          'source_quantity': item['source_quantity'],
          'source_unit': item['source_unit'] ?? '',
          'outputs_json': jsonEncode(item['outputs'] ?? const <dynamic>[]),
          'moysklad_document_id': item['moysklad_document_id'],
          'moysklad_document_href': item['moysklad_document_href'],
          'sync_status': item['sync_status'] ?? 'local',
          'sync_error': item['sync_error'],
          'config_json': jsonEncode(item['config'] ?? <String, dynamic>{}),
        });
      }
      await batch.commit(noResult: true);
      return recordId;
    });
  }

  Future<List<Map<String, dynamic>>> getRecordsForDate(String workDate) async {
    final db = await _databaseHelper.database;
    final records = await db.query(
      'production_records',
      where: 'work_date = ?',
      whereArgs: [workDate],
      orderBy: 'created_at DESC, id DESC',
    );
    return _attachItems(records);
  }

  Future<Map<String, dynamic>?> getLatestProductionRecordForTechCard({
    required String workDate,
    required String techCardId,
  }) async {
    final db = await _databaseHelper.database;
    final rows = await db.rawQuery(
      '''
      SELECT r.id
      FROM production_records r
      INNER JOIN production_record_items i ON i.record_id = r.id
      WHERE r.original_work_date = ?
        AND r.record_type = 'production'
        AND i.item_type IN ('production', 'manual')
        AND i.moysklad_plan_id = ?
      ORDER BY r.created_at DESC, r.id DESC
      LIMIT 1
      ''',
      [workDate, techCardId],
    );
    if (rows.isEmpty) return null;
    final recordId = rows.first['id'] as int?;
    if (recordId == null) return null;
    return getRecordById(recordId);
  }

  Future<Map<String, dynamic>?> getLatestWriteoffRecordForProduct({
    required String workDate,
    required String productId,
  }) async {
    final db = await _databaseHelper.database;
    final rows = await db.rawQuery(
      '''
      SELECT r.id
      FROM production_records r
      INNER JOIN production_record_items i ON i.record_id = r.id
      WHERE r.original_work_date = ?
        AND r.record_type = 'writeoff'
        AND i.item_type = 'writeoff'
        AND i.moysklad_plan_id = ?
      ORDER BY r.created_at DESC, r.id DESC
      LIMIT 1
      ''',
      [workDate, productId],
    );
    if (rows.isEmpty) return null;
    final recordId = rows.first['id'] as int?;
    if (recordId == null) return null;
    return getRecordById(recordId);
  }

  /// Loads one bounded slice of history. Child rows are attached only for
  /// the selected page, keeping calendar memory and SQLite work predictable.
  Future<List<Map<String, dynamic>>> getRecordsPage({
    int offset = 0,
    int limit = 50,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, 200);
    final db = await _databaseHelper.database;
    final records = await db.query(
      'production_records',
      orderBy: 'work_date DESC, created_at DESC, id DESC',
      limit: safeLimit,
      offset: safeOffset,
    );
    return _attachItems(records);
  }

  /// Loads the next history page strictly after the last displayed row.
  ///
  /// The complete sort key is used so rows inserted at the beginning of the
  /// history cannot shift the boundary and cause older rows to be skipped.
  Future<List<Map<String, dynamic>>> getRecordsPageAfter({
    required String workDate,
    required String createdAt,
    required int id,
    int limit = 50,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final db = await _databaseHelper.database;
    final records = await db.query(
      'production_records',
      where: '''
        work_date < ? OR
        (work_date = ? AND created_at < ?) OR
        (work_date = ? AND created_at = ? AND id < ?)
      ''',
      whereArgs: [workDate, workDate, createdAt, workDate, createdAt, id],
      orderBy: 'work_date DESC, created_at DESC, id DESC',
      limit: safeLimit,
    );
    return _attachItems(records);
  }

  /// Compatibility method for callers that explicitly require the full history.
  Future<List<Map<String, dynamic>>> getAllRecords() async {
    final db = await _databaseHelper.database;
    final records = await db.query(
      'production_records',
      orderBy: 'work_date DESC, created_at DESC, id DESC',
    );
    return _attachItems(records);
  }

  Future<List<Map<String, dynamic>>> getRecordsByIds(
    Iterable<int> recordIds,
  ) async {
    final ids = recordIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final db = await _databaseHelper.database;
    final records = <Map<String, Object?>>[];
    // Stay below SQLite's bind-parameter limit on large calendars.
    for (var offset = 0; offset < ids.length; offset += 400) {
      final chunk = ids.skip(offset).take(400).toList();
      final placeholders = List.filled(chunk.length, '?').join(', ');
      records.addAll(
        await db.query(
          'production_records',
          where: 'id IN ($placeholders)',
          whereArgs: chunk,
          orderBy: 'work_date DESC, created_at DESC, id DESC',
        ),
      );
    }
    return _attachItems(records);
  }

  Future<Map<String, dynamic>?> getRecordById(int recordId) async {
    final db = await _databaseHelper.database;
    final records = await db.query(
      'production_records',
      where: 'id = ?',
      whereArgs: [recordId],
      limit: 1,
    );
    if (records.isEmpty) return null;
    final items = await db.query(
      'production_record_items',
      where: 'record_id = ?',
      whereArgs: [recordId],
      orderBy: 'sort_order, id',
    );
    return {...records.single, 'items': items};
  }

  /// Persists the intent to delete remote documents before issuing any
  /// destructive MoySklad request. A pending marker survives process death.
  Future<void> beginRecordDeletion(
    int recordId, {
    String? allowedSyncLockOwnerToken,
  }) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'production_records',
        columns: ['deletion_state'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Локальная запись не найдена.');
      if (rows.single['deletion_state'] != 'remote_deleted') {
        final lockRows = await txn.query(
          'production_sync_locks',
          columns: ['acquired_at', 'owner_token'],
          where: 'record_id = ?',
          whereArgs: [recordId],
        );
        final now = DateTime.now().toUtc();
        final hasActiveSync = lockRows.any((lock) {
          if (allowedSyncLockOwnerToken != null &&
              lock['owner_token'] == allowedSyncLockOwnerToken) {
            return false;
          }
          final acquiredAt = DateTime.tryParse(
            lock['acquired_at']?.toString() ?? '',
          );
          return acquiredAt == null ||
              now.difference(acquiredAt.toUtc()) < const Duration(minutes: 2);
        });
        if (hasActiveSync) {
          throw StateError(
            'Нельзя начать удаление записи, пока выполняется её синхронизация.',
          );
        }
        await txn.update(
          'production_records',
          {'deletion_state': 'pending', 'updated_at': _now()},
          where: 'id = ?',
          whereArgs: [recordId],
        );
      }
    });
  }

  /// Called only after every linked remote document was deleted or confirmed
  /// absent (404). Local deletion is guarded by this durable confirmation.
  Future<void> completeRecordDeletion(int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'production_records',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Локальная запись не найдена.');
      await txn.update(
        'production_records',
        {'deletion_state': 'remote_deleted', 'updated_at': _now()},
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }

  /// Fails closed before destructive local mutations while any sync lease
  /// can still belong to an active foreground/background worker.
  Future<void> _assertNoActiveSyncLeases(
    Transaction txn, {
    int? recordId,
  }) async {
    const leaseLifetime = Duration(minutes: 2);
    final now = DateTime.now().toUtc();
    final globalRows = await txn.query(
      'production_global_sync_lock',
      columns: ['acquired_at'],
      where: 'id = 1',
      limit: 1,
    );
    if (globalRows.isNotEmpty) {
      final acquiredAt = DateTime.tryParse(
        globalRows.single['acquired_at']?.toString() ?? '',
      );
      if (acquiredAt == null || now.difference(acquiredAt.toUtc()) < leaseLifetime) {
        throw StateError(
          'Нельзя удалить работу: выполняется синхронизация. '
          'Остановите отправку и дождитесь освобождения блокировки.',
        );
      }
    }

    if (recordId == null) return;
    final recordRows = await txn.query(
      'production_sync_locks',
      columns: ['acquired_at'],
      where: 'record_id = ?',
      whereArgs: [recordId],
    );
    final hasActiveRecordLease = recordRows.any((row) {
      final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
      return acquiredAt == null || now.difference(acquiredAt.toUtc()) < leaseLifetime;
    });
    if (hasActiveRecordLease) {
      throw StateError(
        'Нельзя удалить работу: для неё ещё действует блокировка синхронизации.',
      );
    }
  }

  /// Removes a production entry and its local report history only.
  /// This intentionally does not delete documents already created in MoySklad.
  /// Deletes only local calendar data. A confirmed MoySklad document is
  /// independent from its source record and is never mutated by local cleanup.
  /// This intentionally does not acquire or inspect sync leases: the user's
  /// explicit confirmation is the boundary for deleting the local record.
  Future<void> deleteRecordLocally(int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await _assertNoActiveSyncLeases(txn, recordId: recordId);
      final recordRows = await txn.query(
        'production_records',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (recordRows.isEmpty) return;

      final items = await txn.query(
        'production_record_items',
        columns: ['id'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      for (final item in items) {
        final itemId = item['id'];
        if (itemId is! int) continue;
        final journalKey = remoteOperationJournalKey(recordId, itemId);
        final journalRows = await txn.query(
          'app_settings',
          columns: ['setting_value'],
          where: 'setting_key = ?',
          whereArgs: [journalKey],
          limit: 1,
        );
        if (journalRows.isEmpty) continue;
        try {
          final decoded = jsonDecode(
            journalRows.single['setting_value']?.toString() ?? '',
          );
          // Retire only old delete intents. An unresolved create journal must
          // remain available for outcome reconciliation after local cleanup.
          if (decoded is Map &&
              decoded['operation'] == 'delete_item_document') {
            await txn.delete(
              'app_settings',
              where: 'setting_key = ?',
              whereArgs: [journalKey],
            );
          }
        } on FormatException {
          // Preserve malformed or unknown journals for diagnostics.
        }
      }
      await txn.delete(
        'production_reports',
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      await txn.delete(
        'production_record_items',
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      await txn.delete(
        'production_records',
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }

  /// Permanently clears all local calendar records, items and reports.
  ///
  /// This is intentionally local-only: no MoySklad API is called and remote
  /// documents are never deleted. Record-scoped journals are removed so
  /// orphaned local sync errors cannot block future work. Templates, settings,
  /// API diagnostics and MoySklad credentials are preserved.
  Future<int> clearAllLocalWorkRecords() async {
    final db = await _databaseHelper.database;
    return db.transaction((txn) async {
      final globalLocks = await txn.query(
        'production_global_sync_lock',
        columns: ['acquired_at'],
        where: 'id = 1',
        limit: 1,
      );
      if (globalLocks.isNotEmpty) {
        final acquiredAt = DateTime.tryParse(
          globalLocks.single['acquired_at']?.toString() ?? '',
        );
        final isActive = acquiredAt == null ||
            DateTime.now().toUtc().difference(acquiredAt.toUtc()) <
                const Duration(minutes: 2);
        if (isActive) {
          throw StateError(
            'Нельзя очистить работы: сейчас выполняется синхронизация. '
            'Дождитесь её завершения и повторите очистку.',
          );
        }
      }

      final recordLocks = await txn.query(
        'production_sync_locks',
        columns: ['acquired_at'],
      );
      final now = DateTime.now().toUtc();
      final hasActiveRecordLock = recordLocks.any((lock) {
        final acquiredAt = DateTime.tryParse(
          lock['acquired_at']?.toString() ?? '',
        );
        return acquiredAt == null ||
            now.difference(acquiredAt.toUtc()) < const Duration(minutes: 2);
      });
      if (hasActiveRecordLock) {
        throw StateError(
          'Нельзя очистить работы: не все блокировки синхронизации освобождены.',
        );
      }

      final count = Sqflite.firstIntValue(
            await txn.rawQuery('SELECT COUNT(*) FROM production_records'),
          ) ??
          0;

      // Child records, reports and per-record locks are removed by FK cascade.
      await txn.delete('production_records');
      await txn.delete(
        'app_settings',
        where: "setting_key GLOB 'production_remote_operation_*'",
      );
      // A stale global lease must not keep the now-empty local calendar locked.
      await txn.delete('production_global_sync_lock', where: 'id = 1');
      return count;
    });
  }

  /// Removes a single item from the local record without changing MoySklad.
  Future<void> deleteRecordItemLocally(int itemId, int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await _assertNoActiveSyncLeases(txn, recordId: recordId);
      final itemRows = await txn.query(
        'production_record_items',
        columns: ['id'],
        where: 'id = ? AND record_id = ?',
        whereArgs: [itemId, recordId],
        limit: 1,
      );
      if (itemRows.isEmpty) return;

      final journalKey = remoteOperationJournalKey(recordId, itemId);
      final journalRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: [journalKey],
        limit: 1,
      );
      if (journalRows.isNotEmpty) {
        try {
          final decoded = jsonDecode(
            journalRows.single['setting_value']?.toString() ?? '',
          );
          if (decoded is Map &&
              decoded['operation'] == 'delete_item_document') {
            await txn.delete(
              'app_settings',
              where: 'setting_key = ?',
              whereArgs: [journalKey],
            );
          }
        } on FormatException {
          // Preserve malformed journals for diagnostics.
        }
      }

      await txn.delete(
        'production_record_items',
        where: 'id = ? AND record_id = ?',
        whereArgs: [itemId, recordId],
      );
      final remaining = await txn.query(
        'production_record_items',
        columns: ['id', 'sync_status'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      if (remaining.isEmpty) {
        await txn.delete(
          'production_reports',
          where: 'record_id = ?',
          whereArgs: [recordId],
        );
        await txn.delete(
          'production_records',
          where: 'id = ?',
          whereArgs: [recordId],
        );
      } else {
        await txn.update(
          'production_records',
          {
            'sync_status':
                remaining.every(
                  (row) =>
                      row['sync_status'] == 'synced' ||
                      row['sync_status'] == 'not_required',
                )
                ? (remaining.every(
                        (row) => row['sync_status'] == 'not_required',
                      )
                      ? 'not_required'
                      : 'synced')
                : 'pending',
            'report_status': 'not_sent',
            'updated_at': _now(),
          },
          where: 'id = ?',
          whereArgs: [recordId],
        );
      }
    });
  }

  /// Blocks starting a new production operation while another remote
  /// mutation is active or its outcome is still ambiguous.
  ///
  /// The durable operation journal deliberately outlives the in-memory task
  /// and lease, so a timeout/process restart cannot silently permit a duplicate.
  Future<bool> hasUnresolvedRemoteSync() async {
    final db = await _databaseHelper.database;
    final lockRows = await db.query(
      'production_global_sync_lock',
      columns: ['acquired_at'],
      where: 'id = 1',
      limit: 1,
    );
    if (lockRows.isNotEmpty) {
      final acquiredAt = DateTime.tryParse(
        lockRows.single['acquired_at']?.toString() ?? '',
      );
      if (acquiredAt == null ||
          DateTime.now().toUtc().difference(acquiredAt.toUtc()) <
              const Duration(minutes: 2)) {
        return true;
      }
    }
    final journals = await getPendingRemoteOperationJournals();
    // Even a malformed marker means the previous remote outcome cannot be
    // established. Fail closed until the operator reviews the diagnostics.
    return journals.isNotEmpty;
  }

  Future<int> getPendingItemCount({String syncScope = 'all'}) async {
    final db = await _databaseHelper.database;
    const statuses =
        "'local', 'pending', 'pending_update', 'pending_check', 'sending', 'checking', 'error', 'deleted'";
    final typeClause = switch (syncScope) {
      'production' => "AND item_type != 'writeoff'",
      'writeoff' => "AND item_type = 'writeoff'",
      'all' => '',
      _ => null,
    };
    if (typeClause == null) return 0;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS item_count FROM production_record_items '
      'WHERE sync_status IN ($statuses) $typeClause '
      "AND EXISTS (SELECT 1 FROM production_records r "
      "WHERE r.id = production_record_items.record_id "
      "AND r.deletion_state = 'active')",
    );
    return (rows.single['item_count'] as num?)?.toInt() ?? 0;
  }

  Future<List<Map<String, dynamic>>> getPendingRecords({
    String syncScope = 'all',
  }) async {
    final db = await _databaseHelper.database;
    const statuses = "'local', 'pending', 'pending_update', 'pending_check', 'sending', 'checking', 'error'";
    final typeClause = switch (syncScope) {
      'production' => "AND i.item_type != 'writeoff'",
      'writeoff' => "AND i.item_type = 'writeoff'",
      _ => 'AND 1 = 0',
    };
    final pendingCondition = syncScope == 'all'
        ? "sync_status IN ($statuses) OR EXISTS (SELECT 1 FROM production_record_items i "
              "WHERE i.record_id = production_records.id AND i.sync_status IN ($statuses))"
        : "EXISTS (SELECT 1 FROM production_record_items i "
              "WHERE i.record_id = production_records.id AND i.sync_status IN ($statuses) $typeClause)";
    final where = "deletion_state = 'active' AND ($pendingCondition)";
    final records = await db.query(
      'production_records',
      where: where,
      orderBy: 'work_date, id',
    );
    return _attachItems(records);
  }

  Future<void> _assertRecordNotSyncing(
    DatabaseExecutor executor,
    int recordId,
  ) async {
    final rows = await executor.query(
      'production_sync_locks',
      columns: ['acquired_at'],
      where: 'record_id = ?',
      whereArgs: [recordId],
    );
    final now = DateTime.now().toUtc();
    final hasActiveLease = rows.any((row) {
      final acquiredAt = DateTime.tryParse(
        row['acquired_at']?.toString() ?? '',
      );
      return acquiredAt != null &&
          now.difference(acquiredAt.toUtc()) < const Duration(minutes: 2);
    });
    if (hasActiveLease) {
      throw StateError(
        'Нельзя менять работу: её ручная отправка ещё выполняется.',
      );
    }
  }

  Future<void> _assertRecordEditable(
    DatabaseExecutor executor,
    int recordId,
  ) async {
    final records = await executor.query(
      'production_records',
      columns: ['deletion_state'],
      where: 'id = ?',
      whereArgs: [recordId],
      limit: 1,
    );
    if (records.isEmpty) throw StateError('Локальная запись не найдена.');
    final deletionState =
        records.single['deletion_state']?.toString() ?? 'active';
    if (deletionState.isNotEmpty && deletionState != 'active') {
      throw StateError(
        'Нельзя редактировать запись, для которой уже начато удаление.',
      );
    }
    await _assertRecordNotSyncing(executor, recordId);
  }

  Future<void> saveCalendarDraft(int recordId, String workDate, String title,
      Map<int, Map<String, dynamic>> rows) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await _assertRecordEditable(txn, recordId);
      final current = await txn.query('production_record_items',
          where: 'record_id = ?', whereArgs: [recordId]);
      if (current.length != rows.length || current.any((item) =>
          !rows.containsKey(item['id']) ||
          (item['moysklad_document_id'] ?? '') != '' ||
          !const {'local', 'not_required'}.contains(item['sync_status']))) {
        throw StateError('Запись уже отправлялась. Откройте её заново.');
      }
      for (final entry in rows.entries) {
        await txn.update('production_record_items', entry.value,
            where: 'id = ? AND record_id = ?', whereArgs: [entry.key, recordId]);
      }
      await txn.rawUpdate(
        'UPDATE production_records SET work_date = ?, title = ?, updated_at = ?, '
        "report_status = CASE WHEN report_status IN ('prepared','handoff_requested','confirmed_sent') "
        "THEN 'not_sent' ELSE report_status END, sync_status = ? WHERE id = ?",
        [workDate, title, _now(), rows.values.any((r) => r['sync_status'] == 'local')
            ? 'local' : 'not_required', recordId],
      );
    });
  }

  Future<void> updateRecord({
    required int recordId,
    required String workDate,
    required String title,
  }) async {
    final db = await _databaseHelper.database;
    final now = _now();
    await db.transaction((txn) async {
      await _assertRecordEditable(txn, recordId);
      final rows = await txn.query(
        'production_records',
        columns: ['report_status'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      final oldReportStatus = rows.isEmpty
          ? ''
          : rows.single['report_status']?.toString() ?? '';
      final reportWasShared = const {
        'prepared',
        'handoff_requested',
        'confirmed_sent',
      }.contains(oldReportStatus);
      await txn.update(
        'production_records',
        {
          'work_date': workDate,
          'title': title,
          if (reportWasShared) 'report_status': 'not_sent',
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }

  Future<void> _validateItemStatusTransition(
    DatabaseExecutor executor, {
    required int itemId,
    required String nextStatus,
  }) async {
    final rows = await executor.query(
      'production_record_items',
      columns: ['sync_status'],
      where: 'id = ?',
      whereArgs: [itemId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final current = ProductionItemSyncStatus.fromStorage(
      rows.single['sync_status'],
    );
    final next = ProductionItemSyncStatus.fromStorage(nextStatus);
    if (!current.canTransitionTo(next)) {
      current.transitionTo(next);
    }
  }

  Future<void> updateRecordItemConfig({
    required int itemId,
    required Map<String, dynamic> config,
  }) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'production_record_items',
        columns: ['record_id'],
        where: 'id = ?',
        whereArgs: [itemId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        await _assertRecordEditable(txn, rows.single['record_id'] as int);
      }
      await txn.update(
        'production_record_items',
        {'config_json': jsonEncode(config)},
        where: 'id = ?',
        whereArgs: [itemId],
      );
    });
  }

  Future<void> updateRecordItem({
    required int itemId,
    required double quantity,
    required String quantityUnit,
    required Map<String, dynamic> config,
    required String syncStatus,
  }) async {
    final db = await _databaseHelper.database;
    final now = _now();
    await db.transaction((txn) async {
      final itemRows = await txn.query(
        'production_record_items',
        columns: ['record_id', 'sync_status', 'item_type'],
        where: 'id = ?',
        whereArgs: [itemId],
        limit: 1,
      );
      if (itemRows.isNotEmpty) {
        await _assertRecordEditable(txn, itemRows.single['record_id'] as int);
      }
      await _validateItemStatusTransition(
        txn,
        itemId: itemId,
        nextStatus: syncStatus,
      );
      // Keep immutable correlation UUIDs when editing confirmed work.
      // The remote document's externalCode is the stable proof of ownership;
      // rotating either UUID here makes the next sync mistake that document
      // for an unrelated one and create a duplicate.
      await txn.update(
        'production_record_items',
        {
          'quantity': quantity,
          'quantity_unit': quantityUnit,
          'config_json': jsonEncode(config),
          'sync_status': syncStatus,
          'sync_error': null,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );
      if (itemRows.isNotEmpty) {
        final recordId = itemRows.single['record_id'];
        final records = await txn.query(
          'production_records',
          columns: ['report_status'],
          where: 'id = ?',
          whereArgs: [recordId],
          limit: 1,
        );
        final oldReportStatus = records.isEmpty
            ? ''
            : records.single['report_status']?.toString() ?? '';
        if (const {
          'prepared',
          'handoff_requested',
          'confirmed_sent',
        }.contains(oldReportStatus)) {
          await txn.update(
            'production_records',
            {'report_status': 'not_sent', 'updated_at': now},
            where: 'id = ?',
            whereArgs: [recordId],
          );
        } else {
          await txn.update(
            'production_records',
            {'updated_at': now},
            where: 'id = ?',
            whereArgs: [recordId],
          );
        }
      }
    });
  }

  /// Atomically acquires the global and record-scoped leases in one
  /// SQLite transaction. No caller can hold only half of the lock pair.
  Future<bool> tryAcquireSyncOperationLocks({
    required int recordId,
    required String globalOwnerToken,
    required String recordOwnerToken,
    String syncScope = 'all',
    Duration staleAfter = const Duration(minutes: 2),
  }) => _syncLockRepository.tryAcquireSyncOperationLocks(
    recordId: recordId,
    globalOwnerToken: globalOwnerToken,
    recordOwnerToken: recordOwnerToken,
    syncScope: syncScope,
    staleAfter: staleAfter,
  );

  Future<bool> tryAcquireGlobalSyncLock(
    String ownerToken, {
    Duration staleAfter = const Duration(minutes: 2),
  }) => _syncLockRepository.tryAcquireGlobalSyncLock(
    ownerToken,
    staleAfter: staleAfter,
  );

  Future<bool> renewSyncOperationLocks({
    required int recordId,
    required String globalOwnerToken,
    required String recordOwnerToken,
    String syncScope = 'all',
  }) => _syncLockRepository.renewSyncOperationLocks(
    recordId: recordId,
    globalOwnerToken: globalOwnerToken,
    recordOwnerToken: recordOwnerToken,
    syncScope: syncScope,
  );

  Future<bool> renewGlobalSyncLock(String ownerToken) =>
      _syncLockRepository.renewGlobalSyncLock(ownerToken);

  Future<void> releaseGlobalSyncLock(String ownerToken) =>
      _syncLockRepository.releaseGlobalSyncLock(ownerToken);

  Future<bool> tryAcquireSyncLock(
    int recordId, {
    required String ownerToken,
    String syncScope = 'all',
    Duration staleAfter = const Duration(minutes: 2),
  }) => _syncLockRepository.tryAcquireSyncLock(
    recordId,
    ownerToken: ownerToken,
    syncScope: syncScope,
    staleAfter: staleAfter,
  );

  Future<bool> renewSyncLock(
    int recordId,
    String ownerToken, {
    String syncScope = 'all',
  }) => _syncLockRepository.renewSyncLock(
    recordId,
    ownerToken,
    syncScope: syncScope,
  );  Future<void> releaseSyncLock(
    int recordId,
    String ownerToken, {
    String syncScope = 'all',
  }) => _syncLockRepository.releaseSyncLock(
    recordId,
    ownerToken,
    syncScope: syncScope,
  );
  Future<void> updateRecordSyncStatus({
    required int recordId,
    required String status,
    String? error,
    String? documentId,
    String? documentHref,
  }) async {
    final db = await _databaseHelper.database;
    await db.update(
      'production_records',
      {
        'sync_status': status,
        'sync_error': error,
        ...?(documentId == null ? null : {'moysklad_document_id': documentId}),
        ...?(documentHref == null
            ? null
            : {'moysklad_document_href': documentHref}),
        'updated_at': _now(),
      },
      where: 'id = ?',
      whereArgs: [recordId],
    );
  }

  /// Rebuilds the parent summary from all child queue states atomically.
  /// Production and write-off workers may finish concurrently; this prevents a
  /// stale summary from one queue overwriting the other queue's latest state.
  /// Commit a whole remote document (including every grouped loss row)
  /// under the same lease. This path cannot insert or detach documents.
  Future<void> saveCalendarDocument({
    required int recordId,
    required String owner,
    required String documentId,
    required Map<int, Map<String, dynamic>> changes,
  }) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final lease = await txn.rawQuery(
        'SELECT 1 FROM production_sync_locks r, production_global_sync_lock g '
        "WHERE r.record_id = ? AND r.sync_scope = 'all' "
        'AND r.owner_token = ? AND g.owner_token = ?',
        [recordId, owner, owner],
      );
      if (lease.isEmpty) throw StateError('Блокировка потеряна.');
      for (final entry in changes.entries) {
        final count = await txn.update(
          'production_record_items', entry.value,
          where: 'record_id = ? AND id = ? AND moysklad_document_id = ?',
          whereArgs: [recordId, entry.key, documentId],
        );
        if (count != 1) throw StateError('Изменилась связь с документом.');
      }
      await txn.update('production_records', {'updated_at': _now()},
          where: 'id = ?', whereArgs: [recordId]);
    });
  }

  Future<void> refreshRecordSyncStatus(int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'production_record_items',
        columns: ['sync_status', 'sync_error'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      final statuses = rows
          .map(
            (row) => ProductionItemSyncStatus.fromStorage(
              row['sync_status'] ?? 'local',
            ),
          )
          .toList();
      final errors = rows
          .map((row) => row['sync_error']?.toString().trim() ?? '')
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList();
      final hasError = statuses.any((status) => status.isTerminalFailure);
      final hasPending = statuses.any((status) => status.isIncomplete);
      final allNotRequired =
          statuses.isNotEmpty &&
          statuses.every(
            (status) => status == ProductionItemSyncStatus.notRequired,
          );
      final status = hasError
          ? ProductionItemSyncStatus.error
          : statuses.contains(ProductionItemSyncStatus.checking)
          ? ProductionItemSyncStatus.checking
          : statuses.contains(ProductionItemSyncStatus.sending)
          ? ProductionItemSyncStatus.sending
          : hasPending
          ? ProductionItemSyncStatus.pending
          : statuses.isEmpty || allNotRequired
          ? ProductionItemSyncStatus.notRequired
          : ProductionItemSyncStatus.synced;
      await txn.update(
        'production_records',
        {
          'sync_status': status.storageValue,
          'sync_error': errors.isEmpty ? null : errors.join('\n'),
          'updated_at': _now(),
        },
        where: 'id = ?',
        whereArgs: [recordId],
      );
    });
  }

  Future<void> updateRecordItemSyncStatus({
    required int itemId,
    required String status,
    String? error,
    String? documentId,
    String? documentHref,
    bool clearDocumentLink = false,
  }) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      await _validateItemStatusTransition(
        txn,
        itemId: itemId,
        nextStatus: status,
      );
      await txn.update(
        'production_record_items',
        {
          'sync_status': status,
          'sync_error': error,
          ...?(clearDocumentLink
              ? {'moysklad_document_id': null, 'moysklad_document_href': null}
              : null),
          ...?(documentId == null
              ? null
              : {'moysklad_document_id': documentId}),
          ...?(documentHref == null
              ? null
              : {'moysklad_document_href': documentHref}),
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );
    });
  }

  Future<int> saveReport({
    required int recordId,
    required String channel,
    required String recipient,
    required String messageText,
  }) => _reportRepository.saveReport(
    recordId: recordId,
    channel: channel,
    recipient: recipient,
    messageText: messageText,
  );

  Future<List<Map<String, dynamic>>> getReportsForRecord(int recordId) =>
      _reportRepository.getReportsForRecord(recordId);

  Future<void> deleteReport(int reportId, int recordId) =>
      _reportRepository.deleteReport(reportId, recordId);

  Future<void> updateReportStatus({
    required int reportId,
    required int recordId,
    required String status,
    String? error,
    bool handedOff = false,
    bool confirmedSent = false,
  }) => _reportRepository.updateReportStatus(
    reportId: reportId,
    recordId: recordId,
    status: status,
    error: error,
    handedOff: handedOff,
    confirmedSent: confirmedSent,
  );
  Future<Map<String, int>> getStatusCounts() =>
      _diagnosticsRepository.getStatusCounts();

  Future<List<Map<String, dynamic>>> getSyncIssues({int limit = 100}) =>
      _diagnosticsRepository.getSyncIssues(limit: limit);

  Future<List<int>> getPendingRecordDeletions() =>
      _diagnosticsRepository.getPendingRecordDeletions();

  String remoteOperationJournalKey(int recordId, int itemId) =>
      _diagnosticsRepository.remoteOperationJournalKey(recordId, itemId);

  Future<void> saveRemoteOperationJournal({
    required int recordId,
    required int itemId,
    required Map<String, dynamic> operation,
  }) => _diagnosticsRepository.saveRemoteOperationJournal(
    recordId: recordId,
    itemId: itemId,
    operation: operation,
  );

  Future<List<Map<String, dynamic>>> getPendingRemoteOperationJournals() =>
      _diagnosticsRepository.getPendingRemoteOperationJournals();

  Future<void> clearRemoteOperationJournal({
    required int recordId,
    required int itemId,
  }) => _diagnosticsRepository.clearRemoteOperationJournal(
    recordId: recordId,
    itemId: itemId,
  );
  static const String syncEmergencyStopSettingKey =
      'production_sync_emergency_stopped';

  /// A fail-closed, durable global gate shared by UI and background workers.
  Future<bool> isSyncEmergencyStopped() async =>
      (await loadSetting(syncEmergencyStopSettingKey)) == 'true';

  Future<void> stopAllSync({String reason = 'manual_emergency_stop'}) async {
    await saveSettings({
      syncEmergencyStopSettingKey: 'true',
      'production_sync_emergency_stop_reason': reason,
      'production_sync_emergency_stopped_at': _now(),
    });
  }

  /// Re-enables queues only after an explicit operator review.
  Future<void> resumeSyncAfterReview() async {
    await saveSettings({
      syncEmergencyStopSettingKey: 'false',
      'production_sync_emergency_stop_reason': '',
      'production_sync_resumed_at': _now(),
    });
  }
}
