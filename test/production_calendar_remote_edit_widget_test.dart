import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'calendar menu commits a quantity edit and reloads confirmed status',
    (tester) async {
      const id = '12345678-1234-1234-1234-123456789abc';
      const title = 'RMK calendar edit regression';
      tester.view.physicalSize = const Size(412, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late DatabaseHelper helper;
      late ProductionWorkplaceRepository repository;
      late Directory temporary;
      late int recordId;
      late Map<String, dynamic> document;
      Map<String, dynamic>? stale;
      final calls = <String>[];
      await tester.runAsync(() async {
        temporary = await Directory.systemTemp.createTemp(
          'rmk_calendar_remote_test_',
        );
        helper = DatabaseHelper.forTesting(
          databasePath: '${temporary.path}/calendar.db',
        );
        repository = ProductionWorkplaceRepository(databaseHelper: helper);
        recordId = await repository.createRecord(
          workDate: '2026-12-24',
          title: title,
          employeeName: 'Test',
          employeeRole: '',
          recordType: 'production',
          syncStatus: 'synced',
          items: [
            {
              'item_type': 'production',
              'item_name': 'Product',
              'moysklad_plan_id': 'plan',
              'moysklad_document_id': id,
              'quantity': 2,
              'quantity_unit': 'pcs',
              'sync_status': 'synced',
              'config': {'piecesPerWhole': 1},
            },
          ],
        );
        final item = (await repository.getRecordById(recordId))!['items'][0];
        document = {
          'id': id,
          'meta': {'type': 'processing'},
          'name': '0001',
          'updated': 'v1',
          'moment': '2026-12-24 10:00:00',
          'applicable': true,
          'externalCode': 'lzakup-workplace-item-${item["sync_uuid"]}',
          'processingPlan': {
            'meta': {
              'href': 'https://api.moysklad.ru/entity/processingplan/plan',
              'type': 'processingplan',
            },
          },
          'quantity': 2,
          for (final field in ['products', 'materials'])
            field: {
              'meta': {'size': 1},
              'rows': [
                {
                  'id': field,
                  'quantity': field == 'products' ? 2 : 0.2,
                  'assortment': {
                    'meta': {
                      'href': 'https://api.moysklad.ru/entity/product/$field',
                      'type': 'product',
                    },
                  },
                },
              ],
            },
        };
      });
      try {
        final service = ProductionWorkplaceSyncService(
          repository: repository,
          api: MoySkladApiClient(
            databaseHelper: helper,
            tokenReader: () async => 'test-only',
            transport:
                ({
                  required method,
                  required uri,
                  required headers,
                  body,
                  required connectionTimeout,
                  required requestTimeout,
                }) async {
                  calls.add(method);
                  expect(uri.path.endsWith('/processing/$id'), isTrue);
                  if (method == 'PUT') {
                    stale = jsonDecode(jsonEncode(document));
                    final patch = jsonDecode(body as String);
                    document['quantity'] = patch['quantity'];
                    document['updated'] = 'v2';
                    for (final field in ['products', 'materials']) {
                      document[field]['rows'] = [
                        for (final row in patch[field])
                          {...row, 'id': 'new-$field'},
                      ];
                    }
                  } else if (method == 'GET' && stale != null) {
                    final old = stale;
                    stale = null;
                    return MoySkladTransportResponse(
                      statusCode: 200,
                      headers: const {'content-type': 'application/json'},
                      body: jsonEncode(old),
                    );
                  } else {
                    expect(method, 'GET');
                  }
                  return MoySkladTransportResponse(
                    statusCode: 200,
                    headers: const {'content-type': 'application/json'},
                    body: jsonEncode(document),
                  );
                },
          ),
        );
        Future<void> waitFor(Finder finder) async {
          for (var frame = 0; frame < 220; frame++) {
            await tester.pump(const Duration(milliseconds: 75));
            if (finder.evaluate().isNotEmpty) return;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
          }
          expect(finder, findsWidgets);
        }

        await tester.pumpWidget(
          MaterialApp(
            home: ProductionCalendarPage(
              initialDate: DateTime(2026, 12, 24),
              repository: repository,
              syncService: service,
            ),
          ),
        );
        await waitFor(find.text(title));
        final menu = find.byTooltip('Документы МойСклад');
        await tester.ensureVisible(menu);
        await tester.tap(menu);
        final edit = find.text('Редактировать в МС');
        await waitFor(edit);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(edit);
        await waitFor(find.byType(TextFormField));
        final quantity = find.byType(TextFormField).first;
        await tester.pump(const Duration(milliseconds: 250));
        await tester.enterText(quantity, '4');
        final save = find.text('Сохранить в МС');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await waitFor(find.text('Сверено с МС: 1.'));
        expect(calls, ['GET', 'GET', 'PUT', 'GET', 'GET']);
        final close = find.text('Закрыть');
        await tester.tap(close);
        await waitFor(find.text('Готово'));
        expect(find.text('Нужна сверка с МС'), findsNothing);
        final saved = await tester.runAsync(
          () => repository.getRecordById(recordId),
        );
        expect(saved!['items'][0]['quantity'], 4);
        expect(saved['items'][0]['sync_status'], 'synced');
        expect(saved['items'][0]['moysklad_document_id'], id);
        expect(document['quantity'], 4);
        expect(document['materials']['rows'][0]['quantity'], 0.4);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await helper.close();
          // This directory is created exclusively for this test invocation.
          await temporary.delete(recursive: true);
        });
      }
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
