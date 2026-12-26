import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';

void main() {
  group('MoySkladApiClient transport boundary', () {
    test('current stock report is fetched once and preserves recalculating rows', () async {
      final requests = <Uri>[];
      final rows = List.generate(1000, (i) => {
        'assortmentId': 'product-$i',
        'storeId': 'store-one',
        'stock': i == 0 ? null : i,
      });
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-only',
        transport: ({required method, required uri, required headers, body,
            required connectionTimeout, required requestTimeout}) async {
          requests.add(uri);
          expect(method, 'GET');
          return MoySkladTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode(requests.length == 1 ? rows : []),
          );
        },
      );
      final result = await api.getStockByStoreCurrent('store-one');
      expect(requests, hasLength(1));
      expect(requests.single.queryParameters, {
        'stockType': 'stock',
        'filter': 'storeId=store-one',
        'withRecalculate': 'true',
        'include': 'zeroLines',
      });
      expect(result, hasLength(1000));
      expect(result.first, containsPair('stock', null));
      expect(result.last['stock'], 999);
    });

    test('unexpected stock response cannot be interpreted as zero', () async {
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-only',
        transport: ({required method, required uri, required headers, body,
            required connectionTimeout, required requestTimeout}) async {
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{}',
          );
        },
      );
      await expectLater(api.getStockByStoreCurrent('store-one'),
          throwsA(isA<MoySkladApiException>()));
    });

    test('sends a lightweight authenticated API probe', () async {
      var requestCount = 0;
      Map<String, String>? capturedHeaders;
      Uri? capturedUri;

      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          capturedHeaders = headers;
          capturedUri = uri;
          expect(method, 'GET');
          expect(body, isNull);
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[]}',
          );
        },
      );

      await api.checkConnection();

      expect(requestCount, 1);
      expect(
        capturedHeaders?.entries
            .singleWhere((entry) => entry.key.toLowerCase() == 'authorization')
            .value,
        'Bearer test-token',
      );
      expect(capturedUri?.path, '/api/remap/1.2/entity/organization');
      expect(capturedUri?.queryParameters['limit'], '1');
    });

    test('calendar reads request nested assortment units within three expand levels', () async {
      final requests = <Uri>[];
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-only',
        transport: ({required method, required uri, required headers, body,
            required connectionTimeout, required requestTimeout}) async {
          expect(method, 'GET');
          requests.add(uri);
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{}',
          );
        },
      );
      const id = '12345678-1234-1234-1234-123456789abc';
      await api.readCalendarDocument(id, loss: true);
      await api.readCalendarDocument(id, loss: false);
      expect(requests.map((uri) => uri.path), [
        '/api/remap/1.2/entity/loss/$id',
        '/api/remap/1.2/entity/processing/$id',
      ]);
      expect(requests[0].queryParameters['expand']?.split(','),
          contains('positions.assortment.uom'));
      expect(requests[1].queryParameters['expand']?.split(','),
          containsAll(['products.assortment.uom', 'materials.assortment.uom']));
      for (final request in requests) {
        expect(request.queryParameters['expand']!.split(',').every(
          (path) => path.split('.').length <= 3), isTrue);
      }
    });

    test('converts Android secure-storage decryption failures into a safe recovery message', () async {
      final api = MoySkladApiClient(
        tokenReader: () async => throw PlatformException(
          code: 'Exception encountered, read',
          message: 'javax.crypto.BadPaddingException: BAD_DECRYPT',
        ),
      );

      await expectLater(
        api.checkConnection(),
        throwsA(
          isA<MoySkladSecureStorageException>()
              .having((error) => error.message, 'message', contains('введи токен заново'))
              .having((error) => error.message, 'message', contains('Локальные производственные записи не затронуты')),
        ),
      );
    });

    test('classifies an invalid token without retrying', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'invalid-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          return const MoySkladTransportResponse(
            statusCode: 401,
            headers: {'content-type': 'application/json'},
            body: '{"errors":[{"error":"Токен недействителен"}]}',
          );
        },
      );

      await expectLater(
        api.checkConnection(),
        throwsA(
          isA<MoySkladApiException>()
              .having((error) => error.statusCode, 'statusCode', 401)
              .having((error) => error.message, 'message', 'Токен недействителен'),
        ),
      );
      expect(requestCount, 1);
    });

    test('retries a rate-limited request using MoySklad retry milliseconds', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          if (requestCount == 1) {
            return const MoySkladTransportResponse(
              statusCode: 429,
              headers: {
                'content-type': 'application/json',
                'X-Lognex-Retry-After': '1',
              },
              body: '{"errors":[{"error":"rate limit"}]}',
            );
          }
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[]}',
          );
        },
      );

      await api.checkConnection();

      expect(requestCount, 2);
    });

    test('retries an HTML 502 gateway response for a read-only request', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          expect(method, 'GET');
          if (requestCount == 1) {
            return const MoySkladTransportResponse(
              statusCode: 502,
              headers: {'content-type': 'text/html'},
              body: '<html><body><h1>502 Bad Gateway</h1></body></html>',
            );
          }
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[]}',
          );
        },
      );

      await api.checkConnection();

      expect(requestCount, 2);
    });

    test('does not retry a rate-limited document creation', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          expect(method, 'POST');
          return const MoySkladTransportResponse(
            statusCode: 429,
            headers: {
              'content-type': 'application/json',
              'X-Lognex-Retry-After': '1',
            },
            body: '{"errors":[{"error":"rate limit"}]}',
          );
        },
      );

      await expectLater(
        api.createProcessing({'name': 'Тест'}),
        throwsA(isA<MoySkladApiException>().having(
          (error) => error.statusCode,
          'statusCode',
          429,
        )),
      );
      expect(requestCount, 1);
    });

    test('creates a batch and preserves per-document errors from the response', () async {
      Object? capturedBody;
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          expect(method, 'POST');
          expect(uri.path, '/api/remap/1.2/entity/processing');
          capturedBody = jsonDecode(body!);
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '[{"id":"created-1"},{"errors":[{"error":"Неверный склад"}]}]',
          );
        },
      );

      final result = await api.createProcessingsBatch([
        {'name': 'Работа 1'},
        {'name': 'Работа 2'},
      ]);

      expect(capturedBody, [
        {'name': 'Работа 1'},
        {'name': 'Работа 2'},
      ]);
      expect(result, hasLength(2));
      expect(result.first['id'], 'created-1');
      expect((result.last['errors'] as List).single['error'], 'Неверный склад');
    });

    test('rejects malformed JSON instead of treating it as a successful probe', () async {
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async =>
            const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'text/html'},
          body: '<html>proxy error</html>',
        ),
      );

      await expectLater(
        api.checkConnection(),
        throwsA(
          isA<MoySkladApiException>()
              .having((error) => error.statusCode, 'statusCode', 200)
              .having((error) => error.message, 'message', contains('невалидный JSON')),
        ),
      );
    });
  });
  group('MoySklad offline catalog cache', () {
    late DatabaseHelper helper;
    late Database db;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      helper = DatabaseHelper.forTesting(databasePath: ':memory:');
      db = await helper.database;
    });

    tearDown(() async {
      await helper.close();
    });

    test('returns the cached catalog before a slow background refresh finishes', () async {
      const path = '/entity/processingplan?order=name';
      final cacheKey =
          'moysklad_catalog_cache_${base64Url.encode(utf8.encode(path))}';
      await db.insert('app_settings', {
        'setting_key': cacheKey,
        'setting_value': jsonEncode({
          'cached_at': DateTime.now().toUtc().toIso8601String(),
          'data': [
            {'id': 'cached-plan', 'name': 'Наполеон'},
          ],
        }),
      });

      final responseCompleter = Completer<MoySkladTransportResponse>();
      final requestStarted = Completer<void>();
      final refreshFinished = Completer<void>();
      var requestCount = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          if (!requestStarted.isCompleted) requestStarted.complete();
          final response = await responseCompleter.future;
          if (!refreshFinished.isCompleted) refreshFinished.complete();
          return response;
        },
      );

      final cachedResult = await api
          .getProcessingPlans(cacheFirst: true)
          .timeout(const Duration(seconds: 2));
      expect(cachedResult.single['name'], 'Наполеон');
      final secondCachedResult = await api
          .getProcessingPlans(cacheFirst: true)
          .timeout(const Duration(seconds: 2));
      expect(secondCachedResult.single['name'], 'Наполеон');
      await requestStarted.future.timeout(const Duration(seconds: 2));
      expect(requestCount, 1);
      responseCompleter.complete(
        const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'application/json'},
          body: '{"rows":[{"id":"cached-plan","name":"Наполеон"}]}',
        ),
      );
      await refreshFinished.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('migrates oversized legacy catalogs into bounded SQLite chunks', () async {
      const path = '/entity/assortment?expand=uom';
      final cacheKey =
          'moysklad_catalog_cache_${base64Url.encode(utf8.encode(path))}';
      final products = List.generate(
        3000,
        (index) => {
          'id': 'product-$index',
          'name': 'Товар $index ${List.filled(700, 'x').join()}',
        },
      );
      final legacyValue = jsonEncode({
        'cached_at': DateTime.now().toUtc().toIso8601String(),
        'data': products,
      });
      expect(utf8.encode(legacyValue).length, greaterThan(2 * 1024 * 1024));
      await db.insert('app_settings', {
        'setting_key': cacheKey,
        'setting_value': legacyValue,
      });

      final refreshResponse = Completer<MoySkladTransportResponse>();
      final requestStarted = Completer<void>();
      final refreshFinished = Completer<void>();
      var requestCount = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          if (!requestStarted.isCompleted) requestStarted.complete();
          final response = await refreshResponse.future;
          if (!refreshFinished.isCompleted) refreshFinished.complete();
          return response;
        },
      );

      final firstRead = await api
          .getAssortmentCatalog(cacheFirst: true)
          .timeout(const Duration(seconds: 5));
      expect(firstRead, hasLength(3000));
      expect(firstRead.first['name'], startsWith('Товар 0'));

      final metadataRows = await db.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: [cacheKey],
        limit: 1,
      );
      final metadata = jsonDecode(
        metadataRows.single['setting_value']?.toString() ?? '{}',
      ) as Map;
      expect(metadata['format'], 2);
      expect(metadata['data_type'], 'list_chunks');
      expect(metadata['item_count'], 3000);

      final chunkRows = await db.query(
        'app_settings',
        columns: ['setting_key', 'setting_value'],
        where: 'setting_key GLOB ?',
        whereArgs: ['$cacheKey.chunk.*'],
      );
      expect(chunkRows.length, greaterThan(1));
      expect(
        chunkRows.every(
          (row) =>
              utf8.encode(row['setting_value']?.toString() ?? '').length <=
              256 * 1024,
        ),
        isTrue,
      );

      final secondRead = await api
          .getAssortmentCatalog(cacheFirst: true)
          .timeout(const Duration(seconds: 5));
      expect(secondRead, hasLength(3000));
      expect(secondRead.last['id'], 'product-2999');
      await requestStarted.future.timeout(const Duration(seconds: 5));
      expect(requestCount, 1);

      refreshResponse.complete(
        const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'application/json'},
          body: '{"rows":[]}',
        ),
      );
      await refreshFinished.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('routes inventory position writes through the injectable API transport', () async {
      final requests = <({String method, String path, String? body})>[];
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requests.add((method: method, path: uri.path, body: body));
          return MoySkladTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            body: method == 'DELETE' ? '' : '{}',
          );
        },
      );

      await api.updateInventoryPosition(
        inventoryId: 'inventory-1',
        positionId: 'position-1',
        quantity: 12.5,
      );
      await api.deleteInventoryPosition(
        inventoryId: 'inventory-1',
        positionId: 'position-1',
      );

      expect(requests, hasLength(2));
      expect(requests[0].method, 'PUT');
      expect(
        requests[0].path,
        '/api/remap/1.2/entity/inventory/inventory-1/positions/position-1',
      );
      expect(jsonDecode(requests[0].body!)['quantity'], 12.5);
      expect(requests[1].method, 'DELETE');
      expect(requests[1].path, requests[0].path);
    });

    test('redacts write payloads and omits successful response bodies from logs', () async {
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          expect(method, 'POST');
          expect(body, contains('private-product-name'));
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"id":"loss-1","name":"private-response-name"}',
          );
        },
      );

      await api.createLoss({
        'externalCode': 'private-document-code',
        'positions': [
          {'name': 'private-product-name', 'quantity': 1},
        ],
      });

      final log = (await db.query('moysklad_api_logs')).single;
      expect(log['request_body'], contains('скрыто'));
      expect(log['request_body'], isNot(contains('private-product-name')));
      expect(log['response_body'], isNull);
    });

    test('bounds catalog cache by aggregate size without expiring stale snapshots', () async {
      final oldestKey = 'moysklad_catalog_cache_${base64Url.encode(utf8.encode('/oldest'))}';
      final recentKey = 'moysklad_catalog_cache_${base64Url.encode(utf8.encode('/recent'))}';
      await db.insert('app_settings', {
        'setting_key': oldestKey,
        'setting_value': jsonEncode({'data': {'payload': 'я' * (3 * 1024 * 1024 + 100)}}),
      });
      await db.insert('app_settings', {
        'setting_key': recentKey,
        'setting_value': jsonEncode({'data': {'payload': 'я' * (3 * 1024 * 1024 + 100)}}),
      });

      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async => const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'application/json'},
          body: '{"rows":[{"id":"fresh-plan","name":"Свежая техкарта"}]}',
        ),
      );

      final result = await api.getProcessingPlans();
      expect(result.single['id'], 'fresh-plan');

      final keys = (await db.query(
        'app_settings',
        columns: ['setting_key'],
        where: "setting_key LIKE 'moysklad_catalog_cache_%'",
      )).map((row) => row['setting_key']).toSet();
      final freshKey =
          'moysklad_catalog_cache_${base64Url.encode(utf8.encode('/entity/processingplan?order=name'))}';
      expect(keys, contains(freshKey));
      expect(keys, contains(recentKey));
      expect(keys, isNot(contains(oldestKey)));
    });

    test('returns cached tech cards without a token or network request', () async {
      const path = '/entity/processingplan?order=name';
      final cacheKey =
          'moysklad_catalog_cache_${base64Url.encode(utf8.encode(path))}';
      await db.insert('app_settings', {
        'setting_key': cacheKey,
        'setting_value': jsonEncode({
          'cached_at': DateTime.now().toUtc().toIso8601String(),
          'data': [
            {'id': 'plan-1', 'name': 'Наполеон'},
            {'id': 'plan-2', 'name': 'Медовик'},
          ],
        }),
      });

      var networkCalls = 0;
      final api = MoySkladApiClient(
        databaseHelper: helper,
        tokenReader: () async => null,
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          networkCalls++;
          throw StateError('Network must not be reached without a token');
        },
      );

      final allPlans = await api.getProcessingPlans();
      final searchedPlans = await api.getProcessingPlans(search: 'напо', cacheFirst: true);

      expect(allPlans.map((row) => row['name']), ['Наполеон', 'Медовик']);
      expect(searchedPlans.map((row) => row['name']), ['Наполеон']);
      expect(networkCalls, 0);

      const assortmentPath = '/entity/assortment?expand=uom';
      final assortmentKey =
          'moysklad_catalog_cache_${base64Url.encode(utf8.encode(assortmentPath))}';
      await db.insert('app_settings', {
        'setting_key': assortmentKey,
        'setting_value': jsonEncode({
          'cached_at': DateTime.now().toUtc().toIso8601String(),
          'data': [
            {'id': 'product-1', 'name': 'Мука высший сорт'},
            {'id': 'product-2', 'name': 'Сахар'},
          ],
        }),
      });

      final cachedProducts = await api.searchAssortment(
        'мука',
        cacheFirst: true,
      );
      expect(cachedProducts.map((row) => row['name']), ['Мука высший сорт']);
      expect(networkCalls, 0);
    });
  });


  test('a slow response from one API client does not block another client request', () async {
    final firstResponse = Completer<MoySkladTransportResponse>();
    final firstStarted = Completer<void>();
    final secondStarted = Completer<void>();
    var firstFinished = false;

    final firstApi = MoySkladApiClient(
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        if (!firstStarted.isCompleted) firstStarted.complete();
        final response = await firstResponse.future;
        firstFinished = true;
        return response;
      },
    );
    final secondApi = MoySkladApiClient(
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        if (!secondStarted.isCompleted) secondStarted.complete();
        return const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'application/json'},
          body: '{"rows":[]}',
        );
      },
    );

    final firstRequest = firstApi.checkConnection();
    await firstStarted.future.timeout(const Duration(seconds: 2));
    final secondRequest = secondApi.checkConnection();

    await secondStarted.future.timeout(const Duration(seconds: 3));
    expect(firstFinished, isFalse);

    firstResponse.complete(
      const MoySkladTransportResponse(
        statusCode: 200,
        headers: {'content-type': 'application/json'},
        body: '{"rows":[]}',
      ),
    );
    await Future.wait([firstRequest, secondRequest]);
    expect(firstFinished, isTrue);
  });

  test('creates a posted shipment with the requested document moment', () async {
    Map<String, dynamic>? capturedPayload;
    Uri? capturedUri;
    final api = MoySkladApiClient(
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        expect(method, 'POST');
        capturedUri = uri;
        capturedPayload = jsonDecode(body!) as Map<String, dynamic>;
        return const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'application/json'},
          body: '{"id":"demand-1","name":"00017","applicable":true}',
        );
      },
    );

    final result = await api.createPostedDemand(
      organizationId: 'org-1',
      counterpartyId: 'agent-1',
      storeId: 'store-1',
      moment: DateTime(2026, 11, 13, 9, 41, 52),
      lines: [
        {
          'productId': 'product-1',
          'quantity': 2,
          'price': 12500,
          'vat': 20,
          'vatEnabled': true,
        },
      ],
    );

    expect(capturedUri?.path, '/api/remap/1.2/entity/demand');
    expect(capturedPayload?['applicable'], isTrue);
    expect(capturedPayload?['moment'], '2026-11-13 09:41:00');
    expect(capturedPayload?['organization']['meta']['href'],
        contains('/entity/organization/org-1'));
    expect(capturedPayload?['agent']['meta']['href'],
        contains('/entity/counterparty/agent-1'));
    expect(capturedPayload?['store']['meta']['href'],
        contains('/entity/store/store-1'));
    expect(capturedPayload?['positions'], hasLength(1));
    expect(result['applicable'], isTrue);
  });


  test('externalCode lookup checks every page before binding a document', () async {
    final requestedOffsets = <String?>[];
    final api = MoySkladApiClient(
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        expect(method, 'GET');
        requestedOffsets.add(uri.queryParameters['offset']);
        if (uri.queryParameters['offset'] == '0') {
          final rows = List.generate(
            100,
            (index) => {
              'id': 'processing-$index',
              'externalCode': index == 0 ? 'duplicate-work-code' : 'unrelated-$index',
            },
          );
          return MoySkladTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({'rows': rows}),
          );
        }
        if (uri.queryParameters['offset'] == '100') {
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[{"id":"processing-duplicate","externalCode":"duplicate-work-code"}]}',
          );
        }
        throw StateError('Unexpected offset: ${uri.queryParameters['offset']}');
      },
    );
    await expectLater(
      api.findProcessingByExternalCode('duplicate-work-code'),
      throwsA(isA<FormatException>()),
    );
    expect(requestedOffsets, ['0', '100']);
  });

}