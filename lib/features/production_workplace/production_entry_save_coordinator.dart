import 'production_workplace_repository.dart';
import 'production_workplace_sync_payload_builder.dart';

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
    String defaultOrganizationId = '',
  }) async {
    if (items.isEmpty) {
      throw ArgumentError.value(items, 'items', 'Must not be empty');
    }

    final persistedItems = items.map((rawItem) {
      final item = Map<String, dynamic>.from(rawItem);
      if (recordType == 'writeoff' && item['item_type'] == 'writeoff') {
        final config = Map<String, dynamic>.from(
          item['config'] as Map? ?? const <String, dynamic>{},
        );
        if (config['needsMoySklad'] != false) {
          config['_writeoffSnapshot'] =
              ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
            item: item,
            config: config,
            defaultOrganizationId: defaultOrganizationId,
          );
        }
        item['config'] = config;
      }
      return item;
    }).toList();

    // A production list is one calendar operation containing all of its
    // work items. The sync service sends eligible processing documents in one
    // collection request and keeps per-item outcomes for partial API failures.
    final recordId = await _repository.createRecord(
      workDate: workDate,
      recordType: recordType,
      title: recordType == 'production' && items.length == 1
          ? (items.single['item_name']?.toString() ?? 'Работа')
          : recordType == 'writeoff' && items.length == 1
              ? (items.single['item_name']?.toString() ?? templateTitle)
              : templateTitle,
      employeeName: employeeName,
      employeeRole: employeeRole,
      items: persistedItems,
      syncStatus: hasMoySkladItems ? 'local' : 'not_required',
    );
    return [recordId];
  }
}