import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_quantity_form.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProductionEntryQuantityForm', () {
    late ProductionEntryDraft entry;
    late TextEditingController sourceQuantityController;
    late FocusNode sourceQuantityFocusNode;
    late FocusNode quantityFocusNode;

    setUp(() {
      entry = ProductionEntryDraft(
        templateItem: const {'source_unit': 'кг', 'quantity_unit': 'кг'},
        name: 'Шоколадный торт',
        remoteId: 'product-1',
        config: const {'needsMoySklad': false},
        isProcessing: false,
      );
      entry.quantityController.text = '12';
      sourceQuantityController = TextEditingController(text: '3');
      sourceQuantityFocusNode = FocusNode();
      quantityFocusNode = FocusNode();
    });

    tearDown(() {
      entry.dispose();
      sourceQuantityController.dispose();
      sourceQuantityFocusNode.dispose();
      quantityFocusNode.dispose();
    });

    testWidgets('shows quantity, date, employee and local-only status',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProductionEntryQuantityForm(
              entry: entry,
              currentIndex: 2,
              isProcessing: false,
              sourceQuantityController: sourceQuantityController,
              sourceQuantityFocusNode: sourceQuantityFocusNode,
              onFocusSourceQuantity: () {},
              quantityFocusNode: quantityFocusNode,
              onFocusQuantity: () {},
              formatNumber: (value) => value.toString(),
              workDateLabel: '12.11.2026',
              employeeLabel: 'Кондитер Анна',
            ),
          ),
        ),
      );

      expect(find.text('Шоколадный торт'), findsOneWidget);
      expect(find.text('Эта работа сохранится только в календаре.'), findsOneWidget);
      expect(find.text('Дата: 12.11.2026'), findsOneWidget);
      expect(find.text('Сотрудник: Кондитер Анна'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);
    });

    testWidgets('shows processing source quantity and conversion',
        (tester) async {
      entry.dispose();
      entry = ProductionEntryDraft(
        templateItem: const {'source_unit': 'кг', 'quantity_unit': 'шт'},
        name: 'Пирожные',
        remoteId: 'product-2',
        config: const {
          'needsMoySklad': true,
          'sourceProductName': 'Бисквит',
          'sourceUnit': 'кг',
          'entryUnit': 'шт',
          'outputUnit': 'шт',
          'piecesPerWhole': 2,
        },
        isProcessing: true,
      );
      entry.quantityController.text = '4';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProductionEntryQuantityForm(
              entry: entry,
              currentIndex: 0,
              isProcessing: true,
              sourceQuantityController: sourceQuantityController,
              sourceQuantityFocusNode: sourceQuantityFocusNode,
              onFocusSourceQuantity: () {},
              quantityFocusNode: quantityFocusNode,
              onFocusQuantity: () {},
              formatNumber: (value) => value.toStringAsFixed(0),
              workDateLabel: '12.11.2026',
              employeeLabel: 'Кондитер Анна',
            ),
          ),
        ),
      );

      expect(find.text('Исходный продукт: Бисквит'), findsOneWidget);
      expect(find.text('Сколько исходного продукта использовано'), findsOneWidget);
      expect(find.text('Пересчёт для МойСклад'), findsOneWidget);
      expect(find.text('4 шт × 2 = 8 шт'), findsOneWidget);
    });
  });
}
