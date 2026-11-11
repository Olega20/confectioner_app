import 'dart:convert';

import 'production_entry_draft.dart';

/// Builds editable production drafts from immutable template rows.
class ProductionEntryDraftFactory {
  const ProductionEntryDraftFactory._();

  static List<ProductionEntryDraft> build(
    Map<String, dynamic> template, {
    required bool isProcessing,
  }) {
    final rows = (template['items'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();

    Map<String, dynamic> decodeConfig(Map<String, dynamic> item) {
      Map<String, dynamic> config = {};
      try {
        final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
        if (decoded is Map) config = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      config.putIfAbsent('piecesPerWhole', () => item['quantity_multiplier'] ?? 1);
      config.putIfAbsent('entryUnit', () => item['source_unit']?.toString() ?? 'шт');
      config.putIfAbsent('outputUnit', () => item['quantity_unit']?.toString() ?? 'шт');
      config.putIfAbsent('needsMoySklad', () => true);
      return config;
    }

    if (_isProcessing && rows.isNotEmpty) {
      final item = rows.first;
      final config = decodeConfig(item);
      final outputs = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      if (outputs.isNotEmpty) {
        return outputs.map((output) {
          final outputConfig = <String, dynamic>{
            ...config,
            'piecesPerWhole': 1.0,
            'outputProductId': output['productId']?.toString() ?? '',
            'outputProductName': output['productName']?.toString() ?? 'Продукция',
            'outputMeta': output['productMeta'],
            'outputUnit': output['unit']?.toString() ?? 'шт',
          };
          final draft = ProductionEntryDraft(
            templateItem: item,
            name: outputConfig['outputProductName'].toString(),
            remoteId: outputConfig['outputProductId'].toString(),
            config: outputConfig,
            isProcessing: true,
          );
          final defaultQuantity = output['defaultQuantity'];
          if (defaultQuantity is num && defaultQuantity > 0) {
            draft.quantityController.text = defaultQuantity.toString();
          }
          return draft;
        }).toList();
      }
    }

    return rows.map((item) {
      final config = decodeConfig(item);
      final draft = ProductionEntryDraft(
        templateItem: item,
        name: item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : (item['moysklad_plan_name']?.toString() ?? 'Без названия'),
        remoteId: item['moysklad_plan_id']?.toString() ?? '',
        config: config,
        isProcessing: _isProcessing,
      );
      final defaultQuantity = item['default_quantity'];
      if (defaultQuantity is num && defaultQuantity > 0) {
        draft.quantityController.text = defaultQuantity.toString();
      }
      return draft;
    }).toList();
  
  }
}
