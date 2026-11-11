import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';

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
