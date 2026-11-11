import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_quantity_validator.dart';

void main() {
  late ProductionEntryDraft draft;

  setUp(() {
    draft = ProductionEntryDraft(
      templateItem: const {'quantity_unit': 'кг'},
      name: 'Сахар',
      remoteId: 'product-sugar',
      config: const {},
      isProcessing: false,
    );
  });

  tearDown(() => draft.dispose());

  test('rejects malformed and negative quantities with the row index', () {
    const validator = ProductionEntryQuantityValidator();
    draft.quantityController.text = '-2';
    final negative = validator.validate(
      entries: [draft],
      isProcessing: false,
    );
    expect(negative.isValid, isFalse);
    expect(negative.invalidEntryIndex, 0);

    draft.quantityController.text = 'abc';
    final malformed = validator.validate(
      entries: [draft],
      isProcessing: false,
    );
    expect(malformed.isValid, isFalse);
    expect(malformed.invalidEntryIndex, 0);
  });

  test('requires at least one positive quantity', () {
    const validator = ProductionEntryQuantityValidator();
    final result = validator.validate(
      entries: [draft],
      isProcessing: false,
    );
    expect(result.isValid, isFalse);
    expect(result.message, contains('хотя бы для одной техкарты'));
  });

  test('accepts a positive quantity and skips zero quantities', () {
    const validator = ProductionEntryQuantityValidator();
    draft.quantityController.text = '0';
    final skipped = validator.validate(
      entries: [draft],
      isProcessing: false,
    );
    expect(skipped.isValid, isFalse);

    draft.quantityController.text = '2,5';
    final valid = validator.validate(
      entries: [draft],
      isProcessing: false,
    );
    expect(valid.isValid, isTrue);
  });
}
