import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Transfers reusable workplace configuration without touching dated records,
/// employee identity, device preferences, or MoySklad credentials.
class ProductionConfigurationTransfer {
  ProductionConfigurationTransfer({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  static const formatVersion = 1;
  static const _profileKey = 'production_workplace_profile';
  static const _notificationPrefix = 'production_notification_';
  static const _employeeConfigPrefix = 'production_employee_techcard_configs_';
  static const _localReportKeys = {
    'production_workplace_report_phone',
    'production_workplace_report_channel',
  };

  bool _isTransferableSetting(String key) {
    if (key == _profileKey ||
        key.startsWith(_notificationPrefix) ||
        _localReportKeys.contains(key)) {
      return false;
    }
    return key.startsWith('production_workplace_') ||
        key == 'app_dark_mode' ||
        key == 'app_accent_color';
  }

  Future<Map<String, dynamic>> createExport() async {
    final db = await _databaseHelper.database;
    final templates = await db.query(
      'production_templates',
      orderBy: 'template_type, name COLLATE NOCASE',
    );
    final exportedTemplates = <Map<String, dynamic>>[];
    for (final template in templates) {
      final items = await db.query(
        'production_template_items',
        where: 'template_id = ?',
        whereArgs: [template['id']],
        orderBy: 'sort_order, id',
      );
      exportedTemplates.add({
        'name': template['name'],
        'template_type': template['template_type'],
        'description': template['description'],
        'items': items.map((item) => {
          'sort_order': item['sort_order'],
          'item_type': item['item_type'],
          'moysklad_plan_id': item['moysklad_plan_id'],
          'moysklad_plan_name': item['moysklad_plan_name'],
          'item_name': item['item_name'],
          'products_store_id': item['products_store_id'],
          'products_store_name': item['products_store_name'],
          'materials_store_id': item['materials_store_id'],
          'materials_store_name': item['materials_store_name'],
          'quantity_multiplier': item['quantity_multiplier'],
          'default_quantity': item['default_quantity'],
          'quantity_unit': item['quantity_unit'],
          'source_product_id': item['source_product_id'],
          'source_product_name': item['source_product_name'],
          'source_unit': item['source_unit'],
          'config_json': item['config_json'],
        }).toList(),
      });
    }

    final settingRows = await db.query('app_settings', orderBy: 'setting_key');
    final settings = <String, String>{};
    final employeeTechCardConfigs = <String, dynamic>{};
    for (final row in settingRows) {
      final key = row['setting_key']?.toString() ?? '';
      final value = row['setting_value']?.toString() ?? '';
      if (key.startsWith(_employeeConfigPrefix)) {
        try {
          final decoded = jsonDecode(value);
          if (decoded is Map) {
            employeeTechCardConfigs.addAll(Map<String, dynamic>.from(decoded));
          }
        } catch (_) {
          // Ignore malformed obsolete employee config rows in the export.
        }
      } else if (_isTransferableSetting(key)) {
        settings[key] = value;
      }
    }

    return {
      'format': 'confectioner_workplace_configuration',
      'formatVersion': formatVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'templates': exportedTemplates,
      'settings': settings,
      'employeeTechCardConfigs': employeeTechCardConfigs,
      'summary': {
        'templates': exportedTemplates.length,
        'templateItems': exportedTemplates.fold<int>(
          0,
          (total, template) => total + (template['items'] as List).length,
        ),
        'settings': settings.length,
        'employeeTechCardConfigs': employeeTechCardConfigs.length,
      },
    };
  }

  Map<String, dynamic> validateImport(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('Файл конфигурации имеет неверный формат.');
    }
    final data = Map<String, dynamic>.from(decoded);
    if (data['format'] != 'confectioner_workplace_configuration' ||
        data['formatVersion'] != formatVersion) {
      throw const FormatException(
        'Формат файла не поддерживается этой версией приложения.',
      );
    }
    if (data['templates'] is! List ||
        data['settings'] is! Map ||
        (data['employeeTechCardConfigs'] != null &&
            data['employeeTechCardConfigs'] is! Map)) {
      throw const FormatException('В файле отсутствуют настройки или списки.');
    }
    final templates = (data['templates'] as List).whereType<Map>();
    for (final template in templates) {
      if ((template['name']?.toString().trim() ?? '').isEmpty ||
          (template['template_type']?.toString().trim() ?? '').isEmpty ||
          template['items'] is! List) {
        throw const FormatException('В файле найден некорректный список.');
      }
      for (final item in (template['items'] as List).whereType<Map>()) {
        if (item['config_json'] != null &&
            item['config_json'] is! String) {
          throw const FormatException('Повреждены настройки позиции списка.');
        }
      }
    }
    for (final entry in Map<String, dynamic>.from(data['settings']).entries) {
      if (!_isTransferableSetting(entry.key) || entry.value is! String) {
        throw const FormatException('В файле содержатся недопустимые настройки.');
      }
    }
    return data;
  }

  Future<void> importConfiguration(Map<String, dynamic> data) async {
    final db = await _databaseHelper.database;
    final templates = (data['templates'] as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
    final settings = Map<String, dynamic>.from(data['settings'] as Map);
    final employeeConfigs = Map<String, dynamic>.from(
      data['employeeTechCardConfigs'] as Map? ?? const <String, dynamic>{},
    );

    await db.transaction((txn) async {
      // Replace reusable configuration only. Calendar/history/report tables
      // are intentionally never queried for writes here.
      await txn.delete('production_template_items');
      await txn.delete('production_templates');

      for (final template in templates) {
        final templateId = await txn.insert('production_templates', {
          'name': template['name'].toString().trim(),
          'template_type': template['template_type'].toString(),
          'description': template['description']?.toString() ?? '',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
        final items = (template['items'] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList()
          ..sort((a, b) => ((a['sort_order'] as num?)?.toInt() ?? 0)
              .compareTo((b['sort_order'] as num?)?.toInt() ?? 0));
        final batch = txn.batch();
        for (var index = 0; index < items.length; index++) {
          final item = items[index];
          batch.insert('production_template_items', {
            'template_id': templateId,
            'sort_order': index,
            'item_type': item['item_type'] ?? 'production',
            'moysklad_plan_id': item['moysklad_plan_id'],
            'moysklad_plan_name': item['moysklad_plan_name'] ?? '',
            'item_name': item['item_name'] ?? '',
            'products_store_id': item['products_store_id'],
            'products_store_name': item['products_store_name'] ?? '',
            'materials_store_id': item['materials_store_id'],
            'materials_store_name': item['materials_store_name'] ?? '',
            'quantity_multiplier': item['quantity_multiplier'] ?? 1,
            'default_quantity': item['default_quantity'] ?? 0,
            'quantity_unit': item['quantity_unit'] ?? '',
            'source_product_id': item['source_product_id'],
            'source_product_name': item['source_product_name'] ?? '',
            'source_unit': item['source_unit'] ?? '',
            'config_json': item['config_json'] ?? '{}',
          });
        }
        await batch.commit(noResult: true);
      }

      final profileRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: ['production_workplace_profile'],
        limit: 1,
      );
      final profileRows = await txn.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: [_profileKey],
        limit: 1,
      );
      Map<String, dynamic> profile = {};
      if (profileRows.isNotEmpty) {
        try {
          final decoded = jsonDecode(
            profileRows.first['setting_value']?.toString() ?? '{}',
          );
          if (decoded is Map) profile = Map<String, dynamic>.from(decoded);
        } catch (_) {
          // A malformed local profile is not a valid target for employee
          // settings; fail before replacing any of the existing configuration.
        }
      }
      if (employeeConfigs.isNotEmpty) {
        final firstName = profile['firstName']?.toString().trim().toLowerCase() ?? '';
        final lastName = profile['lastName']?.toString().trim().toLowerCase() ?? '';
        final role = profile['role']?.toString().trim().toLowerCase() ?? '';
        if (firstName.isEmpty && lastName.isEmpty) {
          throw const FormatException(
            'Сначала создай профиль сотрудника на этом устройстве, затем импортируй персональные настройки техкарт.',
          );
        }
        final employeeKey = [firstName, lastName, role].join('|');
        final localConfigKey =
            '${_employeeConfigPrefix}${base64Url.encode(utf8.encode(employeeKey))}';
        await txn.insert(
          'app_settings',
          {
            'setting_key': localConfigKey,
            'setting_value': jsonEncode(employeeConfigs),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      final existing = await txn.query(
        'app_settings',
        columns: ['setting_key'],
      );
      for (final row in existing) {
        final key = row['setting_key']?.toString() ?? '';
        if (_isTransferableSetting(key) ||
            key.startsWith(_employeeConfigPrefix)) {
          await txn.delete(
            'app_settings',
            where: 'setting_key = ?',
            whereArgs: [key],
          );
        }
      }
      if (employeeConfigs.isNotEmpty) {
        final firstName = profile['firstName']?.toString().trim().toLowerCase() ?? '';
        final lastName = profile['lastName']?.toString().trim().toLowerCase() ?? '';
        final role = profile['role']?.toString().trim().toLowerCase() ?? '';
        final employeeKey = [firstName, lastName, role].join('|');
        final localConfigKey =
            '${_employeeConfigPrefix}${base64Url.encode(utf8.encode(employeeKey))}';
        await txn.insert(
          'app_settings',
          {
            'setting_key': localConfigKey,
            'setting_value': jsonEncode(employeeConfigs),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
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
}
