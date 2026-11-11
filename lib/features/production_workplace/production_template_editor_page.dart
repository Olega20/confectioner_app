import 'dart:convert';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import '../../utils/smart_search.dart';
import 'production_entry_page.dart';
import 'production_workplace_repository.dart';

class ProductionTemplateFeatures {
  static bool supportsPersonalTechCards(String templateType) =>
      templateType == 'processing' || templateType == 'production';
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
