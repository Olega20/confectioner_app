import 'dart:convert';
import '../../utils/smart_search.dart';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_card_defaults.dart';
import 'production_workplace_repository.dart';

/// The assortment is the main write-off workflow. Named lists are optional.
class ProductionWriteoffPage extends StatefulWidget {
  const ProductionWriteoffPage({super.key});

  @override
  State<ProductionWriteoffPage> createState() => _ProductionWriteoffPageState();
}

class _ProductionWriteoffPageState extends State<ProductionWriteoffPage> {
  static const _favoritesKey = 'production_workplace_favorite_writeoff_product_ids';
  static const _defaultsKey = 'production_workplace_writeoff_product_defaults';

  final MoySkladApiClient _api = MoySkladApiClient();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _units = [];
  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _organizations = [];
  List<Map<String, dynamic>> _templates = [];
  final Map<String, Map<String, dynamic>> _selected = {};
  Set<String> _favoriteIds = {};
  Map<String, Map<String, dynamic>> _productDefaults = {};
  String _defaultOrganizationId = '';
  String _defaultOrganizationName = '';
  String _defaultProductsStoreId = '';
  String _defaultProductsStoreName = '';
  String _search = '';
  String? _selectedGroup;
  bool _loading = true;
  final bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      if (mounted) setState(() => _search = _searchController.text.trim());
    });
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _id(Map<String, dynamic> row) {
    final id = row['id']?.toString() ?? '';
    if (id.isNotEmpty) return id;
    final meta = row['meta'];
    final href = meta is Map ? meta['href']?.toString() ?? '' : '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String _unitIdFor(Map<String, dynamic> product) {
    final uom = product['uom'];
    if (uom is String) {
      final value = uom.trim();
      if (value.isEmpty) return '';
      final parts = value.split('/').where((part) => part.isNotEmpty).toList();
      return parts.isEmpty ? value : parts.last;
    }
    if (uom is! Map) return '';
    final directId = uom['id']?.toString().trim() ?? '';
    if (directId.isNotEmpty) return directId;
    final meta = uom['meta'];
    final href = meta is Map ? meta['href']?.toString().trim() ?? '' : '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String _unit(Map<String, dynamic> product) {
    final uom = product['uom'];
    if (uom is Map) {
      final name = uom['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) return name;
    } else if (uom is String) {
      final value = uom.trim();
      for (final unit in _units) {
        final name = unit['name']?.toString().trim() ?? '';
        if (name.isNotEmpty &&
            (name.toLowerCase() == value.toLowerCase() || _id(unit) == value)) {
          return name;
        }
      }
    }
    final unitId = _unitIdFor(product);
    if (unitId.isNotEmpty) {
      for (final unit in _units) {
        final unitIdFromRow = _id(unit);
        final unitHref = unit['meta'] is Map
            ? (unit['meta']['href']?.toString() ?? '')
            : '';
        if (unitIdFromRow == unitId ||
            (unitId.isNotEmpty && unitHref.endsWith('/$unitId'))) {
          final unitName = unit['name']?.toString().trim() ?? '';
          if (unitName.isNotEmpty) return unitName;
        }
      }
    }
    return unitId.isNotEmpty ? 'Ед. изм.' : 'шт';
  }

  Map<String, dynamic> _config(Map<String, dynamic> product) {
    final defaults = _productDefaults[_id(product)] ?? const <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }

    final unit = _unit(product);
    return {
      'sourceMeta': product['meta'],
      'organizationId': _defaultOrganizationId.isNotEmpty
          ? _defaultOrganizationId
          : value('organizationId', ''),
      'organizationName': _defaultOrganizationId.isNotEmpty
          ? _defaultOrganizationName
          : value('organizationName', ''),
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'piecesPerWhole': 1.0,
      'entryUnit': unit,
      'outputUnit': unit,
      'defaultQuantity': 0.0,
      'needsMoySklad': true,
    };
  }

  Future<void> _editProductDefaults(Map<String, dynamic> product) async {
    final id = _id(product);
    if (id.isEmpty) return;
    final initial = _config(product);
    final savedDefaults = _productDefaults[id] ?? const <String, dynamic>{};
    if ((savedDefaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    final updated = await ProductionCardDefaults.edit(
      context: context,
      organizations: _organizations,
      stores: _stores,
      initial: initial,
      isWriteoff: true,
    );
    if (updated == null || !mounted) return;
    _productDefaults[id] = updated;
    await _repository.saveSetting(_defaultsKey, jsonEncode(_productDefaults));
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        throw const FormatException(
          'В настройках LZakup не найдено подключение к МойСклад.',
        );
      }
      final values = await Future.wait([
        _api.getAssortmentCatalog(),
        _api.getStores(),
        _api.getOrganizations(),
        _repository.getTemplates(templateType: 'writeoff'),
      ]);
      try {
        _units = await _api.getUnitsOfMeasure();
      } catch (_) {
        // The assortment catalog may already contain expanded unit names.
        _units = [];
      }
      _products = values[0].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      final unresolvedUnitIds = _products
          .where((product) {
            final unitId = _unitIdFor(product);
            return unitId.isNotEmpty &&
                !_units.any((unit) =>
                    _id(unit) == unitId &&
                    (unit['name']?.toString().trim().isNotEmpty ?? false)) &&
                ((product['uom'] is! Map) ||
                    ((product['uom'] as Map)['name']?.toString().trim().isEmpty ?? true));
          })
          .map(_unitIdFor)
          .toSet();
      for (final unitId in unresolvedUnitIds) {
        try {
          final unit = await _api.getUnitOfMeasure(unitId);
          if (_id(unit).isNotEmpty && !_units.any((row) => _id(row) == _id(unit))) {
            _units.add(unit);
          }
        } catch (_) {
          // Keep the rest of the catalog usable if one unit reference is unavailable.
        }
      }
      _stores = values[1].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _organizations = values[2].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _templates = values[3];
      _defaultOrganizationId = (await _repository.loadSetting('production_workplace_default_organization_id') ?? '').trim();
      _defaultOrganizationName = (await _repository.loadSetting('production_workplace_default_organization_name') ?? '').trim();
      _defaultProductsStoreId = (await _repository.loadSetting('production_workplace_default_products_store_id') ?? '').trim();
      _defaultProductsStoreName = (await _repository.loadSetting('production_workplace_default_products_store_name') ?? '').trim();
      _productDefaults = await ProductionCardDefaults.load(_repository, _defaultsKey);
      final rawFavorites = await _repository.loadSetting(_favoritesKey);
      final decoded = jsonDecode(rawFavorites ?? '[]');
      _favoriteIds = decoded is List
          ? decoded.map((value) => value.toString()).toSet()
          : <String>{};
      _favoriteIds.removeWhere((id) => !_products.any((product) => _id(product) == id));
      _selected.removeWhere((id, _) => !_products.any((product) => _id(product) == id));
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<String> get _groups => _products
      .map((product) => product['pathName']?.toString().trim() ?? '')
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  List<Map<String, dynamic>> get _filteredProducts {
    final query = _search.toLowerCase();
    final source = query.isEmpty
        ? _products.where((product) => _favoriteIds.contains(_id(product)))
        : _products;
    return source.where((product) {
      final name = product['name']?.toString().toLowerCase() ?? '';
      final code = product['code']?.toString().toLowerCase() ?? '';
      final group = product['pathName']?.toString().trim() ?? '';
      return matchesSmartSearch(query, [name, code]) &&
          (_selectedGroup == null || group == _selectedGroup);
    }).toList();
  }

  Future<void> _toggleFavorite(Map<String, dynamic> product) async {
    final id = _id(product);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) _favoriteIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  void _toggleProduct(Map<String, dynamic> product) {
    final id = _id(product);
    if (id.isEmpty) return;
    setState(() {
      if (_selected.containsKey(id)) {
        _selected.remove(id);
      } else {
        _selected[id] = {
          'id': id,
          'name': product['name']?.toString() ?? 'Товар',
          'config': _config(product),
        };
      }
    });
  }

  Future<void> _startWriteoff({String? onlyId, bool saveAsList = false}) async {
    final chosen = onlyId == null
        ? _selected.entries.toList()
        : _selected.entries.where((entry) => entry.key == onlyId).toList();
    if (chosen.isEmpty) return;
    if (_stores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В МойСклад не найден склад для списания.')),
      );
      return;
    }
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
    if (saveAsList) {
      await _createList(chosen);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(
          template: <String, dynamic>{
            'template_type': 'writeoff',
            'name': chosen.length == 1
                ? 'Списание: ${chosen.first.value['name']}'
                : 'Списание выбранных товаров',
            'items': items,
          },
        ),
      ),
    );
    if (mounted) {
      setState(() {
        for (final entry in chosen) {
          _selected.remove(entry.key);
        }
      });
      await _load();
    }
  }

  Future<void> _createList(
    List<MapEntry<String, Map<String, dynamic>>> chosen,
  ) async {
    if (chosen.isEmpty || _saving) return;
    final controller = TextEditingController();
    String? errorText;
    var dialogSaving = false;
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Создать список списаний'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Название списка',
                    hintText: 'Например, Списание за смену',
                  ),
                ),
                if (errorText != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: dialogSaving
                    ? null
                    : () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: dialogSaving
                    ? null
                    : () async {
                        final listName = controller.text.trim();
                        if (listName.isEmpty) {
                          setDialogState(() => errorText = 'Укажи название списка.');
                          return;
                        }
                        setDialogState(() {
                          errorText = null;
                          dialogSaving = true;
                          // Keep the dialog open until SQLite confirms the save.
                        });
                        try {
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
                              'products_store_id': config['productsStoreId'],
                              'products_store_name': config['productsStoreName'] ?? '',
                              'quantity_multiplier': config['piecesPerWhole'] ?? 1,
                              'default_quantity': config['defaultQuantity'] ?? 0,
                              'quantity_unit': config['outputUnit'] ?? '',
                              'source_unit': config['entryUnit'] ?? '',
                              'config': config,
                            };
                          }).toList();
                          await _repository.saveTemplate(
                            name: listName,
                            templateType: 'writeoff',
                            items: items,
                          );
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, listName);
                          }
                        } catch (error) {
                          if (dialogContext.mounted) {
                            setDialogState(() => errorText = 'Не удалось сохранить список: $error');
                          }
                        } finally {
                          if (dialogContext.mounted) {
                            setDialogState(() => dialogSaving = false);
                          }
                        }
                      },
                child: const Text('Создать'),
              ),
            ],
          ),
        ),
      );
      if (name != null && mounted) {
        setState(_selected.clear);
        await _load();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Список «$name» создан')),
          );
        }
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _deleteList(Map<String, dynamic> template) async {
    final id = template['id'];
    if (id is! int) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить список?'),
        content: Text('Список «${template['name']}» будет удалён. Записи календаря останутся.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _repository.deleteTemplate(id);
      if (mounted) await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить список: $error')),
        );
      }
    }
  }

  Future<void> _startSavedList(Map<String, dynamic> template) async {
    // Saved lists may contain old fallback units/warehouses. Rebuild each
    // write-off item from the current MoySklad catalog and current defaults.
    final normalized = Map<String, dynamic>.from(template);
    final rawItems = (template['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    normalized['items'] = rawItems.map((item) {
      final id = item['moysklad_plan_id']?.toString() ?? '';
      Map<String, dynamic>? product;
      for (final row in _products) {
        if (_id(row) == id) {
          product = row;
          break;
        }
      }
      if (product == null) return item;
      Map<String, dynamic> oldConfig = {};
      try {
        final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
        if (decoded is Map) oldConfig = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      final config = <String, dynamic>{
        ..._config(product),
        'piecesPerWhole': oldConfig['piecesPerWhole'] ?? item['quantity_multiplier'] ?? 1,
        'defaultQuantity': oldConfig['defaultQuantity'] ?? item['default_quantity'] ?? 0,
        'needsMoySklad': oldConfig['needsMoySklad'] ?? true,
      };
      return <String, dynamic>{
        ...item,
        'source_unit': _unit(product),
        'quantity_unit': _unit(product),
        'config_json': jsonEncode(config),
      };
    }).toList();

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: normalized),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final products = _filteredProducts;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Списания'),
        actions: [
          IconButton(
            tooltip: 'Обновить каталог',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: TextField(
                        controller: _searchController,
                        decoration: const InputDecoration(
                          labelText: 'Поиск товара для списания',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    if (_groups.isNotEmpty)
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
                            for (final group in _groups)
                              DropdownMenuItem<String?>(
                                value: group,
                                child: Text(group, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (value) =>
                              setState(() => _selectedGroup = value),
                        ),
                      ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        children: [
                          ExpansionTile(
                            initiallyExpanded: false,
                            tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                            title: const Text('Сохранённые списки'),
                            children: [
                              if (_templates.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.fromLTRB(4, 4, 4, 12),
                                  child: Text('Списков пока нет. Можно списывать товары по одному или выделить несколько.'),
                                )
                              else
                                ..._templates.map((template) {
                                  final items = template['items'] as List? ?? const [];
                                  return Card(
                                    child: ListTile(
                                      leading: const CircleAvatar(
                                        child: Icon(Icons.playlist_remove_outlined),
                                      ),
                                      title: Text(template['name']?.toString() ?? ''),
                                      subtitle: Text('${items.length} поз.'),
                                      trailing: PopupMenuButton<String>(
                                        tooltip: 'Действия со списком',
                                        onSelected: (value) {
                                          if (value == 'start') _startSavedList(template);
                                          if (value == 'delete') _deleteList(template);
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(
                                            value: 'start',
                                            child: Text('Заполнить обязательные поля'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('Удалить список'),
                                          ),
                                        ],
                                      ),
                                      onTap: () => _startSavedList(template),
                                    ),
                                  );
                                }),
                            ],
                          ),
                          ExpansionTile(
                            initiallyExpanded: false,
                            tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                            title: Text(_search.isEmpty ? 'Избранные товары для списания' : 'Результаты поиска'),
                            children: [
                              if (products.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
                                  child: Text(
                                    _search.isEmpty
                                        ? 'Избранных товаров пока нет. Найди товар через поиск и нажми на звезду.'
                                        : 'Товары не найдены.',
                                  ),
                                )
                              else
                                ...products.map((product) {
                                  final id = _id(product);
                                  final selected = _selected.containsKey(id);
                                  final favorite = _favoriteIds.contains(id);
                                  return Card(
                                    child: ListTile(
                                      leading: Checkbox(
                                        value: selected,
                                        onChanged: (_) => _toggleProduct(product),
                                      ),
                                      title: Text(product['name']?.toString() ?? 'Без названия'),
                                      subtitle: Text(
                                        [
                                          if ((product['code']?.toString() ?? '').isNotEmpty)
                                            'Код: ${product['code']}',
                                          'Ед. изм.: ${_unit(product)}',
                                        ].join(' • '),
                                      ),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            tooltip: 'Настройки организации и склада',
                                            onPressed: () => _editProductDefaults(product),
                                            icon: const Icon(Icons.tune),
                                          ),
                                          IconButton(
                                            tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
                                            onPressed: () => _toggleFavorite(product),
                                            icon: Icon(
                                              favorite ? Icons.star : Icons.star_border,
                                              color: favorite ? Theme.of(context).colorScheme.primary : null,
                                            ),
                                          ),
                                        ],
                                      ),
                                      onLongPress: () => _toggleProduct(product),
                                      onTap: _selected.isNotEmpty
                                          ? () => _toggleProduct(product)
                                          : () {
                                              _selected[id] = {
                                                'id': id,
                                                'name': product['name']?.toString() ?? 'Товар',
                                                'config': _config(product),
                                              };
                                              _startWriteoff(onlyId: id);
                                            },
                                    ),
                                  );
                                }),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (_selected.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerLow,
                            border: Border(
                              top: BorderSide(color: Theme.of(context).dividerColor),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Выбранные товары — нажми на товар, чтобы списать его отдельно'),
                              const SizedBox(height: 4),
                              SizedBox(
                                height: 42,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (final entry in _selected.entries)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 8),
                                        child: InputChip(
                                          label: Text(entry.value['name']?.toString() ?? 'Товар'),
                                          onPressed: () => _startWriteoff(onlyId: entry.key),
                                          onDeleted: () => setState(() => _selected.remove(entry.key)),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: _saving ? null : _startWriteoff,
                                      icon: const Icon(Icons.remove_circle_outline),
                                      label: const Text('Списать выбранное'),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: _saving ? null : () => _startWriteoff(saveAsList: true),
                                      icon: const Icon(Icons.playlist_add),
                                      label: const Text('Создать список'),
                                    ),
                                  ),
                                ],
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
