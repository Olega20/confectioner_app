import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_template_catalog_item_tile.dart';

void main() {
  testWidgets('catalog tile toggles selection and exposes configuration',
      (tester) async {
    var selected = false;
    var configured = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProductionTemplateCatalogItemTile(
            item: const {'name': 'Булочка', 'code': 'B-01'},
            selected: false,
            coefficient: null,
            onSelectionChanged: (value) => selected = value,
            onConfigure: () => configured = true,
          ),
        ),
      ),
    );

    expect(find.text('Булочка'), findsOneWidget);
    expect(find.text('Код: B-01'), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    expect(selected, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProductionTemplateCatalogItemTile(
            item: const {'name': 'Булочка'},
            selected: true,
            coefficient: 2,
            onSelectionChanged: (value) => selected = value,
            onConfigure: () => configured = true,
          ),
        ),
      ),
    );
    expect(find.text('Коэффициент: 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Настроить позицию'));
    expect(configured, isTrue);
  });
}
