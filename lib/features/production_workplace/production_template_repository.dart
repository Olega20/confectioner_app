import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Thrown when a template name is already used for the same template type.
class DuplicateProductionTemplateNameException implements Exception {
  const DuplicateProductionTemplateNameException(this.name);

  final String name;

  @override
  String toString() => 'Template name already exists: $name';
}

/// Owns reusable production templates and their child items.
class ProductionTemplateRepository {
  ProductionTemplateRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  String _now() => DateTime.now().toUtc().toIso8601String();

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
}
