import 'dart:convert';

import '../moysklad/moysklad_api_client.dart';
import 'production_orders_data.dart';
import 'production_workplace_repository.dart';

/// Uses the existing lists/settings without changing any local records.
class ProductionOrdersService {
  ProductionOrdersService({
    MoySkladApiClient? api,
    ProductionWorkplaceRepository? repository,
    DateTime Function()? now,
  }) : _api = api ?? MoySkladApiClient(),
       _repository = repository ?? ProductionWorkplaceRepository(),
       _now = now ?? DateTime.now;

  final MoySkladApiClient _api;
  final ProductionWorkplaceRepository _repository;
  final DateTime Function() _now;
  // Memory only, scoped to this screen instance; no shipment data or names
  // are stored in backups. A refresh starts a new complete day snapshot.
  final _days =
      <DateTime, Future<({DateTime at, List<Map<String, dynamic>> rows})>>{};
  final _outputs = <String, Future<List<Map<String, dynamic>>>>{};

  String _text(Object? value) => value?.toString().trim() ?? '';

  Future<List<ProductionOrderList>> getLists() async {
    final groups = <ProductionOrderList>[];
    final templates = await _repository.getTemplates(
      templateType: 'production',
    );
    for (final template in templates) {
      final items = template['items'];
      if (items is! List) continue;
      final plans = <String, ProductionOrderPlan>{};
      for (final raw in items.whereType<Map>()) {
        final id = _text(raw['moysklad_plan_id']);
        if (id.isEmpty) continue;
        var name = _text(raw['moysklad_plan_name']);
        if (name.isEmpty) name = _text(raw['item_name']);
        plans.putIfAbsent(
          id,
          () => ProductionOrderPlan(id, name.isEmpty ? id : name),
        );
      }
      if (plans.isNotEmpty)
        groups.add(
          ProductionOrderList(
            'template:${template['id']}',
            _text(template['name']),
            plans.values.toList(),
          ),
        );
    }
    final rawFavorites = await _repository.loadSetting(
      'production_workplace_favorite_plan_ids',
    );
    final decoded = jsonDecode(rawFavorites ?? '[]');
    if (decoded is! List)
      throw const FormatException('Не удалось прочитать избранные техкарты.');
    final rawCache = await _repository.loadSetting(
      'production_workplace_favorite_plan_cache',
    );
    Map cache = {};
    try {
      final decodedCache = jsonDecode(rawCache ?? '{}');
      if (decodedCache is Map) cache = decodedCache;
    } catch (_) {
      // The exact saved IDs remain useful even when display names are missing.
    }
    final favorites = <ProductionOrderPlan>[];
    for (final id in decoded.map(_text).where((id) => id.isNotEmpty).toSet()) {
      final entry = cache[id];
      final plan = entry is Map ? entry['plan'] : null;
      final name = plan is Map ? _text(plan['name']) : '';
      favorites.add(
        ProductionOrderPlan(id, name.isEmpty ? 'Техкарта $id' : name),
      );
    }
    if (favorites.isNotEmpty)
      groups.add(
        ProductionOrderList('favorites', 'Избранные техкарты', favorites),
      );
    return groups;
  }

  Future<ProductionOrdersData> getOrders(
    DateTime date,
    ProductionOrderList list, {
    required bool refresh,
  }) async {
    final day = DateTime(date.year, date.month, date.day);
    if (refresh) {
      _days.clear();
      _outputs.clear();
    }
    Future<({DateTime at, List<Map<String, dynamic>> rows})>
    newSnapshot() async =>
        (rows: await _api.getOrdersShipmentsForDay(day), at: _now());
    var fetch = _days.putIfAbsent(day, newSnapshot);
    late ({DateTime at, List<Map<String, dynamic>> rows}) snapshot;
    try {
      snapshot = await fetch;
      final age = _now().difference(snapshot.at);
      if (age.isNegative || age >= const Duration(minutes: 1)) {
        if (identical(_days[day], fetch)) {
          _outputs.clear();
          _days[day] = newSnapshot();
        }
        fetch = _days[day] ?? _days.putIfAbsent(day, newSnapshot);
        snapshot = await fetch;
      }
    } catch (_) {
      if (identical(_days[day], fetch)) _days.remove(day);
      rethrow;
    }
    final outputRows = <String, List<Map<String, dynamic>>>{};
    // Sequential and on demand; the shared API client paces real requests.
    for (final plan in list.plans) {
      final pending = _outputs.putIfAbsent(
        plan.id,
        () => _api.getOrdersPlanProducts(plan.id),
      );
      try {
        outputRows[plan.id] = await pending;
      } catch (_) {
        if (identical(_outputs[plan.id], pending)) _outputs.remove(plan.id);
        // Missing output data is reported separately, never as 0.
      }
    }
    return ProductionOrdersData.aggregate(
      plans: list.plans,
      outputsByPlan: outputRows,
      shipments: snapshot.rows,
      snapshotAt: snapshot.at,
    );
  }
}
