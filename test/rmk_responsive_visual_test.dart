import 'dart:io';
import 'dart:convert';

import 'package:confectioner_app/features/production_workplace/production_favorites_page.dart';
import 'package:confectioner_app/features/production_workplace/production_processing_page.dart';
import 'package:confectioner_app/features/production_workplace/production_writeoff_page.dart';
import 'package:confectioner_app/features/production_workplace/production_template_editor_page.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_status_presenter.dart';

import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_page.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_settings_page.dart';
import 'package:confectioner_app/features/production_workplace/production_remote_journal_diagnostics_page.dart';
import 'package:confectioner_app/features/production_workplace/production_settings_appearance_section.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:confectioner_app/app_theme.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_document_dialog.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_documents.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_day_record_card.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_week_strip.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_draft.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_quantity_form.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_repository.dart';
import 'package:confectioner_app/features/production_workplace/production_template_position_config_dialog.dart';
import 'package:confectioner_app/widgets/quantity_keyboard.dart';

const _docId = '12345678-1234-1234-1234-123456789012';
const _longName = 'Чиабатта с курицей и свежими овощами XXL';
const _secondName = 'Шоколадный торт с орехами и кремом';
final _items = <Map<String, dynamic>>[
  {
    'id': 11,
    'item_type': 'writeoff',
    'item_name': _longName,
    'quantity': 1.5,
    'quantity_unit': 'кг',
    'moysklad_plan_id': 'product-one',
    'sync_uuid': 'item-11',
    'config_json': '{}',
    'sync_status': 'synced',
    'moysklad_document_id': _docId,
  },
  {
    'id': 12,
    'item_type': 'writeoff',
    'item_name': _secondName,
    'quantity': 5.0,
    'quantity_unit': 'шт',
    'moysklad_plan_id': 'product-two',
    'sync_uuid': 'item-12',
    'config_json': '{}',
    'sync_status': 'synced',
    'moysklad_document_id': _docId,
  },
];
final _record = <String, dynamic>{
  'id': 1,
  'title': 'Списание за рабочий день',
  'record_type': 'writeoff',
  'work_date': '2026-12-25',
  'employee_role': 'Кондитер',
  'employee_name': 'Александра Константиновна',
  'sync_uuid': 'record-1',
  'items': _items,
};

class _FakeRepository extends ProductionWorkplaceRepository {
  @override
  Future<Map<String, dynamic>?> getRecordById(int recordId) async => _record;
  @override
  Future<List<Map<String, dynamic>>>
  getPendingRemoteOperationJournals() async => [];
}

class _FakeApi extends MoySkladApiClient {
  _FakeApi({this.removed = false});
  final bool removed;
  @override
  Future<Map<String, dynamic>> readCalendarDocument(
    String id, {
    required bool loss,
  }) async {
    return {
      'id': id,
      'name': '01115',
      'externalCode': 'lzakup-workplace-record-record-1-writeoff',
      'meta': {'type': 'loss'},
      'moment': '2026-12-25 16:04:00.000',
      'updated': '2026-12-25 16:05:00.000',
      'description': 'Проверено сотрудником',
      'positions': {
        'meta': {'size': 2},
        'rows': [
          {
            'id': 'pos1',
            'quantity': 2.0,
            'assortment': {
              'meta': {
                'href': 'https://example.test/entity/product/product-one',
              },
            },
          },
          {
            'id': 'pos2',
            'quantity': 5.0,
            'assortment': {
              'meta': {
                'href': 'https://example.test/entity/product/product-two',
              },
            },
          },
        ],
      },
      'applicable': true,
      if (removed) 'isDeleted': true,
    };
  }
}

