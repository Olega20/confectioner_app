import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_quantity_reconciliation.dart';

void main() {
  group('ProductionCalendar local quantity formatting', () {
    test('decodes stored item config safely', () {
      expect(
        ProductionCalendarQuantityReconciliation.decodeConfig(
          '{"piecesPerWhole":2,"outputUnit":"шт"}',
        ),
        {'piecesPerWhole': 2, 'outputUnit': 'шт'},
      );
      expect(
        ProductionCalendarQuantityReconciliation.decodeConfig('{broken'),
        isEmpty,
      );
    });

    test('formats local quantities without unnecessary decimal zeroes', () {
      expect(
        ProductionCalendarQuantityReconciliation.formatQuantity(3.500, 'кг'),
        '3.5 кг',
      );
      expect(
        ProductionCalendarQuantityReconciliation.formatQuantity(4, 'шт'),
        '4 шт',
      );
    });
  });
}
