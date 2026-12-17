import 'package:material_ui/material_ui.dart';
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

    // The global API indicator starts an asynchronous connectivity check.
    // Let its five-second lookup timeout settle, then unmount the app so its
    // periodic refresh timer is cancelled before the test ends.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
