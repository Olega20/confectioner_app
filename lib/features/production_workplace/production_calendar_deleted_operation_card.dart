import 'package:material_ui/material_ui.dart';

import 'production_calendar_quantity_format.dart';

class ProductionCalendarDeletedOperationCard extends StatelessWidget {
  const ProductionCalendarDeletedOperationCard({
    super.key,
    required this.record,
    required this.item,
  });
  final Map<String, dynamic> record, item;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: ListTile(
        leading: Icon(Icons.delete_outline, color: colors.error),
        title: Text(
          item['item_name']?.toString() ??
              item['moysklad_plan_name']?.toString() ??
              'Техоперация',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${ProductionCalendarQuantityFormat.formatQuantity(item['quantity'], item['quantity_unit'])} • ${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
            ),
            const SizedBox(height: 4),
            Text(
              'Удалено в МойСклад',
              style: TextStyle(
                color: colors.error,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
