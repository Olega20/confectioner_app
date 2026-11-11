import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'production_calendar_page.dart';
import 'production_quantity_rules.dart';
import 'production_workplace_notifications.dart';
import '../../widgets/quantity_keyboard.dart';
import 'production_catalog_browser_page.dart';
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

class _EntryDraft {
  _EntryDraft({
    required this.templateItem,
    required this.name,
    required this.remoteId,
    required this.config,
    required this.isProcessing,
  }) : quantityController = TextEditingController();

  final Map<String, dynamic> templateItem;
  final String name;
  final String remoteId;
  final Map<String, dynamic> config;
  final bool isProcessing;
  final TextEditingController quantityController;

  double get enteredQuantity =>
      double.tryParse(quantityController.text.trim().replaceAll(',', '.')) ?? 0;

  double get multiplier =>
      (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;

  String get entryUnit => isProcessing
      ? outputUnit
      : config['entryUnit']?.toString().trim().isNotEmpty == true
          ? config['entryUnit'].toString().trim()
          : (templateItem['source_unit']?.toString() ?? 'шт');

  String get outputUnit =>
      config['outputUnit']?.toString().trim().isNotEmpty == true
          ? config['outputUnit'].toString().trim()
          : (templateItem['quantity_unit']?.toString() ?? entryUnit);

  bool get needsMoySklad => config['needsMoySklad'] != false;

  double get moySkladQuantity => enteredQuantity * multiplier;

  bool get hasConversion => (multiplier - 1).abs() > 0.000001;

  void dispose() => quantityController.dispose();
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
  bool _sourceQuantityActive = false;

  late List<_EntryDraft> _entries;
  late Map<String, dynamic> _activeTemplate;
  int _currentIndex = 0;
  bool _saving = false;
  bool _loading = true;
  String _employeeName = '';
  String _employeeRole = 'Кондитер';
  DateTime _workDate = DateTime.now();

  bool get _isWriteoff => _activeTemplate['template_type'] == 'writeoff';
  bool get _isProcessing => _activeTemplate['template_type'] == 'processing';
  List<_EntryDraft> get _activeEntries => _entries.where((entry) {
        final raw = entry.quantityController.text.trim().replaceAll(',', '.');
        final quantity = double.tryParse(raw);
        return raw.isNotEmpty && quantity != null && quantity.isFinite && quantity > 0;
      }).toList();
  bool get _hasConversion => _activeEntries.any((entry) => entry.hasConversion);
  _EntryDraft get _current => _entries[_currentIndex];

  @override
  void initState() {
    super.initState();
    _activeTemplate = Map<String, dynamic>.from(widget.template);
    _entries = _buildEntries(_activeTemplate);
    _loadProfile();
  }

  List<_EntryDraft> _buildEntries(Map<String, dynamic> template) {
    final rows = (template['items'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();

    Map<String, dynamic> decodeConfig(Map<String, dynamic> item) {
      Map<String, dynamic> config = {};
      try {
        final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
        if (decoded is Map) config = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      config.putIfAbsent('piecesPerWhole', () => item['quantity_multiplier'] ?? 1);
      config.putIfAbsent('entryUnit', () => item['source_unit']?.toString() ?? 'шт');
      config.putIfAbsent('outputUnit', () => item['quantity_unit']?.toString() ?? 'шт');
      config.putIfAbsent('needsMoySklad', () => true);
      return config;
    }

    if (_isProcessing && rows.isNotEmpty) {
      final item = rows.first;
      final config = decodeConfig(item);
      final outputs = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      if (outputs.isNotEmpty) {
        return outputs.map((output) {
          final outputConfig = <String, dynamic>{
            ...config,
            'piecesPerWhole': 1.0,
            'outputProductId': output['productId']?.toString() ?? '',
            'outputProductName': output['productName']?.toString() ?? 'Продукция',
            'outputMeta': output['productMeta'],
            'outputUnit': output['unit']?.toString() ?? 'шт',
          };
          final draft = _EntryDraft(
            templateItem: item,
            name: outputConfig['outputProductName'].toString(),
            remoteId: outputConfig['outputProductId'].toString(),
            config: outputConfig,
            isProcessing: true,
          );
          final defaultQuantity = output['defaultQuantity'];
          if (defaultQuantity is num && defaultQuantity > 0) {
            draft.quantityController.text = defaultQuantity.toString();
          }
          return draft;
        }).toList();
      }
    }

    return rows.map((item) {
      final config = decodeConfig(item);
      final draft = _EntryDraft(
        templateItem: item,
        name: item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : (item['moysklad_plan_name']?.toString() ?? 'Без названия'),
        remoteId: item['moysklad_plan_id']?.toString() ?? '',
        config: config,
        isProcessing: _isProcessing,
      );
      final defaultQuantity = item['default_quantity'];
      if (defaultQuantity is num && defaultQuantity > 0) {
        draft.quantityController.text = defaultQuantity.toString();
      }
      return draft;
    }).toList();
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
    final employeeConfigs =
        loadedSettings[0] as Map<String, dynamic>;
    final settings = loadedSettings[1] as Map<String, String>;
    final defaultOrganizationId =
        (settings['production_workplace_default_organization_id'] ?? '').trim();
    final defaultOrganizationName =
        (settings['production_workplace_default_organization_name'] ?? '').trim();
    final defaultProductsStoreId =
        (settings['production_workplace_default_products_store_id'] ?? '').trim();
    final defaultProductsStoreName =
        (settings['production_workplace_default_products_store_name'] ?? '').trim();
    final defaultMaterialsStoreId =
        (settings['production_workplace_default_materials_store_id'] ?? '').trim();
    final defaultMaterialsStoreName =
        (settings['production_workplace_default_materials_store_name'] ?? '').trim();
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
          entry.config['materialsStoreName'] = defaultMaterialsStoreId.isNotEmpty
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
      if (mounted && _entries.isNotEmpty) _focusQuantityField();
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
  }

  void _focusSourceQuantityField() {
    if (!mounted) return;
    setState(() => _sourceQuantityActive = true);
    FocusScope.of(context).requestFocus(_sourceQuantityFocusNode);
    _sourceQuantityFocusNode.requestFocus();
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
    final activeEntries = <_EntryDraft>[];
    for (var index = 0; index < _entries.length; index++) {
      final entry = _entries[index];
      final raw = entry.quantityController.text.trim().replaceAll(',', '.');
      if (raw.isEmpty) continue;

      final quantity = double.tryParse(raw);
      if (quantity == null || !quantity.isFinite || quantity < 0) {
        _setCurrentIndex(index);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Проверь количество для «${entry.name}». Используй 0 или пустое поле для пропуска.'),
          ),
        );
        return false;
      }
      // An empty quantity or zero means this tech card is intentionally skipped.
      if (quantity == 0) continue;

      activeEntries.add(entry);
      if (entry.hasConversion &&
          (entry.moySkladQuantity - entry.moySkladQuantity.roundToDouble())
                  .abs() >
              0.000001) {
        _setCurrentIndex(index);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Пересчёт «${entry.name}» даёт дробное количество порций. Проверь коэффициент.',
            ),
          ),
        );
        return false;
      }
    }

