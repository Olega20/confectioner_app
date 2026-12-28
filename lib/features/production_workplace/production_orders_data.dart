class ProductionOrderPlan {
  const ProductionOrderPlan(this.id, this.name);
  final String id;
  final String name;
}

class ProductionOrderList {
  const ProductionOrderList(this.id, this.name, this.plans);
  final String id;
  final String name;
  final List<ProductionOrderPlan> plans;
}

class ProductionOrderPoint {
  const ProductionOrderPoint({
    required this.id,
    required this.name,
    required this.realName,
    required this.quantity,
    required this.draftQuantity,
    required this.unresolved,
    this.alternativeUnavailable = false,
  });
  final String id, name, realName;
  final double quantity, draftQuantity;
  final bool unresolved;
  final bool alternativeUnavailable;
}

class ProductionOrderProduct {
  const ProductionOrderProduct({
    required this.id,
    required this.name,
    required this.unit,
    required this.planNames,
    required this.points,
    required this.quantity,
    required this.draftQuantity,
  });
  final String id, name, unit;
  final List<String> planNames;
  final List<ProductionOrderPoint> points;
  final double quantity, draftQuantity;
}

String _text(Object? value) => value is String ? value.trim() : '';

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};

String _entityId(Object? value, {Set<String>? allowedTypes}) {
  final row = _map(value);
  final id = _text(row['id']);
  final meta = _map(row['meta']);
  final rawHref = _text(meta['href']);
  final validId = RegExp(r'^[A-Za-z0-9_-]+$');
  if (id.isNotEmpty && !validId.hasMatch(id)) return '';
  if (rawHref.isEmpty) return id.toLowerCase();
  final href = Uri.tryParse(rawHref);
  if (href == null ||
      href.scheme != 'https' ||
      href.host != 'api.moysklad.ru' ||
      href.pathSegments.length < 6 ||
      href.pathSegments.take(4).join('/') != 'api/remap/1.2/entity')
    return '';
  final fromHref = href.pathSegments.last;
  if (!validId.hasMatch(fromHref) ||
      (id.isNotEmpty && id.toLowerCase() != fromHref.toLowerCase()))
    return '';
  if (allowedTypes != null) {
    final pathType = href.pathSegments[4];
    final type = _text(meta['type']);
    if (href.pathSegments.length != 6 ||
        !(allowedTypes.contains(pathType) || pathType == 'assortment') ||
        (type.isNotEmpty && !allowedTypes.contains(type)))
      return '';
  }
  return fromHref.toLowerCase();
}

const _assortmentTypes = {
  'product',
  'variant',
  'bundle',
  'service',
  'consignment',
  'assortment',
};
const _partyTypes = {'counterparty', 'organization'};

String _normalizedName(String value) =>
    value.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

String _alternateName(Map<String, dynamic> entity) {
  final attributes = entity['attributes'];
  if (attributes is! List) return '';
  // Only accept the user's precise custom field, never an approximate match.
  final candidates = <String>{};
  for (final raw in attributes) {
    final attribute = _map(raw);
    if (_normalizedName(_text(attribute['name'])) ==
        'альтернативное наименование') {
      final value = _text(attribute['value']);
      if (value.isNotEmpty) candidates.add(value);
    }
  }
  return candidates.length == 1 ? candidates.first : '';
}

String _shortId(String id) => id.length > 8 ? id.substring(id.length - 8) : id;

class _PointSum {
  _PointSum(
    this.id,
    this.name,
    this.realName,
    this.unresolved,
    this.alternativeUnavailable,
  );
  final String id, name, realName;
  final bool unresolved;
  final bool alternativeUnavailable;
  double qty = 0, drafts = 0;
  ProductionOrderPoint freeze() => ProductionOrderPoint(
    id: id,
    name: name,
    realName: realName,
    quantity: qty,
    draftQuantity: drafts,
    unresolved: unresolved,
    alternativeUnavailable: alternativeUnavailable,
  );
}

