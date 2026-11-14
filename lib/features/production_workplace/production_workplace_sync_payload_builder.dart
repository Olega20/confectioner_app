/// Builds MoySklad payloads independently from sync orchestration.
class ProductionWorkplaceSyncPayloadBuilder {
  static const _baseUrl = 'https://api.moysklad.ru/api/remap/1.2';

  static String _text(Object? value) => value?.toString().trim() ?? '';

  static Map<String, dynamic> _meta({
    required String entityType,
    required String id,
  }) {
    return {
      'meta': {
        'href': '$_baseUrl/entity/$entityType/$id',
        'type': entityType,
        'mediaType': 'application/json',
      },
    };
  }

  /// Captures the immutable remote identity and quantity for a newly saved
  /// write-off item. Sync compares the live row against this snapshot before
  /// building or mutating any MoySklad document.
  static Map<String, dynamic> buildWriteoffSnapshot({
    required Map<String, dynamic> item,
    required Map<String, dynamic> config,
    required String defaultOrganizationId,
  }) {
    final payload = _buildWriteoffPayload(
      item: item,
      config: config,
      defaultOrganizationId: defaultOrganizationId,
      externalCode: 'writeoff-snapshot',
      employeeName: '',
      employeeRole: '',
      workDate: '',
    );
    final position = (payload['positions'] as List).single as Map;
    final storeMeta = (payload['store'] as Map)['meta'] as Map;
    final assortmentMeta = (position['assortment'] as Map)['meta'] as Map;
    final organizationMeta = (payload['organization'] as Map?)?['meta'] as Map?;
    return {
      'version': 1,
      'storeHref': storeMeta['href']?.toString() ?? '',
      'organizationHref': organizationMeta?['href']?.toString() ?? '',
      'assortmentHref': assortmentMeta['href']?.toString() ?? '',
      'quantity': position['quantity'],
    };
  }

  static Map<String, dynamic> build({
    required Map<String, dynamic> item,
    required Map<String, dynamic> config,
    required String defaultOrganizationId,
    required String itemType,
    required String externalCode,
    required String employeeName,
    required String employeeRole,
    required String workDate,
  }) {
    if (itemType == 'writeoff') {
      return _buildWriteoffPayload(
        item: item,
        config: config,
        defaultOrganizationId: defaultOrganizationId,
        externalCode: externalCode,
        employeeName: employeeName,
        employeeRole: employeeRole,
        workDate: workDate,
      );
    }
    return _buildProductionPayload(
      item: item,
      config: config,
      defaultOrganizationId: defaultOrganizationId,
      itemType: itemType,
      externalCode: externalCode,
      employeeName: employeeName,
      employeeRole: employeeRole,
      workDate: workDate,
    );
  }

  static Map<String, dynamic> _buildWriteoffPayload({
    required Map<String, dynamic> item,
    required Map<String, dynamic> config,
    required String defaultOrganizationId,
    required String externalCode,
    required String employeeName,
    required String employeeRole,
    required String workDate,
  }) {
    final quantity = _moySkladQuantity(item, config);
    final comment = _employeeComment(employeeName, employeeRole);
    final organizationId = _configuredOrganizationId(
      config,
      defaultOrganizationId,
    );
    final payload = _baseDocumentPayload(
      externalCode: externalCode,
      comment: comment,
      workDate: workDate,
    );
    if (organizationId.isNotEmpty) {
      payload['organization'] =
          _meta(entityType: 'organization', id: organizationId);
    }

    final storeId = _text(config['productsStoreId']);
    if (storeId.isEmpty) {
      throw const FormatException(
        'Для списания выбери склад в настройках шаблона.',
      );
    }
    final rawMeta = config['sourceMeta'];
    final assortmentMeta = rawMeta is Map
        ? Map<String, dynamic>.from(rawMeta)
        : _meta(
            entityType: 'product',
            id: _text(item['moysklad_plan_id']),
          )['meta'];
    payload['store'] = _meta(entityType: 'store', id: storeId);
    payload['positions'] = [
      {
        'assortment': {'meta': assortmentMeta},
        'quantity': quantity,
        'reason': comment,
      },
    ];
    return payload;
  }

