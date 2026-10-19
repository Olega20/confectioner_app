import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zakupki_app/data/database_helper.dart';
import 'package:zakupki_app/features/purchases/purchase_start_page.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'does not open purchase when selected warehouse has no eligible products',
    (tester) async {
      final helper = DatabaseHelper.forTesting(databasePath: ':memory:');
      addTearDown(helper.close);

      final db = await helper.database;
      final warehouseId =
          await db.insert('warehouses', {'name': 'Пустой склад'});
      final productId = await db.insert('products', {
        'name': 'Товар только для заказа',
        'purchase_enabled': 0,
        'order_enabled': 1,
      });
      await db.insert('product_warehouses', {
        'product_id': productId,
        'warehouse_id': warehouseId,
        'storage_location_id': null,
      });

      await tester.pumpWidget(MaterialApp(
        home: PurchaseStartPage(
          operationType: 'Закупка',
          databaseHelper: helper,
        ),
      ));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(find.text('Пустой склад'), findsOneWidget);
      await tester.tap(find.text('Весь склад (отдельных мест нет)'));
      await tester.pump();
      await tester.tap(find.text('Далее'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(find.text('Нет подходящих товаров'), findsOneWidget);
      expect(find.text('Новый закупка'), findsNothing);
      expect(await db.query('purchases'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
