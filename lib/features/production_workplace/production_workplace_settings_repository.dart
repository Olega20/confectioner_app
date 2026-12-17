import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

/// Persists workplace profile and key/value configuration in app_settings.
class ProductionWorkplaceSettingsRepository {
  ProductionWorkplaceSettingsRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

  static const profileSettingKey = 'production_workplace_profile';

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
}