  static Map<String, dynamic> _buildProductionPayload({
    required Map<String, dynamic> item,
    required Map<String, dynamic> config,
    required String defaultOrganizationId,
    required String itemType,
    required String externalCode,
    required String employeeName,
    required String employeeRole,
    required String workDate,
  }) {
    final quantity = _moySkladQuantity(item, config);
    final comment = _employeeComment(employeeName, employeeRole);
    final organizationId = _configuredOrganizationId(
      config,
      defaultOrganizationId,
    );
    if (organizationId.isEmpty) {
      throw const FormatException(
        'Укажи организацию по умолчанию в настройках рабочего места.',
      );
    }
    final payload = _baseDocumentPayload(
      externalCode: externalCode,
      comment: comment,
      workDate: workDate,
    );
    payload['organization'] =
        _meta(entityType: 'organization', id: organizationId);

    final planId = _text(item['moysklad_plan_id']);
    if (planId.isEmpty) {
      throw const FormatException(
        'У позиции не выбрана технологическая карта МойСклад.',
      );
    }
    final productsStoreId = _text(config['productsStoreId']);
    final materialsStoreId = _text(config['materialsStoreId']);
    if (productsStoreId.isEmpty || materialsStoreId.isEmpty) {
      throw const FormatException(
        'Для техкарты выбери склады готовой продукции и материалов в настройках шаблона.',
      );
    }
    payload['processingPlan'] =
        _meta(entityType: 'processingplan', id: planId);
    payload['quantity'] = quantity;
    payload['productsStore'] = _meta(entityType: 'store', id: productsStoreId);
    payload['materialsStore'] = _meta(entityType: 'store', id: materialsStoreId);

    if (itemType == 'processing') {
      final sourceProductId = _text(config['sourceProductId']);
      final sourceQuantity =
          (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      if (sourceProductId.isEmpty || sourceQuantity <= 0) {
        throw const FormatException(
          'Для переработки не настроен исходный продукт или количество выхода.',
        );
      }
      final rawSourceMeta = config['sourceProductMeta'];
      final sourceMeta = rawSourceMeta is Map
          ? Map<String, dynamic>.from(rawSourceMeta)
          : _meta(entityType: 'product', id: sourceProductId)['meta'];
      final outputRows = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      if (outputRows.isEmpty) {
        throw const FormatException(
          'В техкарте не настроены выходные продукты. Открой раздел «Продукция» в МойСклад и обнови шаблон.',
        );
      }
      payload['products'] = [
        for (final output in outputRows)
          () {
            final productId = _text(output['productId']);
            final rawMeta = output['productMeta'];
            final productMeta = rawMeta is Map
                ? Map<String, dynamic>.from(rawMeta)
                : _meta(entityType: 'product', id: productId)['meta'];
            final outputQuantity = (output['quantity'] as num?)?.toDouble() ?? 0;
            if (productId.isEmpty ||
                !outputQuantity.isFinite ||
                outputQuantity <= 0) {
              throw const FormatException(
                'Укажи положительное количество для каждого выходного продукта.',
              );
            }
            return {
              'assortment': {'meta': productMeta},
              'quantity': outputQuantity,
            };
          }(),
      ];
      final processingMaterialQuantity =
          (config['processingMaterialQuantity'] as num?)?.toDouble() ??
              sourceQuantity;
      if (!processingMaterialQuantity.isFinite ||
          processingMaterialQuantity <= 0 ||
          processingMaterialQuantity > sourceQuantity + 0.000001) {
        throw const FormatException(
          'Количество материала для техоперации выходит за пределы исходного продукта.',
        );
      }
      final rawMaterials = (config['materials'] as List? ?? const [])
          .whereType<Map>()
          .map((material) => Map<String, dynamic>.from(material))
          .toList();
      if (rawMaterials.isEmpty) {
        payload['materials'] = [
          {
            'assortment': {'meta': sourceMeta},
            'quantity': processingMaterialQuantity,
          },
        ];
      } else {
        final firstPlanQuantity =
            (rawMaterials.first['planQuantity'] as num?)?.toDouble() ?? 0;
        if (!firstPlanQuantity.isFinite || firstPlanQuantity <= 0) {
          throw const FormatException(
            'В техкарте количество первого материала должно быть больше нуля.',
          );
        }
        final scale = processingMaterialQuantity / firstPlanQuantity;
        payload['quantity'] = scale;
        payload['materials'] = [
          for (var index = 0; index < rawMaterials.length; index++)
            () {
              final material = rawMaterials[index];
              final productId = _text(material['productId']);
              final rawMeta = material['productMeta'];
              final materialMeta = rawMeta is Map
                  ? Map<String, dynamic>.from(rawMeta)
                  : _meta(entityType: 'product', id: productId)['meta'];
              final planQuantity =
                  (material['planQuantity'] as num?)?.toDouble() ?? 0;
              final materialQuantity = index == 0
                  ? processingMaterialQuantity
                  : planQuantity * scale;
              if (productId.isEmpty ||
                  !materialQuantity.isFinite ||
                  materialQuantity <= 0) {
                throw const FormatException(
                  'В материалах техкарты есть товар без ссылки или некорректное количество.',
                );
              }
              return {
                'assortment': {'meta': materialMeta},
                'quantity': materialQuantity,
              };
            }(),
        ];
      }
    }
    return payload;
  }

  static double _moySkladQuantity(
    Map<String, dynamic> item,
    Map<String, dynamic> config,
  ) {
    final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final result = quantity * multiplier;
    if (!result.isFinite || result <= 0) {
      throw const FormatException(
        'Количество для отправки должно быть больше нуля.',
      );
    }
    return result;
  }

  static String _employeeComment(String employeeName, String employeeRole) =>
      [employeeRole, employeeName]
          .map((part) => part.trim())
          .where((part) => part.isNotEmpty)
          .join(' ');

  static String _configuredOrganizationId(
    Map<String, dynamic> config,
    String defaultOrganizationId,
  ) {
    final configured = _text(config['organizationId']);
    return configured.isNotEmpty ? configured : defaultOrganizationId;
  }

  static Map<String, dynamic> _baseDocumentPayload({
    required String externalCode,
    required String comment,
    required String workDate,
  }) =>
      {
        'externalCode': externalCode,
        'description': comment,
        'moment': _momentForDate(workDate),
        'applicable': true,
      };

  static String _momentForDate(String workDate) {
    final parsed = DateTime.tryParse(workDate);
    final date = parsed ?? DateTime.now();
    final now = DateTime.now();
    // Use the selected work date but the current local time, not a fixed noon.
    final localDate = DateTime(
      date.year,
      date.month,
      date.day,
      now.hour,
      now.minute,
      now.second,
    );
    final y = localDate.year.toString().padLeft(4, '0');
    final m = localDate.month.toString().padLeft(2, '0');
    final d = localDate.day.toString().padLeft(2, '0');
    final h = localDate.hour.toString().padLeft(2, '0');
    final min = localDate.minute.toString().padLeft(2, '0');
    final sec = localDate.second.toString().padLeft(2, '0');
    return '$y-$m-$d $h:$min:$sec';
  }
}
