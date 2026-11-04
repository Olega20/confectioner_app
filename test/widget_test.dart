import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/app_theme.dart';
import 'package:confectioner_app/main.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_page.dart';

void main() {
  testWidgets('Application opens the confectioner workplace', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ConfectionerApp(themeController: AppThemeController()),
    );

    expect(find.byType(ProductionWorkplacePage), findsOneWidget);
  });
}
