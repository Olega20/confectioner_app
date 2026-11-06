import 'dart:convert';
import '../../utils/smart_search.dart';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_card_defaults.dart';
import 'production_personal_works_page.dart';
import 'production_workplace_repository.dart';

/// Production cards are the primary workflow. Named lists are optional saved
/// groups built from cards selected by a long press.
class ProductionFavoritesPage extends StatefulWidget {
  const ProductionFavoritesPage({super.key});

  @override
  State<ProductionFavoritesPage> createState() => _ProductionFavoritesPageState();
}

class _ProductionFavoritesPageState extends State<ProductionFavoritesPage> {
  static const _favoritesKey = 'production_workplace_favorite_plan_ids';
  static const _defaultsKey = 'production_workplace_plan_defaults';

  final MoySkladApiClient _api = MoySkladApiClient();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _plans = [];
  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _organizations = [];
  List<Map<String, dynamic>> _templates = [];
  Set<String> _favoriteIds = {};
  Map<String, Map<String, dynamic>> _planDefaults = {};
  Map<String, List<String>> _favoriteStockLabels = {};
  Map<String, dynamic> _employeeTechCardConfigs = {};
  String _employeeKey = '';
  String _defaultOrganizationId = '';
  String _defaultOrganizationName = '';
  String _defaultProductsStoreId = '';
  String _defaultProductsStoreName = '';
  String _defaultMaterialsStoreId = '';
  String _defaultMaterialsStoreName = '';
  final Set<String> _selectedIds = {};
  String _search = '';
  bool _savedListsExpanded = false;
  bool _favoritesExpanded = false;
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
        _api.getProcessingPlans(),
        _api.getStores(),
        _api.getOrganizations(),
        _repository.getTemplates(templateType: 'production'),
      ]);
      _plans = values[0].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _stores = values[1].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _organizations = values[2].where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _templates = values[3];
      final profile = await _repository.loadProfile();
      _employeeKey = _repository.employeeProfileKey(profile);
      _employeeTechCardConfigs =
          await _repository.loadEmployeeTechCardConfigs(_employeeKey);
      _defaultOrganizationId = (await _repository.loadSetting('production_workplace_default_organization_id') ?? '').trim();
      _defaultOrganizationName = (await _repository.loadSetting('production_workplace_default_organization_name') ?? '').trim();
      _defaultProductsStoreId = (await _repository.loadSetting('production_workplace_default_products_store_id') ?? '').trim();
      _defaultProductsStoreName = (await _repository.loadSetting('production_workplace_default_products_store_name') ?? '').trim();
      _defaultMaterialsStoreId = (await _repository.loadSetting('production_workplace_default_materials_store_id') ?? '').trim();
      _defaultMaterialsStoreName = (await _repository.loadSetting('production_workplace_default_materials_store_name') ?? '').trim();
      _planDefaults = await ProductionCardDefaults.load(_repository, _defaultsKey);
      final rawFavorites = await _repository.loadSetting(_favoritesKey);
      final decoded = jsonDecode(rawFavorites ?? '[]');
      _favoriteIds = decoded is List
          ? decoded.map((value) => value.toString()).toSet()
          : <String>{};
      _selectedIds.removeWhere((id) => !_plans.any((plan) => _id(plan) == id));
      await _loadFavoriteStocks();
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _formatStockQuantity(double value) {
    if ((value - value.roundToDouble()).abs() < 0.000001) {
      return value.round().toString();
    }
    return value
        .toStringAsFixed(3)
        .replaceFirst(RegExp(r'0+
    final query = _search.toLowerCase();
    return source.where((plan) {
      final name = plan['name']?.toString().toLowerCase() ?? '';
      final code = plan['code']?.toString().toLowerCase() ?? '';
      return matchesSmartSearch(query, [name, code]);
    }).toList();
  }

  Future<void> _toggleFavorite(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) _favoriteIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
    await _loadFavoriteStocks();
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _configFor(Map<String, dynamic> plan) {
    final defaults = _planDefaults[_id(plan)] ?? const <String, dynamic>{};
    final rawEmployeeConfig = _employeeTechCardConfigs[_id(plan)];
    final employeeConfig = rawEmployeeConfig is Map
        ? Map<String, dynamic>.from(rawEmployeeConfig)
        : const <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }

    return {
      'organizationId': value('organizationId', _defaultOrganizationId),
      'organizationName': value('organizationName', _defaultOrganizationName),
      'sourceMeta': plan['meta'],
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'materialsStoreId': value('materialsStoreId', _defaultMaterialsStoreId),
      'materialsStoreName': value('materialsStoreName', _defaultMaterialsStoreName),
      'piecesPerWhole': defaults['piecesPerWhole'] ??
          employeeConfig['piecesPerWhole'] ?? 1.0,
      'defaultQuantity': employeeConfig['defaultQuantity'] ?? 0.0,
      'entryUnit': employeeConfig['entryUnit'] ?? 'шт',
      'outputUnit': employeeConfig['outputUnit'] ?? 'шт',
      'needsMoySklad': employeeConfig['needsMoySklad'] ?? true,
    };
  }

  Future<void> _editPlanDefaults(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    final initial = _configFor(plan);
    final savedDefaults = _planDefaults[id] ?? const <String, dynamic>{};
    if ((savedDefaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    if ((savedDefaults['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['materialsStoreId'] = '';
    }
    final updated = await ProductionCardDefaults.edit(
      context: context,
      organizations: _organizations,
      stores: _stores,
      initial: initial,
      isWriteoff: false,
    );
    if (updated == null || !mounted) return;
    _planDefaults[id] = updated;
    await _repository.saveSetting(_defaultsKey, jsonEncode(_planDefaults));
    if (_favoriteIds.contains(id)) await _loadFavoriteStocks();
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _templateItem(Map<String, dynamic> plan) {
    final id = _id(plan);
    final config = _configFor(plan);
    return {
      'item_type': 'production',
      'moysklad_plan_id': id,
      'moysklad_plan_name': plan['name']?.toString() ?? 'Техкарта',
      'item_name': plan['name']?.toString() ?? 'Техкарта',
      'products_store_id': config['productsStoreId'],
      'products_store_name': config['productsStoreName'],
      'materials_store_id': config['materialsStoreId'],
      'materials_store_name': config['materialsStoreName'],
      'quantity_multiplier': config['piecesPerWhole'] ?? 1.0,
      'default_quantity': config['defaultQuantity'] ?? 0.0,
      'quantity_unit': 'шт',
      'source_unit': 'шт',
      'config': config,
    };
  }

  Future<void> _startPlan(Map<String, dynamic> plan) async {
    if (_stores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В МойСклад не найден склад для технологической операции.'),
        ),
      );
      return;
    }
    final item = _templateItem(plan);
    final template = <String, dynamic>{
      'template_type': 'production',
      'name': plan['name']?.toString() ?? 'Производство',
      'items': [
        {
          ...item,
          'config_json': jsonEncode(item['config']),
        },
      ],
    };
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _toggleSelected(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.contains(id)) _favoriteIds.add(id);
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  Future<void> _createList() async {
    final selected = _plans
        .where((plan) => _selectedIds.contains(_id(plan)))
        .toList();
    if (selected.isEmpty || _saving) return;
    final controller = TextEditingController();
    String? errorText;
    var dialogSaving = false;
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Создать список производства'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название списка',
                    hintText: 'Например, Заготовки на утро',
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
                onPressed: dialogSaving ? null : () => Navigator.pop(dialogContext),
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
                        });
                        try {
                          await _repository.saveTemplate(
                            name: listName,
                            templateType: 'production',
                            items: selected.map(_templateItem).toList(),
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
      if (name == null || !mounted) return;
      setState(_selectedIds.clear);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Список «$name» создан')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _startList(Map<String, dynamic> template) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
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

  Widget _planTile(Map<String, dynamic> plan) {
    final id = _id(plan);
    final favorite = _favoriteIds.contains(id);
    final selected = _selectedIds.contains(id);
    return Card(
      child: ListTile(
        leading: selected
            ? const CircleAvatar(child: Icon(Icons.check))
            : const CircleAvatar(child: Icon(Icons.receipt_long_outlined)),
        title: Text(plan['name']?.toString() ?? 'Без названия'),
        subtitle: (_favoriteStockLabels[id]?.isNotEmpty ?? false) ||
                (plan['code']?.toString() ?? '').isNotEmpty
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if ((plan['code']?.toString() ?? '').isNotEmpty)
                    Text('Код: ${plan['code']}'),
                  ...(_favoriteStockLabels[id] ?? const <String>[])
                      .map((label) => Text(label)),
                ],
              )
            : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Настройки организации и складов',
              onPressed: () => _editPlanDefaults(plan),
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
              onPressed: () => _toggleFavorite(plan),
              icon: Icon(
                favorite ? Icons.star : Icons.star_border,
                color: favorite ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
          ],
        ),
        onLongPress: () => _toggleSelected(plan),
        onTap: _selectedIds.isNotEmpty
            ? () => _toggleSelected(plan)
            : () => _startPlan(plan),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favorites = _filter(
      _plans.where((plan) => _favoriteIds.contains(_id(plan))),
    );
    final allPlans = _filter(_plans);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Списки производства'),
        actions: [
          IconButton(
            tooltip: 'Обновить техкарты',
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
                          labelText: 'Поиск техкарты или списка',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        children: [
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              leading: const Icon(Icons.playlist_add_check),
                              title: Text('Сохранённые списки (${_templates.length})'),
                              initiallyExpanded: _savedListsExpanded,
                              onExpansionChanged: (expanded) => setState(
                                () => _savedListsExpanded = expanded,
                              ),
                              children: [
                                if (_templates.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        'Списков пока нет. Выдели техкарты долгим нажатием и создай список.',
                                      ),
                                    ),
                                  )
                                else
                                  ..._templates.map((template) {
                                    final items = template['items'] as List? ?? const [];
                                    return ListTile(
                                      leading: const Icon(Icons.playlist_add_check),
                                      title: Text(template['name']?.toString() ?? ''),
                                      subtitle: Text('${items.length} техкарт'),
                                      trailing: PopupMenuButton<String>(
                                        tooltip: 'Действия со списком',
                                        onSelected: (value) {
                                          if (value == 'delete') _deleteList(template);
                                          if (value == 'start') _startList(template);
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
                                      onTap: () => _startList(template),
                                    );
                                  }),
                              ],
                            ),
                          ),
                          if (_search.isEmpty) ...[
                            const SizedBox(height: 8),
                            Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                leading: const Icon(Icons.star_outline),
                                title: Text('Избранные техкарты (${favorites.length})'),
                                initiallyExpanded: _favoritesExpanded,
                                onExpansionChanged: (expanded) => setState(
                                  () => _favoritesExpanded = expanded,
                                ),
                                children: [
                                  if (favorites.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Избранных пока нет. Найди техкарту через поиск и нажми на звезду.',
                                        ),
                                      ),
                                    )
                                  else
                                    ...favorites.map(_planTile),
                                ],
                              ),
                            ),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                              child: Text(
                                'Результаты поиска',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            if (allPlans.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('По запросу ничего не найдено.'),
                              )
                            else
                              ...allPlans.map(_planTile),
                          ],
                          const ProductionPersonalWorksSection(),
                        ],
                      ),
                    ),
                    if (_selectedIds.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text('Выбрано: ${_selectedIds.length}'),
                              ),
                              TextButton(
                                onPressed: () => setState(_selectedIds.clear),
                                child: const Text('Сбросить'),
                              ),
                              FilledButton.icon(
                                onPressed: _saving ? null : _createList,
                                icon: _saving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.playlist_add),
                                label: const Text('Создать список'),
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
), '')
        .replaceFirst(RegExp(r'\.
    final query = _search.toLowerCase();
    return source.where((plan) {
      final name = plan['name']?.toString().toLowerCase() ?? '';
      final code = plan['code']?.toString().toLowerCase() ?? '';
      return matchesSmartSearch(query, [name, code]);
    }).toList();
  }

  Future<void> _toggleFavorite(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) _favoriteIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  Map<String, dynamic> _configFor(Map<String, dynamic> plan) {
    final defaults = _planDefaults[_id(plan)] ?? const <String, dynamic>{};
    final rawEmployeeConfig = _employeeTechCardConfigs[_id(plan)];
    final employeeConfig = rawEmployeeConfig is Map
        ? Map<String, dynamic>.from(rawEmployeeConfig)
        : const <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }

    return {
      'organizationId': value('organizationId', _defaultOrganizationId),
      'organizationName': value('organizationName', _defaultOrganizationName),
      'sourceMeta': plan['meta'],
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'materialsStoreId': value('materialsStoreId', _defaultMaterialsStoreId),
      'materialsStoreName': value('materialsStoreName', _defaultMaterialsStoreName),
      'piecesPerWhole': defaults['piecesPerWhole'] ??
          employeeConfig['piecesPerWhole'] ?? 1.0,
      'defaultQuantity': employeeConfig['defaultQuantity'] ?? 0.0,
      'entryUnit': employeeConfig['entryUnit'] ?? 'шт',
      'outputUnit': employeeConfig['outputUnit'] ?? 'шт',
      'needsMoySklad': employeeConfig['needsMoySklad'] ?? true,
    };
  }

  Future<void> _editPlanDefaults(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    final initial = _configFor(plan);
    final savedDefaults = _planDefaults[id] ?? const <String, dynamic>{};
    if ((savedDefaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    if ((savedDefaults['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['materialsStoreId'] = '';
    }
    final updated = await ProductionCardDefaults.edit(
      context: context,
      organizations: _organizations,
      stores: _stores,
      initial: initial,
      isWriteoff: false,
    );
    if (updated == null || !mounted) return;
    _planDefaults[id] = updated;
    await _repository.saveSetting(_defaultsKey, jsonEncode(_planDefaults));
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _templateItem(Map<String, dynamic> plan) {
    final id = _id(plan);
    final config = _configFor(plan);
    return {
      'item_type': 'production',
      'moysklad_plan_id': id,
      'moysklad_plan_name': plan['name']?.toString() ?? 'Техкарта',
      'item_name': plan['name']?.toString() ?? 'Техкарта',
      'products_store_id': config['productsStoreId'],
      'products_store_name': config['productsStoreName'],
      'materials_store_id': config['materialsStoreId'],
      'materials_store_name': config['materialsStoreName'],
      'quantity_multiplier': config['piecesPerWhole'] ?? 1.0,
      'default_quantity': config['defaultQuantity'] ?? 0.0,
      'quantity_unit': 'шт',
      'source_unit': 'шт',
      'config': config,
    };
  }

  Future<void> _startPlan(Map<String, dynamic> plan) async {
    if (_stores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В МойСклад не найден склад для технологической операции.'),
        ),
      );
      return;
    }
    final item = _templateItem(plan);
    final template = <String, dynamic>{
      'template_type': 'production',
      'name': plan['name']?.toString() ?? 'Производство',
      'items': [
        {
          ...item,
          'config_json': jsonEncode(item['config']),
        },
      ],
    };
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _toggleSelected(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.contains(id)) _favoriteIds.add(id);
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  Future<void> _createList() async {
    final selected = _plans
        .where((plan) => _selectedIds.contains(_id(plan)))
        .toList();
    if (selected.isEmpty || _saving) return;
    final controller = TextEditingController();
    String? errorText;
    var dialogSaving = false;
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Создать список производства'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название списка',
                    hintText: 'Например, Заготовки на утро',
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
                onPressed: dialogSaving ? null : () => Navigator.pop(dialogContext),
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
                        });
                        try {
                          await _repository.saveTemplate(
                            name: listName,
                            templateType: 'production',
                            items: selected.map(_templateItem).toList(),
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
      if (name == null || !mounted) return;
      setState(_selectedIds.clear);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Список «$name» создан')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _startList(Map<String, dynamic> template) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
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

  Widget _planTile(Map<String, dynamic> plan) {
    final id = _id(plan);
    final favorite = _favoriteIds.contains(id);
    final selected = _selectedIds.contains(id);
    return Card(
      child: ListTile(
        leading: selected
            ? const CircleAvatar(child: Icon(Icons.check))
            : const CircleAvatar(child: Icon(Icons.receipt_long_outlined)),
        title: Text(plan['name']?.toString() ?? 'Без названия'),
        subtitle: (plan['code']?.toString() ?? '').isEmpty
            ? null
            : Text('Код: ${plan['code']}'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Настройки организации и складов',
              onPressed: () => _editPlanDefaults(plan),
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
              onPressed: () => _toggleFavorite(plan),
              icon: Icon(
                favorite ? Icons.star : Icons.star_border,
                color: favorite ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
          ],
        ),
        onLongPress: () => _toggleSelected(plan),
        onTap: _selectedIds.isNotEmpty
            ? () => _toggleSelected(plan)
            : () => _startPlan(plan),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favorites = _filter(
      _plans.where((plan) => _favoriteIds.contains(_id(plan))),
    );
    final allPlans = _filter(_plans);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Списки производства'),
        actions: [
          IconButton(
            tooltip: 'Обновить техкарты',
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
                          labelText: 'Поиск техкарты или списка',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        children: [
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              leading: const Icon(Icons.playlist_add_check),
                              title: Text('Сохранённые списки (${_templates.length})'),
                              initiallyExpanded: _savedListsExpanded,
                              onExpansionChanged: (expanded) => setState(
                                () => _savedListsExpanded = expanded,
                              ),
                              children: [
                                if (_templates.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        'Списков пока нет. Выдели техкарты долгим нажатием и создай список.',
                                      ),
                                    ),
                                  )
                                else
                                  ..._templates.map((template) {
                                    final items = template['items'] as List? ?? const [];
                                    return ListTile(
                                      leading: const Icon(Icons.playlist_add_check),
                                      title: Text(template['name']?.toString() ?? ''),
                                      subtitle: Text('${items.length} техкарт'),
                                      trailing: PopupMenuButton<String>(
                                        tooltip: 'Действия со списком',
                                        onSelected: (value) {
                                          if (value == 'delete') _deleteList(template);
                                          if (value == 'start') _startList(template);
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
                                      onTap: () => _startList(template),
                                    );
                                  }),
                              ],
                            ),
                          ),
                          if (_search.isEmpty) ...[
                            const SizedBox(height: 8),
                            Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                leading: const Icon(Icons.star_outline),
                                title: Text('Избранные техкарты (${favorites.length})'),
                                initiallyExpanded: _favoritesExpanded,
                                onExpansionChanged: (expanded) => setState(
                                  () => _favoritesExpanded = expanded,
                                ),
                                children: [
                                  if (favorites.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Избранных пока нет. Найди техкарту через поиск и нажми на звезду.',
                                        ),
                                      ),
                                    )
                                  else
                                    ...favorites.map(_planTile),
                                ],
                              ),
                            ),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                              child: Text(
                                'Результаты поиска',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            if (allPlans.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('По запросу ничего не найдено.'),
                              )
                            else
                              ...allPlans.map(_planTile),
                          ],
                          const ProductionPersonalWorksSection(),
                        ],
                      ),
                    ),
                    if (_selectedIds.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text('Выбрано: ${_selectedIds.length}'),
                              ),
                              TextButton(
                                onPressed: () => setState(_selectedIds.clear),
                                child: const Text('Сбросить'),
                              ),
                              FilledButton.icon(
                                onPressed: _saving ? null : _createList,
                                icon: _saving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.playlist_add),
                                label: const Text('Создать список'),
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
), '');
  }

  Future<void> _loadFavoriteStocks() async {
    final favorites = _plans
        .where((plan) => _favoriteIds.contains(_id(plan)))
        .toList();
    final outputsByPlan = <String, List<Map<String, dynamic>>>{};
    final storeByPlan = <String, String>{};
    final storeIds = <String>{};

    await Future.wait(favorites.map((plan) async {
      final planId = _id(plan);
      final config = _configFor(plan);
      final storeId = config['productsStoreId']?.toString().trim() ?? '';
      storeByPlan[planId] = storeId;
      if (storeId.isNotEmpty) storeIds.add(storeId);

      try {
        final rows = await _api.getProcessingPlanProducts(planId);
        outputsByPlan[planId] = rows.map((row) {
          final rawAssortment = row['assortment'] ?? row['product'];
          final assortment = rawAssortment is Map
              ? Map<String, dynamic>.from(rawAssortment)
              : <String, dynamic>{};
          final productId = _id(assortment);
          final rawUom = assortment['uom'] ?? row['uom'];
          final uom = rawUom is Map
              ? Map<String, dynamic>.from(rawUom)
              : <String, dynamic>{};
          return {
            'id': productId,
            'name': assortment['name']?.toString() ??
                row['name']?.toString() ??
                'Готовая продукция',
            'unit': uom['name']?.toString().trim().isNotEmpty == true
                ? uom['name'].toString()
                : 'шт',
          };
        }).where((product) => (product['id']?.toString() ?? '').isNotEmpty)
            .toList();
      } catch (_) {
        outputsByPlan[planId] = [];
      }
    }));

    final stockByStore = <String, Map<String, double>>{};
    final failedStores = <String>{};
    await Future.wait(storeIds.map((storeId) async {
      try {
        final rows = await _api.getStockByStoreCurrent(storeId);
        final stockByProduct = <String, double>{};
        for (final row in rows) {
          final productId = row['assortmentId']?.toString() ?? '';
          if (productId.isEmpty) continue;
          final rawStock = row['stock'];
          final quantity = rawStock is num
              ? rawStock.toDouble()
              : double.tryParse(rawStock?.toString() ?? '');
          if (quantity != null && quantity.isFinite) {
            stockByProduct[productId] =
                (stockByProduct[productId] ?? 0) + quantity;
          }
        }
        stockByStore[storeId] = stockByProduct;
      } catch (_) {
        failedStores.add(storeId);
      }
    }));

    final labels = <String, List<String>>{};
    for (final plan in favorites) {
      final planId = _id(plan);
      final outputs = outputsByPlan[planId] ?? const [];
      final storeId = storeByPlan[planId] ?? '';
      if (outputs.isEmpty) {
        labels[planId] = ['Не удалось определить готовую продукцию'];
      } else if (storeId.isEmpty) {
        labels[planId] = ['Не выбран склад готовой продукции'];
      } else if (failedStores.contains(storeId)) {
        labels[planId] = ['Не удалось загрузить остаток из МойСклад'];
      } else {
        final stock = stockByStore[storeId] ?? const <String, double>{};
        labels[planId] = outputs.map((output) {
          final productId = output['id']?.toString() ?? '';
          final productName = output['name']?.toString() ?? 'Готовая продукция';
          final unit = output['unit']?.toString() ?? 'шт';
          final quantity = stock[productId] ?? 0;
          return productName + ': ' + _formatStockQuantity(quantity) + ' ' + unit;
        }).toList();
      }
    }
    _favoriteStockLabels = labels;
  }

  List<Map<String, dynamic>> _filter(Iterable<Map<String, dynamic>> source) {
    final query = _search.toLowerCase();
    return source.where((plan) {
      final name = plan['name']?.toString().toLowerCase() ?? '';
      final code = plan['code']?.toString().toLowerCase() ?? '';
      return matchesSmartSearch(query, [name, code]);
    }).toList();
  }

  Future<void> _toggleFavorite(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) _favoriteIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  Map<String, dynamic> _configFor(Map<String, dynamic> plan) {
    final defaults = _planDefaults[_id(plan)] ?? const <String, dynamic>{};
    final rawEmployeeConfig = _employeeTechCardConfigs[_id(plan)];
    final employeeConfig = rawEmployeeConfig is Map
        ? Map<String, dynamic>.from(rawEmployeeConfig)
        : const <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }

    return {
      'organizationId': value('organizationId', _defaultOrganizationId),
      'organizationName': value('organizationName', _defaultOrganizationName),
      'sourceMeta': plan['meta'],
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'materialsStoreId': value('materialsStoreId', _defaultMaterialsStoreId),
      'materialsStoreName': value('materialsStoreName', _defaultMaterialsStoreName),
      'piecesPerWhole': defaults['piecesPerWhole'] ??
          employeeConfig['piecesPerWhole'] ?? 1.0,
      'defaultQuantity': employeeConfig['defaultQuantity'] ?? 0.0,
      'entryUnit': employeeConfig['entryUnit'] ?? 'шт',
      'outputUnit': employeeConfig['outputUnit'] ?? 'шт',
      'needsMoySklad': employeeConfig['needsMoySklad'] ?? true,
    };
  }

  Future<void> _editPlanDefaults(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    final initial = _configFor(plan);
    final savedDefaults = _planDefaults[id] ?? const <String, dynamic>{};
    if ((savedDefaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    if ((savedDefaults['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['materialsStoreId'] = '';
    }
    final updated = await ProductionCardDefaults.edit(
      context: context,
      organizations: _organizations,
      stores: _stores,
      initial: initial,
      isWriteoff: false,
    );
    if (updated == null || !mounted) return;
    _planDefaults[id] = updated;
    await _repository.saveSetting(_defaultsKey, jsonEncode(_planDefaults));
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _templateItem(Map<String, dynamic> plan) {
    final id = _id(plan);
    final config = _configFor(plan);
    return {
      'item_type': 'production',
      'moysklad_plan_id': id,
      'moysklad_plan_name': plan['name']?.toString() ?? 'Техкарта',
      'item_name': plan['name']?.toString() ?? 'Техкарта',
      'products_store_id': config['productsStoreId'],
      'products_store_name': config['productsStoreName'],
      'materials_store_id': config['materialsStoreId'],
      'materials_store_name': config['materialsStoreName'],
      'quantity_multiplier': config['piecesPerWhole'] ?? 1.0,
      'default_quantity': config['defaultQuantity'] ?? 0.0,
      'quantity_unit': 'шт',
      'source_unit': 'шт',
      'config': config,
    };
  }

  Future<void> _startPlan(Map<String, dynamic> plan) async {
    if (_stores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В МойСклад не найден склад для технологической операции.'),
        ),
      );
      return;
    }
    final item = _templateItem(plan);
    final template = <String, dynamic>{
      'template_type': 'production',
      'name': plan['name']?.toString() ?? 'Производство',
      'items': [
        {
          ...item,
          'config_json': jsonEncode(item['config']),
        },
      ],
    };
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _toggleSelected(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.contains(id)) _favoriteIds.add(id);
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
  }

  Future<void> _createList() async {
    final selected = _plans
        .where((plan) => _selectedIds.contains(_id(plan)))
        .toList();
    if (selected.isEmpty || _saving) return;
    final controller = TextEditingController();
    String? errorText;
    var dialogSaving = false;
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Создать список производства'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название списка',
                    hintText: 'Например, Заготовки на утро',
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
                onPressed: dialogSaving ? null : () => Navigator.pop(dialogContext),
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
                        });
                        try {
                          await _repository.saveTemplate(
                            name: listName,
                            templateType: 'production',
                            items: selected.map(_templateItem).toList(),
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
      if (name == null || !mounted) return;
      setState(_selectedIds.clear);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Список «$name» создан')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _startList(Map<String, dynamic> template) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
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

  Widget _planTile(Map<String, dynamic> plan) {
    final id = _id(plan);
    final favorite = _favoriteIds.contains(id);
    final selected = _selectedIds.contains(id);
    return Card(
      child: ListTile(
        leading: selected
            ? const CircleAvatar(child: Icon(Icons.check))
            : const CircleAvatar(child: Icon(Icons.receipt_long_outlined)),
        title: Text(plan['name']?.toString() ?? 'Без названия'),
        subtitle: (plan['code']?.toString() ?? '').isEmpty
            ? null
            : Text('Код: ${plan['code']}'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Настройки организации и складов',
              onPressed: () => _editPlanDefaults(plan),
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
              onPressed: () => _toggleFavorite(plan),
              icon: Icon(
                favorite ? Icons.star : Icons.star_border,
                color: favorite ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
          ],
        ),
        onLongPress: () => _toggleSelected(plan),
        onTap: _selectedIds.isNotEmpty
            ? () => _toggleSelected(plan)
            : () => _startPlan(plan),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favorites = _filter(
      _plans.where((plan) => _favoriteIds.contains(_id(plan))),
    );
    final allPlans = _filter(_plans);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Списки производства'),
        actions: [
          IconButton(
            tooltip: 'Обновить техкарты',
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
                          labelText: 'Поиск техкарты или списка',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        children: [
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              leading: const Icon(Icons.playlist_add_check),
                              title: Text('Сохранённые списки (${_templates.length})'),
                              initiallyExpanded: _savedListsExpanded,
                              onExpansionChanged: (expanded) => setState(
                                () => _savedListsExpanded = expanded,
                              ),
                              children: [
                                if (_templates.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        'Списков пока нет. Выдели техкарты долгим нажатием и создай список.',
                                      ),
                                    ),
                                  )
                                else
                                  ..._templates.map((template) {
                                    final items = template['items'] as List? ?? const [];
                                    return ListTile(
                                      leading: const Icon(Icons.playlist_add_check),
                                      title: Text(template['name']?.toString() ?? ''),
                                      subtitle: Text('${items.length} техкарт'),
                                      trailing: PopupMenuButton<String>(
                                        tooltip: 'Действия со списком',
                                        onSelected: (value) {
                                          if (value == 'delete') _deleteList(template);
                                          if (value == 'start') _startList(template);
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
                                      onTap: () => _startList(template),
                                    );
                                  }),
                              ],
                            ),
                          ),
                          if (_search.isEmpty) ...[
                            const SizedBox(height: 8),
                            Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                leading: const Icon(Icons.star_outline),
                                title: Text('Избранные техкарты (${favorites.length})'),
                                initiallyExpanded: _favoritesExpanded,
                                onExpansionChanged: (expanded) => setState(
                                  () => _favoritesExpanded = expanded,
                                ),
                                children: [
                                  if (favorites.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Избранных пока нет. Найди техкарту через поиск и нажми на звезду.',
                                        ),
                                      ),
                                    )
                                  else
                                    ...favorites.map(_planTile),
                                ],
                              ),
                            ),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                              child: Text(
                                'Результаты поиска',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            if (allPlans.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('По запросу ничего не найдено.'),
                              )
                            else
                              ...allPlans.map(_planTile),
                          ],
                          const ProductionPersonalWorksSection(),
                        ],
                      ),
                    ),
                    if (_selectedIds.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text('Выбрано: ${_selectedIds.length}'),
                              ),
                              TextButton(
                                onPressed: () => setState(_selectedIds.clear),
                                child: const Text('Сбросить'),
                              ),
                              FilledButton.icon(
                                onPressed: _saving ? null : _createList,
                                icon: _saving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.playlist_add),
                                label: const Text('Создать список'),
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
