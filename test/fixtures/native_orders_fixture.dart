// Developer-only Android QA fixture. Never uses the real MS server/token.
import 'dart:convert';

import 'package:confectioner_app/app_theme.dart';

import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_orders_page.dart';
import 'package:confectioner_app/features/production_workplace/production_orders_service.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:material_ui/material_ui.dart';

const cake = {
  'id': 'qa-cake',
  'name': 'Торт Медовик',
  'uom': {'name': 'шт'},
};
const sandwich = {
  'id': 'qa-sandwich',
  'name': 'Сэндвич с курицей',
  'uom': {'name': 'шт'},
};

Map<String, dynamic> page(List<Map<String, dynamic>> rows) => {
  'meta': {'size': rows.length, 'offset': 0},
  'rows': rows,
};
Map<String, dynamic> line(
  String id,
  Map<String, dynamic> assortment,
  num qty,
) => {'id': id, 'assortment': assortment, 'quantity': qty};
Map<String, dynamic> party(String id, String name, String alternative) => {
  'id': id,
  'name': name,
  'attributes': [
    {'name': 'Альтернативное наименование', 'value': alternative},
  ],
};

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final repository = ProductionWorkplaceRepository();
  await repository.saveSetting(
    'production_workplace_favorite_plan_ids',
    '["qa-plan-cake","qa-plan-sandwich"]',
  );
  await repository.saveSetting(
    'production_workplace_favorite_plan_cache',
    jsonEncode({
      'qa-plan-cake': {
        'plan': {'id': 'qa-plan-cake', 'name': 'Медовик'},
      },
      'qa-plan-sandwich': {
        'plan': {'id': 'qa-plan-sandwich', 'name': 'Сэндвич'},
      },
    }),
  );
  final templates = await repository.getTemplates(templateType: 'production');
  if (!templates.any((x) => x['name'] == 'QA Сэндвичи')) {
    await repository.saveTemplate(
      name: 'QA Сэндвичи',
      templateType: 'production',
      items: [
        {
          'moysklad_plan_id': 'qa-plan-sandwich',
          'moysklad_plan_name': 'Сэндвич',
          'item_name': 'Сэндвич',
        },
        {
          'moysklad_plan_id': 'qa-plan-cake',
          'moysklad_plan_name': 'Медовик',
          'item_name': 'Медовик',
        },
      ],
    );
  }
  final api = MoySkladApiClient(
    tokenReader: () async => 'synthetic-fixture-only',
    transport:
        ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          if (method != 'GET' || body != null)
            throw StateError('QA: unexpected write');
          Object payload;
          var code = 200;
          if (uri.path.endsWith('/entity/demand')) {
            final filter = uri.queryParameters['filter'] ?? '';
            if (!filter.contains('moment>=2026-12-29')) {
              payload = {
                'errors': [
                  {'error': 'QA 403'},
                ],
              };
              code = 403;
            } else {
              final buyer = party('qa-buyer', 'QA покупатель', 'QA покупатель');
              payload = page([
                {
                  'id': 'qa-demand-one',
                  'moment': '2026-12-29 08:00:00.000',
                  'applicable': true,
                  'agent': buyer,
                  'consignee': party(
                    'qa-point-one',
                    'Точка А',
                    'Кофейня Север',
                  ),
                  'positions': page([
                    line('qa-pos-one', sandwich, 12),
                    line('qa-pos-two', cake, 4),
                  ]),
                },
                {
                  'id': 'qa-demand-two',
                  'moment': '2026-12-29 09:00:00.000',
                  'applicable': false,
                  'agent': buyer,
                  'consignee': party('qa-point-two', 'Точка Б', 'Кофейня Юг'),
                  'positions': page([line('qa-pos-three', sandwich, 8)]),
                },
              ]);
            }
          } else if (uri.path.endsWith('/qa-plan-sandwich/products')) {
            payload = page([line('qa-output-one', sandwich, 1)]);
          } else if (uri.path.endsWith('/qa-plan-cake/products')) {
            payload = page([line('qa-output-two', cake, 1)]);
          } else {
            throw StateError('QA: unexpected endpoint ${uri.path}');
          }
          return MoySkladTransportResponse(
            statusCode: code,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode(payload),
          );
        },
  );
  final service = ProductionOrdersService(api: api, repository: repository);
  runApp(
    MaterialApp(
      theme: buildAppTheme(darkMode: false),
      darkTheme: buildAppTheme(darkMode: true),
      debugShowCheckedModeBanner: false,
      home: ProductionOrdersPage(
        now: () => DateTime(2026, 12, 28),
        loadLists: service.getLists,
        loadOrders: service.getOrders,
      ),
    ),
  );
}
