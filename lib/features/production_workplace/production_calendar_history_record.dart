import 'package:material_ui/material_ui.dart';

class ProductionCalendarHistoryRecord extends StatelessWidget {
  const ProductionCalendarHistoryRecord({
    required this.record,
    required this.statusText,
    required this.formatQuantity,
    required this.onTap,
    super.key,
  });

  final Map<String, dynamic> record;
  final String statusText;
  final String Function(Object?, Object?) formatQuantity;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              record['title']?.toString() ?? 'Работа',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 3),
            Text(
              '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''} • '
              '${items.length} поз. • $statusText',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.check_circle_outline, size: 17),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
                        '${formatQuantity(item['quantity'], item['quantity_unit'])}',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
