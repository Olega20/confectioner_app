import 'dart:convert';

import 'package:confectioner_app/diagnostics/diagnostic_mode_overlay.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_diagnostics_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeDiagnosticsRepository
    extends ProductionWorkplaceDiagnosticsRepository {
  @override
  Future<Map<String, int>> getStatusCounts() async => {
    'pending_sync': 3,
    'pending_reports': 1,
  };

  @override
  Future<List<Map<String, dynamic>>> getPendingRemoteOperationJournals() async =>
      [
        {'record_id': 1, 'item_id': 2},
      ];

  @override
  Future<List<Map<String, dynamic>>> getSyncIssues({int limit = 100}) async =>
      [
        {'sync_status': 'error', 'item_type': 'production'},
      ];
}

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

  testWidgets('selected region diagnostic is copied as text JSON', (tester) async {
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: DiagnosticModeOverlay(
          diagnosticsRepository: _FakeDiagnosticsRepository(),
          child: const Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 240,
                height: 180,
                child: Center(child: Text('Проблемный элемент')),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Режим диагностики'));
    await tester.pump();
    await tester.dragFrom(const Offset(20, 40), const Offset(140, 100));
    await tester.pumpAndSettle();

    expect(copiedText, isNotNull);
    final report = jsonDecode(copiedText!) as Map<String, dynamic>;
    expect(report['format'], 'confectioner_diagnostic_v2');
    expect((report['diagnostic_id'] as String), startsWith('diag-'));
    expect(report['selection'], isA<Map<String, dynamic>>());
    expect(report['ui_tree'], isA<List<dynamic>>());
    expect(report['application_state']['pending_sync_items'], 3);
    expect(report['application_state']['pending_reports'], 1);
    expect(report['privacy']['screenshot_included'], isFalse);
    expect(report['privacy']['raw_database_included'], isFalse);
    expect(report['privacy']['credentials_included'], isFalse);
    expect(find.textContaining('Диагностика скопирована'), findsOneWidget);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });
}
