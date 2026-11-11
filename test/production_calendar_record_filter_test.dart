import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_record_filter.dart';

void main() {
  test('keeps deleted operations visible while projecting record items', () {
    final records = <Map<String, dynamic>>[
      {
        'id': 1,
        'title': 'Списание',
        'items': [
          {'id': 11, 'sync_status': 'synced'},
          {'id': 12, 'sync_status': 'deleted'},
        ],
      },
      {
        'id': 2,
        'title': 'Пустая запись',
        'items': const [],
      },
    ];

    final result = ProductionCalendarRecordFilter.apply(records);

    expect(result.activeRecords, hasLength(1));
    expect(result.activeRecords.single['id'], 1);
    expect(result.activeRecords.single['has_deleted_operations'], isTrue);
    expect(
      (result.activeRecords.single['items'] as List)
          .map((item) => item['id']),
      [11, 12],
    );
    expect(result.deletedItems, hasLength(1));
    expect(result.deletedItems.single['record']['id'], 1);
    expect(result.deletedItems.single['item']['id'], 12);
  });
}
