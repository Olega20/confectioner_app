part of 'moysklad_api_client.dart';

mixin MoySkladInventoryMixin on MoySkladApiClientAccessMixin {
  Future<Map<String, dynamic>> createInventoryForProducts({
    required String storeId,
    required String organizationId,
    required List<Map<String, dynamic>> products,
    Map<String, double> quantitiesByProductId = const {},
    String description = '',
  }) async {
    if (storeId.trim().isEmpty ||
        organizationId.trim().isEmpty ||
        products.isEmpty) {
      throw const MoySkladApiException(
        'Для создания инвентаризации нужны организация, склад и хотя бы один товар.',
      );
    }
    final organization = <String, dynamic>{
      'meta': {
        'href': '$MoySkladApiClient._baseUrl/entity/organization/$organizationId',
        'type': 'organization',
        'mediaType': 'application/json',
      },
    };
    final store = <String, dynamic>{
      'meta': {
        'href': '$MoySkladApiClient._baseUrl/entity/store/$storeId',
        'type': 'store',
        'mediaType': 'application/json',
      },
    };
    final created = await _request(
      '/entity/inventory',
      method: 'POST',
      requestBody: {
        'description': description,
        'applicable': false,
        'organization': organization,
        'store': store,
      },
    );
    final inventoryId =
        created['id']?.toString().trim() ??
        ((created['meta'] as Map?)?['href']?.toString().split('/').last ?? '');
    if (inventoryId.isEmpty) {
      throw const MoySkladApiException(
        'Инвентаризация создана, но API не вернул её идентификатор.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    for (final product in products) {
      final id = product['id']?.toString().trim() ?? '';
      final meta = product['meta'];
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productId = id.isNotEmpty
          ? id
          : (href
                    .split('/')
                    .where((part) => part.isNotEmpty)
                    .toList()
                    .isNotEmpty
                ? href.split('/').where((part) => part.isNotEmpty).toList().last
                : '');
      if (productId.isEmpty || !seenIds.add(productId)) continue;
      positions.add({
        'assortment': {
          'meta': {
            'href': href.isNotEmpty
                ? href
                : '$MoySkladApiClient._baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantitiesByProductId[productId] ?? 0,
      });
    }
    if (positions.isEmpty) {
      throw const MoySkladApiException(
        'Не удалось получить идентификаторы выбранных товаров.',
      );
    }
    try {
      final updated = await _request(
        '/entity/inventory/$inventoryId',
        method: 'PUT',
        requestBody: {'positions': positions},
      );
      return updated.isNotEmpty ? updated : created;
    } catch (error) {
      throw MoySkladApiException(
        'Документ ${created['name']?.toString() ?? 'без номера'} создан в МойСклад, но добавить позиции не удалось: $error',
      );
    }
  }

  Future<List<Map<String, dynamic>>> getInventories() async {
    // This screen displays only inventory number and ID, so do not expand
    // store relations. Without expand, request the API maximum page size and
    // use explicit offsets to avoid truncating the collection at 100 rows.
    const pageSize = 1000;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=created,desc',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

      for (final row in page) {
        final meta = row['meta'];
        final hrefId = meta is Map
            ? meta['href']?.toString().split('/').last ?? ''
            : '';
        final directId = row['id']?.toString().trim() ?? '';
        final id = directId.isNotEmpty ? directId : hrefId;
        if (id.isEmpty || seenIds.add(id)) {
          rows.add(row);
        }
      }

      offset += page.length;
      final collectionMeta = response['meta'];
      final total = collectionMeta is Map
          ? int.tryParse(collectionMeta['size']?.toString() ?? '')
          : null;
      if (page.isEmpty ||
          page.length < pageSize ||
          (total != null && offset >= total)) {
        break;
      }
    }
    return rows;
  }

  /// Returns the 20 most recently created inventory documents.
  /// Creation time, not the business moment, determines which documents appear.
  Future<List<Map<String, dynamic>>> getInventoriesForInventory2() async {
    final response = await _request(
      '/entity/inventory?limit=20&offset=0&order=created,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    rows.sort((a, b) {
      final aDate =
          DateTime.tryParse(a['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final bDate =
          DateTime.tryParse(b['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return rows;
  }

  /// Searches inventory documents by their exact number/name.
  /// API failures are allowed to propagate so the UI can display the real error.
  Future<List<Map<String, dynamic>>> searchInventoriesByNumber(
    String number,
  ) async {
    final query = number.trim();
    if (query.isEmpty) {
      throw const MoySkladApiException(
        'Введи номер инвентаризации для поиска.',
      );
    }
    final encodedNumber = Uri.encodeQueryComponent(query);
    final response = await _request(
      '/entity/inventory?filter=name=$encodedNumber&limit=100&order=moment,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where((row) => row['name']?.toString().trim() == query)
        .toList();
    return rows;
  }

  /// Fetch one inventory with its warehouse relation expanded. This is
  /// used when the list endpoint returned only a partial relation or no store.
  Future<Map<String, dynamic>> getInventory(String inventoryId) =>
      _request('/entity/inventory/$inventoryId?expand=store');

  Future<List<Map<String, dynamic>>> getInventoryPositions(
    String inventoryId,
  ) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom,slot,slot.zone',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      rows.addAll(page);
      if (page.length < pageSize) break;
      offset += page.length;
    }
    return rows;
  }

  Future<void> updateInventoryPosition({
    required String inventoryId,
    required String positionId,
    required double quantity,
  }) async {
    await _request(
      '/entity/inventory/$inventoryId/positions/$positionId',
      method: 'PUT',
      requestBody: {'quantity': quantity},
    );
  }

  Future<void> deleteInventoryPosition({
    required String inventoryId,
    required String positionId,
  }) async {
    await _request(
      '/entity/inventory/$inventoryId/positions/$positionId',
      method: 'DELETE',
    );
  }
}
