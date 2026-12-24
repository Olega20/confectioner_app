import 'package:material_ui/material_ui.dart';
import 'production_calendar_documents.dart';
import 'production_calendar_document_dialog.dart';

import 'production_calendar_quantity_format.dart';

class ProductionCalendarDayRecordCard extends StatelessWidget {
  const ProductionCalendarDayRecordCard({
    super.key,
    required this.record,
    required this.highlighted,
    required this.expanded,
    required this.syncing,
    required this.statusText,
    required this.statusColor,
    required this.onRecordTap,
    required this.onToggleExpanded,
    required this.onSync,
    required this.onSendReport,
    this.onRemote,
    required this.onEdit,
    required this.onDelete,
  });

  final ValueChanged<bool>? onRemote;
  final Map<String, dynamic> record;
  final bool highlighted, expanded, syncing;
  final String statusText;
  final Color statusColor;
  final VoidCallback onRecordTap, onToggleExpanded, onSync, onSendReport, onEdit, onDelete;

  bool get _processing =>
      record['record_type'] == 'processing' || record['record_type'] == 'production';

  String _itemStatus(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'remote_deleted':
        return 'Удалено из МС';
      case 'remote_edit_check':
      case 'remote_delete_check':
        return 'Нужна сверка с МС';
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Документ удалён в МойСклад';
      case 'pending_check':
      case 'checking':
        return 'Сверяем отправку';
      case 'sending':
        return 'Отправляем';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final canSync = items.any((item) => const {
          'local', 'pending', 'pending_update', 'pending_check',
          'sending', 'checking', 'error'
        }.contains(item['sync_status']?.toString()));

    return Card(
      color: highlighted ? colors.primaryContainer : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
        child: Column(
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                child: Icon(
                  record['record_type'] == 'writeoff'
                      ? Icons.remove_circle_outline
                      : record['record_type'] == 'manual'
                          ? Icons.edit_note
                          : Icons.precision_manufacturing_outlined,
                ),
              ),
              title: Text(
                record['title']?.toString() ?? 'Работа',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                '${record['employee_role']} ${record['employee_name']}\n${items.length} поз. • $statusText',
              ),
              isThreeLine: true,
              onTap: onRecordTap,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                children: [
                  for (final item in (expanded ? items : items.take(3)))
                    _itemChip(context, item),
                  if (items.length > 3)
                    TextButton(
                      onPressed: onToggleExpanded,
                      child: Text(expanded ? 'Свернуть' : 'Показать все (+${items.length - 3})'),
                    ),
                ],
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
                if (syncing)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (canSync)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                    tooltip: 'Синхронизировать',
                    onPressed: onSync,
                    icon: const Icon(Icons.cloud_upload_outlined, size: 19),
                  ),
                if (record['record_type'] != 'writeoff')
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 36),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onSendReport,
                    icon: const Icon(Icons.send_outlined, size: 17),
                    label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                  ),
                if (items.any(CalendarDocuments.hasHistory))
                  CalendarDocumentMenu(onAction: syncing ? null : onRemote)
                else
                  IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                  tooltip: 'Изменить черновик',
                  onPressed: syncing ? null : onEdit,
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                  tooltip: 'Удалить только из календаря',
                  onPressed: syncing ? null : onDelete,
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _itemChip(BuildContext context, Map<String, dynamic> item) {
    final config = ProductionCalendarQuantityFormat.decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final quantity = _processing
        ? (item['quantity'] as num? ?? 0) * multiplier
        : item['quantity'];
    final unit = _processing
        ? config['outputUnit'] ?? item['quantity_unit']
        : item['quantity_unit'];
    final label =
        '${item['item_name'] ?? 'Работа'}: ${ProductionCalendarQuantityFormat.formatQuantity(quantity, unit)} • ${_itemStatus(item)}';

    return ActionChip(onPressed: onRecordTap, label: Text(label));
  }
}
