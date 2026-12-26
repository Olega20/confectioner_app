import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_day_record_card.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_deleted_operation_card.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_record_details_dialog.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_quantity_format.dart';
import 'package:confectioner_app/features/production_workplace/production_template_position_config_dialog.dart';

void main() {
  group('Production calendar extracted cards', () {
    testWidgets('shows the locally saved quantity without checking MoySklad', (tester) async {
      final record = <String, dynamic>{
        'id': 1,
        'record_type': 'production',
        'title': 'Торт',
        'employee_role': 'Кондитер',
        'employee_name': 'Анна',
        'items': [
          {
            'id': 10,
            'item_type': 'production',
            'item_name': 'Бисквит',
            'quantity': 1,
            'quantity_unit': 'шт',
            'sync_status': 'synced',
            'moysklad_document_id': 'doc-10',
          },
        ],
      };
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductionCalendarDayRecordCard(
            record: record,
            highlighted: false,
            expanded: false,
            syncing: false,
            statusText: 'Синхронизировано',
            statusColor: Colors.green,
            onRecordTap: () {},
            onToggleExpanded: () {},
            onSync: () {},
            onSendReport: () {},
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      ));
      expect(find.textContaining('1 шт'), findsOneWidget);
      expect(find.textContaining('Проведено в МойСклад'), findsOneWidget);
      expect(find.textContaining('В МойСклад:'), findsNothing);
      expect(find.textContaining('позиции не найдены'), findsNothing);
    });

    testWidgets('record details show only locally saved quantity', (tester) async {
      final record = <String, dynamic>{
        'title': 'Торт',
        'employee_role': 'Кондитер',
        'employee_name': 'Анна',
        'sync_status': 'synced',
        'items': [
          {
            'id': 11,
            'item_type': 'production',
            'item_name': 'Бисквит',
            'quantity': 1,
            'quantity_unit': 'шт',
            'sync_status': 'synced',
            'moysklad_document_id': 'doc-11',
          },
        ],
      };
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => ProductionCalendarRecordDetailsDialog(
                  record: record,
                  reports: const [],
                  statusText: 'Готово',
                  reportStatusText: 'Отчёт ещё не создавался',
                  formatQuantity: ProductionCalendarQuantityFormat.formatQuantity,
                  decodeConfig: ProductionCalendarQuantityFormat.decodeConfig,
                  itemSyncText: (_) => 'Готово',
                  itemSyncColor: (_, _) => Colors.green,
                  onDeleteReport: (_) async {},
                  onEdit: () async {},
                  onRetryUnsent: () async {},
                  onRetryItem: (_) async {},
                ),
              ),
              child: const Text('Открыть запись'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Открыть запись'));
      await tester.pumpAndSettle();
      expect(find.text('Количество: 1 шт'), findsOneWidget);
      expect(find.textContaining('В МойСклад:'), findsNothing);
      expect(find.textContaining('позиции не найдены'), findsNothing);
      expect(find.textContaining('Не удалось проверить количество'), findsNothing);
    });

    testWidgets('renders deleted operation label and quantity', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductionCalendarDeletedOperationCard(
            record: const {'employee_role': 'Кондитер', 'employee_name': 'Анна'},
            item: const {
              'item_name': 'Крем',
              'quantity': 3,
              'quantity_unit': 'кг',
            },
          ),
        ),
      ));
      expect(find.text('Удалено в МойСклад'), findsOneWidget);
      expect(find.textContaining('3 кг'), findsOneWidget);
    });
  });

  group('Production template position configuration', () {
    testWidgets('returns edited coefficient, units, warehouse and MoySklad settings', (tester) async {
      Map<String, dynamic>? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await ProductionTemplatePositionConfigDialog.show(
                context: context,
                itemName: 'Бисквит',
                config: const {
                  'piecesPerWhole': 1,
                  'entryUnit': 'шт',
                  'outputUnit': 'кус.',
                  'defaultQuantity': 0,
                  'organizationId': 'org-1',
                  'productsStoreId': 'store-1',
                  'materialsStoreId': 'store-2',
                  'needsMoySklad': true,
                },
                organizations: const [
                  {'id': 'org-1', 'name': 'Организация'},
                ],
                stores: const [
                  {'id': 'store-1', 'name': 'Готовая продукция'},
                  {'id': 'store-2', 'name': 'Материалы'},
                ],
                isProcessing: false,
                isWriteoff: false,
                defaultOrganizationId: 'org-1',
              );
            },
            child: const Text('Открыть настройки'),
          )),
        ),
      ));
      await tester.tap(find.text('Открыть настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Настройки позиции'), findsOneWidget);
      expect(find.text('Бисквит'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Кратность'), '12');
      await tester.enterText(find.widgetWithText(TextField, 'Единица ввода'), 'шт');
      await tester.enterText(find.widgetWithText(TextField, 'Единица в МойСклад'), 'кус.');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!['piecesPerWhole'], '12');
      expect(result!['entryUnit'], 'шт');
      expect(result!['outputUnit'], 'кус.');
      expect(result!['organizationId'], 'org-1');
      expect(result!['productsStoreId'], 'store-1');
      expect(result!['materialsStoreId'], 'store-2');
      expect(result!['needsMoySklad'], isTrue);
    });
  });
}
