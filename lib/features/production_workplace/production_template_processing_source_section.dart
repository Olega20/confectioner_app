import 'package:material_ui/material_ui.dart';

class ProductionTemplateProcessingSourceSection extends StatelessWidget {
  const ProductionTemplateProcessingSourceSection({
    super.key,
    required this.sourceProductId,
    required this.sourceProductName,
    required this.assortments,
    required this.sourceUnitController,
    required this.maxYieldController,
    required this.onProductChanged,
  });
  final String? sourceProductId;
  final String sourceProductName;
  final List<Map<String, dynamic>> assortments;
  final TextEditingController sourceUnitController, maxYieldController;
  final ValueChanged<Map<String, dynamic>?> onProductChanged;
  String _id(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final meta = row['meta'];
    if (meta is Map) {
      final parts = (meta['href']?.toString() ?? '')
          .split('/')
          .where((e) => e.isNotEmpty)
          .toList();
      return parts.isEmpty ? '' : parts.last;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Исходный продукт переработки',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              initialValue: sourceProductId,
              isExpanded: true,
              itemHeight: null,
              isDense: false,
              decoration: const InputDecoration(
                labelText: 'Что перерабатываем',
              ),
              items: [
                if (sourceProductId != null &&
                    sourceProductId!.isNotEmpty &&
                    !assortments.any((r) => _id(r) == sourceProductId))
                  DropdownMenuItem<String?>(
                    value: sourceProductId,
                    child: Text(sourceProductName),
                  ),
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Выбрать продукт'),
                ),
                for (final row in assortments)
                  DropdownMenuItem<String?>(
                    value: _id(row),
                    child: Text(row['name']?.toString() ?? 'Без названия'),
                  ),
              ],
              onChanged: (value) {
                final matches = assortments.where((r) => _id(r) == value);
                onProductChanged(matches.isEmpty ? null : matches.first);
              },
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final unit = TextField(
                  controller: sourceUnitController,
                  decoration: const InputDecoration(labelText: 'Единица входа'),
                );
                final yieldField = TextField(
                  controller: maxYieldController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                  decoration: const InputDecoration(
                    labelText: 'Макс. выход / вход',
                    helperText: 'Напр. 1.0',
                  ),
                );
                if (constraints.maxWidth < 320 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18) {
                  return Column(
                    children: [unit, const SizedBox(height: 10), yieldField],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: unit),
                    const SizedBox(width: 10),
                    Expanded(child: yieldField),
                  ],
                );
              },
            ),
            const SizedBox(height: 6),
            const Text(
              'Для совместимых единиц приложение сравнит общий выход с входом автоматически. Для кг → шт нужен явный коэффициент.',
            ),
          ],
        ),
      ),
    ),
  );
}
