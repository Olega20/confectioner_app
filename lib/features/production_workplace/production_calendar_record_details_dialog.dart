import 'package:flutter/material.dart';

typedef CalendarQuantityFormatter = String Function(Object?, Object?);
typedef CalendarConfigDecoder = Map<String, dynamic> Function(Object?);
typedef CalendarQuantityDiff = bool Function(
  Map<String, dynamic>,
  Map<String, dynamic>,
);
typedef CalendarItemText = String Function(Map<String, dynamic>);
typedef CalendarItemColor = Color Function(
  BuildContext,
  Map<String, dynamic>,
);

class ProductionCalendarRecordDetailsDialog extends StatelessWidget {
  const ProductionCalendarRecordDetailsDialog({
    required this.record,
    required this.reports,
    required this.currentProducts,
    required this.quantityErrors,
    required this.checkingItemIds,
    required this.statusText,
    required this.reportStatusText,
    required this.usesProcessingDocument,
    required this.formatQuantity,
    required this.decodeConfig,
    required this.quantityDiffers,
    required this.itemSyncText,
    required this.itemSyncColor,
    required this.onDeleteReport,
    required this.onEdit,
    super.key,
  });

  final Map<String, dynamic> record;
  final List<Map<String, dynamic>> reports;
  final Map<int, List<Map<String, dynamic>>> currentProducts;
  final Map<int, String> quantityErrors;
  final Set<int> checkingItemIds;
  final String statusText;
  final String reportStatusText;
  final bool Function(Map<String, dynamic>) usesProcessingDocument;
  final CalendarQuantityFormatter formatQuantity;
  final CalendarConfigDecoder decodeConfig;
  final CalendarQuantityDiff quantityDiffers;
  final CalendarItemText itemSyncText;
  final CalendarItemColor itemSyncColor;
  final Future<void> Function(int reportId) onDeleteReport;
  final Future<void> Function() onEdit;

  @override
  Widget build(BuildContext context) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    return AlertDialog(
      title: Text(record['title']?.toString() ?? 'Запись'),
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
                Text('История отчётов',
                    style: Theme.of(context).textTheme.titleSmall),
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
              const Divider(height: 24),
              for (final item in items)
                _CalendarRecordDetailItem(
                  item: item,
                  usesProcessingDocument: usesProcessingDocument(record),
                  currentProducts: currentProducts[item['id']] ?? const [],
                  quantityError: quantityErrors[item['id']],
                  isChecking: checkingItemIds.contains(item['id']),
                  formatQuantity: formatQuantity,
                  decodeConfig: decodeConfig,
                  quantityDiffers: quantityDiffers,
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
    required this.usesProcessingDocument,
    required this.currentProducts,
    required this.quantityError,
    required this.isChecking,
    required this.formatQuantity,
    required this.decodeConfig,
    required this.quantityDiffers,
    required this.itemSyncText,
    required this.itemSyncColor,
  });

  final Map<String, dynamic> item;
  final bool usesProcessingDocument;
  final List<Map<String, dynamic>> currentProducts;
  final String? quantityError;
  final bool isChecking;
  final CalendarQuantityFormatter formatQuantity;
  final CalendarConfigDecoder decodeConfig;
  final CalendarQuantityDiff quantityDiffers;
  final CalendarItemText itemSyncText;
  final CalendarItemColor itemSyncColor;

  @override
  Widget build(BuildContext context) {
    final config = decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final synced = usesProcessingDocument &&
        item['sync_status']?.toString() == 'synced';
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
                if (synced && currentProducts.isNotEmpty)
                  for (final product in currentProducts)
                    Text(
                      'Количество: ${formatQuantity(
                        product['quantity'],
                        ((product['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                            config['outputUnit'] ?? item['quantity_unit'],
                      )}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    )
                else
                  Text(
                    'В приложении: ${formatQuantity(
                      (item['quantity'] as num? ?? 0) * multiplier,
                      multiplier == 1
                          ? item['quantity_unit']
                          : config['outputUnit'] ?? item['quantity_unit'],
                    )}',
                  ),
                if (quantityError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      'Не удалось проверить количество в МойСклад: $quantityError',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ),
                const SizedBox(height: 3),
                if (synced && currentProducts.isNotEmpty)
                  for (final product in currentProducts)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        '${quantityDiffers(item, product) ? 'Не совпадает • ' : ''}В МойСклад: ${formatQuantity(
                          product['quantity'],
                          ((product['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                              config['outputUnit'] ?? item['quantity_unit'],
                        )}',
                        style: TextStyle(
                          color: quantityDiffers(item, product)
                              ? Theme.of(context).colorScheme.error
                              : Theme.of(context).colorScheme.tertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                else if (synced)
                  Text(
                    currentProducts.isEmpty
                        ? (isChecking
                            ? 'Сверяем'
                            : 'В МойСклад: позиции не найдены')
                        : 'Количество из МойСклад пока не загружено.',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else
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
        ],
      ),
    );
  }
}
