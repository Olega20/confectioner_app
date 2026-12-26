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

String _displayMoment(Object? raw) {
  final date = DateTime.tryParse(raw?.toString() ?? '');
  if (date == null) return raw?.toString() ?? '';
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(date.day)}.${two(date.month)}.${date.year}  ${two(date.hour)}:${two(date.minute)}';
}

Future<bool?> confirmCalendarChange(
  BuildContext context,
  CalendarReview review, {
  required bool delete,
}) {
  final form = GlobalKey<FormState>();
  return showDialog<bool>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        actionsOverflowButtonSpacing: 4,
        title: Text(delete ? 'Удалить из МС?' : 'Редактировать в МС'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (review.documents.length > 1)
                  Text(
                    'Документов: ${review.documents.length}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                if (delete) ...[
                  const SizedBox(height: 12),
                  const _Notice(
                    message: 'Документы будут удалены из МойСклад. Остатки могут измениться. Запись календаря останется.',
                    warning: true,
                  ),
                ],
                for (final doc in review.documents) ...[
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(doc.label, style: theme.textTheme.titleMedium),
                          if (_displayMoment(doc.data['moment'])
                              .isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              _displayMoment(doc.data['moment']),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (doc.removed) ...[
                            const SizedBox(height: 8),
                            const _Notice(
                              message: 'Уже в корзине МС',
                              warning: true,
                            ),
                          ],
                          for (final item in doc.items) ...[
                            const SizedBox(height: 16),
                            if (delete || doc.removed)
                              Text(
                                '${item["item_name"]} — ${doc.quantities[item["id"]] ?? item["quantity"]}',
                              )
                            else ...[
                              Text(
                                item['item_name'].toString(),
                                style: theme.textTheme.titleSmall,
                              ),
                              if (item['item_type'] != 'processing' &&
                                  item['quantity'] is num &&
                                  ((item['quantity'] as num) -
                                              doc.quantities[item['id']]!)
                                          .abs() >
                                      0.000001) ...[
                                const SizedBox(height: 6),
                                _Notice(
                                  message:
                                      'В календаре ${ProductionCalendarQuantityFormat.formatQuantity(item["quantity"], item["quantity_unit"])}. '
                                      'В поле указано количество из МойСклад.',
                                  warning: true,
                                ),
                              ],
                              if (item['item_type'] == 'processing') ...[
                                const SizedBox(height: 6),
                                const _Notice(
                                  message: 'Количество операций. Сырьё и выходы изменятся пропорционально.',
                                ),
                              ],
                              const SizedBox(height: 14),
                              Semantics(
                                label: 'Количество: ${item['item_name']}',
                                child: TextFormField(
                                  initialValue: doc.quantities[item['id']]
                                      .toString(),
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  textInputAction: TextInputAction.next,
                                  decoration: InputDecoration(
                                    labelText: 'Количество',
                                    suffixText:
                                        item['item_type'] == 'processing'
                                        ? 'оп.'
                                        : item['quantity_unit']?.toString(),
                                  ),
                                  validator: (raw) {
                                    final q = double.tryParse(
                                      (raw ?? '').trim().replaceAll(',', '.'),
                                    );
                                    if (q == null || !q.isFinite || q <= 0) {
                                      return 'Введите число больше нуля';
                                    }
                                    doc.quantities[item['id'] as int] = q;
                                    return null;
                                  },
                                ),
                              ),
                            ],
                          ],
                          if (!delete && !doc.removed) ...[
                            const SizedBox(height: 16),
                            TextFormField(
                              initialValue: doc.description,
                              minLines: 1,
                              maxLines: 3,
                              decoration: const InputDecoration(
                                labelText: 'Комментарий в МС',
                              ),
                              onChanged: (value) => doc.description = value,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: delete
                ? FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  )
                : null,
            onPressed: !delete && review.documents.any((d) => d.removed)
                ? null
                : () {
                    if (form.currentState!.validate()) {
                      Navigator.pop(context, true);
                    }
                  },
            child: Text(delete ? 'Удалить из МС' : 'Сохранить в МС'),
          ),
        ],
      );
    },
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.message, this.warning = false});
  final String message;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: warning ? colors.errorContainer : colors.secondaryContainer,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            warning ? Icons.warning_amber_outlined : Icons.info_outline,
            size: 18,
            color: warning
                ? colors.onErrorContainer
                : colors.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: warning
                    ? colors.onErrorContainer
                    : colors.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
