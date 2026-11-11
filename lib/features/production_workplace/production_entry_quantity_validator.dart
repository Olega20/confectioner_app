import 'production_entry_draft.dart';
import 'production_quantity_rules.dart';

class ProductionEntryValidationResult {
  const ProductionEntryValidationResult({
    required this.isValid,
    this.invalidEntryIndex,
    this.message,
  });

  final bool isValid;
  final int? invalidEntryIndex;
  final String? message;
}

/// Pure validation for production, processing, and write-off quantities.
class ProductionEntryQuantityValidator {
  const ProductionEntryQuantityValidator();

  ProductionEntryValidationResult validate({
    required List<ProductionEntryDraft> entries,
    required bool isProcessing,
    double? sourceQuantity,
  }) {
    final activeEntries = <ProductionEntryDraft>[];
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final raw = entry.quantityController.text.trim().replaceAll(',', '.');
      if (raw.isEmpty) continue;
      final quantity = double.tryParse(raw);
      if (quantity == null || !quantity.isFinite || quantity < 0) {
        return ProductionEntryValidationResult(
          isValid: false,
          invalidEntryIndex: index,
          message:
              'Проверь количество для «${entry.name}». Используй 0 или пустое поле для пропуска.',
        );
      }
      if (quantity == 0) continue;
      activeEntries.add(entry);
      if (entry.hasConversion &&
          (entry.moySkladQuantity - entry.moySkladQuantity.roundToDouble())
                  .abs() >
              0.000001) {
        return ProductionEntryValidationResult(
          isValid: false,
          invalidEntryIndex: index,
          message:
              'Пересчёт «${entry.name}» даёт дробное количество порций. Проверь коэффициент.',
        );
      }
    }

    if (activeEntries.isEmpty) {
      return const ProductionEntryValidationResult(
        isValid: false,
        message:
            'Укажи количество больше нуля хотя бы для одной техкарты. Остальные можно оставить пустыми или указать 0.',
      );
    }

    if (isProcessing) {
      if (sourceQuantity == null ||
          !sourceQuantity.isFinite ||
          sourceQuantity <= 0) {
        return const ProductionEntryValidationResult(
          isValid: false,
          message:
              'Для переработки укажи положительное количество исходного продукта.',
        );
      }
      final config = activeEntries.first.config;
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: config['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (config['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (final entry in activeEntries)
            ProcessingOutputQuantity(
              name: entry.name,
              quantity: entry.moySkladQuantity,
              unit: entry.outputUnit,
            ),
        ],
      );
      if (!validation.isValid) {
        return ProductionEntryValidationResult(
          isValid: false,
          message: validation.message,
        );
      }
    }

    return const ProductionEntryValidationResult(isValid: true);
  }
}