class _ProductSum {
  _ProductSum(this.id, this.name, this.unit);
  final String id, name, unit;
  final plans = <String>[];
  final points = <String, _PointSum>{};
  double qty = 0, drafts = 0;
  ProductionOrderProduct freeze() => ProductionOrderProduct(
    id: id,
    name: name,
    unit: unit,
    planNames: List.unmodifiable(plans),
    quantity: qty,
    draftQuantity: drafts,
    points: points.values.map((p) => p.freeze()).toList()
      ..sort((a, b) {
        final named = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return named != 0 ? named : a.id.compareTo(b.id);
      }),
  );
}

/// Pure aggregator: only matching finished product identities count. A shared
/// finished product appearing in several recipes is not multiplied by plans.
class ProductionOrdersData {
  const ProductionOrdersData({
    required this.products,
    required this.unresolvedPlans,
    this.snapshotAt,
  });
  final List<ProductionOrderProduct> products;
  final List<String> unresolvedPlans;
  final DateTime? snapshotAt;

  static ProductionOrdersData aggregate({
    required List<ProductionOrderPlan> plans,
    required Map<String, List<Map<String, dynamic>>> outputsByPlan,
    required List<Map<String, dynamic>> shipments,
    DateTime? snapshotAt,
  }) {
    final sums = <String, _ProductSum>{};
    final unresolved = <String>[];
    for (final plan in plans) {
      final outputs = outputsByPlan[plan.id] ?? const [];
      var complete = outputs.isNotEmpty;
      for (final output in outputs) {
        final raw = output['assortment'] ?? output['product'];
        final assortment = _map(raw);
        final id = _entityId(raw, allowedTypes: _assortmentTypes);
        final name = _text(assortment['name']);
        if (id.isEmpty || name.isEmpty) {
          complete = false;
          continue;
        }
        final unit = _text(_map(assortment['uom'] ?? output['uom'])['name']);
        final item = sums.putIfAbsent(
          id,
          () => _ProductSum(id, name, unit.isEmpty ? 'ед.' : unit),
        );
        if (!item.plans.contains(plan.name)) item.plans.add(plan.name);
      }
      if (!complete) unresolved.add(plan.name.isEmpty ? plan.id : plan.name);
    }

    final seenDocuments = <String>{};
    for (final doc in shipments) {
      final docId = _entityId(doc);
      if (docId.isEmpty ||
          !seenDocuments.add(docId) ||
          doc['applicable'] is! bool ||
          doc['positions'] is! List) {
        throw const FormatException('Не удалось проверить состав отгрузок.');
      }
      final party = _map(doc['consignee'] ?? doc['agent']);
      final existingId = _entityId(party, allowedTypes: _partyTypes);
      // An inaccessible or malformed point stays tied to its source document.
      final id = existingId.isEmpty ? 'document:$docId' : existingId;
      final key = id;
      final real = _text(party['name']);
      final alternative = _alternateName(party);
      final missingName = real.isEmpty && alternative.isEmpty;
      final name = alternative.isNotEmpty
          ? alternative
          : real.isNotEmpty
          ? real
          : 'Точка недоступна (${_shortId(id)})';
      final draft = doc['applicable'] == false;
      final seenPositions = <String>{};
      for (final raw in doc['positions'] as List) {
        final position = _map(raw);
        final posId = _entityId(position);
        final productId = _entityId(
          position['assortment'],
          allowedTypes: _assortmentTypes,
        );
        final quantity = position['quantity'];
        if (posId.isEmpty ||
            !seenPositions.add(posId) ||
            productId.isEmpty ||
            quantity is! num ||
            !quantity.isFinite ||
            quantity < 0) {
          throw const FormatException(
            'Неполная или неоднозначная позиция отгрузки.',
          );
        }
        final sum = sums[productId];
        if (sum == null || quantity == 0) continue;
        // API quantity is the assortment quantity; pack is supplementary
        // metadata, not a second multiplier.
        final amount = quantity.toDouble();
        sum.qty += amount;
        if (draft) sum.drafts += amount;
        final point = sum.points.putIfAbsent(
          key,
          () => _PointSum(
            id,
            name,
            real,
            missingName || existingId.isEmpty,
            party['_ordersAlternativeUnavailable'] == true,
          ),
        );
        point.qty += amount;
        if (draft) point.drafts += amount;
      }
    }
    return ProductionOrdersData(
      products: sums.values.map((s) => s.freeze()).toList(),
      unresolvedPlans: unresolved,
      snapshotAt: snapshotAt,
    );
  }
}
