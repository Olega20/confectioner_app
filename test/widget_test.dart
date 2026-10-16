import 'package:flutter_test/flutter_test.dart';

import 'package:zakupki_app/main.dart';

void main() {
  testWidgets('Home screen displays the main actions', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ZakupkiApp());

    expect(find.text('Закупки'), findsOneWidget);
    expect(find.text('Эта неделя'), findsOneWidget);
    expect(find.text('Начать закупку'), findsNothing);
    expect(find.text('Рабочие разделы'), findsOneWidget);
  });
}