    if (activeEntries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Укажи количество больше нуля хотя бы для одной техкарты. Остальные можно оставить пустыми или указать 0.'),
        ),
      );
      return false;
    }

    if (_isProcessing) {
      final sourceQuantity = double.tryParse(
            _sourceQuantityController.text.trim().replaceAll(',', '.'),
          ) ??
          0;
      if (!sourceQuantity.isFinite || sourceQuantity <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Для переработки укажи положительное количество исходного продукта.')),
        );
        return false;
      }
      final config = activeEntries.first.config;
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: config['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (config['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (final entry in activeEntries)
            ProcessingOutputQuantity(
              name: entry.name,
              quantity: entry.moySkladQuantity,
              unit: entry.outputUnit,
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return false;
      }
    }
    return true;
  }

  Future<bool> _showPreview() async {
    if (!_validateQuantities()) return false;
    var conversionReviewed = !_hasConversion;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Проверка перед сохранением'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${_isWriteoff ? 'Списание' : _isProcessing ? 'Переработка' : 'Производство'} • ${_activeTemplate['name']}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                  if (_isProcessing) ...[
                    Text('Исходный продукт: ${_activeEntries.first.config['sourceProductName'] ?? 'не выбран'}'),
                    Text('Вход: ${_formatNumber(double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)} ${_activeEntries.first.config['sourceUnit'] ?? 'кг'}'),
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
                              'В МойСклад: ${_formatNumber(entry.moySkladQuantity)} ${entry.outputUnit}',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          Text(
                            entry.needsMoySklad
                                ? 'Будет создан и проведён документ МойСклад'
                                : 'Только запись в календаре, без документа МойСклад',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (entry.needsMoySklad &&
                              (entry.config['productsStoreId']?.toString().isEmpty ??
                                  true))
                            Text(
                              'Не выбран склад готовой продукции',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          if (!_isWriteoff &&
                              entry.needsMoySklad &&
                              (entry.config['materialsStoreId']?.toString().isEmpty ??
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
                        'Например: 10 целых тортов × 12 кусочков = 120 кусочков в МойСклад.',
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
          templateType: _activeTemplate['template_type']?.toString() ?? 'production',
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
      _entries = _buildEntries(updatedTemplate);
      final newSourceProductId = _entries.isNotEmpty
          ? _entries.first.config['sourceProductId']?.toString()
          : null;
      final newSourceUnit = _entries.isNotEmpty
          ? _entries.first.config['sourceUnit']?.toString()
          : null;
      if (_isProcessing &&
          (oldSourceProductId != newSourceProductId || oldSourceUnit != newSourceUnit)) {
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
        content: Text('Список обновлён. Введённые количества сохранены для совпадающих позиций.'),
      ),
    );
  }

  Future<void> _openCatalog() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionCatalogBrowserPage(
          catalogType: _isWriteoff ? 'assortment' : 'plans',
        ),
      ),
    );
  }

  Future<void> _saveRecord() async {
    if (_saving) return;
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
      final recordType = _isWriteoff
          ? 'writeoff'
          : _isProcessing
              ? 'processing'
              : 'production';
      final processingSourceConfig = _isProcessing
          ? Map<String, dynamic>.from(_activeEntries.first.config)
          : <String, dynamic>{};
      final processingSourceQuantity = _isProcessing
          ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
          : 0.0;
      late final List<Map<String, dynamic>> items;
      if (_isProcessing) {
        final first = _activeEntries.first;
        final sourceQuantity = processingSourceQuantity;
        final sourceUnit = processingSourceConfig['sourceUnit']?.toString() ?? 'кг';
        final outputs = [
          for (final entry in _activeEntries)
            <String, dynamic>{
              'productId': entry.config['outputProductId'] ?? entry.remoteId,
              'productName': entry.name,
              'productMeta': entry.config['outputMeta'],
              'quantity': entry.moySkladQuantity,
              'unit': entry.outputUnit,
            },
        ];
        items = [
          <String, dynamic>{
            'item_type': 'processing',
            'item_name': _activeTemplate['name']?.toString() ?? 'Переработка',
            'moysklad_plan_id': first.templateItem['moysklad_plan_id']?.toString() ??
                first.config['sourcePlanId']?.toString() ?? '',
            'moysklad_plan_name': _activeTemplate['name']?.toString() ?? 'Переработка',
            'quantity': sourceQuantity,
            'quantity_unit': sourceUnit,
            'sync_status': 'local',
            'config': {
              ...processingSourceConfig,
              'sourcePlanId': first.templateItem['moysklad_plan_id']?.toString() ??
                  processingSourceConfig['sourcePlanId'],
              'sourceProductId': processingSourceConfig['sourceProductId'],
              'sourceProductName': processingSourceConfig['sourceProductName'],
              'sourceProductMeta': processingSourceConfig['sourceProductMeta'],
              'sourceUnit': sourceUnit,
              'sourceQuantity': sourceQuantity,
              'outputs': outputs,
              'piecesPerWhole': 1,
              'needsMoySklad': true,
            },
          },
        ];
        // The tech operation consumes the entered source quantity. MoySklad
        // handles recipe balance/loss itself; do not create a second write-off
        // document or reduce the source quantity to the sum of outputs.
      } else {
        items = _activeEntries.map((entry) {
          final needsMoySklad = entry.needsMoySklad;
          return <String, dynamic>{
            'item_type': needsMoySklad
                ? (_isWriteoff ? 'writeoff' : 'production')
                : 'manual',
            'item_name': entry.name,
            'moysklad_plan_id': entry.remoteId,
            'moysklad_plan_name': entry.name,
            'quantity': entry.enteredQuantity,
            'quantity_unit': entry.entryUnit,
            'sync_status': needsMoySklad ? 'local' : 'not_required',
            'config': {
              ...entry.config,
              'piecesPerWhole': entry.multiplier,
              'needsMoySklad': needsMoySklad,
              'moySkladQuantity': entry.moySkladQuantity,
            },
          };
        }).toList();
      }
      final hasMoySkladItems = items.any(
        (item) => item['sync_status'] == 'local',
      );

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
              final byCreatedAt = (b['created_at']?.toString() ?? '')
                  .compareTo(a['created_at']?.toString() ?? '');
              if (byCreatedAt != 0) return byCreatedAt;
              return ((b['id'] as num?) ?? 0)
                  .compareTo((a['id'] as num?) ?? 0);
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
                  initialDate: DateTime.tryParse(_dateKey(_workDate)) ?? _workDate,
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
          if (techCardId.isEmpty || duplicates.containsKey(techCardId)) continue;
          final previous = await _repository.getLatestProductionRecordForTechCard(
            workDate: _dateKey(_workDate),
            techCardId: techCardId,
          );
          if (previous != null) duplicates[techCardId] = previous;
        }

        if (duplicates.isNotEmpty && mounted) {
          final duplicateLines = <String>[];
          for (final item in items) {
            final techCardId = item['moysklad_plan_id']?.toString().trim() ?? '';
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
              final decoded = jsonDecode(previousItem['config_json']?.toString() ?? '{}');
              if (decoded is Map) oldConfig.addAll(Map<String, dynamic>.from(decoded));
            } catch (_) {}
            final oldMultiplier = (oldConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final oldQuantity = (previousItem['quantity'] as num?)?.toDouble() ?? 0;
            final oldUnit = oldMultiplier == 1
                ? previousItem['quantity_unit']?.toString() ?? 'шт'
                : oldConfig['outputUnit']?.toString() ?? 'шт';
            final newQuantity = (item['quantity'] as num?)?.toDouble() ?? 0;
            final newConfig = item['config'] is Map
                ? Map<String, dynamic>.from(item['config'] as Map)
                : <String, dynamic>{};
            final newMultiplier = (newConfig['piecesPerWhole'] as num?)?.toDouble() ?? 1;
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
              final byCreatedAt = (b['created_at']?.toString() ?? '')
                  .compareTo(a['created_at']?.toString() ?? '');
              if (byCreatedAt != 0) return byCreatedAt;
              return ((b['id'] as num?) ?? 0)
                  .compareTo((a['id'] as num?) ?? 0);
            });
          final previousRecord = latestDuplicate.first;
          final duplicateDateLabel = _dateKey(_workDate) == _dateKey(DateTime.now())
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
                  initialDate: DateTime.tryParse(_dateKey(_workDate)) ?? _workDate,
                  initialRecordId: previousRecord['id'] as int?,
                ),
              ),
            );
            return;
          }
        }
      }
      // A production list is a convenient input form, not one calendar
      // operation. Persist every work as its own record, just as if it had
      // been entered and posted separately. Processing and write-off retain
      // their multi-position document semantics.
      final recordIds = <int>[];
      if (recordType == 'production' && items.length > 1) {
        for (final item in items) {
          recordIds.add(await _repository.createRecord(
            workDate: _dateKey(_workDate),
            recordType: recordType,
            title: item['item_name']?.toString().trim().isNotEmpty == true
                ? item['item_name'].toString()
                : 'Работа',
            employeeName: _employeeName,
            employeeRole: _employeeRole,
            items: [item],
            syncStatus: item['sync_status'] == 'local' ? 'local' : 'not_required',
          ));
        }
      } else {
        recordIds.add(await _repository.createRecord(
          workDate: _dateKey(_workDate),
          recordType: recordType,
          title: recordType == 'production' && items.length == 1
              ? (items.single['item_name']?.toString() ?? 'Работа')
              : (_activeTemplate['name']?.toString() ?? 'Работа'),
          employeeName: _employeeName,
          employeeRole: _employeeRole,
          items: items,
          syncStatus: hasMoySkladItems ? 'local' : 'not_required',
        ));
      }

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
              'Работа сохранена в календаре. Документ МойСклад для этих позиций не создавался.',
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
          title: const Text('Отправить в МойСклад?'),
          content: Text(
            'Запись сохранена локально. Будет создано ${items.where((item) => item['sync_status'] == 'local').length} отдельных проведённых документов. Имя и должность сотрудника будут записаны в комментарий.\n\nПеред отправкой ещё раз проверь список в МойСклад.',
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
        final navigator = Navigator.of(context, rootNavigator: true);
        navigator.popUntil((route) => route.isFirst);
        unawaited(_enqueueBackgroundSync(recordIds));
        await navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ProductionCalendarPage(initialDate: _workDate),
          ),
        );
        return;
      } else if (mounted) {
        // Keep a network-constrained one-off task queued even when the user
        // chooses not to send immediately. Android can start it as soon as a
        // network is available; the worker still verifies MoySklad itself.
        unawaited(
          ProductionWorkplaceNotifications.instance
              .enqueueSyncAll()
              .catchError((Object _) {}),
        );
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Запись сохранена. Отправим автоматически, когда МойСклад станет доступен.'),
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

  Future<void> _enqueueBackgroundSync(List<int> recordIds) async {
    // Persist a WorkManager task first so Android can resume the queue if the
    // process is killed. Also start the same DB-locked queue immediately while
    // the app is alive; WorkManager is the recovery path, not a reason to wait.
    unawaited(() async {
      try {
        await ProductionWorkplaceNotifications.instance.initializeBackgroundTasks();
        await ProductionWorkplaceNotifications.instance.enqueueSyncAll();
      } catch (_) {
        // Continue with foreground synchronization if WorkManager is unavailable.
      }
    }());

    // Do not make the user wait through connection timeouts when the API is
    // known to be offline (or its last health check is stale). The queued
    // WorkManager task will run when the network is connected and will probe
    // MoySklad before sending anything.
    final apiStatus =
        await _repository.loadSetting('production_moysklad_api_status');
    final lastCheckedRaw =
        await _repository.loadSetting('production_moysklad_api_checked_at');
    final lastChecked = DateTime.tryParse(lastCheckedRaw ?? '');
    final apiWasRecentlyReachable = apiStatus == 'online' &&
        lastChecked != null &&
        DateTime.now().toUtc().difference(lastChecked.toUtc()) <=
            const Duration(minutes: 1);
    if (apiWasRecentlyReachable) {
      for (final recordId in recordIds) {
        try {
          if (_isWriteoff) {
        await _syncService.syncWriteoffRecord(recordId);
      } else {
        await _syncService.syncProductionRecord(recordId);
      }
        } catch (_) {
          // The service persists item-level errors for the calendar to display.
        }
      }
    }
    try {
      await ProductionWorkplaceNotifications.instance.refreshPendingNotification();
    } catch (_) {
      // Notification rendering must not affect the saved records or sync queue.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_entries.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Ввод работ')),
        body: const Center(child: Text('В шаблоне нет позиций.')),
      );
    }
    final entry = _current;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isWriteoff
              ? 'Ввод списания'
              : _isProcessing
                  ? 'Ввод переработки'
                  : 'Ввод производства',
        ),
        actions: [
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
            tooltip: 'Открыть каталог МойСклад',
            onPressed: _openCatalog,
            icon: const Icon(Icons.menu_book_outlined),
          ),
          IconButton(
            tooltip: 'Изменить дату',
            onPressed: _chooseDate,
            icon: const Icon(Icons.calendar_month_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
              children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _activeTemplate['name']?.toString() ?? 'Работы',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              Text('${_currentIndex + 1}/${_entries.length}'),
            ],
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(value: (_currentIndex + 1) / _entries.length),
          const SizedBox(height: 20),
          if (_isProcessing)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Исходный продукт: ${entry.config['sourceProductName'] ?? 'не выбран'}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    TextField(
                        controller: _sourceQuantityController,
                        focusNode: _sourceQuantityFocusNode,
                        readOnly: true,
                        showCursor: true,
                        enableInteractiveSelection: false,
                        onTap: _focusSourceQuantityField,
                        decoration: InputDecoration(
                        labelText: 'Сколько исходного продукта использовано',
                        suffixText: entry.config['sourceUnit']?.toString() ?? 'кг',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Общий выход будет проверен перед сохранением. Для разных единиц нужен заранее заданный коэффициент.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          if (_isProcessing) const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.name,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    entry.needsMoySklad
                        ? 'После подтверждения будет создан и проведён документ МойСклад.'
                        : 'Эта работа сохранится только в календаре.',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 22),
                  TextField(
                    key: ValueKey('production-quantity-$_currentIndex'),
                    controller: entry.quantityController,
                    focusNode: _quantityFocusNode,
                    autofocus: true,
                    readOnly: true,
                    showCursor: true,
                    enableInteractiveSelection: false,
                    onTap: _focusQuantityField,
                    decoration: InputDecoration(
                      labelText: 'Сколько сделано',
                      suffixText: entry.entryUnit,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (entry.hasConversion) ...[
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Пересчёт для МойСклад',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: colors.onSecondaryContainer,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${_formatNumber(entry.enteredQuantity)} ${entry.entryUnit} × ${_formatNumber(entry.multiplier)} = ${_formatNumber(entry.moySkladQuantity)} ${entry.outputUnit}',
                            style: TextStyle(color: colors.onSecondaryContainer),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    'Дата: ${_dateKey(_workDate)}',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  Text(
                    'Сотрудник: $_employeeRole $_employeeName',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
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
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  if (_currentIndex > 0)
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
                                  : Icons.fact_check_outlined,
                            ),
                      label: Text(
                        _saving
                            ? 'Сохранение…'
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
