/// Derived view data for the calendar, kept separate from widget rendering.
class ProductionCalendarRecordFilterResult {
  const ProductionCalendarRecordFilterResult({
    required this.activeRecords,
    required this.deletedItems,
  });

  final List<Map<String, dynamic>> activeRecords;
  final List<Map<String, dynamic>> deletedItems;
}

class ProductionCalendarRecordFilter {
  const ProductionCalendarRecordFilter._();

  static ProductionCalendarRecordFilterResult apply(
    List<Map<String, dynamic>> records,
  ) {
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];

    for (final sourceRecord in records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
          deletedItems.add({'record': sourceRecord, 'item': item});
        }
        activeItems.add(item);
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }

    return ProductionCalendarRecordFilterResult(
      activeRecords: activeRecords,
      deletedItems: deletedItems,
    );
  }
}
