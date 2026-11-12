import 'production_entry_draft.dart';

class ProductionEntryRecordPayload {
  const ProductionEntryRecordPayload({
    required this.recordType,
    required this.items,
    required this.hasMoySkladItems,
  });

  final String recordType;
  final List<Map<String, dynamic>> items;
  final bool hasMoySkladItems;
}

/// Builds the immutable local record payload independently of the entry UI.
class ProductionEntryRecordPayloadBuilder {
  const ProductionEntryRecordPayloadBuilder();

  ProductionEntryRecordPayload build({
    required List<ProductionEntryDraft> entries,
    required Map<String, dynamic> activeTemplate,
    required bool isWriteoff,
    required bool isProcessing,
    required String sourceQuantityText,
  }) {
    if (entries.isEmpty) {
      throw ArgumentError.value(entries, 'entries', 'Must not be empty');
    }
    final recordType = isWriteoff
        ? 'writeoff'
        : isProcessing
            ? 'processing'
            : 'production';
    final processingSourceConfig = isProcessing
        ? Map<String, dynamic>.from(entries.first.config)
        : <String, dynamic>{};
    final processingSourceQuantity = isProcessing
        ? (double.tryParse(sourceQuantityText.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;

    late final List<Map<String, dynamic>> items;
    if (isProcessing) {
      final first = entries.first;
      final sourceQuantity = processingSourceQuantity;
      final sourceUnit = processingSourceConfig['sourceUnit']?.toString() ?? 'кг';
      final outputs = [
        for (final entry in entries)
          <String, dynamic>{
            'productId': entry.config['outputProductId'] ?? entry.remoteId,
            'productName': entry.name,
            'productMeta': entry.config['outputMeta'],
            'quantity': entry.moySkladQuantity,
            'unit': entry.outputUnit,
          },
      ];
      final templateName =
          activeTemplate['name']?.toString() ?? 'Переработка';
      items = [
        <String, dynamic>{
          'item_type': 'processing',
          'item_name': templateName,
          'moysklad_plan_id':
              first.templateItem['moysklad_plan_id']?.toString() ??
                  first.config['sourcePlanId']?.toString() ??
                  '',
          'moysklad_plan_name': templateName,
          'quantity': sourceQuantity,
          'quantity_unit': sourceUnit,
          'sync_status': 'local',
          'config': {
            ...processingSourceConfig,
            'sourcePlanId':
                first.templateItem['moysklad_plan_id']?.toString() ??
                    processingSourceConfig['sourcePlanId'],
            'sourceProductId': processingSourceConfig['sourceProductId'],
            'sourceProductName': processingSourceConfig['sourceProductName'],
            'sourceProductMeta': processingSourceConfig['sourceProductMeta'],
            'sourceUnit': sourceUnit,
            'sourceQuantity': sourceQuantity,
            'outputs': outputs,
            'piecesPerWhole': 1,
            'needsMoySklad': true,
          },
        },
      ];
      // The processing document consumes the source quantity exactly once.
    } else {
      items = entries.map((entry) {
        final needsMoySklad = entry.needsMoySklad;
        return <String, dynamic>{
          'item_type': needsMoySklad
              ? (isWriteoff ? 'writeoff' : 'production')
              : 'manual',
          'item_name': entry.name,
          'moysklad_plan_id': entry.remoteId,
          'moysklad_plan_name': entry.name,
          'quantity': entry.enteredQuantity,
          'quantity_unit': entry.entryUnit,
          'sync_status': needsMoySklad ? 'local' : 'not_required',
          'config': {
            ...entry.config,
            'piecesPerWhole': entry.multiplier,
            'needsMoySklad': needsMoySklad,
            'moySkladQuantity': entry.moySkladQuantity,
          },
        };
      }).toList();
    }

    return ProductionEntryRecordPayload(
      recordType: recordType,
      items: items,
      hasMoySkladItems:
          items.any((item) => item['sync_status'] == 'local'),
    );
  }
}
