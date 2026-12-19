import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_draft_factory.dart';

void main() {
  ProductionEntryDraft createDraft({
    Map<String, dynamic> config = const {},
    bool isProcessing = false,
    Map<String, dynamic> templateItem = const {},
  }) {
    return ProductionEntryDraft(
      templateItem: templateItem,
      name: 'Сахар',
      remoteId: 'sugar-id',
      config: Map<String, dynamic>.from(config),
      isProcessing: isProcessing,
    );
  }


  test('factory creates drafts from a production template', () {
    final drafts = ProductionEntryDraftFactory.build({
      'template_type': 'production',
      'items': [
        {
          'item_name': 'Круассан',
          'moysklad_plan_id': 'plan-1',
          'quantity_multiplier': 6,
          'source_unit': 'заготовка',
          'quantity_unit': 'шт',
          'default_quantity': 2,
        },
      ],
    }, isProcessing: false);
    addTearDown(() {
      for (final draft in drafts) {
        draft.dispose();
      }
    });

    expect(drafts, hasLength(1));
    expect(drafts.single.name, 'Круассан');
    expect(drafts.single.remoteId, 'plan-1');
    expect(drafts.single.quantityController.text, '2');
    expect(drafts.single.config['piecesPerWhole'], 6);
  });

  test('factory preserves the saved order of template positions', () {
    final drafts = ProductionEntryDraftFactory.build({
      'template_type': 'production',
      'items': [
        {'item_name': 'Третья', 'moysklad_plan_id': '3'},
        {'item_name': 'Первая', 'moysklad_plan_id': '1'},
        {'item_name': 'Вторая', 'moysklad_plan_id': '2'},
      ],
    }, isProcessing: false);
    addTearDown(() {
      for (final draft in drafts) {
        draft.dispose();
      }
    });

    expect(
      drafts.map((draft) => draft.name),
      ['Третья', 'Первая', 'Вторая'],
    );
    expect(
      drafts.map((draft) => draft.remoteId),
      ['3', '1', '2'],
    );
  });

  test('factory expands processing outputs into separate drafts', () {
    final drafts = ProductionEntryDraftFactory.build({
      'template_type': 'processing',
      'items': [
        {
          'item_name': 'Тесто',
          'config_json': '''
            {"outputs":[
              {"productId":"out-1","productName":"Булочка","unit":"шт","defaultQuantity":4},
              {"productId":"out-2","productName":"Пирог","unit":"кг"}
            ]}
          ''',
        },
      ],
    }, isProcessing: true);
    addTearDown(() {
      for (final draft in drafts) {
        draft.dispose();
      }
    });

    expect(drafts.map((draft) => draft.name), ['Булочка', 'Пирог']);
    expect(drafts.map((draft) => draft.remoteId), ['out-1', 'out-2']);
    expect(drafts.first.quantityController.text, '4');
    expect(drafts.every((draft) => draft.isProcessing), isTrue);
  });

  test('calculates converted MoySklad quantity from entered quantity', () {
    final draft = createDraft(config: {'piecesPerWhole': 12});
    addTearDown(draft.dispose);
    draft.quantityController.text = '2,5';

    expect(draft.enteredQuantity, 2.5);
    expect(draft.moySkladQuantity, 30);
    expect(draft.hasConversion, isTrue);
  });

  test('uses configured entry and output units for normal production', () {
    final draft = createDraft(config: {
      'entryUnit': 'коробка',
      'outputUnit': 'шт',
      'needsMoySklad': false,
    });
    addTearDown(draft.dispose);

    expect(draft.entryUnit, 'коробка');
    expect(draft.outputUnit, 'шт');
    expect(draft.needsMoySklad, isFalse);
  });

  test('processing entry unit follows output unit', () {
    final draft = createDraft(
      isProcessing: true,
      config: {'entryUnit': 'кг', 'outputUnit': 'шт'},
    );
    addTearDown(draft.dispose);

    expect(draft.entryUnit, 'шт');
    expect(draft.outputUnit, 'шт');
  });

  test('falls back to template units when config units are empty', () {
    final draft = createDraft(
      templateItem: {'source_unit': 'л', 'quantity_unit': 'бут'},
    );
    addTearDown(draft.dispose);

    expect(draft.entryUnit, 'л');
    expect(draft.outputUnit, 'бут');
  });
}
