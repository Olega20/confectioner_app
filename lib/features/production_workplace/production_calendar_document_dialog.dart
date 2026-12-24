import 'package:material_ui/material_ui.dart';
import 'production_calendar_documents.dart';
import 'production_calendar_quantity_format.dart';

class CalendarDocumentMenu extends StatelessWidget {
  const CalendarDocumentMenu({super.key, required this.onAction});
  final ValueChanged<bool>? onAction;

  @override
  Widget build(BuildContext context) => PopupMenuButton<bool>(
    tooltip: 'Документы МойСклад',
    icon: const Icon(Icons.more_vert),
    enabled: onAction != null,
    onSelected: onAction,
    itemBuilder: (_) => const [
      PopupMenuItem(value: false, child: Text('Редактировать в МС')),
      PopupMenuItem(value: true, child: Text('Удалить из МС')),
    ],
  );
}

Future<bool?> confirmCalendarChange(BuildContext context, CalendarReview review,
    {required bool delete}) {
  final form = GlobalKey<FormState>();
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(delete ? 'Удалить из МС?' : 'Редактировать в МС'),
      scrollable: true,
      content: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Документов: ${review.documents.length}'),
            if (delete)
              const Text('Документы будут удалены из МойСклад. Остатки могут измениться. Запись календаря останется.'),
            for (final doc in review.documents) ...[
              const Divider(),
              Text(doc.label, style: Theme.of(context).textTheme.titleMedium),
              Text('${doc.data["moment"] ?? ""}'),
              if (doc.removed) const Text('Уже в корзине МС'),
              for (final item in doc.items)
                if (delete || doc.removed)
                  Text('${item["item_name"]} · ${doc.quantities[item["id"]] ?? item["quantity"]}')
                else ...[
                  if (item['item_type'] != 'processing' && item['quantity'] is num &&
                      ((item['quantity'] as num) - doc.quantities[item['id']]!).abs() > 0.000001)
                    Text(
                      'В календаре ${ProductionCalendarQuantityFormat.formatQuantity(item["quantity"], item["quantity_unit"])}. '
                      'В поле указано количество из МойСклад.',
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  if (item['item_type'] == 'processing')
                    const Text('Количество операций. Сырьё и выходы изменятся пропорционально.'),
                  TextFormField(
                    initialValue: doc.quantities[item['id']].toString(),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: item['item_name'].toString(),
                        suffixText: item['item_type'] == 'processing' ? 'оп.' : item['quantity_unit']?.toString()),
                    validator: (raw) {
                      final q = double.tryParse((raw ?? '').trim().replaceAll(',', '.'));
                      if (q == null || !q.isFinite || q <= 0) return 'Введите число больше нуля';
                      doc.quantities[item['id'] as int] = q;
                      return null;
                    },
                  ),
                ],
              if (!delete && !doc.removed)
                TextFormField(
                  initialValue: doc.description,
                  decoration: const InputDecoration(labelText: 'Комментарий в МС'),
                  onChanged: (value) => doc.description = value,
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
        FilledButton(
          onPressed: !delete && review.documents.any((d) => d.removed) ? null : () {
            if (form.currentState!.validate()) Navigator.pop(context, true);
          },
          child: Text(delete ? 'Удалить из МС' : 'Сохранить в МС'),
        ),
      ],
    ),
  );
}
