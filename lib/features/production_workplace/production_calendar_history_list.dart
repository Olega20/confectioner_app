import 'package:material_ui/material_ui.dart';

import 'production_calendar_history_record.dart';

class ProductionCalendarHistoryList extends StatelessWidget {
  const ProductionCalendarHistoryList({
    super.key,
    required this.records,
    required this.scrollController,
    required this.onRefresh,
    required this.statusText,
    required this.formatQuantity,
    required this.displayDate,
    required this.onRecordTap,
    required this.loadingMore,
    required this.hasMore,
  });

  final List<Map<String, dynamic>> records;
  final ScrollController scrollController;
  final Future<void> Function() onRefresh;
  final String Function(Map<String, dynamic>) statusText;
  final String Function(Object?, Object?) formatQuantity;
  final String Function(DateTime) displayDate;
  final ValueChanged<Map<String, dynamic>> onRecordTap;
  final bool loadingMore;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    if (records.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Text('История работ пока пуста.', textAlign: TextAlign.center),
        ),
      );
    }
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final record in records) {
      final key = record['work_date']?.toString() ?? '';
      grouped.putIfAbsent(key, () => <Map<String, dynamic>>[]).add(record);
    }
    final dates = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        children: [
          for (final dateKey in dates) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
              child: Row(
                children: [
                  Icon(
                    Icons.calendar_today_outlined,
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    DateTime.tryParse(dateKey) == null
                        ? dateKey
                        : displayDate(DateTime.parse(dateKey)),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            for (final record in grouped[dateKey]!)
              Card(
                clipBehavior: Clip.antiAlias,
                margin: const EdgeInsets.only(bottom: 6),
                child: ProductionCalendarHistoryRecord(
                  record: record,
                  statusText: statusText(record),
                  formatQuantity: formatQuantity,
                  onTap: () => onRecordTap(record),
                ),
              ),
            const SizedBox(height: 8),
          ],
          if (loadingMore)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (hasMore)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Прокрути вниз, чтобы загрузить ещё')),
            ),
        ],
      ),
    );
  }
}
