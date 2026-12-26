import 'package:material_ui/material_ui.dart';

import 'production_calendar_documents.dart';
import 'production_calendar_document_dialog.dart';

typedef CalendarQuantityFormatter = String Function(Object?, Object?);
typedef CalendarConfigDecoder = Map<String, dynamic> Function(Object?);
typedef CalendarItemText = String Function(Map<String, dynamic>);
typedef CalendarItemColor = Color Function(BuildContext, Map<String, dynamic>);

class ProductionCalendarRecordDetailsDialog extends StatelessWidget {
  const ProductionCalendarRecordDetailsDialog({
    required this.record,
    required this.reports,
    required this.statusText,
    required this.reportStatusText,
    required this.formatQuantity,
    required this.decodeConfig,
    required this.itemSyncText,
    required this.itemSyncColor,
    required this.onDeleteReport,
    this.onRemote,
    required this.onEdit,
    required this.onRetryUnsent,
    required this.onRetryItem,
    super.key,
  });

  final ValueChanged<bool>? onRemote;
  final Map<String, dynamic> record;
  final List<Map<String, dynamic>> reports;
  final String statusText;
  final String reportStatusText;
  final CalendarQuantityFormatter formatQuantity;
  final CalendarConfigDecoder decodeConfig;
  final CalendarItemText itemSyncText;
  final CalendarItemColor itemSyncColor;
  final Future<void> Function(int reportId) onDeleteReport;
  final Future<void> Function() onEdit;
  final Future<void> Function() onRetryUnsent;
  final Future<void> Function(int itemId) onRetryItem;

  bool _canRetry(Map<String, dynamic> item) {
    final itemType = item['item_type']?.toString();
    if (itemType == 'manual') return false;
    final config = decodeConfig(item['config_json']);
    if (config['needsMoySklad'] == false) return false;
    return const {
      'local',
      'pending',
      'pending_update',
      'pending_check',
      'error',
    }.contains(item['sync_status']?.toString());
  }

  @override
  Widget build(BuildContext context) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    final retryableItems = items.where(_canRetry).toList();

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      titlePadding: const EdgeInsets.fromLTRB(18, 16, 10, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      actionsOverflowButtonSpacing: 4,
      title: Row(
        children: [
          Expanded(child: Text(record['title']?.toString() ?? 'Запись')),
          if (items.any(CalendarDocuments.hasHistory))
            CalendarDocumentMenu(onAction: onRemote),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${record['employee_role']} ${record['employee_name']}'),
              const SizedBox(height: 8),
              Text('Синхронизация: $statusText'),
              const SizedBox(height: 4),
              Text(reportStatusText),
              if (reports.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'История отчётов',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                for (final report in reports)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(report['channel']?.toString() ?? 'Отчёт'),
                    subtitle: Text(
                      '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                    ),
                    trailing: IconButton(
                      tooltip: 'Удалить отчёт',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (dialogContext) => AlertDialog(
                            title: const Text('Удалить отчёт?'),
                            content: const Text(
                              'Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, false),
                                child: const Text('Отмена'),
                              ),
                              FilledButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, true),
                                child: const Text('Удалить'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed == true) {
                          await onDeleteReport(report['id'] as int);
                        }
                      },
                    ),
                  ),
              ],
              if (retryableItems.isNotEmpty) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: onRetryUnsent,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(
                      'Отправить неотправленные (${retryableItems.length})',
                    ),
                  ),
                ),
              ],
              const Divider(height: 24),
              for (final item in items)
                _CalendarRecordDetailItem(
                  item: item,
                  canRetry: _canRetry(item),
                  onRetry: () => onRetryItem(item['id'] as int),
                  formatQuantity: formatQuantity,
                  decodeConfig: decodeConfig,
                  itemSyncText: itemSyncText,
                  itemSyncColor: itemSyncColor,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        if (!items.any(CalendarDocuments.hasHistory))
          OutlinedButton.icon(
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
      ],
    );
  }
}

class _CalendarRecordDetailItem extends StatelessWidget {
  const _CalendarRecordDetailItem({
    required this.item,
    required this.canRetry,
    required this.onRetry,
    required this.formatQuantity,
    required this.decodeConfig,
    required this.itemSyncText,
    required this.itemSyncColor,
  });

  final Map<String, dynamic> item;
  final bool canRetry;
  final VoidCallback onRetry;
  final CalendarQuantityFormatter formatQuantity;
  final CalendarConfigDecoder decodeConfig;
  final CalendarItemText itemSyncText;
  final CalendarItemColor itemSyncColor;

  @override
  Widget build(BuildContext context) {
    final config = decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final isProcessing = const {
      'processing',
      'production',
    }.contains(item['item_type']?.toString());
    final quantity = (item['quantity'] as num? ?? 0) * multiplier;
    final unit = isProcessing && multiplier != 1
        ? config['outputUnit'] ?? item['quantity_unit']
        : item['quantity_unit'];

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_outline, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item['item_name']?.toString() ??
                      item['moysklad_plan_name']?.toString() ??
                      'Работа',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text('Количество: ${formatQuantity(quantity, unit)}'),
                const SizedBox(height: 6),
                Text(
                  itemSyncText(item),
                  style: TextStyle(
                    color: itemSyncColor(context, item),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (canRetry)
            IconButton(
              tooltip: 'Отправить эту работу отдельно',
              onPressed: onRetry,
              icon: const Icon(Icons.cloud_upload_outlined),
            ),
        ],
      ),
    );
  }
}
