import 'production_workplace_repository.dart';

/// Persists the entry workflow as one or more local calendar records.
class ProductionEntrySaveCoordinator {
  ProductionEntrySaveCoordinator({
    required ProductionWorkplaceRepository repository,
  }) : this._(repository);

  ProductionEntrySaveCoordinator._(this._repository);

  final ProductionWorkplaceRepository _repository;

  Future<List<int>> save({
    required String workDate,
    required String recordType,
    required String templateTitle,
    required String employeeName,
    required String employeeRole,
    required List<Map<String, dynamic>> items,
    required bool hasMoySkladItems,
  }) async {
    if (items.isEmpty) {
      throw ArgumentError.value(items, 'items', 'Must not be empty');
    }

    final recordIds = <int>[];
    if ((recordType == 'production' || recordType == 'writeoff') &&
        items.length > 1) {
      // Production and write-off list items are independent calendar
      // operations and must be sent to MoySklad as separate documents.
      for (final item in items) {
        recordIds.add(await _repository.createRecord(
          workDate: workDate,
          recordType: recordType,
          title: item['item_name']?.toString().trim().isNotEmpty == true
              ? item['item_name'].toString()
              : (recordType == 'writeoff' ? 'Списание' : 'Работа'),
          employeeName: employeeName,
          employeeRole: employeeRole,
          items: [item],
          syncStatus:
              item['sync_status'] == 'local' ? 'local' : 'not_required',
        ));
      }
    } else {
      recordIds.add(await _repository.createRecord(
        workDate: workDate,
        recordType: recordType,
        title: recordType == 'production' && items.length == 1
            ? (items.single['item_name']?.toString() ?? 'Работа')
            : recordType == 'writeoff' && items.length == 1
                ? (items.single['item_name']?.toString() ?? templateTitle)
                : templateTitle,
        employeeName: employeeName,
        employeeRole: employeeRole,
        items: items,
        syncStatus: hasMoySkladItems ? 'local' : 'not_required',
      ));
    }
    return recordIds;
  }
}