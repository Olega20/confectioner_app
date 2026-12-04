import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_quantity_format.dart';

void main() {
  group('ProductionCalendar local quantity formatting', () {
    test('decodes stored item config safely', () {
      expect(
        ProductionCalendarQuantityFormat.decodeConfig(
          '{"piecesPerWhole":2,"outputUnit":"шт"}',
        ),
        {'piecesPerWhole': 2, 'outputUnit': 'шт'},
      );
      expect(
        ProductionCalendarQuantityFormat.decodeConfig('{broken'),
        isEmpty,
      );
    });

    test('formats local quantities without unnecessary decimal zeroes', () {
      expect(ProductionCalendarQuantityFormat.formatQuantity(3.500, 'кг'), '3.5 кг');
      expect(ProductionCalendarQuantityFormat.formatQuantity(4, 'шт'), '4 шт');
    });
  });
}
