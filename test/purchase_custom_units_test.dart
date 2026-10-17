import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zakupki_app/data/database_helper.dart';
import 'package:zakupki_app/features/purchases/purchase_product_page.dart';

Future<void> pumpAndSettleSafely(WidgetTester tester) async {
  // Avoid pumpAndSettle's long default timeout when a looping animation exists.
  var idleFrames = 0;
  for (var i = 0; i < 50; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (tester.binding.hasScheduledFrame) {
      idleFrames = 0;
    } else {
      idleFrames++;
      if (idleFrames >= 2) return;
    }
  }
  fail('Widget tree did not settle within 5 simulated seconds.');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<({DatabaseHelper helper, Database db, int warehouseId})>
      createFixture() async {
    final helper =
        DatabaseHelper.forTesting(databasePath: ':memory:');
    final db = await helper.database;
    final warehouseId =
        await db.insert('warehouses', {'name': 'Тестовый склад'});
    final productId = await db.insert('products', {
      'name': 'Тестовый товар',
      'purchase_enabled': 1,
      'default_unit': 'шт',
    });
    await db.insert('product_warehouses', {
      'product_id': productId,
      'warehouse_id': warehouseId,
      'storage_location_id': null,
    });
    final secondProductId = await db.insert('products', {
      'name': 'Второй тестовый товар',
      'purchase_enabled': 1,
      'default_unit': 'шт',
    });
    await db.insert('product_warehouses', {
      'product_id': secondProductId,
      'warehouse_id': warehouseId,
      'storage_location_id': null,
    });
    return (helper: helper, db: db, warehouseId: warehouseId);
  }

  Widget buildScreen(DatabaseHelper helper, int warehouseId) {
    return MaterialApp(
      home: PurchaseProductPage(
        operationType: 'Закупка',
        databaseHelper: helper,
        warehouses: [
          {
            'warehouse_id': warehouseId,
            'warehouse_name': 'Тестовый склад',
            'storage_location_id': null,
            'storage_location_name': '',
          },
        ],
      ),
    );
  }

  Future<void> pumpPurchaseScreen(
    WidgetTester tester,
    DatabaseHelper helper,
    int warehouseId,
  ) async {
    // SQLite FFI needs real async time while initState loads the screen data.
    await tester.runAsync(() async {
      await tester.pumpWidget(buildScreen(helper, warehouseId));
      // Let the SQLite-backed initState chain finish in real async time.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
  }

  Future<void> openAddUnitDialog(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ActionChip, 'Добавить'));
    await pumpAndSettleSafely(tester);
    expect(find.text('Добавить единицу измерения'), findsOneWidget);
  }

  Future<void> confirmAddUnit(WidgetTester tester, String unit) async {
    await tester.enterText(find.byType(TextField).last, unit);
    await tester.tap(find.widgetWithText(FilledButton, 'Добавить'));
    await pumpAndSettleSafely(tester);
  }

  group('PurchaseProductPage custom units', () {
    testWidgets('adds a unit without throwing and stores it in SQLite',
        (tester) async {
      debugPrint('custom-unit test: create fixture');
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);
      debugPrint('custom-unit test: fixture ready');

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      debugPrint('custom-unit test: first frame pumped');
      await pumpAndSettleSafely(tester);
      debugPrint('custom-unit test: screen settled');
      expect(find.text('Тестовый товар'), findsOneWidget);

      await openAddUnitDialog(tester);
      debugPrint('custom-unit test: add-unit dialog opened');
      await confirmAddUnit(tester, 'коробка');
      debugPrint('custom-unit test: add-unit dialog submitted');

      expect(find.text('коробка'), findsOneWidget);
      debugPrint('custom-unit test: querying saved unit');
      expect(
        (await fixture.db.query('custom_units')).map((row) => row['name']),
        contains('коробка'),
      );
      debugPrint('custom-unit test: saved unit verified');
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not save an empty unit and can cancel the dialog',
        (tester) async {
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);
      await openAddUnitDialog(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Добавить'));
      await pumpAndSettleSafely(tester);
      expect(find.text('Добавить единицу измерения'), findsOneWidget);
      expect(await fixture.db.query('custom_units'), isEmpty);

      await tester.tap(find.widgetWithText(TextButton, 'Отмена'));
      await pumpAndSettleSafely(tester);

      expect(find.text('Добавить единицу измерения'), findsNothing);
      expect(await fixture.db.query('custom_units'), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('adding a duplicate with different case does not create an error',
        (tester) async {
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);
      await fixture.db.insert('custom_units', {'name': 'Короб'});

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);
      await openAddUnitDialog(tester);
      await confirmAddUnit(tester, 'короб');

      final rows = await fixture.db.query('custom_units');
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Короб');
      expect(find.text('Короб'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a saved custom unit is available when a new purchase is opened',
        (tester) async {
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);
      await openAddUnitDialog(tester);
      await confirmAddUnit(tester, 'поддон');

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpAndSettleSafely(tester);
      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);

      expect(find.text('поддон'), findsOneWidget);
      expect(
        (await fixture.db.query('custom_units')).map((row) => row['name']),
        contains('поддон'),
      );
      expect(tester.takeException(), isNull);
    });
    testWidgets('rejects zero quantity without writing a purchase item',
        (tester) async {
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);
      await tester.tap(find.widgetWithText(FilledButton, '0'));
      await tester.tap(find.widgetWithText(FilledButton, 'Далее'));
      await pumpAndSettleSafely(tester);

      expect(
        find.text('Введи корректное количество больше нуля.'),
        findsOneWidget,
      );
      expect(await fixture.db.query('purchase_items'), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('saves a decimal quantity and the selected unit',
        (tester) async {
      final fixture = await createFixture();
      addTearDown(fixture.helper.close);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);

      for (final key in ['1', '2', '.', '5']) {
        await tester.tap(find.widgetWithText(FilledButton, key));
      }
      await tester.tap(find.widgetWithText(ChoiceChip, 'кг'));
      await tester.tap(find.widgetWithText(FilledButton, 'Далее'));
      await pumpAndSettleSafely(tester);

      final items = await fixture.db.query('purchase_items');
      expect(items, hasLength(1));
      expect(items.single['quantity'], 12.5);
      expect(items.single['unit'], 'кг');
      expect(tester.takeException(), isNull);
    });

  });
}
