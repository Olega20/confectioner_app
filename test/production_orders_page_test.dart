import 'dart:async';

import 'package:confectioner_app/features/production_workplace/production_orders_data.dart';
import 'package:confectioner_app/features/production_workplace/production_orders_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const list = ProductionOrderList('list', 'Сэндвичи', [
  ProductionOrderPlan('p1', 'Сэндвич'),
]);
ProductionOrdersData result(double qty) => ProductionOrdersData(
  products: [
    ProductionOrderProduct(
      id: 'one',
      name: 'Сэндвич с курицей',
      unit: 'шт',
      planNames: ['Сэндвич'],
      points: [
        ProductionOrderPoint(
          id: 'a',
          name: 'Точка 1',
          realName: 'Магазин',
          quantity: qty,
          draftQuantity: qty,
          unresolved: false,
        ),
      ],
      quantity: qty,
      draftQuantity: qty,
    ),
  ],
  unresolvedPlans: [],
);
void main() {
  testWidgets(
    'tomorrow default, existing named list, product and point detail at compact size',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      DateTime? day;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: ProductionOrdersPage(
            now: () => DateTime(2026, 12, 28, 23),
            loadLists: () async => [list],
            loadOrders: (date, group, {required refresh}) async {
              day = date;
              return result(5);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('29.12.2026'), findsOneWidget);
      await tester.tap(find.text('Сэндвичи'));
      await tester.pumpAndSettle();
      expect(day, DateTime(2026, 12, 29));
      expect(find.text('Сэндвич с курицей'), findsOneWidget);
      expect(find.textContaining('5 шт'), findsWidgets);
      await tester.tap(find.text('Сэндвич с курицей'));
      await tester.pumpAndSettle();
      expect(find.text('Точка 1'), findsOneWidget);
      expect(find.textContaining('Черновик'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('failed reads show error and never fabricate zero', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProductionOrdersPage(
          loadLists: () async => [list],
          loadOrders: (date, group, {required refresh}) async {
            throw StateError('Test failure');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сэндвичи'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Не удалось'), findsWidgets);
    expect(find.text('0 шт'), findsNothing);
    expect(find.text('Обновить'), findsWidgets);
  });
  testWidgets('a late group response cannot replace the current group', (
    tester,
  ) async {
    const next = ProductionOrderList('next', 'Другой список', [
      ProductionOrderPlan('p2', 'Торт'),
    ]);
    final slow = Completer<ProductionOrdersData>();
    await tester.pumpWidget(
      MaterialApp(
        home: ProductionOrdersPage(
          loadLists: () async => [list, next],
          loadOrders: (day, group, {required refresh}) =>
              group.id == 'list' ? slow.future : Future.value(result(9)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сэндвичи'));
    await tester.pump();
    await tester.tap(find.text('Списки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Другой список'));
    await tester.pumpAndSettle();
    expect(find.text('9 шт'), findsOneWidget);
    slow.complete(result(2));
    await tester.pumpAndSettle();
    expect(find.text('9 шт'), findsOneWidget);
    expect(find.text('2 шт'), findsNothing);
  });
  testWidgets(
    'cached snapshot time remains visible instead of implying live quantities',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProductionOrdersPage(
            loadLists: () async => [list],
            loadOrders: (day, group, {required refresh}) async =>
                ProductionOrdersData(
                  products: result(5).products,
                  unresolvedPlans: [],
                  snapshotAt: DateTime(2026, 12, 28, 23, 42),
                ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сэндвичи'));
      await tester.pumpAndSettle();
      expect(find.textContaining('23:42'), findsOneWidget);
    },
  );
}
