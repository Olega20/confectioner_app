import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_history_list.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_week_strip.dart';

void main() {
  group('Production calendar display modes', () {
    testWidgets('week strip renders seven days and reports selected date', (tester) async {
      DateTime? selected;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductionCalendarWeekStrip(
            selectedDate: DateTime(2026, 11, 11),
            onDateSelected: (date) => selected = date,
          ),
        ),
      ));

      expect(find.text('Пн'), findsOneWidget);
      expect(find.text('Вт'), findsOneWidget);
      expect(find.text('Ср'), findsOneWidget);
      expect(find.text('Чт'), findsOneWidget);
      expect(find.text('Пт'), findsOneWidget);
      expect(find.text('Сб'), findsOneWidget);
      expect(find.text('Вс'), findsOneWidget);

      await tester.tap(find.text('Пн'));
      expect(selected, DateTime(2026, 11, 9));
    });

    testWidgets('history groups records by date in descending order', (tester) async {
      final scrollController = ScrollController();
      final tapped = <int>[];
      final records = <Map<String, dynamic>>[
        {
          'id': 1,
          'work_date': '2026-11-09',
          'title': 'Работа за понедельник',
          'employee_name': 'Анна',
          'employee_role': 'Кондитер',
          'items': [
            {'item_name': 'Бисквит', 'quantity': 2, 'quantity_unit': 'шт'},
          ],
        },
        {
          'id': 2,
          'work_date': '2026-11-11',
          'title': 'Работа за среду',
          'employee_name': 'Иван',
          'employee_role': 'Кондитер',
          'items': [
            {'item_name': 'Крем', 'quantity': 3, 'quantity_unit': 'кг'},
          ],
        },
        {
          'id': 3,
          'work_date': '2026-11-11',
          'title': 'Вторая работа за среду',
          'employee_name': 'Ольга',
          'employee_role': 'Кондитер',
          'items': [],
        },
      ];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductionCalendarHistoryList(
            records: records,
            scrollController: scrollController,
            onRefresh: () async {},
            statusText: (_) => 'Синхронизировано',
            formatQuantity: (quantity, unit) => '${quantity ?? 0} ${unit ?? ''}',
            displayDate: (date) => '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}',
            onRecordTap: (record) => tapped.add(record['id'] as int),
            loadingMore: false,
            hasMore: true,
          ),
        ),
      ));

      expect(find.text('Работа за среду'), findsOneWidget);
      expect(find.text('Вторая работа за среду'), findsOneWidget);
      expect(find.text('Работа за понедельник'), findsOneWidget);
      expect(find.text('Прокрути вниз, чтобы загрузить ещё'), findsOneWidget);

      final wednesday = tester.getTopLeft(find.text('Работа за среду')).dy;
      final monday = tester.getTopLeft(find.text('Работа за понедельник')).dy;
      expect(wednesday, lessThan(monday));

      await tester.tap(find.text('Работа за среду'));
      expect(tapped, [2]);
      scrollController.dispose();
    });

    testWidgets('history shows empty state when there are no records', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductionCalendarHistoryList(
            records: const [],
            scrollController: ScrollController(),
            onRefresh: () async {},
            statusText: (_) => '',
            formatQuantity: (_, _) => '',
            displayDate: (_) => '',
            onRecordTap: (_) {},
            loadingMore: false,
            hasMore: false,
          ),
        ),
      ));

      expect(find.text('История работ пока пуста.'), findsOneWidget);
    });
  });
}
