import 'dart:convert';
import '../../utils/smart_search.dart';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_personal_works_page.dart';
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
              ? _ErrorState(message: _error!, onRetry: _load)
              : _templates.isEmpty &&
                      (!_supportsPersonalTechCards || cards.isEmpty) &&
                      widget.templateType != 'production'
                  ? _EmptyState(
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
class ProductionTemplateEditorPage extends StatefulWidget {
  const ProductionTemplateEditorPage({
    super.key,
    required this.templateType,
    this.template,
    this.personalSelectionMode = false,
  });

  final String templateType;
  final Map<String, dynamic>? template;
  final bool personalSelectionMode;

  @override
  State<ProductionTemplateEditorPage> createState() =>
      _ProductionTemplateEditorPageState();
}

class _ProductionTemplateEditorPageState
    extends State<ProductionTemplateEditorPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final MoySkladApiClient _api = MoySkladApiClient();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _sourceUnitController = TextEditingController(text: 'кг');
  final TextEditingController _maxYieldController = TextEditingController(text: '1');

  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  List<Map<String, dynamic>> _sourceRows = [];
  List<Map<String, dynamic>> _assortments = [];
  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _organizations = [];
  final Map<String, Map<String, dynamic>> _selected = {};
  String _search = '';
  String? _selectedGroup;
  String? _sourceProductId;
  String _sourceProductName = '';
  Map<String, dynamic>? _sourceProductMeta;
  String _employeeKey = '';
  Map<String, dynamic> _employeeTechCardConfigs = {};
  String _defaultOrganizationId = '';

  bool get _isWriteoff => widget.templateType == 'writeoff';
  bool get _isProcessing => widget.templateType == 'processing';
  bool get _isPersonalSelection => widget.personalSelectionMode;

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.template?['name']?.toString() ?? '';
    _searchController.addListener(() {
      if (mounted) setState(() => _search = _searchController.text.trim());
    });
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _searchController.dispose();
    _sourceUnitController.dispose();
    _maxYieldController.dispose();
    super.dispose();
  }

  String _remoteId(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final meta = row['meta'];
    if (meta is Map) {
      final href = meta['href']?.toString() ?? '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      return parts.isEmpty ? '' : parts.last;
    }
    return '';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final profile = await _repository.loadProfile();
      _employeeKey = _repository.employeeProfileKey(profile);
      _employeeTechCardConfigs =
          await _repository.loadEmployeeTechCardConfigs(_employeeKey);
      _defaultOrganizationId = (await _repository.loadSetting('production_workplace_default_organization_id') ?? '').trim();
      final savedItems =
          widget.template?['items'] as List<Map<String, Object?>>? ?? [];
      if (_isPersonalSelection) {
        final personalIds = _employeeTechCardConfigs['__personalTechCardIds'];
        if (personalIds is List) {
          for (final rawId in personalIds) {
            final id = rawId.toString();
            final rawConfig = _employeeTechCardConfigs[id];
            final config = rawConfig is Map
                ? Map<String, dynamic>.from(rawConfig)
                : <String, dynamic>{};
            _selected[id] = {
              'id': id,
              'name': config['techCardName']?.toString() ?? '',
              'config': config,
            };
          }
        }
      }
      for (final item in savedItems) {
        final planId = item['moysklad_plan_id']?.toString() ?? '';
        if (planId.isEmpty) continue;
        final savedEmployeeConfig = _employeeTechCardConfigs[planId];
        final config = savedEmployeeConfig is Map
            ? Map<String, dynamic>.from(savedEmployeeConfig)
            : <String, dynamic>{};
        config.putIfAbsent('productsStoreId', () => null);
        config.putIfAbsent('productsStoreName', () => '');
        config.putIfAbsent('materialsStoreId', () => null);
        config.putIfAbsent('materialsStoreName', () => '');
        config.putIfAbsent('piecesPerWhole', () => 1);
        config.putIfAbsent('defaultQuantity', () => 0);
        config.putIfAbsent('entryUnit', () => 'шт');
        config.putIfAbsent('outputUnit', () => 'шт');
        config.putIfAbsent('needsMoySklad', () => true);
        if (_isProcessing && _sourceProductId == null) {
          _sourceProductId = config['sourceProductId']?.toString() ??
              item['source_product_id']?.toString();
          _sourceProductName = config['sourceProductName']?.toString() ??
              item['source_product_name']?.toString() ?? '';
          final sourceMeta = config['sourceProductMeta'];
          if (sourceMeta is Map) {
            _sourceProductMeta = Map<String, dynamic>.from(sourceMeta);
          }
          _sourceUnitController.text = config['sourceUnit']?.toString() ??
              item['source_unit']?.toString() ?? 'кг';
          _maxYieldController.text =
              (config['maxTotalOutputPerInput'] ?? 1).toString();
        }
        _selected[planId] = {
          'id': planId,
          'name': item['moysklad_plan_name']?.toString() ?? '',
          'config': config,
        };
      }

      if (await _api.isConfigured) {
        _sourceRows = _isWriteoff
            ? await _api.getAssortmentCatalog()
            : await _api.getProcessingPlans();
        if (_isProcessing) _assortments = await _api.getAssortmentCatalog();
        _stores = await _api.getStores();
        _organizations = await _api.getOrganizations();
        _organizations = _organizations.where((row) => row['archived'] != true).toList();
        _sourceRows = _sourceRows.where((row) {
          final archived = row['archived'];
          return archived != true;
        }).toList();
        if (_isProcessing && _selected.length > 1) {
          final firstEntry = _selected.entries.first;
          _selected
            ..clear()
            ..[firstEntry.key] = firstEntry.value;
        }
        if (!_isWriteoff) {
          for (final selectedEntry in _selected.entries.toList()) {
            final config = Map<String, dynamic>.from(
              selectedEntry.value['config'] as Map? ?? const {},
            );
            List<Map<String, dynamic>> planProducts;
            try {
              planProducts = await _api.getProcessingPlanProducts(selectedEntry.key, cacheFirst: true);
            } catch (_) {
              continue;
            }
            final outputs = <Map<String, dynamic>>[];
            for (final product in planProducts) {
              final assortment = product['assortment'];
              if (assortment is! Map) continue;
              final meta = assortment['meta'];
              final href = meta is Map ? meta['href']?.toString() ?? '' : '';
              final productId = (assortment['id']?.toString() ?? '').isNotEmpty
                  ? assortment['id'].toString()
                  : (href.isEmpty ? '' : href.split('/').where((part) => part.isNotEmpty).last);
              if (productId.isEmpty) continue;
              final uom = assortment['uom'];
              outputs.add({
                'productId': productId,
                'productName': assortment['name']?.toString() ?? product['name']?.toString() ?? 'Продукция',
                'productMeta': meta,
                'unit': uom is Map ? uom['name']?.toString() ?? 'шт' : 'шт',
                'planQuantity': product['quantity'] is num ? product['quantity'] : 1,
              });
            }
            if (outputs.isNotEmpty) {
              config['entryUnit'] = outputs.first['unit'];
              config['outputUnit'] = outputs.first['unit'];
            }
            if (_isProcessing) {
              config['outputs'] = outputs;
              config['sourcePlanId'] = selectedEntry.key;
              config['sourcePlanName'] = selectedEntry.value['name']?.toString() ?? '';
            }
            _selected[selectedEntry.key] = {
              ...selectedEntry.value,
              'config': config,
            };
          }
        }
      } else {
        _loadError = 'В настройках приложения не найден токен МойСклад. '
            'Список можно просмотреть после настройки подключения.';
      }
    } catch (error) {
      _loadError = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<String> get _availableGroups => _sourceRows
      .map((row) => row['pathName']?.toString().trim() ?? '')
      .where((group) => group.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  List<Map<String, dynamic>> get _filteredRows {
    final query = _search.toLowerCase();
    final rows = _sourceRows.where((row) {
      final name = row['name']?.toString() ?? '';
      final code = row['code']?.toString() ?? '';
      final group = row['pathName']?.toString().trim() ?? '';
      final matchesQuery = matchesSmartSearch(query, [name, code]);
      final matchesGroup = !_isWriteoff ||
          _selectedGroup == null ||
          group == _selectedGroup;
      return matchesQuery && matchesGroup;
    }).toList();
    rows.sort((a, b) => (a['name']?.toString() ?? '')
        .toLowerCase()
        .compareTo((b['name']?.toString() ?? '').toLowerCase()));
    return rows;
  }

  Future<void> _toggleCatalogRow(Map<String, dynamic> row, {required bool selected}) async {
    final id = _remoteId(row);
    if (id.isEmpty) return;
    if (!selected) {
      setState(() => _selected.remove(id));
      return;
    }
    final catalogUnit = row['uom'] is Map ? ((row['uom'] as Map)['name']?.toString() ?? 'шт') : 'шт';
    Map<String, dynamic> config = {
      'sourceMeta': row['meta'],
      'piecesPerWhole': 1.0,
      'entryUnit': catalogUnit,
      'outputUnit': catalogUnit,
      'needsMoySklad': true,
    };
    if (!_isWriteoff) {
      try {
        final planProducts = await _api.getProcessingPlanProducts(id, cacheFirst: true);
        final outputs = <Map<String, dynamic>>[];
        for (final product in planProducts) {
          final assortment = product['assortment'];
          if (assortment is! Map) continue;
          final meta = assortment['meta'];
          final href = meta is Map ? meta['href']?.toString() ?? '' : '';
          final productId = (assortment['id']?.toString() ?? '').isNotEmpty
              ? assortment['id'].toString()
              : (href.isEmpty ? '' : href.split('/').where((part) => part.isNotEmpty).last);
          if (productId.isEmpty) continue;
          final uom = assortment['uom'];
          final outputUnit = uom is Map ? uom['name']?.toString() ?? 'шт' : 'шт';
          outputs.add({
            'productId': productId,
            'productName': assortment['name']?.toString() ?? product['name']?.toString() ?? 'Продукция',
            'productMeta': meta,
            'unit': outputUnit,
            'planQuantity': product['quantity'] is num ? product['quantity'] : 1,
          });
        }
        if (outputs.isNotEmpty) {
          config['entryUnit'] = outputs.first['unit'];
          config['outputUnit'] = outputs.first['unit'];
        }
        if (_isProcessing) {
          if (outputs.isEmpty) {
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('В выбранной техкарте не найдены выходные продукты. Проверь раздел «Продукция» в МойСклад.')));
            return;
          }
          config = {...config, 'outputs': outputs, 'sourcePlanId': id, 'sourcePlanName': row['name']?.toString() ?? ''};
        }
      } catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось загрузить продукцию техкарты: $error')));
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      if (_isProcessing) _selected.clear();
      _selected[id] = {'id': id, 'name': row['name']?.toString() ?? '', 'config': config};
    });
  }
  Future<void> _configureItem(String id) async {
    final selected = _selected[id];
    if (selected == null) return;
    final config = Map<String, dynamic>.from(
      selected['config'] as Map? ?? const {},
    );
    final multiplierController = TextEditingController(
      text: (config['piecesPerWhole'] ?? 1).toString(),
    );
    final entryUnitController = TextEditingController(
      text: config['entryUnit']?.toString() ?? 'шт',
    );
    final outputUnitController = TextEditingController(
      text: config['outputUnit']?.toString() ?? 'шт',
    );
    final defaultQuantityController = TextEditingController(
      text: (config['defaultQuantity'] ?? 0).toString(),
    );
    String? organizationId = config['organizationId']?.toString();
    if (organizationId == null || organizationId.isEmpty) {
      organizationId = _defaultOrganizationId.isNotEmpty ? _defaultOrganizationId : null;
    }
    String? productsStoreId = config['productsStoreId']?.toString();
    if (productsStoreId == null || productsStoreId.isEmpty) {
      productsStoreId = null; // The "По умолчанию" option resolves in the workplace.
    }
    String? materialsStoreId = config['materialsStoreId']?.toString();
    if (materialsStoreId == null || materialsStoreId.isEmpty) {
      materialsStoreId = null; // The "По умолчанию" option resolves in the workplace.
    }
    var needsMoySklad = config['needsMoySklad'] != false;

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Настройка: ${selected['name']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_isProcessing) ...[
                    TextField(
                      controller: multiplierController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: _isWriteoff
                            ? 'Коэффициент списания'
                            : 'Кусочков / порций на одно целое изделие',
                        helperText: _isWriteoff
                            ? 'Оставь 1, если количество списывается без пересчёта.'
                            : 'Например, для Наполеона укажи 12.',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: entryUnitController,
                      decoration: const InputDecoration(
                        labelText: 'Единица ввода сотрудником',
                        hintText: 'шт',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: outputUnitController,
                      decoration: const InputDecoration(
                        labelText: 'Единица в МойСклад',
                        hintText: 'кус.',
                      ),
                    ),
                  ] else
                    const Text('Выходные товары и единицы берутся из раздела «Продукция» выбранной техкарты. Количества будут введены фактически.'),
                  if (_isWriteoff) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: defaultQuantityController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: const InputDecoration(
                        labelText: 'Количество по умолчанию',
                        helperText: '0 — спрашивать количество при каждом списании',
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: organizationId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Организация'),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Не выбрана'),
                      ),
                      if (organizationId != null &&
                          !_organizations.any((row) => _remoteId(row) == organizationId))
                        DropdownMenuItem<String?>(
                          value: organizationId,
                          child: Text(
                            config['organizationName']?.toString().isNotEmpty == true
                                ? config['organizationName'].toString()
                                : 'Сохранённая организация',
                          ),
                        ),
                      for (final organization in _organizations)
                        DropdownMenuItem<String?>(
                          value: _remoteId(organization),
                          child: Text(organization['name']?.toString() ?? 'Организация'),
                        ),
                    ],
                    onChanged: (value) =>
                        setDialogState(() => organizationId = value),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: productsStoreId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Склад готовой продукции',
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Не выбран'),
                      ),
                      if (productsStoreId != null &&
                          !_stores.any((store) => _remoteId(store) == productsStoreId))
                        DropdownMenuItem<String?>(
                          value: productsStoreId,
                          child: Text(config['productsStoreName']?.toString().isNotEmpty == true
                              ? config['productsStoreName'].toString()
                              : 'Сохранённый склад'),
                        ),
                      for (final store in _stores)
                        DropdownMenuItem<String?>(
                          value: _remoteId(store),
                          child: Text(store['name']?.toString() ?? 'Без названия'),
                        ),
                    ],
                    onChanged: (value) =>
                        setDialogState(() => productsStoreId = value),
                  ),
                  if (!_isWriteoff) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      initialValue: materialsStoreId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Склад материалов',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Не выбран'),
                        ),
                        if (materialsStoreId != null &&
                            !_stores.any((store) => _remoteId(store) == materialsStoreId))
                          DropdownMenuItem<String?>(
                            value: materialsStoreId,
                            child: Text(config['materialsStoreName']?.toString().isNotEmpty == true
                                ? config['materialsStoreName'].toString()
                                : 'Сохранённый склад'),
                          ),
                        for (final store in _stores)
                          DropdownMenuItem<String?>(
                            value: _remoteId(store),
                            child: Text(store['name']?.toString() ?? 'Без названия'),
                          ),
                      ],
                      onChanged: (value) =>
                          setDialogState(() => materialsStoreId = value),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (!_isProcessing) SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Создавать документ в МойСклад'),
                    subtitle: Text(
                      _isWriteoff
                          ? 'Если выключено, позиция останется только в календаре.'
                          : 'Если выключено, работу можно записать только в календарь.',
                    ),
                    value: needsMoySklad,
                    onChanged: (value) =>
                        setDialogState(() => needsMoySklad = value),
                  ),
                ],
              ),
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
      ),
    );

    if (result == true && mounted) {
      final multiplier = double.tryParse(
            multiplierController.text.trim().replaceAll(',', '.'),
          ) ??
          0;
      final defaultQuantity = double.tryParse(
            defaultQuantityController.text.trim().replaceAll(',', '.'),
          ) ??
          -1;
      if (defaultQuantity < 0 || !defaultQuantity.isFinite) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Количество по умолчанию не может быть отрицательным.')),
          );
        }
      } else if (multiplier <= 0 || !multiplier.isFinite) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Коэффициент должен быть больше нуля.')),
          );
        }
      } else {
        final productsStoreMatches = _stores.where(
          (store) => _remoteId(store) == productsStoreId,
        );
        final materialsStoreMatches = _stores.where(
          (store) => _remoteId(store) == materialsStoreId,
        );
        final productsStore = productsStoreMatches.isEmpty
            ? null
            : productsStoreMatches.first;
        final materialsStore = materialsStoreMatches.isEmpty
            ? null
            : materialsStoreMatches.first;
        final organizationMatches = _organizations.where(
          (row) => _remoteId(row) == organizationId,
        );
        final organizationName = organizationMatches.isEmpty
            ? config['organizationName']?.toString() ?? ''
            : organizationMatches.first['name']?.toString() ?? '';
        setState(() {
          _selected[id] = {
            ...selected,
            'config': {
              ...config,
              'piecesPerWhole': multiplier,
              'defaultQuantity': defaultQuantity,
              'entryUnit': entryUnitController.text.trim().isEmpty
                  ? 'шт'
                  : entryUnitController.text.trim(),
              'outputUnit': outputUnitController.text.trim().isEmpty
                  ? 'шт'
                  : outputUnitController.text.trim(),
              'organizationId': organizationId,
              'organizationName': organizationName,
              'productsStoreId': productsStoreId,
              'productsStoreName': productsStore?['name']?.toString() ?? '',
              'materialsStoreId': materialsStoreId,
              'materialsStoreName': materialsStore?['name']?.toString() ?? '',
              'needsMoySklad': needsMoySklad,
            },
          };
        });
      }
    }
    multiplierController.dispose();
    entryUnitController.dispose();
    outputUnitController.dispose();
    defaultQuantityController.dispose();
  }

  Future<void> _startSelectedWriteoff({String? onlyId}) async {
    if (!_isWriteoff) return;
    final chosen = onlyId == null
        ? _selected.entries.toList()
        : _selected.entries.where((entry) => entry.key == onlyId).toList();
    if (chosen.isEmpty) return;

    final items = chosen.map((entry) {
      final selected = entry.value;
      final config = Map<String, dynamic>.from(
        selected['config'] as Map? ?? const {},
      );
      return <String, dynamic>{
        'item_type': 'writeoff',
        'moysklad_plan_id': selected['id']?.toString() ?? entry.key,
        'moysklad_plan_name': selected['name']?.toString() ?? 'Товар',
        'item_name': selected['name']?.toString() ?? 'Товар',
        'source_unit': config['entryUnit']?.toString() ?? 'шт',
        'quantity_unit': config['outputUnit']?.toString() ?? 'шт',
        'quantity_multiplier': config['piecesPerWhole'] ?? 1,
        'default_quantity': config['defaultQuantity'] ?? 0,
        'config_json': jsonEncode(config),
      };
    }).toList();

    final title = chosen.length == 1
        ? 'Списание: ${chosen.first.value['name']}'
        : 'Списание выбранных товаров';
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(
          template: <String, dynamic>{
            'template_type': 'writeoff',
            'name': title,
            'items': items,
          },
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_isPersonalSelection) {
      setState(() => _saving = true);
      try {
        final ids = _selected.keys.toList();
        final updatedConfigs = <String, dynamic>{
          ..._employeeTechCardConfigs,
          '__personalTechCardIds': ids,
          for (final item in _selected.values)
            item['id'].toString(): {
              ...Map<String, dynamic>.from(item['config'] as Map? ?? const {}),
              'techCardName': item['name']?.toString() ?? '',
            },
        };
        await _repository.saveEmployeeTechCardConfigs(_employeeKey, updatedConfigs);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось сохранить перечень техкарт: $error')),
          );
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название списка.')),
      );
      return;
    }
    if (_isProcessing &&
        (_sourceProductId == null || _sourceProductId!.isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Для переработки выбери исходный продукт.')),
      );
      return;
    }
    if (_selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Добавь хотя бы одну позицию.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final items = _selected.values.toList();
      final maxYield = double.tryParse(_maxYieldController.text.trim().replaceAll(',', '.')) ?? 0;
      if (_isProcessing && (!maxYield.isFinite || maxYield <= 0)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Коэффициент выхода должен быть больше нуля.')),
        );
        return;
      }
      await _repository.saveTemplate(
        id: widget.template?['id'] as int?,
        name: name,
        templateType: widget.templateType,
        description: '',
        items: [
          for (var index = 0; index < items.length; index++)
            () {
              final item = items[index];
              final config =
                  Map<String, dynamic>.from(item['config'] as Map? ?? const {});
              return {
                'item_type': _isWriteoff
                    ? 'writeoff'
                    : _isProcessing
                        ? 'processing'
                        : 'production',
                'moysklad_plan_id': item['id'],
                'moysklad_plan_name': item['name'],
                'item_name': item['name'],
                'products_store_id': config['productsStoreId'],
                'products_store_name': config['productsStoreName'] ?? '',
                'materials_store_id': config['materialsStoreId'],
                'materials_store_name': config['materialsStoreName'] ?? '',
                'quantity_multiplier': config['piecesPerWhole'] ?? 1,
                'default_quantity': config['defaultQuantity'] ?? 0,
                'quantity_unit': config['outputUnit'] ?? '',
                'source_product_id': _isProcessing ? _sourceProductId : null,
                'source_product_name': _isProcessing ? _sourceProductName : '',
                'source_unit': _isProcessing ? _sourceUnitController.text.trim() : (config['entryUnit'] ?? ''),
                'config': {
                  ...config,
                  if (_isProcessing) ...{
                    'sourceProductId': _sourceProductId,
                    'sourceProductName': _sourceProductName,
                    'sourceProductMeta': _sourceProductMeta,
                    'sourceUnit': _sourceUnitController.text.trim(),
                    'maxTotalOutputPerInput': maxYield,
                  },
                },
              };
            }(),
        ],
      );
      await _repository.saveEmployeeTechCardConfigs(
        _employeeKey,
        {
          ..._employeeTechCardConfigs,
          for (final item in items)
            item['id'].toString():
                Map<String, dynamic>.from(item['config'] as Map? ?? const {}),
        },
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить список: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filteredRows;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isPersonalSelection ? 'Мои техкарты' : widget.template == null ? 'Новый список' : 'Изменить список'),
        actions: [
          IconButton(
            tooltip: 'Обновить каталог МойСклад',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (!_isPersonalSelection)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _nameController,
                      decoration: const InputDecoration(
                        labelText: 'Название списка',
                        hintText: 'Например, понедельник и пятница',
                        prefixIcon: Icon(Icons.drive_file_rename_outline),
                      ),
                    ),
                  )
                else
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Text('Отметь техкарты, которые должны быть в твоём личном перечне. Это не создаёт подборку.'),
                  ),
                if (_isProcessing && !_isPersonalSelection)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Исходный продукт переработки',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String?>(
                              initialValue: _sourceProductId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Что перерабатываем',
                              ),
                              items: [
                                if (_sourceProductId != null &&
                                    _sourceProductId!.isNotEmpty &&
                                    !_assortments.any((row) => _remoteId(row) == _sourceProductId))
                                  DropdownMenuItem<String?>(
                                    value: _sourceProductId,
                                    child: Text(_sourceProductName),
                                  ),
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Выбрать продукт'),
                                ),
                                for (final product in _assortments)
                                  DropdownMenuItem<String?>(
                                    value: _remoteId(product),
                                    child: Text(product['name']?.toString() ?? 'Без названия'),
                                  ),
                              ],
                              onChanged: (value) {
                                final matches = _assortments.where(
                                  (product) => _remoteId(product) == value,
                                );
                                final product = matches.isEmpty ? null : matches.first;
                                final meta = product?['meta'];
                                setState(() {
                                  _sourceProductId = value;
                                  _sourceProductName = product?['name']?.toString() ?? '';
                                  _sourceProductMeta = meta is Map
                                      ? Map<String, dynamic>.from(meta)
                                      : null;
                                  final uom = product?['uom'];
                                  if (uom is Map && uom['name'] != null) {
                                    _sourceUnitController.text = uom['name'].toString();
                                  }
                                });
                              },
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _sourceUnitController,
                                    decoration: const InputDecoration(
                                      labelText: 'Единица входа',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: _maxYieldController,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                                    decoration: const InputDecoration(
                                      labelText: 'Макс. выход / вход',
                                      helperText: 'Напр. 1.0',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Для совместимых единиц приложение сравнит общий выход с входом автоматически. Для кг → шт нужен явный коэффициент.',
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_loadError != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(_loadError!),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      labelText: _isWriteoff
                          ? 'Поиск товаров для списания'
                          : 'Поиск технологических карт',
                      prefixIcon: const Icon(Icons.search),
                    ),
                  ),
                ),
                if (_isWriteoff && _availableGroups.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: DropdownButtonFormField<String?>(
                      initialValue: _selectedGroup,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Группа товаров',
                        prefixIcon: Icon(Icons.folder_outlined),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Все группы'),
                        ),
                        for (final group in _availableGroups)
                          DropdownMenuItem<String?>(
                            value: group,
                            child: Text(group, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (value) => setState(() => _selectedGroup = value),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Выбрано: ${_selected.length}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _selected.isEmpty
                            ? null
                            : () => setState(_selected.clear),
                        icon: const Icon(Icons.clear_all),
                        label: const Text('Очистить'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: rows.isEmpty
                      ? Center(
                          child: Text(
                            _loadError == null
                                ? 'В каталоге ничего не найдено.'
                                : 'Проверь подключение МойСклад и обнови каталог.',
                            textAlign: TextAlign.center,
                          ),
                        )
                      : ListView.builder(
                          itemCount: rows.length,
                          itemBuilder: (context, index) {
                            final row = rows[index];
                            final id = _remoteId(row);
                            if (id.isEmpty) return const SizedBox.shrink();
                            final selected = _selected.containsKey(id);
                            return Card(
                              margin: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              child: ListTile(
                                leading: Checkbox(
                                  value: selected,
                                  onChanged: (value) => _toggleCatalogRow(row, selected: value == true),
                                ),
                                title: Text(row['name']?.toString() ?? 'Без названия'),
                                subtitle: Text(
                                  [
                                    if ((row['code']?.toString() ?? '').isNotEmpty)
                                      'Код: ${row['code']}',
                                    if (selected)
                                      'Коэффициент: ${(_selected[id]!['config'] as Map)['piecesPerWhole'] ?? 1}',
                                  ].join(' • '),
                                ),
                                trailing: selected
                                    ? IconButton(
                                        tooltip: 'Настроить позицию',
                                        onPressed: () => _configureItem(id),
                                        icon: const Icon(Icons.tune),
                                      )
                                    : null,
                                onTap: () => _toggleCatalogRow(row, selected: !selected),
                              ),
                            );
                          },
                        ),
                ),
                if (_isWriteoff && _selected.isNotEmpty)
                  Container(
                    height: 100,
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Добавленные вручную позиции', style: Theme.of(context).textTheme.labelLarge),
                        const SizedBox(height: 4),
                        Expanded(
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              for (final entry in _selected.entries)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: InputChip(
                                     label: Text(entry.value['name']?.toString() ?? 'Товар'),
                                     onPressed: () => _startSelectedWriteoff(onlyId: entry.key),
                                     onDeleted: () => setState(() => _selected.remove(entry.key)),
                                   ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: _isWriteoff && _selected.isNotEmpty
                        ? Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: _saving ? null : _startSelectedWriteoff,
                                  icon: const Icon(Icons.remove_circle_outline),
                                  label: const Text('Списать выбранное'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: _saving ? null : _save,
                                  icon: const Icon(Icons.playlist_add),
                                  label: const Text('Создать список'),
                                ),
                              ),
                            ],
                          )
                        : SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: _saving ? null : _save,
                              icon: _saving
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.save_outlined),
                              label: Text(
                                _saving
                                    ? 'Сохранение…'
                                    : _isPersonalSelection
                                        ? 'Сохранить мои техкарты'
                                        : _isWriteoff
                                            ? 'Создать список'
                                            : 'Сохранить список',
                              ),
                            ),
                          ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 44),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('Повторить')),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onCreate,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 54, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 14),
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(subtitle, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.add),
              label: const Text('Создать список'),
            ),
          ],
        ),
      ),
    );
  }
}
