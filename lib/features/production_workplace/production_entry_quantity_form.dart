import 'package:material_ui/material_ui.dart';

import 'production_entry_draft.dart';

class ProductionEntryQuantityForm extends StatelessWidget {
  const ProductionEntryQuantityForm({
    super.key,
    required this.entry,
    required this.currentIndex,
    required this.isProcessing,
    required this.sourceQuantityController,
    required this.sourceQuantityFocusNode,
    required this.onFocusSourceQuantity,
    required this.quantityFocusNode,
    required this.onFocusQuantity,
    required this.formatNumber,
    required this.workDateLabel,
    required this.employeeLabel,
    this.sourceFieldKey,
    this.quantityFieldKey,
  });

  final ProductionEntryDraft entry;
  final int currentIndex;
  final bool isProcessing;
  final TextEditingController sourceQuantityController;
  final FocusNode sourceQuantityFocusNode;
  final VoidCallback onFocusSourceQuantity;
  final FocusNode quantityFocusNode;
  final VoidCallback onFocusQuantity;
  final String Function(double) formatNumber;
  final String workDateLabel;
  final String employeeLabel;
  final Key? sourceFieldKey;
  final Key? quantityFieldKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        if (isProcessing)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Исходный продукт: ${entry.config['sourceProductName'] ?? 'не выбран'}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: sourceFieldKey,
                    controller: sourceQuantityController,
                    focusNode: sourceQuantityFocusNode,
                    readOnly: true,
                    showCursor: true,
                    enableInteractiveSelection: false,
                    onTap: onFocusSourceQuantity,
                    decoration: InputDecoration(
                      labelText: 'Входное количество',
                      suffixText:
                          entry.config['sourceUnit']?.toString() ?? 'кг',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Выход проверяется при сохранении. Для разных единиц нужен коэффициент.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        if (isProcessing) const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                KeyedSubtree(
                  key: quantityFieldKey,
                  child: TextField(
                    key: ValueKey('production-quantity-$currentIndex'),
                    controller: entry.quantityController,
                    focusNode: quantityFocusNode,
                    autofocus: !isProcessing,
                    readOnly: true,
                    showCursor: true,
                    enableInteractiveSelection: false,
                    onTap: onFocusQuantity,
                    decoration: InputDecoration(
                      labelText: 'Сколько сделано',
                      suffixText: entry.entryUnit,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  entry.needsMoySklad
                      ? 'После подтверждения будет создан и проведён документ МойСклад.'
                      : 'Эта работа сохранится только в календаре.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
                if (entry.hasConversion) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Пересчёт для МойСклад',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${formatNumber(entry.enteredQuantity)} ${entry.entryUnit} × ${formatNumber(entry.multiplier)} = ${formatNumber(entry.moySkladQuantity)} ${entry.outputUnit}',
                          style: TextStyle(color: colors.onSecondaryContainer),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'Дата: $workDateLabel',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                Text(
                  'Сотрудник: $employeeLabel',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
