import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_quantity_reconciliation.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_report_composer.dart';

void main() {
  group('ProductionCalendarQuantityReconciliation', () {
    test('decodes valid configuration and safely handles malformed values', () {
      expect(
        ProductionCalendarQuantityReconciliation.decodeConfig(
          '{"piecesPerWhole":2}',
        )['piecesPerWhole'],
        2,
      );
      expect(
        ProductionCalendarQuantityReconciliation.decodeConfig('{broken'),
        isEmpty,
      );
    });

    test('compares converted production quantity with MoySklad quantity', () {
      final item = <String, dynamic>{
        'item_type': 'production',
        'quantity': 10,
        'config_json': '{"piecesPerWhole":2}',
      };
      expect(
        ProductionCalendarQuantityReconciliation.quantityDiffers(
          item,
          {'quantity': 20},
        ),
        isFalse,
      );
      expect(
        ProductionCalendarQuantityReconciliation.quantityDiffers(
          item,
          {'quantity': 19},
        ),
        isTrue,
      );
    });

    test('ignores quantity differences hidden by the displayed precision', () {
      final item = <String, dynamic>{
        'item_type': 'processing',
        'quantity': 3,
        'config_json':
            '{"outputs":[{"productId":"product-1","quantity":3,"unit":"кг"}]}',
      };
      final remoteProducts = <Map<String, dynamic>>[
        {
          'quantity': 3.000002,
          'assortment': {
            'name': 'Креветка',
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/product/product-1',
            },
          },
        },
      ];

      expect(
        ProductionCalendarQuantityReconciliation.productsMismatch(
          item,
          remoteProducts,
        ),
        isFalse,
      );
      expect(
        ProductionCalendarQuantityReconciliation.formatQuantity(
          3.000002,
          'кг',
        ),
        '3 кг',
      );
    });

    test('detects quantity differences visible at three decimal places', () {
      final item = <String, dynamic>{
        'item_type': 'processing',
        'config_json':
            '{"outputs":[{"productId":"product-1","quantity":3,"unit":"кг"}]}',
      };

      expect(
        ProductionCalendarQuantityReconciliation.productsMismatch(
          item,
          [
            {
              'quantity': 3.002,
              'assortment': {
                'meta': {
                  'href':
                      'https://api.moysklad.ru/api/remap/1.2/entity/product/product-1',
                },
              },
            },
          ],
        ),
        isTrue,
      );
    });

    test('matches multiple processing outputs by product ID, independent of order', () {
      final item = <String, dynamic>{
        'item_type': 'processing',
        'config_json':
            '{"outputs":[{"productId":"product-1","quantity":2},{"productId":"product-2","quantity":1}]}',
      };

      expect(
        ProductionCalendarQuantityReconciliation.productsMismatch(
          item,
          [
            {
              'quantity': 1.000001,
              'assortment': {
                'meta': {
                  'href':
                      'https://api.moysklad.ru/api/remap/1.2/entity/product/product-2',
                },
              },
            },
            {
              'quantity': 2.000001,
              'assortment': {
                'meta': {
                  'href':
                      'https://api.moysklad.ru/api/remap/1.2/entity/product/product-1',
                },
              },
            },
          ],
        ),
        isFalse,
      );
    });

    test('treats missing remote products as a mismatch', () {
      expect(
        ProductionCalendarQuantityReconciliation.productsMismatch(
          {'item_type': 'production', 'quantity': 1},
          const [],
        ),
        isTrue,
      );
    });
  });

  group('ProductionCalendarReportComposer', () {
    test('includes converted quantities in a record report', () {
      final result = ProductionCalendarReportComposer.recordText(
        {
          'employee_role': 'Пекарь',
          'employee_name': 'Иван',
          'record_type': 'production',
          'items': [
            {
              'item_name': 'Булочка',
              'quantity': 5,
              'quantity_unit': 'шт',
              'config_json': '{"piecesPerWhole":2,"outputUnit":"шт"}',
            },
          ],
        },
        selectedDate: DateTime(2026, 11, 11),
      );
      expect(result, contains('Дата: 11.11.2026'));
      expect(result, contains('Булочка — 5 шт'));
      expect(result, contains('В МойСклад: 10 шт'));
    });

    test('composes daily report with normalized employee name', () {
      final result = ProductionCalendarReportComposer.dayText(
        [
          {
            'employee_role': 'Пекарь',
            'employee_name': 'Пекарь Иван',
            'work_date': '2026-11-11',
            'items': [
              {'item_name': 'Хлеб', 'quantity': 2, 'quantity_unit': 'шт'},
            ],
          },
        ],
        profile: const {},
      );
      expect(result, contains('Пекарь: Иван'));
      expect(result, contains('Дата: 11.11.2026'));
      expect(result, contains('Хлеб — 2 шт'));
    });
  });
}
