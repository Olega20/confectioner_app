import 'package:flutter_test/flutter_test.dart';

import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_record_payload_builder.dart';

void main() {
  ProductionEntryDraft? draft;

  setUp(() {
    draft = null;
  });

  tearDown(() {
    draft?.dispose();
  });

  test('builds separate local production item payloads', () {
    draft = ProductionEntryDraft(
      templateItem: const {'source_unit': 'шт', 'quantity_unit': 'шт'},
      name: 'Торт',
      remoteId: 'plan-cake',
      config: const {'needsMoySklad': false},
      isProcessing: false,
    )..quantityController.text = '3';

    final result = const ProductionEntryRecordPayloadBuilder().build(
      entries: [draft!],
      activeTemplate: const {'name': 'Смена'},
      isWriteoff: false,
      isProcessing: false,
      sourceQuantityText: '',
    );

    expect(result.recordType, 'production');
    expect(result.hasMoySkladItems, isFalse);
    expect(result.items.single['item_type'], 'manual');
    expect(result.items.single['quantity'], 3);
    expect(result.items.single['sync_status'], 'not_required');
  });

  test('builds one processing document with source and all output quantities', () {
    draft = ProductionEntryDraft(
      templateItem: const {
        'moysklad_plan_id': 'plan-source',
        'quantity_unit': 'шт',
      },
      name: 'Пирожные',
      remoteId: 'product-output',
      config: const {
        'sourceUnit': 'кг',
        'sourceProductId': 'product-source',
        'sourceProductName': 'Бисквит',
        'outputProductId': 'product-output',
        'outputUnit': 'шт',
        'piecesPerWhole': 2,
      },
      isProcessing: true,
    )..quantityController.text = '4';

    final result = const ProductionEntryRecordPayloadBuilder().build(
      entries: [draft!],
      activeTemplate: const {'name': 'Переработка бисквита'},
      isWriteoff: false,
      isProcessing: true,
      sourceQuantityText: '2,5',
    );

    expect(result.recordType, 'processing');
    expect(result.hasMoySkladItems, isTrue);
    expect(result.items, hasLength(1));
    expect(result.items.single['quantity'], 2.5);
    final config = result.items.single['config'] as Map;
    expect(config['sourceQuantity'], 2.5);
    expect((config['outputs'] as List).single['quantity'], 8);
  });

  test('rejects empty entry lists', () {
    expect(
      () => const ProductionEntryRecordPayloadBuilder().build(
        entries: const [],
        activeTemplate: const {},
        isWriteoff: false,
        isProcessing: false,
        sourceQuantityText: '',
      ),
      throwsArgumentError,
    );
  });
}
