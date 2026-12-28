part of 'moysklad_api_client.dart';

/// Read-only snapshot for production demand. The normal catalogue helper may
/// fall back to stale data; this report must never turn a failed read into zero.
mixin MoySkladOrdersMixin on MoySkladApiClientAccessMixin {
  static const _ordersExpand =
      'agent,consignee,positions,positions.assortment,positions.assortment.uom';

  String _ordersId(Object? value) {
    final id = value?.toString() ?? '';
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const MoySkladApiException('Некорректный идентификатор заявки.');
    }
    return id;
  }

  String _ordersDay(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  List<Map<String, dynamic>> _ordersRows(Object? value) {
    if (value is! List || value.any((e) => e is! Map)) {
      throw const MoySkladApiException('Неполный ответ МойСклад по заявкам.');
    }
    return value.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  int? _ordersSize(Object? value) {
    if (value is! Map || value['size'] is! int) return null;
    final size = value['size'] as int;
    return size >= 0 ? size : null;
  }

  void _ordersUnique(List<Map<String, dynamic>> rows) {
    final ids = <String>{};
    for (final row in rows) {
      if (!ids.add(_ordersId(row['id']))) {
        throw const MoySkladApiException(
          'Ответ МойСклад содержит повторные данные. Обновите заявки.',
        );
      }
    }
  }

  Future<List<Map<String, dynamic>>> _getOrdersPages(
    String path,
    Map<String, String> parameters,
  ) async {
    final rows = <Map<String, dynamic>>[];
    final ids = <String>{};
    int? expected;
    // Defensive cap: never loop indefinitely on an inconsistent response.
    for (var page = 0; page < 1000; page++) {
      final query = Uri(
        queryParameters: {
          ...parameters,
          'limit': '100',
          'offset': '${rows.length}',
        },
      ).query;
      final response = await _request('$path?$query');
      final size = _ordersSize(response['meta']);
      final next = _ordersRows(response['rows']);
      if (size == null ||
          (expected != null && size != expected) ||
          rows.length + next.length > size ||
          next.length > 100) {
        throw const MoySkladApiException(
          'Список МойСклад изменился или неполон. Обновите заявки.',
        );
      }
      expected = size;
      final meta = response['meta'] as Map;
      if (meta['offset'] != null && meta['offset'] != rows.length) {
        throw const MoySkladApiException('Нарушена пагинация заявок.');
      }
      for (final row in next) {
        if (!ids.add(_ordersId(row['id']))) {
          throw const MoySkladApiException(
            'Повторные данные МойСклад. Обновите заявки.',
          );
        }
      }
      rows.addAll(next);
      if (rows.length == expected) return rows;
      if (next.isEmpty) break;
    }
    throw const MoySkladApiException('Не все заявки загружены.');
  }

  Future<Map<String, dynamic>> _ordersRecipient(
    Map<String, dynamic> party,
    Map<String, Map<String, dynamic>> cached,
  ) async {
    // Most demand responses already contain the expanded party. Only resolve
    // metadata-only references; no broad counterparty catalogue downloads.
    if (party['attributes'] is List &&
        party['name'] is String &&
        (party['name'] as String).trim().isNotEmpty) {
      return party;
    }
    final meta = party['meta'];
    if (meta is! Map) return party;
    final href = Uri.tryParse(meta['href']?.toString() ?? '');
    if (href == null ||
        href.scheme != 'https' ||
        href.host != 'api.moysklad.ru' ||
        href.pathSegments.length != 6 ||
        href.pathSegments.take(4).join('/') != 'api/remap/1.2/entity') {
      return party;
    }
    final type = href.pathSegments[4];
    if (type != 'counterparty' && type != 'organization') return party;
    final id = _ordersId(href.pathSegments.last);
    if (party['id'] != null && party['id'] != id) return party;
    final key = '$type/$id';
    if (cached.containsKey(key)) return cached[key]!;
    try {
      final result = await _request('/entity/$key');
      if (result['id'] != id) {
        throw const MoySkladApiException('Не совпал идентификатор точки.');
      }
      return cached[key] = {...party, ...result};
    } on MoySkladApiException catch (error) {
      if (error.statusCode != 403 && error.statusCode != 404) rethrow;
      // Preserve the actual point identity and explicitly report unavailable
      // name, rather than silently collapsing it into the buyer.
      return cached[key] = {...party, '_ordersAlternativeUnavailable': true};
    }
  }

  /// All existing shipments for a calendar day, including drafts. Neither
  /// buyer orders nor reservations are requested; only demand entries count.
  Future<List<Map<String, dynamic>>> getOrdersShipmentsForDay(
    DateTime date,
  ) async {
    final start = DateTime(date.year, date.month, date.day);
    final next = DateTime(date.year, date.month, date.day + 1);
    final day = _ordersDay(start);
    final rows = await _getOrdersPages('/entity/demand', {
      'filter':
          'moment>=$day 00:00:00;moment<${_ordersDay(next)} 00:00:00;isDeleted=false',
      'order': 'moment,asc',
      'expand': _ordersExpand,
    });
    final result = <Map<String, dynamic>>[];
    final parties = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final moment = row['moment'];
      if (moment is! String ||
          !moment.startsWith('$day ') ||
          DateTime.tryParse(moment) == null ||
          row['applicable'] is! bool) {
        throw const MoySkladApiException(
          'Не удалось проверить дату или статус отгрузки.',
        );
      }
      if (row['isDeleted'] == true) {
        throw const MoySkladApiException(
          'Ответ содержит удалённую отгрузку. Обновите заявки.',
        );
      }
      final id = _ordersId(row['id']);
      final raw = row['positions'];
      List<Map<String, dynamic>>? positions;
      if (raw is Map && raw['rows'] is List) {
        final expanded = _ordersRows(raw['rows']);
        if (_ordersSize(raw['meta']) == expanded.length) {
          _ordersUnique(expanded);
          positions = expanded;
        }
      }
      positions ??= await _getOrdersPages('/entity/demand/$id/positions', {
        'expand': 'assortment,assortment.uom',
      });
      // Validate every line before accepting the snapshot.
      for (final position in positions) {
        final qty = position['quantity'];
        if (position['assortment'] is! Map ||
            qty is! num ||
            !qty.isFinite ||
            qty < 0) {
          throw const MoySkladApiException(
            'Не удалось проверить позицию отгрузки.',
          );
        }
      }
      final partyField = row['consignee'] != null ? 'consignee' : 'agent';
      final party = row[partyField];
      final resolved = party is Map
          ? await _ordersRecipient(Map<String, dynamic>.from(party), parties)
          : party;
      result.add({...row, 'positions': positions, partyField: resolved});
    }
    return result;
  }

  /// Fresh complete product outputs; unknown mappings are not counted as zero.
  Future<List<Map<String, dynamic>>> getOrdersPlanProducts(String planId) =>
      _getOrdersPages('/entity/processingplan/${_ordersId(planId)}/products', {
        'expand': 'assortment,assortment.uom',
      });
}
