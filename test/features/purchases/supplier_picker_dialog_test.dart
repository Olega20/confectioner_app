import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/purchases/supplier_picker_dialog.dart';

void main() {
  final suppliers = <Map<String, Object?>>[
    {'id': 1, 'name': 'Поставщик Альфа'},
    {'id': 2, 'name': 'Поставщик Бета'},
  ];

  testWidgets('filters suppliers and closes after saving without framework errors',
      (tester) async {
    int? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog<int>(
                  context: context,
                  builder: (_) => SupplierPickerDialog(suppliers: suppliers),
                );
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('Поменять поставщика'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Бета');
    await tester.pumpAndSettle();
    expect(find.text('Поставщик Альфа'), findsNothing);
    expect(find.text('Поставщик Бета'), findsOneWidget);

    await tester.tap(find.text('Поставщик Бета'));
    await tester.pump();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(result, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancel closes dialog without framework errors', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                showDialog<int>(
                  context: context,
                  builder: (_) => SupplierPickerDialog(suppliers: suppliers),
                );
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    expect(find.text('Поменять поставщика'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
