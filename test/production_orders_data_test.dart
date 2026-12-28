import 'package:confectioner_app/features/production_workplace/production_orders_data.dart';
import 'package:flutter_test/flutter_test.dart';

const cake = {
  'id': 'cake',
  'name': 'Торт',
  'uom': {'name': 'шт'},
};
const cream = {
  'id': 'cream',
  'name': 'Крем',
  'uom': {'name': 'кг'},
};
Map<String, dynamic> output(String id, Map<String, dynamic> product) => {
  'id': id,
  'assortment': product,
};
Map<String, dynamic> item(String id, Map<String, dynamic> product, num qty) => {
  'id': id,
  'assortment': product,
  'quantity': qty,
};
Map<String, dynamic> party(String id, String name, [String? alternate]) => {
  'id': id,
  'name': name,
  if (alternate != null)
    'attributes': [
      {
        'name': 'Альтернативное наименование',
        'value': alternate,
        'type': 'string',
      },
    ],
};
Map<String, dynamic> doc(
  String id,
  List<Map<String, dynamic>> items, {
  required Map<String, dynamic> agent,
  Map<String, dynamic>? consignee,
  bool posted = true,
}) => {
  'id': id,
  'applicable': posted,
  'agent': agent,
  if (consignee != null) 'consignee': consignee,
  'positions': items,
};
void main() {
  test('same output in two recipes is one product; totals by consignee not by buyer or display label', () {
    final result = ProductionOrdersData.aggregate(
      plans: const [
        ProductionOrderPlan('p1', 'Техкарта 1'),
        ProductionOrderPlan('p2', 'Техкарта 2'),
      ],
      outputsByPlan: {
        'p1': [output('out1', cake), output('out2', cream)],
        'p2': [output('out3', cake)],
      },
      shipments: [
        doc(
          'd1',
          [item('l1', cake, 2)],
          agent: party('buyer', 'Покупатель'),
          consignee: party('a', 'Точка А', 'Название'),
        ),
        doc(
          'd2',
          [item('l2', cake, 3)],
          agent: party('buyer', 'Покупатель'),
          consignee: party('b', 'Точка Б', 'Название'),
          posted: false,
        ),
        doc('d3', [
          item('l3', cake, 4),
          item('l4', cream, 1.25),
        ], agent: party('other', 'Магазин', 'Без грузополучателя')),
        doc(
          'd4',
          [item('l5', cake, 5)],
          agent: party('buyer', 'Покупатель'),
          consignee: party('a', 'Точка А', 'Название'),
          posted: false,
        ),
      ],
    );
    expect(result.products, hasLength(2));
    final row = result.products.singleWhere((r) => r.id == 'cake');
    expect(row.quantity, 14);
    expect(row.draftQuantity, 8);
    expect(row.planNames, ['Техкарта 1', 'Техкарта 2']);
    expect(row.points, hasLength(3));
    expect(row.points.singleWhere((p) => p.id == 'a').quantity, 7);
    expect(row.points.singleWhere((p) => p.id == 'b').quantity, 3);
    expect(
      row.points.singleWhere((p) => p.id == 'other').name,
      'Без грузополучателя',
    );
    expect(row.points.singleWhere((p) => p.id == 'a').name, 'Название');
    expect(result.products.singleWhere((r) => r.id == 'cream').quantity, 1.25);
  });
  test(
    'quantity is base assortment amount, not multiplied by package metadata',
    () {
      final row = ProductionOrdersData.aggregate(
        plans: const [ProductionOrderPlan('p1', 'Техкарта')],
        outputsByPlan: {
          'p1': [output('out1', cake)],
        },
        shipments: [
          doc('d1', [
            {
              ...item('l1', cake, 12),
              'pack': {'quantity': 12},
            },
          ], agent: party('buyer', 'Магазин')),
        ],
      ).products.single;
      expect(row.quantity, 12);
    },
  );
  test('only actual output identity, no same-name matching or reserve', () {
    final row = ProductionOrdersData.aggregate(
      plans: const [ProductionOrderPlan('p1', 'Техкарта')],
      outputsByPlan: {
        'p1': [output('out1', cake)],
      },
      shipments: [
        doc('d1', [
          item('l1', {...cake, 'id': 'other-cake'}, 88),
        ], agent: party('buyer', 'Магазин')),
      ],
    ).products.single;
    expect(row.quantity, 0); // confirmed complete snapshot
  });
  test(
    'unresolved plan outputs are reported, not represented with quantity zero',
    () {
      final result = ProductionOrdersData.aggregate(
        plans: const [ProductionOrderPlan('p1', 'Нет данных')],
        outputsByPlan: {},
        shipments: [],
      );
      expect(result.products, isEmpty);
      expect(result.unresolvedPlans, ['Нет данных']);
    },
  );
  test('consignee metadata without name must remain distinct and not fallback to buyer', () {
    final row = ProductionOrdersData.aggregate(
      plans: const [ProductionOrderPlan('p1', 'Техкарта')],
      outputsByPlan: {
        'p1': [output('out1', cake)],
      },
      shipments: [
        doc(
          'd1',
          [item('l1', cake, 2)],
          agent: party('buyer', 'Магазин'),
          consignee: {
            'meta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/counterparty/destination',
            },
          },
        ),
      ],
    ).products.single;
    expect(row.points.single.id, 'destination');
    expect(row.points.single.name, isNot('Магазин'));
    expect(row.points.single.unresolved, isTrue);
  });
  test('conflicting output ID and metadata cannot become a confirmed zero', () {
    final result = ProductionOrdersData.aggregate(
      plans: const [ProductionOrderPlan('p1', 'Техкарта')],
      outputsByPlan: {
        'p1': [
          output('out', {
            ...cake,
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/product/other',
              'type': 'product',
            },
          }),
        ],
      },
      shipments: [],
    );
    expect(result.products, isEmpty);
    expect(result.unresolvedPlans, ['Техкарта']);
  });
  test('matching assortment ID with invalid external metadata fails', () {
    expect(
      () => ProductionOrdersData.aggregate(
        plans: const [ProductionOrderPlan('p1', 'Техкарта')],
        outputsByPlan: {
          'p1': [output('out', cake)],
        },
        shipments: [
          doc('d1', [
            item('l1', {
              ...cake,
              'meta': {'href': 'https://example.com/product/cake'},
            }, 4),
          ], agent: party('buyer', 'Магазин')),
        ],
      ),
      throwsFormatException,
    );
  });
  test('same actual point ID aggregates when one reference contains type metadata', () {
    final row = ProductionOrdersData.aggregate(
      plans: const [ProductionOrderPlan('p1', 'Техкарта')],
      outputsByPlan: {
        'p1': [output('out', cake)],
      },
      shipments: [
        doc('d1', [item('l1', cake, 2)], agent: party('a', 'Точка')),
        doc(
          'd2',
          [item('l2', cake, 3)],
          agent: {
            ...party('a', 'Точка'),
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/counterparty/a',
              'type': 'counterparty',
            },
          },
        ),
      ],
    ).products.single;
    expect(row.points, hasLength(1));
    expect(row.points.single.quantity, 5);
  });
  test(
    'known real name with denied alternate-name lookup remains clearly marked',
    () {
      final row = ProductionOrdersData.aggregate(
        plans: const [ProductionOrderPlan('p1', 'Техкарта')],
        outputsByPlan: {
          'p1': [output('out', cake)],
        },
        shipments: [
          doc(
            'd1',
            [item('l1', cake, 2)],
            agent: {
              ...party('buyer', 'Магазин'),
              '_ordersAlternativeUnavailable': true,
            },
          ),
        ],
      ).products.single;
      expect(row.points.single.name, 'Магазин');
      expect(row.points.single.alternativeUnavailable, isTrue);
    },
  );
}
