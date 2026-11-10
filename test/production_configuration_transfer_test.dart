import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_configuration_transfer.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';

void main() {
  group('ProductionConfigurationTransfer', () {
    late DatabaseHelper helper;
    late ProductionWorkplaceRepository repository;
    late ProductionConfigurationTransfer transfer;
    late Database db;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      helper = DatabaseHelper.forTesting(databasePath: ':memory:');
      db = await helper.database;
      repository = ProductionWorkplaceRepository(databaseHelper: helper);
      transfer = ProductionConfigurationTransfer(databaseHelper: helper);
    });

    tearDown(() async {
      await helper.close();
    });

    test('requires a local employee profile before importing employee settings', () async {
      await repository.saveTemplate(
        name: 'Локальный список',
        templateType: 'production',
        items: const [],
      );
      final source = {
        'format': 'confectioner_workplace_configuration',
        'formatVersion': 1,
        'templates': [
          {
            'name': 'Импортированный список',
            'template_type': 'production',
            'items': const [],
          },
        ],
        'settings': <String, String>{},
        'employeeTechCardConfigs': {'plan-1': {'piecesPerWhole': 12}},
      };

      await expectLater(
        transfer.importConfiguration(source),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('профиль сотрудника'),
        )),
      );

      final templates = await repository.getTemplates();
      expect(templates.map((row) => row['name']), ['Локальный список']);
    });

    test('replaces old employee settings and keeps profile and token local', () async {
      await repository.saveProfile({
        'firstName': 'Иван',
        'lastName': 'Иванов',
        'role': 'Кондитер',
      });
      await repository.saveSetting(
        'production_employee_techcard_configs_old',
        jsonEncode({'stale-plan': {'piecesPerWhole': 3}}),
      );
      await repository.saveSetting('moysklad_access_token', 'must-stay-local');
      await repository.saveSetting('production_workplace_profile', 'must-stay-local');

      await transfer.importConfiguration({
        'format': 'confectioner_workplace_configuration',
        'formatVersion': 1,
        'templates': const [],
        'settings': const {'production_workplace_default_store_id': 'store-1'},
        'employeeTechCardConfigs': {'plan-1': {'piecesPerWhole': 12}},
      });

      final settings = await db.query('app_settings');
      final values = {
        for (final row in settings)
          row['setting_key'].toString(): row['setting_value']?.toString(),
      };
      expect(values['moysklad_access_token'], 'must-stay-local');
      expect(values['production_workplace_profile'], 'must-stay-local');
      expect(values['production_workplace_default_store_id'], 'store-1');
      expect(values.keys.where((key) => key.startsWith('production_employee_techcard_configs_')),
          hasLength(1));
      final configs = await repository.loadEmployeeTechCardConfigs(
        repository.employeeProfileKey({
          'firstName': 'Иван',
          'lastName': 'Иванов',
          'role': 'Кондитер',
        }),
      );
      expect(configs['plan-1']['piecesPerWhole'], 12);
    });
  });
}
