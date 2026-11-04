import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/purchases/purchase_product_page.dart';
import 'package:confectioner_app/features/purchases/quantity_keyboard.dart';

Future<void> pumpAndSettleSafely(WidgetTester tester) async {
  // Avoid pumpAndSettle's long default timeout when a looping animation exists.
  var idleFrames = 0;
  for (var i = 0; i < 10; i++) {
    // Let real async SQLite FFI callbacks finish outside FakeAsync.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    if (tester.binding.hasScheduledFrame) {
      idleFrames = 0;
    } else {
      idleFrames++;
      if (idleFrames >= 2) return;
    }
  }
  fail('Widget tree did not settle within 1 simulated second.');
}

void setQuantityDirectly(WidgetTester tester, String value) {
  // Set the quantity through the controller exposed by the real keyboard
  // widget. These tests cover validation and persistence, not keypad hit-testing.
  final keyboard = tester.widget<QuantityKeyboard>(
    find.byType(QuantityKeyboard),
  );
  keyboard.controller.value = TextEditingValue(
    text: value,
    selection: TextSelection.collapsed(offset: value.length),
  );
}

void useLargeViewport(WidgetTester tester) {
  // The purchase keypad and the bottom action button need more vertical
  // space than the default 800x600 widget-test viewport provides.
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    // Unmount before restoring the view to avoid changing the viewport while
    // the test widget tree is still attached to the raw view.
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<T> runRealAsync<T>(
  WidgetTester tester,
  Future<T> Function() operation,
) async {
  // SQLite FFI uses real asynchronous work; Flutter widget tests otherwise
  // run in FakeAsync, where awaiting database futures can deadlock forever.
  return (await tester.runAsync(operation)) as T;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<({DatabaseHelper helper, Database db, int warehouseId})>
      createFixture(WidgetTester tester) async {
    final helper =
        DatabaseHelper.forTesting(databasePath: ':memory:');
    final db = await runRealAsync(tester, () => helper.database);
    final warehouseId = await runRealAsync(
      tester,
      () => db.insert('warehouses', {'name': 'Тестовый склад'}),
    );
    final productId = await runRealAsync(
      tester,
      () => db.insert('products', {
        'name': 'Тестовый товар',
        'purchase_enabled': 1,
        'default_unit': 'шт',
      }),
    );
    await runRealAsync(tester, () => db.insert('product_warehouses', {
      'product_id': productId,
      'warehouse_id': warehouseId,
      'storage_location_id': null,
    }));
    final secondProductId = await runRealAsync(
      tester,
      () => db.insert('products', {
        'name': 'Второй тестовый товар',
        'purchase_enabled': 1,
        'default_unit': 'шт',
      }),
    );
    await runRealAsync(tester, () => db.insert('product_warehouses', {
      'product_id': secondProductId,
      'warehouse_id': warehouseId,
      'storage_location_id': null,
    }));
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
    await tester.pumpWidget(buildScreen(helper, warehouseId));

    // _loadItems starts in a post-frame callback and then awaits several SQLite
    // FFI operations. A fixed delay is racy: on a slow runner the loading
    // indicator is still visible when the test starts tapping controls.
    // Advance real time in small bounded steps until the actual interactive
    // screen is rendered, while continuing to pump Flutter's fake clock.
    final quantityField = find.byType(QuantityKeyboard);
    final nextButton = find.widgetWithText(FilledButton, 'Далее');
    for (var attempt = 0; attempt < 40; attempt++) {
      if (quantityField.evaluate().isNotEmpty &&
          nextButton.evaluate().isNotEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        return;
      }

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(
      quantityField,
      findsOneWidget,
      reason: 'Purchase screen did not finish loading within 2 seconds.',
    );
    expect(
      nextButton,
      findsOneWidget,
      reason: 'The Далее button should appear after purchase loading.',
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  }

  Future<void> openAddUnitDialog(WidgetTester tester) async {
    final addUnitChip = find.widgetWithText(ActionChip, 'Добавить');
    await tester.ensureVisible(addUnitChip);
    await tester.tap(addUnitChip);
    await pumpAndSettleSafely(tester);
    expect(find.text('Добавить единицу измерения'), findsOneWidget);
  }

  Future<void> confirmAddUnit(WidgetTester tester, String unit) async {
    await tester.enterText(find.byType(TextField).last, unit);
    await tester.tap(find.widgetWithText(FilledButton, 'Добавить'));
    await pumpAndSettleSafely(tester);
  }

  group('PurchaseProductPage custom units', () {
    // SQLite FFI operations must be awaited through runRealAsync in widget tests.
    testWidgets('does not save an empty unit and can cancel the dialog',
        (tester) async {
      final fixture = await createFixture(tester);
      addTearDown(() async {
        await tester.runAsync(() => fixture.helper.close());
      });

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await openAddUnitDialog(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Добавить'));
      await pumpAndSettleSafely(tester);
      expect(find.text('Добавить единицу измерения'), findsOneWidget);
      expect(await runRealAsync(tester, () => fixture.db.query('custom_units')), isEmpty);

      await tester.tap(find.widgetWithText(TextButton, 'Отмена'));
      await pumpAndSettleSafely(tester);

      expect(find.text('Добавить единицу измерения'), findsNothing);
      expect(await runRealAsync(tester, () => fixture.db.query('custom_units')), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('adding a duplicate with different case does not create an error',
        (tester) async {
      final fixture = await createFixture(tester);
      addTearDown(() async {
        await tester.runAsync(() => fixture.helper.close());
      });
      await runRealAsync(tester, () => fixture.db.insert('custom_units', {'name': 'Короб'}));

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await openAddUnitDialog(tester);
      await confirmAddUnit(tester, 'короб');

      final rows = await runRealAsync(tester, () => fixture.db.query('custom_units'));
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Короб');
      expect(find.text('Короб'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a saved custom unit is available when a new purchase is opened',
        (tester) async {
      final fixture = await createFixture(tester);
      addTearDown(() async {
        await tester.runAsync(() => fixture.helper.close());
      });

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await openAddUnitDialog(tester);
      await confirmAddUnit(tester, 'поддон');

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpAndSettleSafely(tester);
      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);

      expect(find.text('поддон'), findsOneWidget);
      expect(
        (await runRealAsync(tester, () => fixture.db.query('custom_units'))).map((row) => row['name']),
        contains('поддон'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('rejects zero quantity without writing a purchase item',
        (tester) async {
      final fixture = await createFixture(tester);
      addTearDown(() async {
        await tester.runAsync(() => fixture.helper.close());
      });
      useLargeViewport(tester);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      setQuantityDirectly(tester, '0');
      await tester.tap(find.text('Далее').last);
      await pumpAndSettleSafely(tester);

      expect(
        find.text('Введи корректное количество больше нуля.'),
        findsOneWidget,
      );
      expect(await runRealAsync(tester, () => fixture.db.query('purchase_items')), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('saves a decimal quantity and the selected unit',
        (tester) async {
      final fixture = await createFixture(tester);
      addTearDown(() async {
        await tester.runAsync(() => fixture.helper.close());
      });
      useLargeViewport(tester);

      await pumpPurchaseScreen(tester, fixture.helper, fixture.warehouseId);
      await pumpAndSettleSafely(tester);

      // Inject the quantity directly; keypad interaction is covered separately.
      setQuantityDirectly(tester, '12,5');
      final kilogramChip = find.widgetWithText(ChoiceChip, 'кг');
      await tester.tap(kilogramChip);
      await tester.pump();
      expect(tester.widget<ChoiceChip>(kilogramChip).selected, isTrue);
      // Tap "Далее" immediately after the unit selection. The chosen unit
      // must not be overwritten by an unfinished initial database read.
      await tester.tap(find.widgetWithText(FilledButton, 'Далее'));
      await pumpAndSettleSafely(tester);

      final items = await runRealAsync(tester, () => fixture.db.query('purchase_items'));
      expect(items, hasLength(1));
      expect(items.single['quantity'], 12.5);
      expect(items.single['unit'], 'кг');
      expect(tester.takeException(), isNull);
    });
  });
}
