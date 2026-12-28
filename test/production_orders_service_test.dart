import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_orders_data.dart';
import 'package:confectioner_app/features/production_workplace/production_orders_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends MoySkladApiClient {
  int calls = 0, planCalls = 0;
  @override
  Future<List<Map<String, dynamic>>> getOrdersShipmentsForDay(
    DateTime day,
  ) async {
    calls++;
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>> getOrdersPlanProducts(
    String planId,
  ) async {
    planCalls++;
    return [
      {
        'id': 'output',
        'assortment': {
          'id': planId,
          'name': 'Товар',
          'uom': {'name': 'шт'},
        },
      },
    ];
  }
}

void main() {
  test('same day fetch reused briefly but refreshed when stale and timestamp reflects original fetch', () async {
    final api = _Api();
    var now = DateTime(2026, 12, 28, 8, 0);
    final service = ProductionOrdersService(api: api, now: () => now);
    final day = DateTime(2026, 12, 29);
    const group = ProductionOrderList('list', 'Список', [
      ProductionOrderPlan('p', 'Техкарта'),
    ]);
    final first = await service.getOrders(day, group, refresh: false);
    expect(first.snapshotAt, now);
    now = now.add(const Duration(seconds: 20));
    final same = await service.getOrders(day, group, refresh: false);
    expect(api.calls, 1);
    expect(api.planCalls, 1);
    expect(same.snapshotAt, first.snapshotAt);
    now = now.add(const Duration(minutes: 2));
    final fresh = await service.getOrders(day, group, refresh: false);
    expect(api.calls, 2);
    expect(fresh.snapshotAt, now);
  });
}