final _stage = Platform.environment['RMK_VISUAL_STAGE'];
final _baseline = _stage == 'before';
const _qaSizes = [
  (320.0, 568.0, 1.0),
  (360.0, 800.0, 1.0),
  (412.0, 800.0, 1.0),
  (320.0, 568.0, 1.6),
  (360.0, 800.0, 1.6),
  (412.0, 800.0, 1.6),
];
Future<void> _fonts() async {
  final sdk =
      Platform.environment['RMK_AUDIT_FONTS'] ??
      (Platform.environment['FLUTTER_ROOT'] == null
          ? '${File(Platform.resolvedExecutable).parent.parent.parent.path}/material_fonts'
          : '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  expect(
    Directory(sdk).existsSync(),
    isTrue,
    reason: 'Flutter SDK test fonts are required for meaningful layout checks',
  );
  final fonts = FontLoader('Roboto');
  for (final font in Directory(sdk).listSync().whereType<File>().where(
    (f) =>
        f.path.split(Platform.pathSeparator).last.startsWith('roboto-') &&
        f.path.endsWith('.ttf'),
  )) {
    fonts.addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
  }
  await fonts.load();
  final iconFile = File('$sdk/materialicons-regular.otf');
  if (iconFile.existsSync()) {
    final icons = FontLoader('MaterialIcons');
    icons.addFont(
      Future.value(ByteData.sublistView(iconFile.readAsBytesSync())),
    );
    await icons.load();
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_stage == null) return;
  final view = tester.binding.renderViews.first;
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  final layer = view.debugLayer! as OffsetLayer;
  await tester.runAsync(() async {
    final dir = Directory('build/visual_audit/$_stage');
    dir.createSync(recursive: true);
    final image = await layer.toImage(
      Rect.fromLTWH(0, 0, size.width, size.height),
      pixelRatio: 1.0,
    );
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void _configure(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _app(Widget body, double scale, bool dark) => MaterialApp(
  theme: buildAppTheme(darkMode: dark),
  debugShowCheckedModeBanner: false,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: body,
);
void _layoutOk(WidgetTester tester) {
  if (_baseline) {
    final error = tester.takeException();
    if (error != null) {
      // The baseline is intentionally a diagnostic run, not the acceptance test.
      debugPrint('Baseline layout issue: $error');
    }
  } else {
    expect(tester.takeException(), isNull);
  }
}

Future<void> _until(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (target.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(target, findsWidgets);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory databaseDirectory;
  setUpAll(() async {
    await _fonts();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    databaseDirectory = Directory.systemTemp.createTempSync('rmk_ui_audit_');
    await databaseFactory.setDatabasesPath(databaseDirectory.path);
    FlutterSecureStorage.setMockInitialValues({});
    await ProductionWorkplaceRepository().saveProfile({
      'firstName': 'Александра',
      'lastName': 'Константиновна',
      'role': 'Кондитер',
    });
  });
  tearDownAll(() async {
    await DatabaseHelper.instance.close();
    if (await databaseDirectory.exists()) {
      await databaseDirectory.delete(recursive: true);
    }
  });

  for (final (width, height, scale) in _qaSizes) {
    for (final dark in [false, true]) {
      final tag =
          '${width.toInt()}x${height.toInt()}_${scale}_${dark ? 'dark' : 'light'}';
      testWidgets('calendar remote edit: $tag', (tester) async {
        _configure(tester, width, height);
        final review = await CalendarDocuments(
          _FakeRepository(),
          _FakeApi(),
        ).prepare(1);
        bool? result;
        await tester.pumpWidget(
          _app(
            Scaffold(
              appBar: AppBar(title: const Text('Календарь работ')),
              body: ListView(
                children: [
                  ProductionCalendarWeekStrip(
                    selectedDate: DateTime(2026, 12, 25),
                    onDateSelected: (_) {},
                  ),
                  Builder(
                    builder: (context) => ProductionCalendarDayRecordCard(
                      record: _record,
                      highlighted: true,
                      expanded: true,
                      syncing: false,
                      statusText: 'Синхронизировано',
                      statusColor: Colors.green,
                      onRecordTap: () {},
                      onToggleExpanded: () {},
                      onSync: () {},
                      onSendReport: () {},
                      onEdit: () {},
                      onDelete: () {},
                      onRemote: (delete) async {
                        result = await confirmCalendarChange(
                          context,
                          review,
                          delete: delete,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            scale,
            dark,
          ),
        );
        await tester.pumpAndSettle();
        await _capture(tester, 'calendar_$tag');
        _layoutOk(tester);
        final menu = find.byType(CalendarDocumentMenu);
        if (!menu.hitTestable().evaluate().isNotEmpty) {
          await tester.scrollUntilVisible(
            menu,
            120,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Редактировать в МС'));
        await tester.pumpAndSettle();
        await _capture(tester, 'edit_$tag');
        _layoutOk(tester);
        if (_baseline) return;
        expect(find.text('Редактировать в МС'), findsOneWidget);
        final fields = find.byType(TextFormField);
        expect(fields, findsNWidgets(3));
        await tester.ensureVisible(fields.first);
        if (width == 320 && scale == 1 && !dark) {
          await tester.enterText(fields.first, '0');
          await tester.tap(find.text('Сохранить в МС'));
          await tester.pumpAndSettle();
          expect(find.text('Введите число больше нуля'), findsOneWidget);
          expect(result, isNull);
          await tester.ensureVisible(fields.first);
        }
        if (width == 320 && scale == 1.6) {
          tester.view.viewInsets = const FakeViewPadding(bottom: 250);
          await tester.pumpAndSettle();
          await tester.ensureVisible(fields.first);
          await tester.pumpAndSettle();
          expect(fields.first.hitTestable(), findsOneWidget);
          expect(
            tester.getRect(fields.first).bottom,
            lessThanOrEqualTo(height - 250 + 1),
          );
          await _capture(tester, 'edit_ime_$tag');
          _layoutOk(tester);
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          expect(find.text('Сохранить в МС').hitTestable(), findsOneWidget);
          expect(find.text('Отмена').hitTestable(), findsOneWidget);
        }
        await tester.enterText(fields.first, '3,25');
        await tester.ensureVisible(fields.last);
        await tester.enterText(fields.last, 'Уточнено');
        await tester.tap(find.text('Сохранить в МС'));
        await tester.pumpAndSettle();
        expect(result, true);
        expect(review.documents.single.quantities[11], 3.25);
        expect(review.documents.single.description, 'Уточнено');
        _layoutOk(tester);
      });
      testWidgets('quantity entry and keypad: $tag', (tester) async {
        _configure(tester, width, height);
        final draft = ProductionEntryDraft(
          templateItem: const {'source_unit': 'кг', 'quantity_unit': 'шт'},
          name: _longName,
          remoteId: 'item',
          config: const {
            'needsMoySklad': true,
            'entryUnit': 'кг',
            'outputUnit': 'шт',
            'piecesPerWhole': 12,
          },
          isProcessing: false,
        );
        final sourceController = TextEditingController();
        final sourceFocus = FocusNode();
        final quantityFocus = FocusNode();
        addTearDown(draft.dispose);
        addTearDown(sourceController.dispose);
        addTearDown(sourceFocus.dispose);
        addTearDown(quantityFocus.dispose);
        await tester.pumpWidget(
          _app(
            Scaffold(
              appBar: AppBar(title: const Text('Ввод производства')),
              body: Column(
                children: [
                  Expanded(
                    child: ListView(
                      children: [
                        ProductionEntryQuantityForm(
                          entry: draft,
                          currentIndex: 0,
                          isProcessing: false,
                          sourceQuantityController: sourceController,
                          sourceQuantityFocusNode: sourceFocus,
                          onFocusSourceQuantity: () {},
                          quantityFocusNode: quantityFocus,
                          onFocusQuantity: () {},
                          formatNumber: (n) => n.toString(),
                          workDateLabel: '25.12.2026',
                          employeeLabel: 'Кондитер Александра Константиновна',
                        ),
                      ],
                    ),
                  ),
                  QuantityKeyboard(
                    controller: draft.quantityController,
                    onChanged: () {},
                  ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: FilledButton(
                      onPressed: () {},
                      child: const Text('Проверить список'),
                    ),
                  ),
                ],
              ),
            ),
            scale,
            dark,
          ),
        );
        await tester.pumpAndSettle();
        await _capture(tester, 'entry_$tag');
        _layoutOk(tester);
        if (_baseline) return;
        final key = find.widgetWithText(FilledButton, '7');
        expect(key, findsOneWidget);
        expect(tester.getSize(key).height, greaterThanOrEqualTo(44));
        await tester.tap(key);
        expect(draft.quantityController.text, '7');
        await tester.tap(find.byTooltip('Открыть калькулятор'));
        await tester.pumpAndSettle();
        await _capture(tester, 'calculator_$tag');
        _layoutOk(tester);
        expect(
          find.widgetWithText(FilledButton, '=').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Проверить список').hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });
      testWidgets('template settings: $tag', (tester) async {
        _configure(tester, width, height);
        await tester.pumpWidget(
          _app(
            Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  onPressed: () => ProductionTemplatePositionConfigDialog.show(
                    context: context,
                    itemName: _longName,
                    config: const {
                      'piecesPerWhole': 12,
                      'entryUnit': 'шт',
                      'outputUnit': 'шт',
                      'organizationId': 'org',
                      'productsStoreId': 'store',
                      'materialsStoreId': 'store',
                      'needsMoySklad': true,
                    },
                    organizations: const [
                      {
                        'id': 'org',
                        'name':
                            'Кондитерский цех производственное подразделение',
                      },
                    ],
                    stores: const [
                      {
                        'id': 'store',
                        'name':
                            'Линейная 2К2 склад материалов и готовой продукции',
                      },
                    ],
                    isProcessing: false,
                    isWriteoff: false,
                    defaultOrganizationId: 'org',
                  ),
                  child: const Text('Настройки позиции'),
                ),
              ),
            ),
            scale,
            dark,
          ),
        );
        await tester.tap(find.text('Настройки позиции'));
        await tester.pumpAndSettle();
        await _capture(tester, 'template_$tag');
        _layoutOk(tester);
        if (_baseline) return;
        expect(find.text('Сохранить').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
        _layoutOk(tester);
      });
    }
  }

  final routeCases = [
    ('production', 320.0, 568.0, 1.0, false),
    ('processing', 320.0, 568.0, 1.6, true),
    ('writeoff', 360.0, 800.0, 1.0, false),
  ];
  for (final (kind, width, height, scale, dark) in routeCases) {
    testWidgets('actual $kind entry route and review', (tester) async {
      _configure(tester, width, height);
      final template = <String, dynamic>{
        'name': 'Длинное название списка рабочих операций',
        'template_type': kind,
        'items': [
          {
            'item_name': _longName,
            'moysklad_plan_id': 'plan1',
            'source_unit': 'кг',
            'quantity_unit': 'кг',
            'config_json': '{"needsMoySklad":false,"sourceProductName":"Лосось без обработки","sourceUnit":"кг","entryUnit":"кг","outputUnit":"кг"}',
          },
          if (kind != 'processing')
            {
              'item_name': _secondName,
              'moysklad_plan_id': 'plan2',
              'source_unit': 'шт',
              'quantity_unit': 'шт',
              'config_json': '{"needsMoySklad":false}',
            },
        ],
      };
      await tester.pumpWidget(
        _app(ProductionEntryPage(template: template), scale, dark),
      );
      await _until(tester, find.byType(QuantityKeyboard));
      await tester.pumpAndSettle();
      await _capture(tester, 'actual_${kind}_entry');
      _layoutOk(tester);
      if (_baseline) {
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      if (kind == 'processing') {
        final field = find.widgetWithText(TextField, 'Входное количество');
        expect(field.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(field).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byType(QuantityKeyboard)).top + 1,
          ),
        );
      }
      await tester.tap(find.byTooltip('Открыть калькулятор'));
      await tester.pumpAndSettle();
      final activeField = find.widgetWithText(
        TextField,
        kind == 'processing' ? 'Входное количество' : 'Сколько сделано',
      );
      expect(activeField.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(activeField).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byType(QuantityKeyboard)).top + 1,
        ),
      );
      await _capture(tester, 'actual_${kind}_calculator');
      await tester.tap(find.byTooltip('Обычная клавиатура'));
      await tester.pumpAndSettle();
      final firstKey = find.widgetWithText(FilledButton, '8');
      await tester.tap(firstKey);
      if (kind == 'processing') {
        await tester.tap(find.text('Далее'));
        await tester.pumpAndSettle();
        final output = find.widgetWithText(TextField, 'Сколько сделано');
        expect(output.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(output).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byType(QuantityKeyboard)).top + 1,
          ),
        );
        await _capture(tester, 'actual_processing_output');
        await tester.tap(find.byTooltip('Открыть калькулятор'));
        await tester.pumpAndSettle();
        expect(output.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(output).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byType(QuantityKeyboard)).top + 1,
          ),
        );
        await _capture(tester, 'actual_processing_output_calculator');
        await tester.tap(find.byTooltip('Обычная клавиатура'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '4'));
      } else {
        await tester.tap(find.text('Следующая техкарта'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '3'));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('Проверить список'));
      await tester.pumpAndSettle();
      await _capture(tester, 'actual_${kind}_review');
      expect(find.text('Проверка перед сохранением'), findsOneWidget);
      expect(
        find.text('Подтвердить и сохранить').hitTestable(),
        findsOneWidget,
      );
      _layoutOk(tester);
      await tester.tap(find.text('Вернуться к вводу'));
      await tester.pumpAndSettle();
      _layoutOk(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final (width, height, scale, dark) in [
    (320.0, 568.0, 1.6, true),
    (360.0, 800.0, 1.0, false),
  ]) {
    testWidgets(
      'actual workplace and diagnostics settings sections: ${width.toInt()}/$scale',
      (tester) async {
        _configure(tester, width, height);
        await tester.pumpWidget(
          _app(
            ProductionWorkplacePage(themeController: AppThemeController()),
            scale,
            dark,
          ),
        );
        await _until(tester, find.text('Рабочие разделы'));
        await _capture(
          tester,
          width == 320 ? 'actual_workplace' : 'actual_workplace_normal',
        );
        _layoutOk(tester);
        await tester.pumpWidget(
          _app(
            ProductionRemoteJournalDiagnosticsPage(
              repository: ProductionWorkplaceRepository(),
            ),
            scale,
            dark,
          ),
        );
        await _until(tester, find.text('Ручная отправка разрешена'));
        await _capture(
          tester,
          width == 320 ? 'actual_diagnostics' : 'actual_diagnostics_normal',
        );
        _layoutOk(tester);
        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ListView(
                children: [
                  ProductionSettingsAppearanceSection(
                    themeController: AppThemeController(),
                  ),
                ],
              ),
            ),
            scale,
            dark,
          ),
        );
        await tester.pumpAndSettle();
        await _capture(
          tester,
          width == 320 ? 'actual_appearance' : 'actual_appearance_normal',
        );
        _layoutOk(tester);
        final settingsTheme = AppThemeController();
        final settingsRepo = ProductionWorkplaceRepository();
        final initialAccent = await tester.runAsync(
          () => settingsRepo
              .loadSetting('app_accent_color')
              .timeout(const Duration(seconds: 5)),
        );
        await tester.pumpWidget(
          _app(
            ProductionWorkplaceSettingsPage(
              themeController: settingsTheme,
              developerMode: true,
            ),
            scale,
            dark,
          ),
        );
        await _until(tester, find.byType(ListView));
        await _capture(
          tester,
          width == 320 ? 'actual_settings' : 'actual_settings_normal',
        );
        _layoutOk(tester);
        final backup = find.text('Создать резервную копию базы');
        // A center-of-viewport drag can hit the interactive color wheel and write
        // SQLite preferences instead of scrolling. This audit should only inspect
        // the settings layout, so move the actual outer scroll position without
        // dispatching an unrelated pointer gesture to controls on its way.
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(ListView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        Future<void> reveal(Finder target) async {
          position.jumpTo(position.minScrollExtent);
          await tester.pump();
          for (var i = 0; i < 80 && target.evaluate().isEmpty; i++) {
            final next = (position.pixels + 200)
                .clamp(position.minScrollExtent, position.maxScrollExtent)
                .toDouble();
            if (next == position.pixels) break;
            position.jumpTo(next);
            await tester.pump();
          }
          expect(target, findsOneWidget);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          expect(target.hitTestable(), findsOneWidget);
        }

        final channel = find.widgetWithText(
          DropdownButtonFormField<String>,
          'Как передавать отчёт',
        );
        await reveal(channel);
        await _capture(
          tester,
          width == 320
              ? 'actual_settings_channel'
              : 'actual_settings_channel_normal',
        );
        expect(find.text('Системное меню «Поделиться»'), findsOneWidget);
        await tester.tap(channel);
        await tester.pumpAndSettle();
        expect(find.text('Telegram').hitTestable(), findsOneWidget);
        expect(find.text('SMS').hitTestable(), findsOneWidget);
        _layoutOk(tester);
        // Inspect the menu without changing the saved report channel.
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        await reveal(backup);
        await _capture(
          tester,
          width == 320
              ? 'actual_settings_backup'
              : 'actual_settings_backup_normal',
        );
        final savedAccent = await tester.runAsync(
          () => settingsRepo
              .loadSetting('app_accent_color')
              .timeout(const Duration(seconds: 5)),
        );
        expect(
          savedAccent,
          initialAccent,
          reason: 'Inspecting settings must not change the stored accent color',
        );
        expect(settingsTheme.accentColor, isNull);
        _layoutOk(tester);
        await tester.pumpWidget(const SizedBox.shrink());
        settingsTheme.dispose();
      },
    );
  }

  testWidgets('actual cached catalog lists keep actions accessible', (
    tester,
  ) async {
    _configure(tester, 320, 568);
    final repo = ProductionWorkplaceRepository();
    await tester.runAsync(() async {
      final item = {
        'id': 'qa-plan',
        'name': _longName,
        'code': 'QA001',
        'uom': {'name': 'кг'},
      };
      await repo.saveSetting(
        'production_workplace_favorite_plan_ids',
        '["qa-plan"]',
      );
      await repo.saveSetting(
        'production_workplace_favorite_plan_cache',
        jsonEncode({
          'qa-plan': {'plan': item},
        }),
      );
      await repo.saveSetting(
        'production_workplace_favorite_processing_plan_ids',
        '["qa-plan"]',
      );
      await repo.saveSetting(
        'production_workplace_favorite_processing_plan_cache',
        jsonEncode({'qa-plan': item}),
      );
      await repo.saveSetting(
        'production_workplace_favorite_writeoff_product_ids',
        '["qa-plan"]',
      );
      await repo.saveSetting(
        'production_workplace_favorite_writeoff_product_cache',
        jsonEncode({'qa-plan': item}),
      );
    });
    final pages = <(String, Widget, String?)>[
      ('favorites', const ProductionFavoritesPage(), 'Избранные техкарты (1)'),
      ('processing', const ProductionProcessingPage(), null),
      (
        'writeoff',
        const ProductionWriteoffPage(),
        'Избранные товары для списания (1)',
      ),
    ];
    for (final (name, page, expander) in pages) {
      await tester.pumpWidget(_app(page, 1.6, true));
      if (expander != null) {
        final handle = find.text(expander);
        await _until(tester, handle);
        await tester.ensureVisible(handle);
        await tester.tap(handle);
        await tester.pumpAndSettle();
      }
      final title = find.text(_longName);
      await _until(tester, title);
      await tester.ensureVisible(title);
      await tester.pumpAndSettle();
      final menu = find.byTooltip('Действия с позицией');
      await tester.ensureVisible(menu);
      await _capture(tester, 'actual_catalog_$name');
      _layoutOk(tester);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Убрать из избранного'), findsOneWidget);
      _layoutOk(tester);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      if (name == 'writeoff') {
        final checkbox = find.byType(Checkbox);
        await tester.ensureVisible(checkbox.first);
        await tester.tap(checkbox.first);
        await tester.pumpAndSettle();
        expect(find.text('Списать выбранное').hitTestable(), findsOneWidget);
        expect(find.text('Создать список').hitTestable(), findsOneWidget);
        await _capture(tester, 'actual_catalog_writeoff_selected');
        _layoutOk(tester);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('actual template editor no hidden metadata or action overflow', (
    tester,
  ) async {
    _configure(tester, 320, 568);
    final template = <String, dynamic>{
      'name': 'Длинное название списка',
      'template_type': 'production',
      'items': [
        {
          'moysklad_plan_id': 'qa-plan',
          'moysklad_plan_name': _longName,
          'config_json':
              '{"productsStoreId":"qa-store","materialsStoreId":"qa-store"}',
        },
      ],
    };
    await tester.pumpWidget(
      _app(
        ProductionTemplateEditorPage(
          templateType: 'production',
          template: template,
        ),
        1.6,
        true,
      ),
    );
    final add = find.text('Добавить техкарты');
    await _until(tester, add);
    await tester.scrollUntilVisible(
      add,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await _capture(tester, 'actual_template_editor');
    expect(find.text('Сохранить изменения').hitTestable(), findsOneWidget);
    _layoutOk(tester);
    await tester.tap(add);
    await _until(tester, find.byType(ListView));
    final search = find.widgetWithText(TextField, 'Поиск техкарт');
    await tester.scrollUntilVisible(
      search,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await _capture(tester, 'actual_template_editor_catalog');
    _layoutOk(tester);
    expect(find.text('Готово').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.widgetWithText(TextField, 'Название списка'),
      -150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Длинное название списка'), findsOneWidget);
    _layoutOk(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unverified calendar document is not rendered as success', (
    tester,
  ) async {
    final record = <String, dynamic>{
      'sync_status': 'synced',
      'items': [
        {'sync_status': 'remote_edit_check'},
      ],
    };
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            final status = ProductionCalendarStatusPresenter.statusText(record);
            final actual = ProductionCalendarStatusPresenter.statusColor(
              context,
              record,
              status: status,
            );
            final synced = ProductionCalendarStatusPresenter.statusColor(
              context,
              {'sync_status': 'synced'},
              status: 'Готово',
            );
            expect(status, 'Нужна сверка с МС');
            expect(actual, isNot(synced));
            expect(
              actual,
              ProductionCalendarStatusPresenter.itemSyncColor(
                context,
                record['items'][0],
              ),
            );
            return const SizedBox.shrink();
          },
        ),
        1,
        false,
      ),
    );
  });

  testWidgets(
    'remote deletion warning and removed document guards at large font',
    (tester) async {
      _configure(tester, 320, 568);
      final review = await CalendarDocuments(
        _FakeRepository(),
        _FakeApi(),
      ).prepare(1);
      final removed = await CalendarDocuments(
        _FakeRepository(),
        _FakeApi(removed: true),
      ).prepare(1);
      bool? result;
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  FilledButton(
                    onPressed: () async {
                      result = await confirmCalendarChange(
                        context,
                        review,
                        delete: true,
                      );
                    },
                    child: const Text('Подтвердить удаление'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      result = await confirmCalendarChange(
                        context,
                        removed,
                        delete: false,
                      );
                    },
                    child: const Text('Проверить корзину'),
                  ),
                ],
              ),
            ),
          ),
          1.6,
          true,
        ),
      );
      await tester.tap(find.text('Подтвердить удаление'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Остатки могут измениться'), findsOneWidget);
      expect(find.text('Удалить из МС').hitTestable(), findsOneWidget);
      expect(find.text('Отмена').hitTestable(), findsOneWidget);
      await _capture(tester, 'delete_320x568_160_dark');
      _layoutOk(tester);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(result, false);
      await tester.tap(find.text('Проверить корзину'));
      await tester.pumpAndSettle();
      expect(find.text('Уже в корзине МС'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Сохранить в МС'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      _layoutOk(tester);
    },
  );
}
