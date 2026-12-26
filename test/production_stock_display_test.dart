import 'dart:convert';
import 'dart:io';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_favorites_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _plan = {'id': 'plan-one', 'name': 'Cake card', 'code': 'P1'};
const _product = {
  'id': 'product-one',
  'name': 'Cake',
  'uom': {'name': 'pcs'},
};

class _Api extends MoySkladApiClient {
  _Api(MoySkladRequestTransport transport)
    : super(tokenReader: () async => 'test-only', transport: transport);

  @override
  Future<Map<String, dynamic>> getProcessingPlan(
    String planId, {
    bool cacheFirst = false,
  }) async => _plan;

  @override
  Future<List<Map<String, dynamic>>> getProcessingPlanProducts(
    String planId, {
    bool cacheFirst = false,
  }) async => [
    {'assortment': _product},
  ];
}

Future<void> _until(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (target.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(target, findsWidgets);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    directory = Directory.systemTemp.createTempSync('rmk_stock_test_');
    await databaseFactory.setDatabasesPath(directory.path);
    final repo = ProductionWorkplaceRepository();
    await repo.saveSetting(
      'production_workplace_favorite_plan_ids',
      '["plan-one"]',
    );
    await repo.saveSetting(
      'production_workplace_favorite_plan_cache',
      jsonEncode({
        'plan-one': {
          'plan': _plan,
          'stockLabels': ['Cake: 0 pcs'],
        },
      }),
    );
    await repo.saveSetting(
      'production_workplace_default_products_store_id',
      'store-one',
    );
    await repo.saveSetting(
      'production_workplace_default_products_store_name',
      'Test store',
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  testWidgets(
    'favorites display recalculation instead of false zero and refresh live balance',
    (tester) async {
      num? stock;
      var includeProduct = true;
      var requestCount = 0;
      final api = _Api(({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        expect(method, 'GET');
        expect(uri.path, endsWith('/report/stock/bystore/current'));
        expect(uri.queryParameters['filter'], 'storeId=store-one');
        requestCount++;
        return MoySkladTransportResponse(
          statusCode: 200,
          headers: const {'content-type': 'application/json'},
          body: jsonEncode([
            if (includeProduct)
              {
                'assortmentId': 'product-one',
                'storeId': 'store-one',
                'stock': stock,
              },
          ]),
        );
      });
      await tester.pumpWidget(
        MaterialApp(home: ProductionFavoritesPage(api: api)),
      );
      final expansion = find.text(
        '\u0418\u0437\u0431\u0440\u0430\u043d\u043d\u044b\u0435 \u0442\u0435\u0445\u043a\u0430\u0440\u0442\u044b (1)',
      );
      await _until(tester, expansion);
      await tester.tap(expansion);
      await tester.pump();
      await _until(
        tester,
        find.text(
          'Cake: \u043e\u0441\u0442\u0430\u0442\u043e\u043a \u043f\u0435\u0440\u0435\u0441\u0447\u0438\u0442\u044b\u0432\u0430\u0435\u0442\u0441\u044f',
        ),
      );
      expect(find.text('Cake: 0 pcs'), findsNothing);
      final refresh = find.byIcon(Icons.refresh);
      stock = 602;
      // The server completes recalculation after the previous report. The
      // displayed value must recover without another tap or a new operation.
      await tester.pump(const Duration(seconds: 3));
      await _until(tester, find.text('Cake: 602 pcs'));
      stock = -3;
      await tester.tap(refresh);
      await _until(tester, find.text('Cake: -3 pcs'));
      stock = 0;
      await tester.tap(refresh);
      await _until(tester, find.text('Cake: 0 pcs'));
      includeProduct = false;
      await tester.tap(refresh);
      await _until(
        tester,
        find.text(
          'Cake: \u043d\u0435\u0442 \u0434\u0430\u043d\u043d\u044b\u0445 \u043e\u0431 \u043e\u0441\u0442\u0430\u0442\u043a\u0435',
        ),
      );
      expect(find.text('Cake: 0 pcs'), findsNothing);
      expect(requestCount, greaterThanOrEqualTo(5));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
