import 'package:confectioner_app/diagnostics/diagnostic_mode_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('diagnostic mode can be activated from any screen', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: DiagnosticModeOverlay(
          child: Scaffold(body: Center(child: Text('Рабочий экран'))),
        ),
      ),
    );

    expect(find.text('Рабочий экран'), findsOneWidget);
    expect(find.byTooltip('Режим диагностики'), findsOneWidget);

    await tester.tap(find.byTooltip('Режим диагностики'));
    await tester.pump();

    expect(
      find.text('Обведи пальцем проблемную область экрана'),
      findsOneWidget,
    );
  });
}
