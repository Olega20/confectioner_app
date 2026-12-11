import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import 'production_item_sync_status.dart';

/// Thrown when a template name is already used for the same template type.
class DuplicateProductionTemplateNameException implements Exception {
  const DuplicateProductionTemplateNameException(this.name);

  final String name;

  @override
  String toString() => 'Template name already exists: $name';
}

/// Local-first storage for the production workplace.
///
/// The template tables are deliberately separate from dated records. Updating
/// a reusable template must never rewrite historical production reports.
class ProductionWorkplaceRepository {
  ProductionWorkplaceRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  static const profileSettingKey = 'production_workplace_profile';

  String _now() => DateTime.now().toUtc().toIso8601String();

  String _newSyncUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  Future<Map<String, dynamic>> loadProfile() async {
    final db = await _databaseHelper.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key = ?',
      whereArgs: [profileSettingKey],
      limit: 1,
    );
    if (rows.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(rows.first['setting_value']! as String);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      // Treat a malformed saved profile as empty rather than blocking the app.
    }
    return <String, dynamic>{};
  }

  Future<void> saveProfile(Map<String, dynamic> profile) async {
    final db = await _databaseHelper.database;
    await db.insert(
      'app_settings',
      {
        'setting_key': profileSettingKey,
        'setting_value': jsonEncode(profile),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String?> loadSetting(String key) async {
    final db = await _databaseHelper.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['setting_value']?.toString();
  }

  Future<Map<String, String>> loadSettings(Iterable<String> keys) async {
    final requestedKeys = keys.toSet().toList();
    if (requestedKeys.isEmpty) return <String, String>{};
    final db = await _databaseHelper.database;
    final placeholders = List.filled(requestedKeys.length, '?').join(', ');
    final rows = await db.query(
      'app_settings',
      columns: ['setting_key', 'setting_value'],
      where: 'setting_key IN ($placeholders)',
      whereArgs: requestedKeys,
    );
    return {
      for (final row in rows)
        row['setting_key'].toString(): row['setting_value']?.toString() ?? '',
    };
  }

  Future<void> saveSetting(String key, String value) async {
    final db = await _databaseHelper.database;
    await db.insert(
      'app_settings',
      {'setting_key': key, 'setting_value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Atomically persists a related set of app settings.
  Future<void> saveSettings(Map<String, String> settings) async {
    if (settings.isEmpty) return;
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in settings.entries) {
        batch.insert(
          'app_settings',
          {'setting_key': entry.key, 'setting_value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  String employeeProfileKey(Map<String, dynamic> profile) {
    final firstName = profile['firstName']?.toString().trim().toLowerCase() ?? '';
    final lastName = profile['lastName']?.toString().trim().toLowerCase() ?? '';
    final role = profile['role']?.toString().trim().toLowerCase() ?? '';
    return [firstName, lastName, role].join('|');
  }

  Future<Map<String, dynamic>> loadEmployeeTechCardConfigs(
    String employeeKey,
  ) async {
    final key = 'production_employee_techcard_configs_${base64Url.encode(utf8.encode(employeeKey))}';
    final raw = await loadSetting(key);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> saveEmployeeTechCardConfigs(
    String employeeKey,
    Map<String, dynamic> configs,
  ) async {
    final key = 'production_employee_techcard_configs_${base64Url.encode(utf8.encode(employeeKey))}';
    await saveSetting(key, jsonEncode(configs));
  }

  Future<List<Map<String, dynamic>>> _attachTemplateItems(
    List<Map<String, dynamic>> templates,
  ) async {
    if (templates.isEmpty) return templates;
    final db = await _databaseHelper.database;
    final grouped = <int, List<Map<String, dynamic>>>{};
    final ids = templates.map((template) => template['id'] as int).toList();
    for (var offset = 0; offset < ids.length; offset += 400) {
      final chunk = ids.skip(offset).take(400).toList();
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final rows = await db.query(
        'production_template_items',
        where: 'template_id IN ($placeholders)',
        whereArgs: chunk,
        orderBy: 'template_id, sort_order, id',
      );
      for (final row in rows) {
        final templateId = row['template_id'] as int;
        (grouped[templateId] ??= <Map<String, dynamic>>[]).add(row);
      }
    }
    return templates
        .map((template) => {
              ...template,
              'items': grouped[template['id'] as int] ??
                  <Map<String, dynamic>>[],
            })
        .toList();
  }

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
        .map((record) => {
              ...record,
              'items': grouped[record['id'] as int] ?? <Map<String, dynamic>>[],
            })
        .toList();
  }

  Future<List<Map<String, dynamic>>> getTemplates({
    String? templateType,
  }) async {
    final db = await _databaseHelper.database;
    final templates = await db.query(
      'production_templates',
      where: templateType == null ? null : 'template_type = ?',
      whereArgs: templateType == null ? null : [templateType],
      orderBy: 'name COLLATE NOCASE',
    );
    return _attachTemplateItems(templates);
  }

  Future<int> saveTemplate({
    int? id,
    required String name,
    required String templateType,
    String description = '',
    required List<Map<String, dynamic>> items,
  }) async {
    final db = await _databaseHelper.database;
    final now = _now();
    return db.transaction((txn) async {
      final candidates = await txn.query(
        'production_templates',
        columns: ['id', 'name'],
        where: 'template_type = ?',
        whereArgs: [templateType],
      );
      final normalizedName = name.trim().toLowerCase();
      final hasDuplicate = candidates.any((row) {
        final sameName =
            row['name']?.toString().trim().toLowerCase() == normalizedName;
        final sameTemplate = id == null || row['id'] != id;
        return sameName && sameTemplate;
      });
      if (hasDuplicate) {
        throw DuplicateProductionTemplateNameException(name.trim());
      }
      final values = <String, Object?>{
        'name': name.trim(),
        'template_type': templateType,
        'description': description.trim(),
        'updated_at': now,
      };
      late final int templateId;
      if (id == null) {
        templateId = await txn.insert(
          'production_templates',
          {...values, 'created_at': now},
        );
      } else {
        await txn.update(
          'production_templates',
          values,
          where: 'id = ?',
          whereArgs: [id],
        );
        templateId = id;
        await txn.delete(
          'production_template_items',
          where: 'template_id = ?',
          whereArgs: [templateId],
        );
      }

      final batch = txn.batch();
      for (var index = 0; index < items.length; index++) {
        final item = items[index];
        batch.insert('production_template_items', {
          'template_id': templateId,
          'sort_order': index,
          'item_type': item['item_type'] ?? 'production',
          'moysklad_plan_id': item['moysklad_plan_id'],
          'moysklad_plan_name': item['moysklad_plan_name'] ?? '',
          'item_name': item['item_name'] ?? item['moysklad_plan_name'] ?? '',
          'products_store_id': item['products_store_id'],
          'products_store_name': item['products_store_name'] ?? '',
          'materials_store_id': item['materials_store_id'],
          'materials_store_name': item['materials_store_name'] ?? '',
          'quantity_multiplier': item['quantity_multiplier'] ?? 1.0,
          'default_quantity': item['default_quantity'] ?? 0.0,
          'quantity_unit': item['quantity_unit'] ?? '',
          'source_product_id': item['source_product_id'],
          'source_product_name': item['source_product_name'] ?? '',
          'source_unit': item['source_unit'] ?? '',
          'config_json': jsonEncode(item['config'] ?? <String, dynamic>{}),
        });
      }
      await batch.commit(noResult: true);
      return templateId;
    }).catchError((Object error) {
      if (error is DatabaseException &&
          error.toString().contains(
            'UNIQUE constraint failed: production_templates.name, production_templates.template_type',
          )) {
        throw DuplicateProductionTemplateNameException(name.trim());
      }
      throw error;
    });
  }

  Future<void> deleteTemplate(int id) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      // Delete child rows explicitly instead of relying on SQLite foreign-key
      // cascade settings, which may differ across existing app installations.
      await txn.delete(
        'production_template_items',
        where: 'template_id = ?',
        whereArgs: [id],
      );
      await txn.delete(
        'production_templates',
        where: 'id = ?',
        whereArgs: [id],
      );
    });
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
      final allDefinitelyUnsent = items.every((item) {
        final status = item['sync_status']?.toString() ?? 'local';
        final documentId = item['moysklad_document_id']?.toString().trim() ?? '';
        return {'local', 'not_required'}.contains(status) && documentId.isEmpty;
      });
      if (!allDefinitelyUnsent) return;
      for (final item in items) {
        final journalKey =
            remoteOperationJournalKey(recordId, item['id'] as int);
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
              now.difference(acquiredAt.toUtc()) <
                  const Duration(minutes: 2);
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

  /// Removes a production entry and its local report history only.
  /// This intentionally does not delete documents already created in MoySklad.
  Future<void> deleteRecordLocally(int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final recordRows = await txn.query(
        'production_records',
        columns: ['deletion_state'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (recordRows.isEmpty) return;
      await _assertRecordNotSyncing(txn, recordId);
      final linkedItems = await txn.query(
        'production_record_items',
        columns: ['moysklad_document_id'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      final hasRemoteLinks = linkedItems.any(
        (item) => (item['moysklad_document_id']?.toString().trim() ?? '').isNotEmpty,
      );
      if (hasRemoteLinks && recordRows.single['deletion_state'] != 'remote_deleted') {
        throw StateError(
          'Нельзя удалить локальную запись до подтверждения удаления документов МойСклад.',
        );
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

  Future<void> deleteRecordItemLocally(int itemId, int recordId) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final journalKey = remoteOperationJournalKey(recordId, itemId);
      final journalRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: [journalKey],
        limit: 1,
      );
      var remoteDeletionConfirmed = false;
      if (journalRows.isNotEmpty) {
        try {
          final decoded = jsonDecode(
            journalRows.single['setting_value']?.toString() ?? '',
          );
          remoteDeletionConfirmed = decoded is Map &&
              decoded['operation'] == 'delete_item_document' &&
              decoded['phase'] == 'remote_complete';
        } on FormatException {
          remoteDeletionConfirmed = false;
        }
      }

      final itemRows = await txn.query(
        'production_record_items',
        columns: ['moysklad_document_id', 'sync_status'],
        where: 'id = ? AND record_id = ?',
        whereArgs: [itemId, recordId],
        limit: 1,
      );
      if (itemRows.isEmpty) {
        if (remoteDeletionConfirmed) {
          await txn.delete(
            'app_settings',
            where: 'setting_key = ?',
            whereArgs: [journalKey],
          );
        }
        return;
      }
      final recordRows = await txn.query(
        'production_records',
        columns: ['deletion_state'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (recordRows.isEmpty) return;
      final deletionState =
          recordRows.single['deletion_state']?.toString() ?? 'active';
      if (deletionState == 'pending') {
        throw StateError(
          'Нельзя изменять позиции записи, для которой уже начато удаление.',
        );
      }
      final item = itemRows.single;
      final lockRows = await txn.query(
        'production_sync_locks',
        columns: ['acquired_at'],
        where: 'record_id = ?',
        whereArgs: [recordId],
      );
      final now = DateTime.now().toUtc();
      final hasActiveSync = lockRows.any((row) {
        final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
        return acquiredAt != null &&
            now.difference(acquiredAt.toUtc()) < const Duration(minutes: 2);
      });
      if (hasActiveSync && !remoteDeletionConfirmed) {
        throw StateError(
          'Нельзя удалить локальную позицию, пока её ручная отправка не завершена.',
        );
      }
      final linkedDocumentId =
          item['moysklad_document_id']?.toString().trim() ?? '';
      if (linkedDocumentId.isNotEmpty &&
          deletionState != 'remote_deleted' &&
          !remoteDeletionConfirmed) {
        throw StateError(
          'Нельзя удалить локальную позицию до подтверждения удаления документа МойСклад.',
        );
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
            'sync_status': remaining.every(
              (row) => row['sync_status'] == 'synced' ||
                  row['sync_status'] == 'not_required',
            )
                ? (remaining.every((row) => row['sync_status'] == 'not_required')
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
      if (remoteDeletionConfirmed) {
        await txn.delete(
          'app_settings',
          where: 'setting_key = ?',
          whereArgs: [journalKey],
        );
      }
    });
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
    const statuses = "'local', 'pending', 'pending_update'";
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
      final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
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
    final deletionState = records.single['deletion_state']?.toString() ?? 'active';
    if (deletionState.isNotEmpty && deletionState != 'active') {
      throw StateError('Нельзя редактировать запись, для которой уже начато удаление.');
    }
    await _assertRecordNotSyncing(executor, recordId);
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
      final oldReportStatus =
          rows.isEmpty ? '' : rows.single['report_status']?.toString() ?? '';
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
    final current = ProductionItemSyncStatus.fromStorage(rows.single['sync_status']);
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
        columns: ['record_id'],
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
        final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
        final owner = row['owner_token']?.toString() ?? '';
        final isActive = acquiredAt == null ||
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
        final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
        final owner = row['owner_token']?.toString() ?? '';
        final isActive = acquiredAt == null ||
            now.difference(acquiredAt.toUtc()) < staleAfter;
        if (isActive && owner != recordOwnerToken) return false;
      }

      await txn.insert(
        'production_global_sync_lock',
        {'id': 1, 'acquired_at': _now(), 'owner_token': globalOwnerToken},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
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
        final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
        final owner = row['owner_token']?.toString() ?? '';
        final active = acquiredAt == null ||
            DateTime.now().toUtc().difference(acquiredAt.toUtc()) < staleAfter;
        if (active && owner != ownerToken) return false;
      }
      await txn.insert(
        'production_global_sync_lock',
        {'id': 1, 'acquired_at': _now(), 'owner_token': ownerToken},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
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
        final acquiredAt = DateTime.tryParse(row['acquired_at']?.toString() ?? '');
        final owner = row['owner_token']?.toString() ?? '';
        final isActive = acquiredAt == null ||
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
        ...?(documentHref == null ? null : {'moysklad_document_href': documentHref}),
        'updated_at': _now(),
      },
      where: 'id = ?',
      whereArgs: [recordId],
    );
  }

  /// Rebuilds the parent summary from all child queue states atomically.
  /// Production and write-off workers may finish concurrently; this prevents a
  /// stale summary from one queue overwriting the other queue's latest state.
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
          .map((row) => ProductionItemSyncStatus.fromStorage(row['sync_status'] ?? 'local'))
          .toList();
      final errors = rows
          .map((row) => row['sync_error']?.toString().trim() ?? '')
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList();
      final hasError = statuses.any((status) => status.isTerminalFailure);
      final hasPending = statuses.any((status) => status.isIncomplete);
      final allNotRequired = statuses.isNotEmpty &&
          statuses.every((status) => status == ProductionItemSyncStatus.notRequired);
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
            ? {
                'moysklad_document_id': null,
                'moysklad_document_href': null,
              }
            : null),
        ...?(documentId == null ? null : {'moysklad_document_id': documentId}),
        ...?(documentHref == null ? null : {'moysklad_document_href': documentHref}),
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

  Future<Map<String, int>> getStatusCounts() async {
    final db = await _databaseHelper.database;
    final pendingSync = Sqflite.firstIntValue(await db.rawQuery(
          "SELECT COUNT(*) FROM production_record_items WHERE sync_status IN ('local', 'pending', 'pending_update', 'pending_check', 'sending', 'checking', 'error', 'deleted')",
        )) ??
        0;
    final pendingReports = Sqflite.firstIntValue(await db.rawQuery(
          "SELECT COUNT(*) FROM production_records WHERE report_status IN ('not_sent', 'prepared', 'handoff_requested', 'error')",
        )) ??
        0;
    return {
      'pending_sync': pendingSync,
      'pending_reports': pendingReports,
    };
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
    await saveSetting(
      remoteOperationJournalKey(recordId, itemId),
      jsonEncode({
        ...operation,
        'record_id': recordId,
        'item_id': itemId,
        'updated_at': _now(),
      }),
    );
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
        if (decoded is Map) {
          operations.add({
            ...Map<String, dynamic>.from(decoded),
            'journal_key': row['setting_key'],
          });
        }
      } on FormatException {
        // Keep malformed journal rows visible for manual diagnosis.
        operations.add({
          'journal_key': row['setting_key'],
          'invalid': true,
        });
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

  String _automaticSyncPauseKey(String scope) {
    if (scope != 'production' && scope != 'writeoff') {
      throw ArgumentError.value(scope, 'scope', 'Expected production or writeoff');
    }
    return 'production_auto_sync_paused_$scope';
  }

  Future<bool> isAutomaticSyncPaused(String scope) async =>
      (await loadSetting(_automaticSyncPauseKey(scope))) == 'true';

  Future<void> pauseAutomaticSync(String scope, String reason) async {
    await saveSettings({
      _automaticSyncPauseKey(scope): 'true',
      'production_auto_sync_pause_reason_$scope': reason,
      'production_auto_sync_paused_at_$scope': _now(),
    });
  }

  Future<void> resumeAutomaticSync(String scope) async {
    await saveSettings({
      _automaticSyncPauseKey(scope): 'false',
      'production_auto_sync_pause_reason_$scope': '',
    });
  }

  Future<void> resumeAllAutomaticSync() async {
    await saveSettings({
      _automaticSyncPauseKey('production'): 'false',
      _automaticSyncPauseKey('writeoff'): 'false',
      'production_auto_sync_pause_reason_production': '',
      'production_auto_sync_pause_reason_writeoff': '',
    });
  }

  /// Re-enables queues only after an explicit operator review.
  Future<void> resumeSyncAfterReview() async {
    await saveSettings({
      syncEmergencyStopSettingKey: 'false',
      'production_sync_emergency_stop_reason': '',
      'production_sync_resumed_at': _now(),
      _automaticSyncPauseKey('production'): 'false',
      _automaticSyncPauseKey('writeoff'): 'false',
      'production_auto_sync_pause_reason_production': '',
      'production_auto_sync_pause_reason_writeoff': '',
    });
  }

}
