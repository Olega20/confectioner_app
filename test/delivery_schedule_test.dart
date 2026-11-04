import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/purchases/delivery_schedule.dart';

void main() {
  group('nextDeliveryDate', () {
    test('uses the next calendar day when schedule is empty', () {
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16, 18), ''),
        DateTime(2026, 10, 17),
      );
    });

    test('uses tomorrow when it matches the schedule', () {
      // 17 октября 2026 года — суббота (6).
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16), '6, 1, 3'),
        DateTime(2026, 10, 17),
      );
    });

    test('skips days until the nearest scheduled weekday', () {
      // После пятницы ближайший понедельник — 19 октября.
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16), '1, 3, 5'),
        DateTime(2026, 10, 19),
      );
    });

    test('handles crossing the end of a month and year', () {
      expect(
        nextDeliveryDate(DateTime(2026, 12, 31), '5'),
        DateTime(2027, 1, 1),
      );
    });

    test('ignores invalid schedule values and falls back to tomorrow', () {
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16), '0, 8, abc, '),
        DateTime(2026, 10, 17),
      );
    });

    test('ignores invalid values while keeping valid weekdays', () {
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16), '0, 8, 1, abc'),
        DateTime(2026, 10, 19),
      );
    });

    test('accepts whitespace and duplicate weekdays', () {
      expect(
        nextDeliveryDate(DateTime(2026, 10, 16), ' 1, 1, 3 '),
        DateTime(2026, 10, 19),
      );
    });
  });
}
