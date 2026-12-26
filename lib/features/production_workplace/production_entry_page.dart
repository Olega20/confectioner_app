import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'production_calendar_page.dart';
import 'production_entry_draft.dart';
import 'production_entry_draft_factory.dart';
import 'production_entry_quantity_validator.dart';
import 'production_entry_quantity_form.dart';
import 'production_entry_record_payload_builder.dart';
import 'production_entry_save_coordinator.dart';
import 'production_entry_manual_send_coordinator.dart';
import 'production_workplace_notifications.dart';
import '../../widgets/quantity_keyboard.dart';
import 'production_template_editor_page.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';
import '../../widgets/app_date_picker.dart';

class ProductionEntryPage extends StatefulWidget {
  const ProductionEntryPage({
    super.key,
    required this.template,
    this.singleItem = false,
  });

  final Map<String, dynamic> template;
  final bool singleItem;

  @override
  State<ProductionEntryPage> createState() => _ProductionEntryPageState();
}

class _ProductionEntryPageState extends State<ProductionEntryPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final ProductionWorkplaceSyncService _syncService =
      ProductionWorkplaceSyncService();
  final TextEditingController _sourceQuantityController =
      TextEditingController();
  final FocusNode _sourceQuantityFocusNode = FocusNode();
  final FocusNode _quantityFocusNode = FocusNode();
  final GlobalKey _sourceFieldKey = GlobalKey(debugLabel: 'source-quantity');
  final GlobalKey _quantityFieldKey = GlobalKey(debugLabel: 'work-quantity');
  bool _sourceQuantityActive = false;

  late List<ProductionEntryDraft> _entries;
  late Map<String, dynamic> _activeTemplate;
  int _currentIndex = 0;
  bool _saving = false;
  bool _loading = true;
  String _employeeName = '';
  String _employeeRole = 'Кондитер';
  DateTime _workDate = DateTime.now();

  bool get _isWriteoff => _activeTemplate['template_type'] == 'writeoff';
  bool get _isProcessing => _activeTemplate['template_type'] == 'processing';
  List<ProductionEntryDraft> get _activeEntries => _entries.where((entry) {
    final raw = entry.quantityController.text.trim().replaceAll(',', '.');
    final quantity = double.tryParse(raw);
    return raw.isNotEmpty &&
        quantity != null &&
        quantity.isFinite &&
        quantity > 0;
  }).toList();
  bool get _hasConversion => _activeEntries.any((entry) => entry.hasConversion);
  ProductionEntryDraft get _current => _entries[_currentIndex];

  @override
  void initState() {
    super.initState();
    _activeTemplate = Map<String, dynamic>.from(widget.template);
    _entries = ProductionEntryDraftFactory.build(
      _activeTemplate,
      isProcessing: _isProcessing,
    );
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final profile = await _repository.loadProfile();
    final employeeKey = _repository.employeeProfileKey(profile);
    final loadedSettings = await Future.wait<Object>([
      _repository.loadEmployeeTechCardConfigs(employeeKey),
      _repository.loadSettings(const [
        'production_workplace_default_organization_id',
        'production_workplace_default_organization_name',
        'production_workplace_default_products_store_id',
        'production_workplace_default_products_store_name',
        'production_workplace_default_materials_store_id',
        'production_workplace_default_materials_store_name',
      ]),
    ]);
    final employeeConfigs = loadedSettings[0] as Map<String, dynamic>;
    final settings = loadedSettings[1] as Map<String, String>;
    final defaultOrganizationId =
        (settings['production_workplace_default_organization_id'] ?? '').trim();
    final defaultOrganizationName =
        (settings['production_workplace_default_organization_name'] ?? '')
            .trim();
    final defaultProductsStoreId =
        (settings['production_workplace_default_products_store_id'] ?? '')
            .trim();
    final defaultProductsStoreName =
        (settings['production_workplace_default_products_store_name'] ?? '')
            .trim();
    final defaultMaterialsStoreId =
        (settings['production_workplace_default_materials_store_id'] ?? '')
            .trim();
    final defaultMaterialsStoreName =
        (settings['production_workplace_default_materials_store_name'] ?? '')
            .trim();
    for (final entry in _entries) {
      final saved = employeeConfigs[entry.remoteId];
      final savedConfig = saved is Map
          ? Map<String, dynamic>.from(saved)
          : <String, dynamic>{};
      final catalogEntryUnit = entry.config['entryUnit'];
      final catalogOutputUnit = entry.config['outputUnit'];
      entry.config.addAll(savedConfig);
      if ((entry.config['organizationId']?.toString().trim() ?? '').isEmpty &&
          defaultOrganizationId.isNotEmpty) {
        entry.config['organizationId'] = defaultOrganizationId;
        entry.config['organizationName'] = defaultOrganizationName;
      }
      if ((entry.config['productsStoreId']?.toString().trim() ?? '').isEmpty &&
          defaultProductsStoreId.isNotEmpty) {
        entry.config['productsStoreId'] = defaultProductsStoreId;
        entry.config['productsStoreName'] = defaultProductsStoreName;
      }
      if ((entry.config['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
        final fallbackStoreId = defaultMaterialsStoreId.isNotEmpty
            ? defaultMaterialsStoreId
            : defaultProductsStoreId;
        if (fallbackStoreId.isNotEmpty) {
          entry.config['materialsStoreId'] = fallbackStoreId;
          entry.config['materialsStoreName'] =
              defaultMaterialsStoreId.isNotEmpty
              ? defaultMaterialsStoreName
              : defaultProductsStoreName;
        }
      }
      // A stale employee profile may contain the old fallback "шт". For
      // write-offs, the current MoySklad assortment unit is authoritative.
      if (_isWriteoff) {
        if (catalogEntryUnit?.toString().trim().isNotEmpty == true) {
          entry.config['entryUnit'] = catalogEntryUnit;
        }
        if (catalogOutputUnit?.toString().trim().isNotEmpty == true) {
          entry.config['outputUnit'] = catalogOutputUnit;
        }
      }
      entry.config.putIfAbsent('productsStoreId', () => null);
      entry.config.putIfAbsent('productsStoreName', () => '');
      entry.config.putIfAbsent('materialsStoreId', () => null);
      entry.config.putIfAbsent('materialsStoreName', () => '');
      entry.config.putIfAbsent('piecesPerWhole', () => 1);
      entry.config.putIfAbsent('defaultQuantity', () => 0);
      entry.config.putIfAbsent('entryUnit', () => 'шт');
      entry.config.putIfAbsent('outputUnit', () => 'шт');
      entry.config.putIfAbsent('needsMoySklad', () => true);
      entry.quantityController.text =
          ((entry.config['defaultQuantity'] as num?)?.toDouble() ?? 0) > 0
          ? (entry.config['defaultQuantity'] as num).toString()
          : '';
    }
    if (!mounted) return;
    setState(() {
      _employeeName = [
        profile['firstName']?.toString().trim() ?? '',
        profile['lastName']?.toString().trim() ?? '',
      ].where((part) => part.isNotEmpty).join(' ');
      _employeeRole = profile['role']?.toString() ?? 'Кондитер';
      _loading = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _entries.isNotEmpty) {
        if (_isProcessing) {
          _focusSourceQuantityField();
        } else {
          _focusQuantityField();
        }
      }
    });
  }

  @override
  void dispose() {
    _sourceQuantityController.dispose();
    _sourceQuantityFocusNode.dispose();
    _quantityFocusNode.dispose();
    for (final entry in _entries) {
      entry.dispose();
    }
    super.dispose();
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String _formatNumber(double value) {
    if ((value - value.roundToDouble()).abs() < 0.000001) {
      return value.round().toString();
    }
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.0+$'), '');
  }

  Future<void> _chooseDate() async {
    final now = DateTime.now();
    final selected = await showAppDatePicker(
      context: context,
      initialDate: _workDate,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 3),
      title: 'Дата выполненных работ',
    );
    if (selected != null && mounted) setState(() => _workDate = selected);
  }

  void _focusQuantityField() {
    if (!mounted) return;
    if (_sourceQuantityActive) {
      setState(() => _sourceQuantityActive = false);
    }
    FocusScope.of(context).requestFocus(_quantityFocusNode);
    _quantityFocusNode.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final fieldContext = _quantityFieldKey.currentContext;
      if (mounted && fieldContext != null) {
        Scrollable.ensureVisible(
          fieldContext,
          duration: const Duration(milliseconds: 150),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _focusSourceQuantityField() {
    if (!mounted) return;
    setState(() => _sourceQuantityActive = true);
    FocusScope.of(context).requestFocus(_sourceQuantityFocusNode);
    _sourceQuantityFocusNode.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final fieldContext = _sourceFieldKey.currentContext;
      if (mounted && fieldContext != null) {
        Scrollable.ensureVisible(
          fieldContext,
          duration: const Duration(milliseconds: 150),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _onKeyboardModeChanged(bool _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final fieldContext =
          (_sourceQuantityActive ? _sourceFieldKey : _quantityFieldKey)
              .currentContext;
      if (fieldContext != null) {
        Scrollable.ensureVisible(
          fieldContext,
          duration: const Duration(milliseconds: 150),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _onQuantityKeyboardChanged() {
    if (mounted) setState(() {});
  }

  void _setCurrentIndex(int index) {
    if (index < 0 || index >= _entries.length) return;
    setState(() {
      _currentIndex = index;
      _sourceQuantityActive = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusQuantityField();
    });
  }

  bool _validateQuantities() {
    final sourceQuantity = double.tryParse(
      _sourceQuantityController.text.trim().replaceAll(',', '.'),
    );
    const validator = ProductionEntryQuantityValidator();
    final result = validator.validate(
      entries: _entries,
      isProcessing: _isProcessing,
      sourceQuantity: sourceQuantity,
    );
    if (result.isValid) return true;
    final invalidIndex = result.invalidEntryIndex;
    if (invalidIndex != null) _setCurrentIndex(invalidIndex);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message ?? 'Проверь введённые количества.'),
      ),
    );
    return false;
  }

  Future<bool> _showPreview() async {
    if (!_validateQuantities()) return false;
    var conversionReviewed = !_hasConversion;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 16,
          ),
          titlePadding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
          contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          actionsOverflowButtonSpacing: 4,
          title: const Text('Проверка перед сохранением'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${_isWriteoff
                        ? 'Списание'
                        : _isProcessing
                        ? 'Переработка'
                        : 'Производство'} • ${_activeTemplate['name']}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                  if (_isProcessing) ...[
                    Text(
                      'Исходный продукт: ${_activeEntries.first.config['sourceProductName'] ?? 'не выбран'}',
                    ),
                    Text(
                      'Вход: ${_formatNumber(double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)} ${_activeEntries.first.config['sourceUnit'] ?? 'кг'}',
                    ),
                    const SizedBox(height: 8),
                  ],
                  for (final entry in _activeEntries) ...[
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entry.name,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Выход: ${_formatNumber(entry.enteredQuantity)} ${entry.entryUnit}',
                          ),
                          if (entry.hasConversion)
                            Text(
                              'Будет передано: ${_formatNumber(entry.moySkladQuantity)} ${entry.outputUnit}',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          Text(
                            entry.needsMoySklad
                                ? 'Будет отправлено автоматически'
                                : 'Только запись в календаре',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (entry.needsMoySklad &&
                              (entry.config['productsStoreId']
                                      ?.toString()
                                      .isEmpty ??
                                  true))
                            Text(
                              'Не выбран склад готовой продукции',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          if (!_isWriteoff &&
                              entry.needsMoySklad &&
                              (entry.config['materialsStoreId']
                                      ?.toString()
                                      .isEmpty ??
                                  true))
                            Text(
                              'Не выбран склад материалов',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_hasConversion) ...[
                    const SizedBox(height: 4),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: conversionReviewed,
                      onChanged: (value) => setDialogState(
                        () => conversionReviewed = value ?? false,
                      ),
                      title: const Text('Проверил пересчёт количества'),
                      subtitle: const Text(
                        'Например: 10 целых тортов × 12 кусочков = 120 кусочков в учёте.',
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text('Сотрудник: $_employeeRole $_employeeName'),
                  Text('Дата работ: ${_dateKey(_workDate)}'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Вернуться к вводу'),
            ),
            FilledButton(
              onPressed: conversionReviewed
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: const Text('Подтвердить и сохранить'),
            ),
          ],
        ),
      ),
    );
    return result == true;
  }

  Future<void> _showEntryList() async {
    final selectedIndex = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Позиции списка'),
        content: SizedBox(
          width: 420,
          height: 420,
          child: ListView.separated(
            itemCount: _entries.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final entry = _entries[index];
              final quantity = entry.quantityController.text.trim();
              return ListTile(
                leading: CircleAvatar(child: Text('${index + 1}')),
                title: Text(entry.name),
                subtitle: Text(
                  quantity.isEmpty
                      ? 'Количество не введено'
                      : '$quantity ${entry.entryUnit}',
                ),
                trailing: index == _currentIndex
                    ? const Icon(Icons.play_arrow)
                    : null,
                onTap: () => Navigator.pop(dialogContext, index),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
    if (selectedIndex != null && mounted) {
      _setCurrentIndex(selectedIndex);
    }
  }

  Future<void> _editCurrentList() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProductionTemplateEditorPage(
          templateType:
              _activeTemplate['template_type']?.toString() ?? 'production',
          template: _activeTemplate,
        ),
      ),
    );
    if (saved != true || !mounted) return;

    final templateId = _activeTemplate['id'];
    final templates = await _repository.getTemplates(
      templateType: _activeTemplate['template_type']?.toString(),
    );
    final matches = templates.where((template) => template['id'] == templateId);
    if (matches.isEmpty || !mounted) return;
    final updatedTemplate = Map<String, dynamic>.from(matches.first);
    final oldSourceProductId = _entries.isNotEmpty
        ? _entries.first.config['sourceProductId']?.toString()
        : null;
    final oldSourceUnit = _entries.isNotEmpty
        ? _entries.first.config['sourceUnit']?.toString()
        : null;
    final oldQuantities = <String, String>{
      for (final entry in _entries)
        if (entry.remoteId.isNotEmpty)
          entry.remoteId: entry.quantityController.text,
    };
    for (final entry in _entries) {
      entry.dispose();
    }
    setState(() {
      _activeTemplate = updatedTemplate;
      _entries = ProductionEntryDraftFactory.build(
        updatedTemplate,
        isProcessing: updatedTemplate['template_type'] == 'processing',
      );
      final newSourceProductId = _entries.isNotEmpty
          ? _entries.first.config['sourceProductId']?.toString()
          : null;
      final newSourceUnit = _entries.isNotEmpty
          ? _entries.first.config['sourceUnit']?.toString()
          : null;
      if (_isProcessing &&
          (oldSourceProductId != newSourceProductId ||
              oldSourceUnit != newSourceUnit)) {
        _sourceQuantityController.clear();
      }
      for (final entry in _entries) {
        final savedQuantity = oldQuantities[entry.remoteId];
        if (savedQuantity != null) {
          entry.quantityController.text = savedQuantity;
        }
      }
      if (_currentIndex >= _entries.length) {
        _currentIndex = _entries.length - 1;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Список обновлён. Введённые количества сохранены для совпадающих позиций.',
        ),
      ),
    );
  }

  Future<void> _sendSavedRecordsInBackground(
    List<int> recordIds, {
    required bool isWriteoff,
  }) async {
    if (recordIds.length != 1) {
      throw StateError(
        'Список должен быть сохранён одной записью календаря. '
        'Пакетная отправка нескольких отдельных записей запрещена.',
      );
    }
    final summary = await ProductionEntryManualSendCoordinator().send(
      recordId: recordIds.single,
      sendRecord: (recordId) => isWriteoff
          ? _syncService.syncWriteoffRecord(recordId)
          : _syncService.syncProductionRecord(recordId),
    );
    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification(alert: !summary.success);
    } catch (_) {
      // Notification rendering must not change the durable sync result.
    }
  }

  Future<void> _saveRecord() async {
    if (_saving) return;
    // Never block local persistence because another remote request is unresolved.
    // The complete entry is saved to SQLite first; the sync coordinator then
    // reports the active lock without losing the user's quantities.
    if (_employeeName.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала заполни профиль сотрудника.')),
      );
      return;
    }
    final approved = await _showPreview();
    if (!approved || !mounted) return;

    setState(() => _saving = true);
    try {
      final payload = const ProductionEntryRecordPayloadBuilder().build(
        entries: _activeEntries,
        activeTemplate: _activeTemplate,
        isWriteoff: _isWriteoff,
        isProcessing: _isProcessing,
        sourceQuantityText: _sourceQuantityController.text,
      );
      final recordType = payload.recordType;
      final items = payload.items;
      final hasMoySkladItems = payload.hasMoySkladItems;

      if (recordType == 'writeoff') {
        final duplicates = <String, Map<String, dynamic>>{};
        for (final item in items) {
          if (item['item_type'] != 'writeoff') continue;
          final productId = item['moysklad_plan_id']?.toString().trim() ?? '';
          if (productId.isEmpty || duplicates.containsKey(productId)) continue;
          final previous = await _repository.getLatestWriteoffRecordForProduct(
            workDate: _dateKey(_workDate),
            productId: productId,
          );
          if (previous != null) duplicates[productId] = previous;
        }

        if (duplicates.isNotEmpty && mounted) {
          final duplicateLines = <String>[];
          for (final item in items) {
            final productId = item['moysklad_plan_id']?.toString().trim() ?? '';
            final previous = duplicates[productId];
            if (previous == null) continue;
            final previousItems = (previous['items'] as List? ?? const [])
                .whereType<Map>();
            final previousItem = previousItems.firstWhere(
              (row) => row['moysklad_plan_id']?.toString() == productId,
              orElse: () => const <String, dynamic>{},
            );
            Map<String, dynamic> oldConfig = {};
            try {
              final decoded = jsonDecode(
                previousItem['config_json']?.toString() ?? '{}',
              );
              if (decoded is Map) {
                oldConfig = Map<String, dynamic>.from(decoded);
              }
            } catch (_) {}
            final oldMultiplier =
                (oldConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final oldQuantity =
                (previousItem['quantity'] as num?)?.toDouble() ?? 0;
            final oldUnit = oldMultiplier == 1
                ? previousItem['quantity_unit']?.toString() ?? 'шт'
                : oldConfig['outputUnit']?.toString() ?? 'шт';
            final newQuantity = (item['quantity'] as num?)?.toDouble() ?? 0;
            final newConfig = item['config'] is Map
                ? Map<String, dynamic>.from(item['config'] as Map)
                : <String, dynamic>{};
            final newMultiplier =
                (newConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final newUnit = newMultiplier == 1
                ? item['quantity_unit']?.toString() ?? 'шт'
                : newConfig['outputUnit']?.toString() ?? 'шт';
            duplicateLines.add(
              '• ${item['item_name']}: ранее '
              '${_formatNumber(oldQuantity * oldMultiplier)} $oldUnit, '
              'сейчас ${_formatNumber(newQuantity * newMultiplier)} $newUnit',
            );
          }

          final latestDuplicate = duplicates.values.toList()
            ..sort((a, b) {
              final byCreatedAt = (b['created_at']?.toString() ?? '').compareTo(
                a['created_at']?.toString() ?? '',
              );
              if (byCreatedAt != 0) return byCreatedAt;
              return ((b['id'] as num?) ?? 0).compareTo((a['id'] as num?) ?? 0);
            });
          final previousRecord = latestDuplicate.first;
          final dateLabel = _dateKey(_workDate) == _dateKey(DateTime.now())
              ? 'Сегодня'
              : 'За ${_dateKey(_workDate)}';
          final isAdditionalWriteoff = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Товар уже списывали'),
              content: Text(
                '$dateLabel уже есть списание по этим товарам:\n\n'
                '${duplicateLines.join('\n')}\n\n'
                'Это дополнительное списание?\n\n'
                '«Дополнительное списание» — сохранить новую запись.\n'
                '«Исправить предыдущее» — открыть последнюю запись с этим товаром.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Исправить предыдущее'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Дополнительное списание'),
                ),
              ],
            ),
          );

          if (!mounted) return;
          if (isAdditionalWriteoff != true) {
            final navigator = Navigator.of(context, rootNavigator: true);
            navigator.popUntil((route) => route.isFirst);
            await navigator.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => ProductionCalendarPage(
                  initialDate:
                      DateTime.tryParse(_dateKey(_workDate)) ?? _workDate,
                  initialRecordId: previousRecord['id'] as int?,
                ),
              ),
            );
            return;
          }
        }
      }

      if (recordType == 'production') {
        final duplicates = <String, Map<String, dynamic>>{};
        for (final item in items) {
          if (!const {'production', 'manual'}.contains(item['item_type'])) {
            continue;
          }
          final techCardId = item['moysklad_plan_id']?.toString().trim() ?? '';
          if (techCardId.isEmpty || duplicates.containsKey(techCardId)) {
            continue;
          }
          final previous = await _repository
              .getLatestProductionRecordForTechCard(
                workDate: _dateKey(_workDate),
                techCardId: techCardId,
              );
          if (previous != null) duplicates[techCardId] = previous;
        }

        if (duplicates.isNotEmpty && mounted) {
          final duplicateLines = <String>[];
          for (final item in items) {
            final techCardId =
                item['moysklad_plan_id']?.toString().trim() ?? '';
            final previous = duplicates[techCardId];
            if (previous == null) continue;
            final previousItems = (previous['items'] as List? ?? const [])
                .whereType<Map>();
            final previousItem = previousItems.firstWhere(
              (row) => row['moysklad_plan_id']?.toString() == techCardId,
              orElse: () => const <String, dynamic>{},
            );
            final oldConfig = <String, dynamic>{};
            try {
              final decoded = jsonDecode(
                previousItem['config_json']?.toString() ?? '{}',
              );
              if (decoded is Map) {
                oldConfig.addAll(Map<String, dynamic>.from(decoded));
              }
            } catch (_) {}
            final oldMultiplier =
                (oldConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final oldQuantity =
                (previousItem['quantity'] as num?)?.toDouble() ?? 0;
            final oldUnit = oldMultiplier == 1
                ? previousItem['quantity_unit']?.toString() ?? 'шт'
                : oldConfig['outputUnit']?.toString() ?? 'шт';
            final newQuantity = (item['quantity'] as num?)?.toDouble() ?? 0;
            final newConfig = item['config'] is Map
                ? Map<String, dynamic>.from(item['config'] as Map)
                : <String, dynamic>{};
            final newMultiplier =
                (newConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final newUnit = newMultiplier == 1
                ? item['quantity_unit']?.toString() ?? 'шт'
                : newConfig['outputUnit']?.toString() ?? 'шт';
            duplicateLines.add(
              '• ${item['item_name']}: ранее ${_formatNumber(oldQuantity * oldMultiplier)} $oldUnit, '
              'сейчас ${_formatNumber(newQuantity * newMultiplier)} $newUnit',
            );
          }

          final latestDuplicate = duplicates.values.toList()
            ..sort((a, b) {
              final byCreatedAt = (b['created_at']?.toString() ?? '').compareTo(
                a['created_at']?.toString() ?? '',
              );
              if (byCreatedAt != 0) return byCreatedAt;
              return ((b['id'] as num?) ?? 0).compareTo((a['id'] as num?) ?? 0);
            });
          final previousRecord = latestDuplicate.first;
          final duplicateDateLabel =
              _dateKey(_workDate) == _dateKey(DateTime.now())
              ? 'Сегодня'
              : 'За ${_dateKey(_workDate)}';
          final isAdditionalWork = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Возможный повтор работы'),
              content: Text(
                '$duplicateDateLabel эти техкарты уже были в календаре:\n\n'
                '${duplicateLines.join('\n')}\n\n'
                'Это дополнительная работа?\n\n'
                '«Да» — сохранить новую работу.\n'
                '«Нет» — открыть предыдущую запись для исправления.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Нет, исправить предыдущую'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Да, дополнительная работа'),
                ),
              ],
            ),
          );

          if (!mounted) return;
          if (isAdditionalWork != true) {
            final navigator = Navigator.of(context, rootNavigator: true);
            navigator.popUntil((route) => route.isFirst);
            await navigator.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => ProductionCalendarPage(
                  initialDate:
                      DateTime.tryParse(_dateKey(_workDate)) ?? _workDate,
                  initialRecordId: previousRecord['id'] as int?,
                ),
              ),
            );
            return;
          }
        }
      }
      // Production list items are separate calendar operations. A write-off
      // list is saved as one operation; sync creates one document per warehouse.
      final recordIds =
          await ProductionEntrySaveCoordinator(repository: _repository).save(
            workDate: _dateKey(_workDate),
            recordType: recordType,
            templateTitle: _activeTemplate['name']?.toString() ?? 'Работа',
            employeeName: _employeeName,
            employeeRole: _employeeRole,
            items: items,
            hasMoySkladItems: hasMoySkladItems,
            defaultOrganizationId:
                (await _repository.loadSetting(
                  'production_workplace_default_organization_id',
                ))?.toString() ??
                '',
          );

      if (hasMoySkladItems) {
        // Reminder scheduling is best-effort. It must never interrupt a
        // successfully persisted production record or prevent its sync flow.
        // Reminder/WorkManager setup is best-effort and must not delay the
        // local save or the user's next operation. Notification permission is
        // requested during app startup, not in the middle of data entry.
        unawaited(
          ProductionWorkplaceNotifications.instance
              .schedulePendingReminders()
              .catchError((Object _) {}),
        );
      }

      if (!mounted) return;
      if (!hasMoySkladItems) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Запись сохранена'),
            content: const Text(
              'Работа сохранена. Для этих позиций отправка не требуется.',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ],
          ),
        );
        if (mounted) Navigator.pop(context, true);
        return;
      }

      final sendNow = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Отправить работу сейчас?'),
          content: const Text(
            'Запись сохранена локально. «Отправить» начнёт ручную отправку в МойСклад. '
            '«Позже» оставит запись в календаре без фоновой отправки.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Позже'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отправить'),
            ),
          ],
        ),
      );

      if (sendNow == true && mounted) {
        final calendarDate = _workDate;
        // The local record is durable before this point. Keep the remote work
        // running while the user returns to the calendar and continues working.
        unawaited(
          _sendSavedRecordsInBackground(recordIds, isWriteoff: _isWriteoff),
        );
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Отправка запущена в фоне. Можно продолжать работу.'),
          ),
        );
        final navigator = Navigator.of(context, rootNavigator: true);
        navigator.popUntil((route) => route.isFirst);
        await navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ProductionCalendarPage(initialDate: calendarDate),
          ),
        );
        return;
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Запись сохранена в календаре. Автоматическая отправка отключена.',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить запись: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_entries.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Ввод работ')),
        body: const Center(child: Text('В шаблоне нет позиций.')),
      );
    }
    final entry = _current;
    final compact =
        MediaQuery.sizeOf(context).width < 355 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final templateName = _activeTemplate['name']?.toString() ?? 'Работы';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isWriteoff
              ? 'Списание'
              : _isProcessing
              ? 'Переработка'
              : 'Производство',
        ),
        actions: [
          if (compact)
            PopupMenuButton<String>(
              tooltip: 'Действия со списком',
              onSelected: (action) {
                if (action == 'positions') _showEntryList();
                if (action == 'edit') _editCurrentList();
                if (action == 'date') _chooseDate();
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'positions',
                  child: Text('Позиции списка'),
                ),
                if (!widget.singleItem)
                  const PopupMenuItem(
                    value: 'edit',
                    child: Text('Изменить список'),
                  ),
                const PopupMenuItem(
                  value: 'date',
                  child: Text('Изменить дату'),
                ),
              ],
            )
          else ...[
            IconButton(
              tooltip: 'Позиции списка',
              onPressed: _showEntryList,
              icon: const Icon(Icons.list_alt_outlined),
            ),
            if (!widget.singleItem)
              IconButton(
                tooltip: 'Изменить список',
                onPressed: _editCurrentList,
                icon: const Icon(Icons.edit_note_outlined),
              ),
            IconButton(
              tooltip: 'Изменить дату',
              onPressed: _chooseDate,
              icon: const Icon(Icons.calendar_month_outlined),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: templateName,
                        child: Text(
                          templateName,
                          maxLines: compact ? 2 : 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    Text('${_currentIndex + 1}/${_entries.length}'),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (_currentIndex + 1) / _entries.length,
                ),
                const SizedBox(height: 10),
                ProductionEntryQuantityForm(
                  entry: entry,
                  currentIndex: _currentIndex,
                  isProcessing: _isProcessing,
                  sourceQuantityController: _sourceQuantityController,
                  sourceFieldKey: _sourceFieldKey,
                  quantityFieldKey: _quantityFieldKey,
                  sourceQuantityFocusNode: _sourceQuantityFocusNode,
                  onFocusSourceQuantity: _focusSourceQuantityField,
                  quantityFocusNode: _quantityFocusNode,
                  onFocusQuantity: _focusQuantityField,
                  formatNumber: _formatNumber,
                  workDateLabel: _dateKey(_workDate),
                  employeeLabel: '$_employeeRole $_employeeName',
                ),
              ],
            ),
          ),
          QuantityKeyboard(
            controller: _sourceQuantityActive
                ? _sourceQuantityController
                : entry.quantityController,
            enabled: !_saving,
            onChanged: _onQuantityKeyboardChanged,
            onModeChanged: _onKeyboardModeChanged,
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: Row(
                children: [
                  if (_currentIndex > 0)
                    if (MediaQuery.sizeOf(context).width < 355 ||
                        MediaQuery.textScalerOf(context).scale(14) > 18)
                      IconButton.outlined(
                        tooltip: 'Назад',
                        onPressed: _saving
                            ? null
                            : () => _setCurrentIndex(_currentIndex - 1),
                        icon: const Icon(Icons.arrow_back),
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                      )
                    else
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _saving
                              ? null
                              : () => _setCurrentIndex(_currentIndex - 1),
                          icon: const Icon(Icons.arrow_back),
                          label: const Text('Назад'),
                        ),
                      ),
                  if (_currentIndex > 0) const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: _saving
                          ? null
                          : (_isProcessing && _sourceQuantityActive)
                          ? _focusQuantityField
                          : _currentIndex < _entries.length - 1
                          ? () => _setCurrentIndex(_currentIndex + 1)
                          : _saveRecord,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _currentIndex < _entries.length - 1
                                  ? Icons.arrow_forward
                                  : (_isProcessing && _sourceQuantityActive)
                                  ? Icons.arrow_forward
                                  : Icons.fact_check_outlined,
                            ),
                      label: Text(
                        _saving
                            ? 'Сохранение…'
                            : (_isProcessing && _sourceQuantityActive)
                            ? 'Далее'
                            : _currentIndex < _entries.length - 1
                            ? 'Следующая техкарта'
                            : 'Проверить список',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
