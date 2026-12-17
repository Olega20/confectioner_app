part of 'moysklad_api_client.dart';

mixin MoySkladWarehouseDocumentsMixin on MoySkladApiClientAccessMixin {
  Future<Map<String, dynamic>> createDraftSlotBalanceDocument({
    required Map<String, dynamic> store,
    required List<Map<String, dynamic>> lines,
    required bool writeOff,
  }) async {
    final storeId = store['id']?.toString() ?? '';
    if (storeId.isEmpty || lines.isEmpty) {
      throw const MoySkladApiException(
        'Не удалось подготовить документ обнуления: нет склада или позиций.',
      );
    }
    final storeMeta = store['meta'] is Map
        ? Map<String, dynamic>.from(store['meta'] as Map)
        : <String, dynamic>{
            'href': '$MoySkladApiClient._baseUrl/entity/store/$storeId',
            'type': 'store',
            'mediaType': 'application/json',
          };
    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final assortmentHref = line['assortmentHref']?.toString() ?? '';
      final assortmentType = line['assortmentType']?.toString() ?? '';
      final slotHref = line['slotHref']?.toString() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      if (assortmentHref.isEmpty || assortmentType.isEmpty || quantity <= 0) {
        throw const MoySkladApiException(
          'В документе обнуления должны быть номенклатура и положительное количество.',
        );
      }
      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': assortmentHref,
            'type': assortmentType,
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
      };
      if (slotHref.isNotEmpty) {
        position['slot'] = {
          'meta': {
            'href': slotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      positions.add(position);
    }

    final entity = writeOff ? 'loss' : 'enter';
    final organization = await _requireDefaultOrganizationMeta();
    final payload = <String, dynamic>{
      'description': writeOff
          ? 'Черновик приложения «Рабочее место кондитера» для обнуления положительных остатков по складу и ячейкам. Проверь позиции и проведи вручную.'
          : 'Черновик приложения «Рабочее место кондитера» для обнуления отрицательных остатков по складу и ячейкам. Проверь позиции и проведи вручную.',
      'applicable': false,
      'store': {'meta': storeMeta},
      'positions': positions,
    };
    payload['organization'] = organization;
    return _request('/entity/$entity', method: 'POST', requestBody: payload);
  }

  Future<Map<String, dynamic>> createDraftSlotPlacementMove({
    required Map<String, dynamic> store,
    required List<Map<String, dynamic>> lines,
    String nameSuffix = 'первичное размещение',
  }) async {
    final storeId = store['id']?.toString() ?? '';
    if (storeId.isEmpty || lines.isEmpty) {
      throw const MoySkladApiException(
        'Не удалось подготовить документ: нет склада или позиций.',
      );
    }

    final storeMeta = store['meta'] is Map
        ? Map<String, dynamic>.from(store['meta'] as Map)
        : <String, dynamic>{
            'href': '$MoySkladApiClient._baseUrl/entity/store/$storeId',
            'type': 'store',
            'mediaType': 'application/json',
          };
    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final assortmentHref = line['assortmentHref']?.toString() ?? '';
      final assortmentType = line['assortmentType']?.toString() ?? '';
      final slotHref = line['slotHref']?.toString() ?? '';
      final sourceSlotHref = line['sourceSlotHref']?.toString() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      final hasTargetSlot = slotHref.isNotEmpty;
      final hasSourceSlot = sourceSlotHref.isNotEmpty;
      if (assortmentHref.isEmpty ||
          assortmentType.isEmpty ||
          quantity <= 0 ||
          hasTargetSlot == hasSourceSlot) {
        throw const MoySkladApiException(
          'В перемещении должна быть номенклатура, положительное количество и ровно одна ячейка-источник или ячейка-приёмник.',
        );
      }

      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': assortmentHref,
            'type': assortmentType,
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
      };
      if (hasTargetSlot) {
        position['targetSlot'] = {
          'meta': {
            'href': slotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      if (hasSourceSlot) {
        position['sourceSlot'] = {
          'meta': {
            'href': sourceSlotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      positions.add(position);
    }

    final isCorrection = nameSuffix.toLowerCase().contains('отрицательных');
    final description = isCorrection
        ? 'Корректирующий черновик приложения «Рабочее место кондитера»: перемещение из выбранных ячеек на склад без ячейки для обнуления отрицательных неразмещённых остатков. Проверь строки и проведи вручную.'
        : 'Черновик создан приложением «Рабочее место кондитера» для размещения существующих положительных остатков по ячейкам. Проверь документ и проведи вручную только если состав и количества верны.';
    final organization = await _requireDefaultOrganizationMeta();
    final response = await _request(
      '/entity/move',
      method: 'POST',
      requestBody: {
        'description': description,
        'applicable': false,
        'organization': organization,
        'sourceStore': {'meta': storeMeta},
        'targetStore': {'meta': storeMeta},
        'positions': positions,
      },
    );
    return response;
  }

  /// Posted shipments belonging to the selected employee counterparty.
  /// Positions are loaded with assortment and unit details for the history view.
  Future<List<Map<String, dynamic>>> getDemandsForCounterparty(
    String counterpartyId,
  ) async {
    final id = counterpartyId.trim();
    if (id.isEmpty) {
      throw const MoySkladApiException('Не выбран контрагент по умолчанию.');
    }
    final agentHref = '$MoySkladApiClient._baseUrl/entity/counterparty/$id';
    final filter = Uri.encodeQueryComponent('agent=$agentHref;applicable=true');
    return _getRows(
      '/entity/demand?filter=$filter&order=moment,desc&expand=agent,store',
      pageSize: 100,
    );
  }

  Future<List<Map<String, dynamic>>> getDemandPositions(String demandId) =>
      _getRows(
        '/entity/demand/$demandId/positions?expand=assortment,assortment.uom',
        pageSize: 100,
      );

  /// Creates a shipment for products selected by a workplace employee and
  /// guarantees that the returned document is posted before reporting success.
  ///
  /// MoySklad stores document moment with minute precision in MSK.
  Future<Map<String, dynamic>> createPostedDemand({
    required String organizationId,
    required String counterpartyId,
    required String storeId,
    required List<Map<String, dynamic>> lines,
    DateTime? moment,
  }) async {
    if (organizationId.trim().isEmpty ||
        counterpartyId.trim().isEmpty ||
        storeId.trim().isEmpty ||
        lines.isEmpty) {
      throw const MoySkladApiException(
        'Для отгрузки нужны организация, контрагент, склад и хотя бы один товар.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final productId = line['productId']?.toString().trim() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      final price = (line['price'] as num?)?.round() ?? 0;
      final rawVat = line['vat'];
      final vat = rawVat is num
          ? rawVat.round()
          : double.tryParse(rawVat?.toString() ?? '')?.round() ?? 0;
      if (productId.isEmpty || quantity <= 0 || price < 0) {
        throw const MoySkladApiException(
          'Проверь товары, количество и цену в отгрузке.',
        );
      }
      positions.add({
        'assortment': {
          'meta': {
            'href': '$MoySkladApiClient._baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
        'price': price,
        'discount': 0,
        'vat': vat,
        'vatEnabled': line['vatEnabled'] == true,
      });
    }

    final documentMoment = moment ?? DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final momentValue =
        '${documentMoment.year}-${two(documentMoment.month)}-${two(documentMoment.day)} '
        '${two(documentMoment.hour)}:${two(documentMoment.minute)}:00';

    final created = await _request(
      '/entity/demand',
      method: 'POST',
      requestBody: {
        'description': 'Отгрузка создана сотрудником через рабочее место цеха.',
        'moment': momentValue,
        'applicable': true,
        'organization': {
          'meta': {
            'href': '$MoySkladApiClient._baseUrl/entity/organization/$organizationId',
            'type': 'organization',
            'mediaType': 'application/json',
          },
        },
        'agent': {
          'meta': {
            'href': '$MoySkladApiClient._baseUrl/entity/counterparty/$counterpartyId',
            'type': 'counterparty',
            'mediaType': 'application/json',
          },
        },
        'store': {
          'meta': {
            'href': '$MoySkladApiClient._baseUrl/entity/store/$storeId',
            'type': 'store',
            'mediaType': 'application/json',
          },
        },
        'positions': positions,
      },
    );

    final demandId =
        created['id']?.toString().trim() ??
        ((created['meta'] as Map?)?['href']?.toString().split('/').last ?? '');
    if (demandId.isEmpty) {
      throw const MoySkladApiException(
        'МойСклад принял создание отгрузки, но не вернул её идентификатор. '
        'Проверь историю перед повторной отправкой, чтобы не создать дубль.',
      );
    }

    var confirmed = created;
    if (confirmed['applicable'] != true) {
      await _request('/entity/demand/$demandId/applicable', method: 'POST');
      confirmed = await _request('/entity/demand/$demandId');
    }
    if (confirmed['applicable'] != true) {
      throw MoySkladApiException(
        'Отгрузка $demandId создана, но МойСклад не подтвердил её проведение. '
        'Проверь документ в МойСклад; не отправляй его повторно.',
      );
    }
    return confirmed;
  }

  /// Creates an unposted inventory document and adds the selected products.
  /// Quantities start at zero so the user must enter actual counts in the app.
}
