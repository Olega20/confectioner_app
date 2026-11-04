import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_quantity_rules.dart';

void main() {
  group('whole product conversion', () {
    test('converts whole cakes to pieces using a configured ratio', () {
      expect(
        ProductionQuantityRules.convertWholeToPieces(
          wholeQuantity: 10,
          piecesPerWhole: 12,
        ),
        120,
      );
    });

    test('requires an explicit review before confirming the conversion', () {
      expect(
        ProductionQuantityRules.validateWholeToPieces(
          wholeQuantity: 10,
          piecesPerWhole: 12,
          conversionReviewed: false,
        ),
        contains('Подтверди'),
      );
      expect(
        ProductionQuantityRules.validateWholeToPieces(
          wholeQuantity: 10,
          piecesPerWhole: 12,
          conversionReviewed: true,
        ),
        isNull,
      );
    });

    test('rejects fractional piece counts', () {
      expect(
        ProductionQuantityRules.validateWholeToPieces(
          wholeQuantity: 0.5,
          piecesPerWhole: 3,
          conversionReviewed: true,
        ),
        contains('должно быть целым'),
      );
    });
  });

  group('processing yield validation', () {
    test('converts kg and grams before comparing output', () {
      final result = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: 1,
        inputUnit: 'кг',
        outputs: const [
          ProcessingOutputQuantity(name: 'Продукт A', quantity: 600, unit: 'г'),
          ProcessingOutputQuantity(name: 'Продукт B', quantity: 0.4, unit: 'кг'),
        ],
      );

      expect(result.isValid, isTrue);
      expect(result.normalizedInput, 1000);
      expect(result.normalizedOutput, closeTo(1000, 0.000001));
    });

    test('converts normalized remainder back to kilograms', () {
      expect(ProductionQuantityRules.fromBaseQuantity(4000, 'кг'), 4);
      expect(ProductionQuantityRules.fromBaseQuantity(4, 'г'), 4);
    });

    test('calculates automatic loss from input minus all outputs', () {
      expect(
        ProductionQuantityRules.remainingQuantity(
          inputQuantity: 20,
          inputUnit: 'кг',
          outputs: const [
            ProcessingOutputQuantity(name: 'Лосось чистый', quantity: 15, unit: 'кг'),
            ProcessingOutputQuantity(name: 'Лосось на киш', quantity: 1, unit: 'кг'),
          ],
        ),
        4,
      );
    });

    test('does not invent a loss when output units cannot be compared', () {
      expect(
        ProductionQuantityRules.remainingQuantity(
          inputQuantity: 1,
          inputUnit: 'кг',
          outputs: const [
            ProcessingOutputQuantity(name: 'Порции', quantity: 12, unit: 'шт'),
          ],
        ),
        isNull,
      );
    });

    test('rejects output above input when dimensions match', () {
      final result = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: 5,
        inputUnit: 'кг',
        outputs: const [
          ProcessingOutputQuantity(name: 'Продукт A', quantity: 4, unit: 'кг'),
          ProcessingOutputQuantity(name: 'Продукт B', quantity: 1.2, unit: 'кг'),
        ],
      );

      expect(result.isValid, isFalse);
      expect(result.message, contains('превышает вход'));
    });

    test('requires a configured ratio when whole cakes become slices', () {
      final result = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: 10,
        inputUnit: 'тортов',
        maxTotalOutputPerInput: 12,
        outputs: const [
          ProcessingOutputQuantity(
            name: 'Наполеон, кусочки',
            quantity: 120,
            unit: 'кус.',
          ),
        ],
      );

      expect(result.isValid, isTrue);
    });

    test('requires a configured ratio for different dimensions', () {
      final result = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: 1,
        inputUnit: 'кг',
        outputs: const [
          ProcessingOutputQuantity(name: 'Порции', quantity: 12, unit: 'шт'),
        ],
      );

      expect(result.isValid, isFalse);
      expect(result.message, contains('коэффициент'));
    });

    test('accepts different dimensions only with an explicit yield ratio', () {
      final result = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: 1,
        inputUnit: 'кг',
        maxTotalOutputPerInput: 12,
        outputs: const [
          ProcessingOutputQuantity(name: 'Порции', quantity: 12, unit: 'шт'),
        ],
      );

      expect(result.isValid, isTrue);
    });
  });
}
