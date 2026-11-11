import 'dart:convert';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_template_state_widgets.dart';
import 'production_personal_works_page.dart';
import 'production_template_editor_page.dart';
import 'production_workplace_repository.dart';

class ProductionTemplateFeatures {
  static bool supportsPersonalTechCards(String templateType) =>
      templateType == 'processing' || templateType == 'production';
}

class ProductionTemplatesPage extends StatefulWidget {
  const ProductionTemplatesPage({
    super.key,
    required this.templateType,
    required this.title,
  });

  final String templateType;
  final String title;

  @override
  State<ProductionTemplatesPage> createState() => _ProductionTemplatesPageState();
}

class _ProductionTemplatesPageState extends State<ProductionTemplatesPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final MoySkladApiClient _api = MoySkladApiClient();
  final Map<int, List<String>> _templateBalances = {};
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _templates = [];
  Map<String, dynamic> _employeeConfigs = {};
  String _employeeKey = '';
  List<Map<String, dynamic>> _stores = [];

  bool get _isWriteoff => widget.templateType == 'writeoff';
  bool get _supportsPersonalTechCards =>
      ProductionTemplateFeatures.supportsPersonalTechCards(widget.templateType);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _templateBalances.clear();
    });
    try {
      _templates = await _repository.getTemplates(templateType: widget.templateType);
      final profile = await _repository.loadProfile();
      _employeeKey = _repository.employeeProfileKey(profile);
      _employeeConfigs = await _repository.loadEmployeeTechCardConfigs(_employeeKey);
      if (widget.templateType != 'writeoff' && await _api.isConfigured) {
        try {
          final stockRows = await _api.getStockByStore();
          final stockByAssortment = <String, List<Map<String, dynamic>>>{};
          for (final stock in stockRows) {
            final assortment = stock['assortment'];
            final meta = assortment is Map ? assortment['meta'] : null;
            final href = meta is Map ? meta['href']?.toString() ?? '' : '';
            final assortmentId = (assortment is Map ? assortment['id']?.toString() : null) ??
                (href.isEmpty ? '' : href.split('/').where((part) => part.isNotEmpty).last);
            if (assortmentId.isNotEmpty) {
              stockByAssortment.putIfAbsent(assortmentId, () => []).add(stock);
            }
          }
          for (final template in _templates) {
            final templateId = template['id'];
            if (templateId is! int) continue;
            final balanceLines = <String>[];
            final seen = <String>{};
            for (final item in (template['items'] as List? ?? const []).whereType<Map>()) {
              final planId = item['moysklad_plan_id']?.toString() ?? '';
              if (planId.isEmpty) continue;
              final products = await _api.getProcessingPlanProducts(planId, cacheFirst: true);
              for (final product in products) {
                final assortment = product['assortment'];
                final meta = assortment is Map ? assortment['meta'] : null;
                final productHref = meta is Map ? meta['href']?.toString() ?? '' : '';
                final assortmentId = (assortment is Map ? assortment['id']?.toString() : null) ??
                    (productHref.isEmpty ? '' : productHref.split('/').where((part) => part.isNotEmpty).last);
                if (assortmentId.isEmpty || !seen.add(assortmentId)) continue;
                for (final stock in stockByAssortment[assortmentId] ?? const []) {
                  final rawQuantity = stock['stock'] ?? stock['quantity'] ?? stock['quantityBalance'];
                  final quantity = rawQuantity is num ? rawQuantity.toDouble() : double.tryParse(rawQuantity?.toString() ?? '') ?? 0;
                  if (quantity.abs() < 0.000001) continue;
                  final stockStore = stock['store'];
                  final storeName = stockStore is Map ? stockStore['name']?.toString() ?? 'Склад' : 'Склад';
                  final productName = assortment is Map ? assortment['name']?.toString() ?? product['name']?.toString() ?? 'Товар' : product['name']?.toString() ?? 'Товар';
                  final uom = assortment is Map ? assortment['uom'] : null;
                  final unit = uom is Map ? uom['name']?.toString() ?? '' : '';
                  var formatted = quantity.toStringAsFixed(3);
                  while (formatted.contains('.') && formatted.endsWith('0')) {
                    formatted = formatted.substring(0, formatted.length - 1);
                  }
                  if (formatted.endsWith('.')) formatted = formatted.substring(0, formatted.length - 1);
                  balanceLines.add('$productName — $storeName: $formatted${unit.isEmpty ? '' : ' $unit'}');
                }
              }
            }
            if (balanceLines.isNotEmpty) _templateBalances[templateId] = balanceLines;
          }
        } catch (_) {
          // Balances are supplementary; a stock-report failure must not block work.
        }
      }
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }
  Future<void> _openPersonalTechCardPicker() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const ProductionTemplateEditorPage(
          templateType: 'processing',
          personalSelectionMode: true,
        ),
      ),
    );
    if (saved == true && mounted) await _load();
  }

  String _manualWorkDateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  Future<void> _addManualRecord() async {
    final messenger = ScaffoldMessenger.of(context);
    final profile = await _repository.loadProfile();
    if (!mounted) return;
    final employeeName = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    if (employeeName.isEmpty) {
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(content: Text('Сначала заполни профиль сотрудника.')),
      );
      return;
    }

    final nameController = TextEditingController();
    final quantityController = TextEditingController();
    final unitController = TextEditingController(text: 'замес');
    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Записать работу без МойСклад'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Что сделано',
                    hintText: 'Например, коржи',
                  ),
                  onSubmitted: (_) => FocusScope.of(dialogContext).nextFocus(),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: quantityController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(labelText: 'Количество'),
                        onSubmitted: (_) => FocusScope.of(dialogContext).nextFocus(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: unitController,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(labelText: 'Единица'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('Сотрудник: ${profile['role'] ?? 'Кондитер'} $employeeName'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      );
      if (result != true || !mounted) return;

      final title = nameController.text.trim();
      final quantity = double.tryParse(
            quantityController.text.trim().replaceAll(',', '.'),
          ) ??
          0;
      final unit = unitController.text.trim();
      if (title.isEmpty || quantity <= 0 || !quantity.isFinite || unit.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Заполни название, количество и единицу измерения.')),
        );
        return;
      }

      await _repository.createRecord(
        workDate: _manualWorkDateKey(DateTime.now()),
        recordType: 'manual',
        title: title,
        employeeName: employeeName,
        employeeRole: profile['role']?.toString() ?? 'Кондитер',
        syncStatus: 'not_required',
        items: [
          {
            'item_type': 'manual',
            'item_name': title,
            'quantity': quantity,
            'quantity_unit': unit,
            'sync_status': 'not_required',
            'config': {'needsMoySklad': false},
          },
        ],
      );
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Работа добавлена в производство без МойСклад.')),
        );
      }
    } finally {
      nameController.dispose();
      quantityController.dispose();
      unitController.dispose();
    }
  }

  Future<void> _openEditor({Map<String, dynamic>? template}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProductionTemplateEditorPage(
          templateType: widget.templateType,
          template: template,
        ),
      ),
    );
    if (saved == true && mounted) await _load();
  }


  Future<void> _copyTemplate(Map<String, dynamic> template) async {
    try {
      final rawItems = (template['items'] as List? ?? const [])
          .whereType<Map>()
          .map((raw) {
        final item = Map<String, dynamic>.from(raw);
        Map<String, dynamic> config = {};
        try {
          final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
          if (decoded is Map) config = Map<String, dynamic>.from(decoded);
        } catch (_) {}
        return <String, dynamic>{
          ...item,
          'config': config,
        };
      }).toList();
      final originalName = template['name']?.toString() ?? 'Список';
      await _repository.saveTemplate(
        name: '$originalName (копия)',
        templateType: template['template_type']?.toString() ?? widget.templateType,
        description: template['description']?.toString() ?? '',
        items: rawItems,
      );
      if (mounted) {
        await _load();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Копия списка создана.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось скопировать список: $error')),
        );
      }
    }
  }

  Future<void> _deleteTemplate(Map<String, dynamic> template) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить список?'),
        content: Text('Список «${template['name']?.toString() ?? ''}» будет удалён. Уже сохранённые записи календаря не изменятся.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _repository.deleteTemplate(template['id'] as int);
    if (mounted) await _load();
  }

  Future<bool> _checkEmployeeProfile() async {
    final profile = await _repository.loadProfile();
    if (!mounted) return false;
    final name = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    if (name.isNotEmpty) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Сначала заполни профиль сотрудника.')),
    );
    return false;
  }

  Future<void> _startTemplate(Map<String, dynamic> template) async {
    if (!await _checkEmployeeProfile() || !mounted) return;
    if ((template['items'] as List? ?? const []).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В этом списке пока нет позиций.')),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => ProductionEntryPage(template: template)),
    );
    if (mounted) await _load();
  }

  List<Map<String, dynamic>> get _personalTechCards {
    if (!_supportsPersonalTechCards) return [];
    final savedIds = _employeeConfigs['__personalTechCardIds'];
    final byId = <String, Map<String, dynamic>>{};
    for (final template in _templates) {
      for (final raw in (template['items'] as List? ?? const [])) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final id = item['moysklad_plan_id']?.toString() ?? '';
        if (id.isNotEmpty) byId.putIfAbsent(id, () => item);
      }
    }
    final result = <Map<String, dynamic>>[];
    if (savedIds is List) {
      for (final rawId in savedIds) {
        final id = rawId.toString();
        final existing = byId[id];
        final rawConfig = _employeeConfigs[id];
        final config = rawConfig is Map ? Map<String, dynamic>.from(rawConfig) : <String, dynamic>{};
        result.add(existing ?? <String, dynamic>{
          'moysklad_plan_id': id,
          'moysklad_plan_name': config['techCardName']?.toString() ?? 'Без названия',
          'item_name': config['techCardName']?.toString() ?? 'Без названия',
          'config_json': jsonEncode(config),
          'quantity_multiplier': config['piecesPerWhole'] ?? 1,
          'default_quantity': config['defaultQuantity'] ?? 0,
          'quantity_unit': config['outputUnit'] ?? 'шт',
          'source_unit': config['entryUnit'] ?? 'шт',
          'products_store_id': config['productsStoreId'],
          'products_store_name': config['productsStoreName'] ?? '',
          'materials_store_id': config['materialsStoreId'],
          'materials_store_name': config['materialsStoreName'] ?? '',
        });
      }
    } else {
      result.addAll(byId.values);
    }
    result.sort((a, b) => _cardName(a).toLowerCase().compareTo(_cardName(b).toLowerCase()));
    return result;
  }

  String _cardName(Map<String, dynamic> item) {
    final name = item['item_name']?.toString().trim() ?? '';
    return name.isNotEmpty ? name : item['moysklad_plan_name']?.toString() ?? 'Без названия';
  }

  String _remoteId(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final meta = row['meta'];
    if (meta is Map) {
      final parts = (meta['href']?.toString() ?? '').split('/').where((part) => part.isNotEmpty).toList();
      return parts.isEmpty ? '' : parts.last;
    }
    return '';
  }

  Map<String, dynamic> _entryItem(Map<String, dynamic> item) {
    final id = item['moysklad_plan_id']?.toString() ?? '';
    final saved = _employeeConfigs[id];
    final config = saved is Map ? Map<String, dynamic>.from(saved) : <String, dynamic>{};
    try {
      final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
      if (decoded is Map) {
        for (final entry in Map<String, dynamic>.from(decoded).entries) {
          config.putIfAbsent(entry.key, () => entry.value);
        }
      }
    } catch (_) {}
    return {
      ...item,
      'config_json': jsonEncode(config),
      'quantity_multiplier': config['piecesPerWhole'] ?? item['quantity_multiplier'] ?? 1,
      'default_quantity': config['defaultQuantity'] ?? item['default_quantity'] ?? 0,
      'quantity_unit': config['outputUnit'] ?? item['quantity_unit'] ?? 'шт',
      'source_unit': config['entryUnit'] ?? item['source_unit'] ?? 'шт',
    };
  }

  Future<void> _startSingleTechCard(Map<String, dynamic> item) async {
    if (!await _checkEmployeeProfile() || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(
          template: {
            'name': _cardName(item),
            'template_type': widget.templateType,
            'items': [_entryItem(item)],
          },
          singleItem: true,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _editTechCard(Map<String, dynamic> item) async {
    final id = item['moysklad_plan_id']?.toString() ?? '';
    if (id.isEmpty) return;
    final rawSaved = _employeeConfigs[id];
    final config = rawSaved is Map ? Map<String, dynamic>.from(rawSaved) : <String, dynamic>{};
    final multiplier = TextEditingController(text: (config['piecesPerWhole'] ?? item['quantity_multiplier'] ?? 1).toString());
    final entryUnit = TextEditingController(text: config['entryUnit']?.toString() ?? item['source_unit']?.toString() ?? 'шт');
    final outputUnit = TextEditingController(text: config['outputUnit']?.toString() ?? item['quantity_unit']?.toString() ?? 'шт');
    String? productsId = config['productsStoreId']?.toString() ?? item['products_store_id']?.toString();
    String? materialsId = config['materialsStoreId']?.toString() ?? item['materials_store_id']?.toString();
    var needsMoySklad = config['needsMoySklad'] != false;
    try {
      if (await _api.isConfigured) _stores = await _api.getStores();
      if (!mounted) return;
      final save = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text('Настройка: ${_cardName(item)}'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(controller: multiplier, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                    decoration: const InputDecoration(labelText: 'Кратность', helperText: 'Сколько единиц выпускает один цикл техкарты')),
                  const SizedBox(height: 10),
                  TextField(controller: entryUnit, decoration: const InputDecoration(labelText: 'Единица ввода')),
                  const SizedBox(height: 10),
                  TextField(controller: outputUnit, decoration: const InputDecoration(labelText: 'Единица продукции')),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: productsId, isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Склад готовой продукции'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Не выбран')),
                      if (productsId != null && !_stores.any((s) => _remoteId(s) == productsId))
                        DropdownMenuItem<String?>(value: productsId, child: Text(config['productsStoreName']?.toString() ?? 'Сохранённый склад')),
                      for (final store in _stores)
                        DropdownMenuItem<String?>(value: _remoteId(store), child: Text(store['name']?.toString() ?? 'Без названия')),
                    ],
                    onChanged: (value) => setDialogState(() => productsId = value),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: materialsId, isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Склад материалов'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Не выбран')),
                      if (materialsId != null && !_stores.any((s) => _remoteId(s) == materialsId))
                        DropdownMenuItem<String?>(value: materialsId, child: Text(config['materialsStoreName']?.toString() ?? 'Сохранённый склад')),
                      for (final store in _stores)
                        DropdownMenuItem<String?>(value: _remoteId(store), child: Text(store['name']?.toString() ?? 'Без названия')),
                    ],
                    onChanged: (value) => setDialogState(() => materialsId = value),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Создавать документ в МойСклад'),
                    value: needsMoySklad, onChanged: (value) => setDialogState(() => needsMoySklad = value)),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Сохранить')),
            ],
          ),
        ),
      );
      if (save != true || !mounted) return;
      final value = double.tryParse(multiplier.text.trim().replaceAll(',', '.'));
      if (value == null || !value.isFinite || value <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Кратность должна быть больше нуля.')));
        return;
      }
      final p = _stores.where((s) => _remoteId(s) == productsId);
      final m = _stores.where((s) => _remoteId(s) == materialsId);
      final products = p.isEmpty ? null : p.first;
      final materials = m.isEmpty ? null : m.first;
      _employeeConfigs[id] = {
        ...config,
        'piecesPerWhole': value,
        'entryUnit': entryUnit.text.trim().isEmpty ? 'шт' : entryUnit.text.trim(),
        'outputUnit': outputUnit.text.trim().isEmpty ? 'шт' : outputUnit.text.trim(),
        'productsStoreId': productsId,
        'productsStoreName': products?['name']?.toString() ?? config['productsStoreName'] ?? item['products_store_name'] ?? '',
        'materialsStoreId': materialsId,
        'materialsStoreName': materials?['name']?.toString() ?? config['materialsStoreName'] ?? item['materials_store_name'] ?? '',
        'needsMoySklad': needsMoySklad,
      };
      await _repository.saveEmployeeTechCardConfigs(_employeeKey, _employeeConfigs);
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось сохранить настройки: $error')));
    } finally {
      multiplier.dispose();
      entryUnit.dispose();
      outputUnit.dispose();
    }
  }

  Future<void> _startSingleItem(Map<String, dynamic> template) async {
    final items = (template['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В этом списке пока нет позиций.')),
      );
      return;
    }

    final selectedIndex = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Выбери одну техкарту'),
        content: SizedBox(
          width: 420,
          height: 420,
          child: ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final item = items[index];
              final name = item['item_name']?.toString().trim().isNotEmpty == true
                  ? item['item_name'].toString()
                  : item['moysklad_plan_name']?.toString() ?? 'Без названия';
              return ListTile(
                leading: const Icon(Icons.play_circle_outline),
                title: Text(name),
                subtitle: Text('Остальные техкарты будут пропущены'),
                onTap: () => Navigator.pop(dialogContext, index),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (selectedIndex == null || !mounted) return;

    final profile = await _repository.loadProfile();
    if (!mounted) return;
    final name = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    if (name.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала заполни профиль сотрудника.')),
      );
      return;
    }

    final selectedItem = items[selectedIndex];
    final itemName = selectedItem['item_name']?.toString().trim().isNotEmpty == true
        ? selectedItem['item_name'].toString()
        : selectedItem['moysklad_plan_name']?.toString() ?? 'Работа';
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(
          template: {
            ...template,
            'name': itemName,
            'items': [selectedItem],
          },
          singleItem: true,
        ),
      ),
    );
    if (mounted) await _load();
  }


  @override
  Widget build(BuildContext context) {
    final cards = _personalTechCards;
    final isWriteoff = _isWriteoff;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.templateType == 'production')
            IconButton(
              tooltip: 'Работа без МойСклад',
              onPressed: _loading ? null : _addManualRecord,
              icon: const Icon(Icons.add_task_outlined),
            ),
          if (_supportsPersonalTechCards)
            IconButton(
              tooltip: 'Добавить техкарты в мой перечень',
              onPressed: _loading ? null : _openPersonalTechCardPicker,
              icon: const Icon(Icons.add_box_outlined),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add),
        label: Text(isWriteoff ? 'Новый список' : 'Новый список работ'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ProductionTemplateErrorState(message: _error!, onRetry: _load)
              : _templates.isEmpty &&
                      (!_supportsPersonalTechCards || cards.isEmpty) &&
                      widget.templateType != 'production'
                  ? ProductionTemplateEmptyState(
                      icon: isWriteoff
                          ? Icons.playlist_remove_outlined
                          : Icons.playlist_add_check_outlined,
                      title: 'Списков пока нет',
                      subtitle: isWriteoff
                          ? 'Создай список списаний с постоянными позициями.'
                          : 'Создай шаблон техкарт, которые сотрудник заполняет регулярно.',
                      onCreate: () => _openEditor(),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                        itemCount: _templates.length +
                            (_supportsPersonalTechCards ? 1 + (cards.isEmpty ? 1 : cards.length) : 0) +
                            (widget.templateType == 'production' ? 1 : 0),
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          if (index >= _templates.length) {
                            final personalIndex = index - _templates.length;
                            final personalTechCardsCount =
                                _supportsPersonalTechCards ? 1 + (cards.isEmpty ? 1 : cards.length) : 0;
                            if (personalIndex >= personalTechCardsCount) {
                              return const ProductionPersonalWorksSection();
                            }
                            if (personalIndex == 0) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 16, bottom: 4),
                                child: Text('Мои техкарты', style: Theme.of(context).textTheme.titleLarge),
                              );
                            }
                            if (cards.isEmpty) {
                              return const Card(child: ListTile(
                                leading: Icon(Icons.precision_manufacturing_outlined),
                                title: Text('Техкарт пока нет'),
                                subtitle: Text('Добавь техкарты через кнопку вверху экрана.'),
                              ));
                            }
                            final item = cards[personalIndex - 1];
                            final configValue = _employeeConfigs[item['moysklad_plan_id']?.toString()];
                            final config = configValue is Map ? configValue : const <String, dynamic>{};
                            return Card(
                              child: ListTile(
                                leading: const Icon(Icons.precision_manufacturing_outlined),
                                title: Text(_cardName(item)),
                                subtitle: Text('Кратность: ${config['piecesPerWhole']?.toString() ?? item['quantity_multiplier']?.toString() ?? '1'} • ${config['productsStoreName']?.toString() ?? item['products_store_name']?.toString() ?? 'Склад продукции не выбран'}'),
                                onTap: () => _startSingleTechCard(item),
                                trailing: IconButton(
                                  tooltip: 'Настроить склады и кратность',
                                  onPressed: () => _editTechCard(item),
                                  icon: const Icon(Icons.settings_outlined),
                                ),
                              ),
                            );
                          }
                          final template = _templates[index];
                          final items =
                              template['items'] as List<Map<String, Object?>>;
                          return Card(
                            child: ListTile(
                              leading: CircleAvatar(
                                child: Icon(
                                  isWriteoff
                                      ? Icons.remove_circle_outline
                                      : Icons.checklist_outlined,
                                ),
                              ),
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      template['name']?.toString() ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  PopupMenuButton<String>(
                                    tooltip: 'Действия со списком',
                                    onSelected: (value) {
                                      if (value == 'start') {
                                        _startTemplate(template);
                                      } else if (value == 'single') {
                                        _startSingleItem(template);
                                      } else if (value == 'edit') {
                                        _openEditor(template: template);
                                      } else if (value == 'copy') {
                                        _copyTemplate(template);
                                      } else if (value == 'delete') {
                                        _deleteTemplate(template);
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      const PopupMenuItem(
                                        value: 'start',
                                        child: Text('Заполнить обязательные поля'),
                                      ),
                                      PopupMenuItem(
                                        value: 'single',
                                        child: Text(_isWriteoff ? 'Одно списание' : 'Одна работа'),
                                      ),
                                      const PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Редактировать список'),
                                      ),
                                      PopupMenuItem(
                                        value: 'copy',
                                        child: Text('Создать копию'),
                                      ),
                                      PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Удалить список'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                [
                                  '${items.length} поз. • Изменён ${_formatDate(template['updated_at']?.toString())}',
                                  ...(_templateBalances[template['id'] as int?] ?? const <String>[])
                                      .map((line) => 'Остаток: $line'),
                                ].join('\n'),
                                maxLines: 5,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => _startTemplate(template),

                            ),
                          );
                        },
                      ),
                    ),
    );
  }

  String _formatDate(String? value) {
    if (value == null) return '—';
    final date = DateTime.tryParse(value);
    if (date == null) return '—';
    return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
  }
}
