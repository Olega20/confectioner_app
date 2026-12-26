import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import '../../utils/smart_search.dart';
import 'production_workplace_repository.dart';
import 'production_card_defaults.dart';
import 'production_template_catalog_item_tile.dart';
import 'production_template_position_config_dialog.dart';
import 'production_template_processing_source_section.dart';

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
  bool _addingItems = false;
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
  String? _listProductsStoreId;
  String? _listMaterialsStoreId;

  bool get _isWriteoff => widget.templateType == 'writeoff';
  bool get _isProcessing => widget.templateType == 'processing';
  bool get _isPersonalSelection => widget.personalSelectionMode;

  @override
  void initState() {
    super.initState();
    _addingItems = widget.template == null && !widget.personalSelectionMode;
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
      final savedItems = (widget.template?['items'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, Object?>.from(item))
          .toList();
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
        Map<String, dynamic> templateConfig = {};
        try {
          final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
          if (decoded is Map) {
            templateConfig = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
        final savedEmployeeConfig = _employeeTechCardConfigs[planId];
        final config = {
          ...templateConfig,
          if (savedEmployeeConfig is Map)
            ...Map<String, dynamic>.from(savedEmployeeConfig),
        };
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
        if (_selected.length == 1) {
          _listProductsStoreId = config['productsStoreId']?.toString();
          _listMaterialsStoreId = config['materialsStoreId']?.toString();
        }
      }
      if (_isWriteoff && _selected.isNotEmpty) {
        final savedStoreIds = _selected.values
            .map((item) {
              final config = item['config'];
              return config is Map
                  ? config['productsStoreId']?.toString().trim() ?? ''
                  : '';
            })
            .toSet();
        // A mixed legacy list must be explicitly assigned one warehouse.
        _listProductsStoreId =
            savedStoreIds.length == 1 && savedStoreIds.single.isNotEmpty
                ? savedStoreIds.single
                : null;
      }

      if (_addingItems && await _api.isConfigured) {
        _sourceRows = _isWriteoff
            ? await _api.getAssortmentCatalog(cacheFirst: true)
            : await _api.getProcessingPlans(cacheFirst: true);
        if (_isProcessing) _assortments = await _api.getAssortmentCatalog(cacheFirst: true);
        _stores = await _api.getStores(cacheFirst: true);
        _organizations = await _api.getOrganizations(cacheFirst: true);
        _organizations = _organizations.where((row) => row['archived'] != true).toList();
        _sourceRows = _sourceRows.where((row) {
          final archived = row['archived'];
          return archived != true;
        }).toList();
        if (_isProcessing && !_isPersonalSelection && _selected.length > 1) {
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
      } else if (_addingItems) {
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
    final query = _search.trim();
    // As in the main production-card search, do not dump the whole catalogue
    // before the user enters at least two characters.
    if (_isWriteoff && query.length < 2) return [];
    final rows = _sourceRows.where((row) {
      final name = row['name']?.toString() ?? '';
      final code = row['code']?.toString() ?? '';
      final article = row['article']?.toString() ?? '';
      final description = row['description']?.toString() ?? '';
      final group = row['pathName']?.toString().trim() ?? '';
      final matchesQuery = matchesSmartSearch(
        query,
        [name, code, article, description],
      );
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
      if (_isProcessing && !_isPersonalSelection) _selected.clear();
      _selected[id] = {'id': id, 'name': row['name']?.toString() ?? '', 'config': config};
    });
  }
  Future<void> _configureItem(String id) async {
    if (_stores.isEmpty || (!_isWriteoff && _organizations.isEmpty)) {
      try {
        final values = await Future.wait([
          _api.getStores(cacheFirst: true),
          if (!_isWriteoff) _api.getOrganizations(cacheFirst: true),
        ]);
        _stores = values.first
            .where((row) => row['archived'] != true)
            .toList();
        if (!_isWriteoff) {
          _organizations = values[1]
              .where((row) => row['archived'] != true)
              .toList();
        }
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось загрузить склады и организации: $error')),
        );
        return;
      }
    }
    if (!mounted) return;
    final selected = _selected[id];
    if (selected == null) return;
    final config = Map<String, dynamic>.from(
      selected['config'] as Map? ?? const {},
    );
    if (!_isWriteoff && !_isProcessing) {
      if (!mounted) return;
      final updated = await ProductionCardDefaults.edit(
        context: context,
        organizations: _organizations,
        stores: _stores,
        initial: config,
        isWriteoff: false,
      );
      if (updated == null || !mounted) return;
      setState(() {
        _selected[id] = {
          ...selected,
          'config': {
            ...config,
            ...updated,
          },
        };
      });
      return;
    }
    if (!mounted) return;
    final result = await ProductionTemplatePositionConfigDialog.show(
      context: context,
      itemName: selected['name']?.toString() ?? 'Позиция',
      config: config,
      organizations: _organizations,
      stores: _stores,
      isProcessing: _isProcessing,
      isWriteoff: _isWriteoff,
      defaultOrganizationId: _defaultOrganizationId,
    );
    if (result == null || !mounted) return;
    final multiplier = double.tryParse(
      (result['piecesPerWhole'] ?? '').toString().trim().replaceAll(',', '.'),
    ) ?? 0;
    final defaultQuantity = double.tryParse(
      (result['defaultQuantity'] ?? '').toString().trim().replaceAll(',', '.'),
    ) ?? -1;
    if (defaultQuantity < 0 || !defaultQuantity.isFinite) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Количество по умолчанию не может быть отрицательным.')),
      );
      return;
    }
    if (multiplier <= 0 || !multiplier.isFinite) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Коэффициент должен быть больше нуля.')),
      );
      return;
    }
    final products = _stores.where((row) => _remoteId(row) == result['productsStoreId']).toList();
    final materials = _stores.where((row) => _remoteId(row) == result['materialsStoreId']).toList();
    final organizations = _organizations.where((row) => _remoteId(row) == result['organizationId']).toList();
    setState(() => _selected[id] = {
      ...selected,
      'config': {
        ...config,
        'piecesPerWhole': multiplier,
        'defaultQuantity': defaultQuantity,
        'entryUnit': (result['entryUnit']?.toString().trim().isNotEmpty ?? false)
            ? result['entryUnit'].toString().trim()
            : 'шт',
        'outputUnit': (result['outputUnit']?.toString().trim().isNotEmpty ?? false)
            ? result['outputUnit'].toString().trim()
            : 'шт',
        'organizationId': result['organizationId'],
        'organizationName': organizations.isEmpty
            ? config['organizationName']?.toString() ?? ''
            : organizations.first['name']?.toString() ?? '',
        'productsStoreId': result['productsStoreId'],
        'productsStoreName': products.isEmpty ? '' : products.first['name']?.toString() ?? '',
        'materialsStoreId': result['materialsStoreId'],
        'materialsStoreName': materials.isEmpty ? '' : materials.first['name']?.toString() ?? '',
        'needsMoySklad': result['needsMoySklad'],
      },
    });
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
    if (_isWriteoff &&
        (_listProductsStoreId == null || _listProductsStoreId!.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выбери склад списания для этого списка.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final items = _selected.values.map((item) {
        final config = Map<String, dynamic>.from(
          item['config'] as Map? ?? const {},
        );
        if (_isWriteoff) {
          final writeoffStore = _stores.where(
            (store) => _remoteId(store) == _listProductsStoreId,
          );
          config['productsStoreId'] = _listProductsStoreId;
          config['productsStoreName'] = writeoffStore.isEmpty
              ? config['productsStoreName']?.toString() ?? ''
              : writeoffStore.first['name']?.toString() ?? '';
        } else if (!_isProcessing) {
          final productsStore = _stores.where(
            (store) => _remoteId(store) == _listProductsStoreId,
          );
          final materialsStore = _stores.where(
            (store) => _remoteId(store) == _listMaterialsStoreId,
          );
          config['productsStoreId'] = _listProductsStoreId;
          config['productsStoreName'] = productsStore.isEmpty
              ? config['productsStoreName']?.toString() ?? ''
              : productsStore.first['name']?.toString() ?? '';
          config['materialsStoreId'] = _listMaterialsStoreId;
          config['materialsStoreName'] = materialsStore.isEmpty
              ? config['materialsStoreName']?.toString() ?? ''
              : materialsStore.first['name']?.toString() ?? '';
        }
        return {...item, 'config': config};
      }).toList();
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
    } on DuplicateProductionTemplateNameException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Это имя уже занято. Выбери другое.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось сохранить список. Попробуй ещё раз.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filteredRows;
    final showCatalog = _addingItems;
    final header = <Widget>[
      if (!_isPersonalSelection)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _nameController,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Название списка',
              hintText: 'Например, понедельник и пятница',
              prefixIcon: Icon(Icons.drive_file_rename_outline),
            ),
          ),
        )
      else if (_isPersonalSelection)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            _addingItems
                ? 'Отметь техкарты, которые должны быть в твоём личном перечне.'
                : 'Зажми техкарту и перетащи её, чтобы изменить порядок личного перечня.',
          ),
        ),
      if (!_isPersonalSelection && _isWriteoff)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: DropdownButtonFormField<String?>(
            key: const ValueKey('writeoff-list-store'),
            initialValue: _listProductsStoreId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Склад списания *',
              prefixIcon: Icon(Icons.warehouse_outlined),
              helperText: 'Один склад для всех позиций этого списка',
              helperMaxLines: 3,
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Выбери склад'),
              ),
              if (_listProductsStoreId != null &&
                    !_stores.any((row) => _remoteId(row) == _listProductsStoreId))
                  DropdownMenuItem<String?>(value: _listProductsStoreId, child: const Text('Сохранённый склад')),
              for (final store in _stores)
                DropdownMenuItem<String?>(
                  value: _remoteId(store),
                  child: Text(
                    store['name']?.toString() ?? 'Без названия',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _saving
                ? null
                : (value) => setState(() => _listProductsStoreId = value),
          ),
        ),
      if (!_isPersonalSelection &&
          !_isWriteoff &&
          !_isProcessing)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            children: [
              DropdownButtonFormField<String?>(
                key: const ValueKey('production-list-products-store'),
                initialValue: _listProductsStoreId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Склад продукции',
                  prefixIcon: Icon(Icons.inventory_2_outlined),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Не выбран'),
                  ),
                  if (_listProductsStoreId != null &&
                    !_stores.any((row) => _remoteId(row) == _listProductsStoreId))
                  DropdownMenuItem<String?>(value: _listProductsStoreId, child: const Text('Сохранённый склад')),
              for (final store in _stores)
                    DropdownMenuItem<String?>(
                      value: _remoteId(store),
                      child: Text(
                        store['name']?.toString() ?? 'Без названия',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) =>
                    setState(() => _listProductsStoreId = value),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String?>(
                key: const ValueKey('production-list-materials-store'),
                initialValue: _listMaterialsStoreId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Склад материалов',
                  prefixIcon: Icon(Icons.warehouse_outlined),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Не выбран'),
                  ),
                  if (_listMaterialsStoreId != null &&
                    !_stores.any((row) => _remoteId(row) == _listMaterialsStoreId))
                  DropdownMenuItem<String?>(value: _listMaterialsStoreId, child: const Text('Сохранённый склад')),
              for (final store in _stores)
                    DropdownMenuItem<String?>(
                      value: _remoteId(store),
                      child: Text(
                        store['name']?.toString() ?? 'Без названия',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) =>
                    setState(() => _listMaterialsStoreId = value),
              ),
            ],
          ),
        ),
      if (_isProcessing && !_isPersonalSelection)
        ProductionTemplateProcessingSourceSection(
          sourceProductId: _sourceProductId,
          sourceProductName: _sourceProductName,
          assortments: _assortments,
          sourceUnitController: _sourceUnitController,
          maxYieldController: _maxYieldController,
          onProductChanged: (product) {
            final meta = product?['meta'];
            final uom = product?['uom'];
            setState(() {
              _sourceProductId = product == null ? null : _remoteId(product);
              _sourceProductName = product?['name']?.toString() ?? '';
              _sourceProductMeta = meta is Map
                  ? Map<String, dynamic>.from(meta)
                  : null;
              if (uom is Map && uom['name'] != null) {
                _sourceUnitController.text = uom['name'].toString();
              }
            });
          },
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
      if (!showCatalog) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Text(
                _isPersonalSelection
                    ? 'Мой перечень (${_selected.length})'
                    : 'Техкарты в списке (${_selected.length})',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              FilledButton.icon(
                onPressed: _saving
                    ? null
                    : () {
                        setState(() => _addingItems = true);
                        _load();
                      },
                icon: const Icon(Icons.add),
                label: const Text('Добавить техкарты'),
              ),
            ],
          ),
        ),
      ] else ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              labelText: _isWriteoff ? 'Поиск товаров' : 'Поиск техкарт',
              hintText: 'Например, сэ ку',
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
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Добавлено: ${_selected.length}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ),
      ],
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isPersonalSelection
              ? 'Мои техкарты'
              : widget.template == null
              ? 'Новый список'
              : 'Редактировать список',
        ),
        actions: [
          if (showCatalog)
            TextButton(
              onPressed: _saving
                  ? null
                  : () {
                      setState(() {
                        _addingItems = false;
                        _searchController.clear();
                      });
                    },
              child: const Text('Готово'),
            ),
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
                Expanded(
                  child: !showCatalog
                      ? _selected.isEmpty
                            ? ListView(
                                children: [
                                  ...header,
                                  Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Text(
                                      _isPersonalSelection
                                          ? 'В личном перечне пока нет техкарт. Добавь их кнопкой выше.'
                                          : 'В списке пока нет техкарт. Добавь их кнопкой выше.',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ],
                              )
                            : ReorderableListView.builder(
                                header: Column(children: header),
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  12,
                                ),
                                buildDefaultDragHandles: false,
                                itemCount: _selected.length,
                                onReorder: (oldIndex, newIndex) {
                                  final entries = _selected.entries.toList();
                                  final moved = entries.removeAt(oldIndex);
                                  final targetIndex = newIndex > oldIndex
                                      ? newIndex - 1
                                      : newIndex;
                                  entries.insert(targetIndex, moved);
                                  setState(() {
                                    _selected
                                      ..clear()
                                      ..addEntries(entries);
                                  });
                                },
                                itemBuilder: (context, index) {
                                  final entry = _selected.entries.elementAt(
                                    index,
                                  );
                                  return ReorderableDelayedDragStartListener(
                                    key: ValueKey(entry.key),
                                    index: index,
                                    child: Card(
                                      child: ListTile(
                                        leading: const Icon(Icons.drag_handle),
                                        title: Text(
                                          entry.value['name']?.toString() ??
                                              'Техкарта',
                                        ),
                                        subtitle: _isPersonalSelection
                                            ? null
                                            : Text(
                                                _configSummary(
                                                  Map<String, dynamic>.from(
                                                    entry.value['config']
                                                            as Map? ??
                                                        const {},
                                                  ),
                                                ),
                                              ),
                                        trailing: PopupMenuButton<String>(
                                          tooltip: 'Действия с техкартой',
                                          onSelected: (action) {
                                            if (action == 'edit') {
                                              _configureItem(entry.key);
                                            }
                                            if (action == 'remove') {
                                              setState(
                                                () =>
                                                    _selected.remove(entry.key),
                                              );
                                            }
                                          },
                                          itemBuilder: (_) => const [
                                            PopupMenuItem(
                                              value: 'edit',
                                              child: Text(
                                                'Редактировать обязательные поля',
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'remove',
                                              child: Text('Убрать из списка'),
                                            ),
                                          ],
                                        ),
                                        onTap: _isPersonalSelection
                                            ? null
                                            : () => _configureItem(entry.key),
                                      ),
                                    ),
                                  );
                                },
                              )
                      : ListView.builder(
                          itemCount: rows.isEmpty ? 2 : rows.length + 1,
                          itemBuilder: (context, index) {
                            if (index == 0) return Column(children: header);
                            // Preserve the search field's element and focus for
                            // empty as well as nonempty results.
                            if (rows.isEmpty) {
                              return Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(_search.isEmpty
                                ? 'Введи название или часть названия для поиска.'
                                : 'По запросу ничего не найдено.',
                                textAlign: TextAlign.center),
                            );
                            }
                            final row = rows[index - 1];
                            final id = _remoteId(row);
                            if (id.isEmpty) return const SizedBox.shrink();
                            final selected = _selected.containsKey(id);
                            return ProductionTemplateCatalogItemTile(
                              item: row,
                              selected: selected,
                              coefficient: selected
                                  ? (_selected[id]!['config']
                                        as Map)['piecesPerWhole']
                                  : null,
                              onSelectionChanged: (value) =>
                                  _toggleCatalogRow(row, selected: value),
                              onConfigure: () => _configureItem(id),
                            );
                          },
                        ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_outlined),
                        label: Text(
                          _saving
                              ? 'Сохранение…'
                              : _isPersonalSelection
                              ? 'Сохранить мои техкарты'
                              : widget.template == null
                              ? 'Создать список'
                              : 'Сохранить изменения',
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  String _configSummary(Map<String, dynamic> config) {
    final parts = <String>[];
    final quantity = config['defaultQuantity'];
    final unit = config['outputUnit']?.toString().trim() ?? '';
    if (quantity != null && quantity.toString() != '0') {
      parts.add('Количество: $quantity ${unit.isEmpty ? '' : unit}');
    }
    final multiplier = config['piecesPerWhole'];
    if (multiplier != null && multiplier.toString() != '1' && multiplier.toString() != '1.0') {
      parts.add('Кратность: $multiplier');
    }
    final productsStore = config['productsStoreName']?.toString().trim() ?? '';
    if (productsStore.isNotEmpty) parts.add('Склад продукции: $productsStore');
    final materialsStore = config['materialsStoreName']?.toString().trim() ?? '';
    if (materialsStore.isNotEmpty) parts.add('Склад материалов: $materialsStore');
    final organization = config['organizationName']?.toString().trim() ?? '';
    if (organization.isNotEmpty) parts.add('Организация: $organization');
    return parts.isEmpty ? 'Обязательные поля ещё не настроены' : parts.join(' · ');
  }
}