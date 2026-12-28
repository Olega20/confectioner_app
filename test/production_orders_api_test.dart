import 'dart:convert';

import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> page(List<Map<String, dynamic>> rows, int size) => {
  'meta': {'size': size},
  'rows': rows,
};
Map<String, dynamic> line(String id, String product, num qty) => {
  'id': id,
  'assortment': {
    'id': product,
    'name': 'Cake',
    'uom': {'name': 'шт'},
  },
  'quantity': qty,
};
Map<String, dynamic> shipment(
  String id,
  Object positions, {
  bool applicable = true,
}) => {
  'id': id,
  'moment': '2026-12-29 05:42:00.000',
  'name': id,
  'applicable': applicable,
  'agent': {'id': 'agent-one', 'name': 'Shop'},
  'positions': positions,
};

MoySkladApiClient apiWith(
  Future<MoySkladTransportResponse> Function(Uri) respond,
) => MoySkladApiClient(
  tokenReader: () async => 'synthetic-only',
  transport:
      ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async {
        expect(method, 'GET');
        expect(body, isNull);
        return respond(uri);
      },
);
MoySkladTransportResponse response(Object body, [int code = 200]) =>
    MoySkladTransportResponse(
      statusCode: code,
      headers: const {'content-type': 'application/json'},
      body: jsonEncode(body),
    );

void main() {
  test(
    'selected day and all demands, partial child rows fetched once',
    () async {
      final requests = <Uri>[];
      final api = apiWith((uri) async {
        requests.add(uri);
        if (uri.path.endsWith('/entity/demand')) {
          expect(
            uri.queryParameters['filter'],
            'moment>=2026-12-29 00:00:00;moment<2026-12-30 00:00:00;isDeleted=false',
          );
          expect(uri.queryParameters['limit'], '100');
          expect(uri.queryParameters['expand'], contains('consignee'));
          expect(uri.queryParameters['filter'], isNot(contains('applicable')));
          final offset = uri.queryParameters['offset'];
          if (offset == '0')
            return response(
              page([
                shipment(
                  'ship-one',
                  page([line('p1', 'x', 2)], 2),
                  applicable: false,
                ),
              ], 2),
            );
          expect(offset, '1');
          return response(
            page([
              shipment('ship-two', page([line('p3', 'y', 1)], 1)),
            ], 2),
          );
        }
        expect(uri.path, endsWith('/entity/demand/ship-one/positions'));
        if (uri.queryParameters['offset'] == '0') {
          return response(page([line('p1', 'x', 2)], 2));
        }
        return response(page([line('p2', 'x', 3)], 2));
      });
      final result = await api.getOrdersShipmentsForDay(DateTime(2026, 12, 29));
      expect(result, hasLength(2));
      expect(result.first['applicable'], isFalse);
      expect((result.first['positions'] as List).map((e) => e['id']), [
        'p1',
        'p2',
      ]);
      expect(requests, hasLength(4));
    },
  );
  test('malformed demand response is not a confirmed empty day', () async {
    final api = apiWith((uri) async => response({}));
    await expectLater(
      api.getOrdersShipmentsForDay(DateTime(2026, 12, 29)),
      throwsA(isA<MoySkladApiException>()),
    );
  });
  test('shipments denied: explicitly propagates 403', () async {
    final api = apiWith(
      (uri) async => response({
        'errors': [
          {'error': 'Forbidden'},
        ],
      }, 403),
    );
    await expectLater(
      api.getOrdersShipmentsForDay(DateTime(2026, 12, 29)),
      throwsA(
        isA<MoySkladApiException>().having(
          (e) => e.statusCode,
          'statusCode',
          403,
        ),
      ),
    );
  });
  test(
    'duplicate document in a moving result fails instead of double counting',
    () async {
      final api = apiWith(
        (uri) async => response(page([shipment('duplicate', page([], 0))], 2)),
      );
      await expectLater(
        api.getOrdersShipmentsForDay(DateTime(2026, 12, 29)),
        throwsA(isA<MoySkladApiException>()),
      );
    },
  );
  test('unexpected date is rejected', () async {
    final api = apiWith(
      (uri) async => response(
        page([
          {
            ...shipment('wrong', page([], 0)),
            'moment': '2026-12-30 00:00:00.000',
          },
        ], 1),
      ),
    );
    await expectLater(
      api.getOrdersShipmentsForDay(DateTime(2026, 12, 29)),
      throwsA(isA<MoySkladApiException>()),
    );
  });
  test('strict plan products uses live read and no unknown zero', () async {
    final api = apiWith((uri) async {
      expect(uri.path, endsWith('/entity/processingplan/plan-one/products'));
      return response(page([line('p', 'cake', 1)], 1));
    });
    expect(await api.getOrdersPlanProducts('plan-one'), hasLength(1));
  });
  test('recipient metadata is resolved only by exact same-service ID and denied lookup preserves point', () async {
    final requests = <Uri>[];
    final api = apiWith((uri) async {
      requests.add(uri);
      if (uri.path.endsWith('/entity/counterparty/dest')) {
        return response({
          'errors': [
            {'error': 'Forbidden'},
          ],
        }, 403);
      }
      final party = {
        'meta': {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/counterparty/dest',
          'type': 'counterparty',
        },
      };
      return response(
        page([
          {
            ...shipment('s1', page([line('p1', 'cake', 2)], 1)),
            'consignee': party,
          },
          {
            ...shipment('s2', page([line('p2', 'cake', 3)], 1)),
            'consignee': party,
          },
        ], 2),
      );
    });
    final result = await api.getOrdersShipmentsForDay(DateTime(2026, 12, 29));
    expect(result, hasLength(2));
    expect(requests, hasLength(2));
    expect((result[0]['consignee'] as Map)['meta'], isNotNull);
  });
  test(
    'expanded party lacking custom attributes is resolved by one exact GET',
    () async {
      final requests = <Uri>[];
      final api = apiWith((uri) async {
        requests.add(uri);
        final meta = {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/counterparty/dest',
          'type': 'counterparty',
        };
        if (uri.path.endsWith('/counterparty/dest'))
          return response({
            'id': 'dest',
            'name': 'Точка',
            'meta': meta,
            'attributes': [
              {'name': 'Альтернативное наименование', 'value': 'Альт'},
            ],
          });
        return response(
          page([
            {
              ...shipment('s1', page([line('p1', 'cake', 2)], 1)),
              'consignee': {'id': 'dest', 'name': 'Точка', 'meta': meta},
            },
            {
              ...shipment('s2', page([line('p2', 'cake', 3)], 1)),
              'consignee': {'id': 'dest', 'name': 'Точка', 'meta': meta},
            },
          ], 2),
        );
      });
      final result = await api.getOrdersShipmentsForDay(DateTime(2026, 12, 29));
      expect(requests, hasLength(2));
      for (final d in result) {
        expect((d['consignee'] as Map)['attributes'], isA<List>());
      }
    },
  );
  test('restored nondeleted shipment counts even with a historical deleted timestamp', () async {
    final api = apiWith((uri) async {
      expect(uri.queryParameters['filter'], contains('isDeleted=false'));
      return response(
        page([
          {
            ...shipment('restored', page([line('p1', 'cake', 2)], 1)),
            'deleted': '2026-12-28 09:00:00.000',
          },
        ], 1),
      );
    });
    final result = await api.getOrdersShipmentsForDay(DateTime(2026, 12, 29));
    expect(result, hasLength(1));
  });
}
