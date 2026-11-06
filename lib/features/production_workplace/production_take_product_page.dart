import 'package:flutter/material.dart';

import '../moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';

/// Employee shopping flow: creates a customer-order draft in MoySklad.
class ProductionTakeProductPage extends StatefulWidget {
  const ProductionTakeProductPage({super.key});

  @override
  State<ProductionTakeProductPage> createState() =>
      _ProductionTakeProductPageState();
}

class _ProductionTakeProductPageState extends State<ProductionTakeProductPage> {
  final MoySkladApiClient _api = MoySkladApiClient();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _stores = [];
  final Map<String, Map<String, dynamic>> _selected = {};
  final Map<String, Map<String, double>> _stockByStore = {};
  String _search = '';
  String _organizationId = '';
  String _organizationName = '';
  String _counterpartyId = '';
  String _counterpartyName = '';
  String _priceTypeId = '';
  String _priceTypeName = '';
  String? _manualStoreId;
  bool _loading = true;
  bool _sending = false;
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
    final id = row['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final meta = row['meta'];
    final href = meta is Map ? meta['href']?.toString() ?? '' : '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String _priceTypeIdFromPrice(Map<String, dynamic> price) {
    final priceType = price['priceType'];
    if (priceType is! Map) return '';
    return _id(Map<String, dynamic>.from(priceType));
  }

  double? _price(Map<String, dynamic> product) {
    final rows = product['salePrices'];
    if (rows is! List) return null;
    for (final value in rows.whereType<Map>()) {
      final row = Map<String, dynamic>.from(value);
      if (_priceTypeIdFromPrice(row) == _priceTypeId) {
        final amount = row['value'];
        if (amount is num) return amount.toDouble();
        return double.tryParse(amount?.toString() ?? '');
      }
    }
    return null;
  }

  double _stock(String storeId, String productId) =>
      _stockByStore[storeId]?[productId] ?? 0;

  String? get _commonStockStoreId {
    if (_selected.isEmpty) return null;
    for (final store in _stores) {
      final storeId = _id(store);
      if (storeId.isEmpty) continue;
      final hasAll = _selected.keys.every(
        (productId) => _stock(storeId, productId) > 0,
      );
      if (hasAll) return storeId;
    }
    return null;
  }

  String? get _effectiveStoreId =>
      _commonStockStoreId ?? _manualStoreId;

  String _storeName(String? id) {
    if (id == null) return '';
    for (final store in _stores) {
      if (_id(store) == id) return store['name']?.toString() ?? '';
    }
    return '';
  }

  double get _total => _selected.entries.fold<double>(
        0,
        (sum, entry) {
          final price = _price(entry.value);
          final quantity = (entry.value['_quantity'] as num?)?.toDouble() ?? 0;
          return sum + (price ?? 0) * quantity;
        },
      );

  String _money(double cents) => '${(cents / 100).toStringAsFixed(2)} ₽';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        throw const FormatException(
          'Сначала подключите МойСклад в настройках рабочего места.',
        );
      }
      final values = await Future.wait([
        _api.getProductCatalog(),
        _api.getStores(),
        _repository.loadSetting('production_workplace_default_organization_id'),
        _repository.loadSetting('production_workplace_default_organization_name'),
        _repository.loadSetting('production_workplace_default_counterparty_id'),
        _repository.loadSetting('production_workplace_default_counterparty_name'),
        _repository.loadSetting('production_workplace_default_price_type_id'),
        _repository.loadSetting('production_workplace_default_price_type_name'),
      ]);
      final products = (values[0] as List<Map<String, dynamic>>)
          .where((row) => row['archived'] != true)
          .toList()
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      final stores = (values[1] as List<Map<String, dynamic>>)
          .where((row) => row['archived'] != true)
          .toList()
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      final stockByStore = <String, Map<String, double>>{};
      for (final store in stores) {
        final storeId = _id(store);
        if (storeId.isEmpty) continue;
        try {
          final rows = await _api.getStockByStoreCurrent(storeId);
          final balances = <String, double>{};
          for (final row in rows) {
            final assortment = row['assortment'];
            final productId = assortment is Map
                ? _id(Map<String, dynamic>.from(assortment))
                : '';
            final amount = row['stock'] ?? row['quantity'];
            if (productId.isNotEmpty && amount is num) {
              balances[productId] = amount.toDouble();
            }
          }
          stockByStore[storeId] = balances;
        } catch (_) {
          stockByStore[storeId] = {};
        }
      }
      if (!mounted) return;
      setState(() {
        _products = products;
        _stores = stores;
        _stockByStore
          ..clear()
          ..addAll(stockByStore);
        _organizationId = values[2]?.toString().trim() ?? '';
        _organizationName = values[3]?.toString().trim() ?? '';
        _counterpartyId = values[4]?.toString().trim() ?? '';
        _counterpartyName = values[5]?.toString().trim() ?? '';
        _priceTypeId = values[6]?.toString().trim() ?? '';
        _priceTypeName = values[7]?.toString().trim() ?? '';
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _loading = false;
        });
      }
    }
  }

  List<Map<String, dynamic>> get _visibleProducts {
    final query = _search.toLowerCase();
    if (query.isEmpty) return _products;
    return _products.where((product) {
      final name = product['name']?.toString().toLowerCase() ?? '';
      final code = product['code']?.toString().toLowerCase() ?? '';
      return name.contains(query) || code.contains(query);
    }).toList();
  }

  Future<void> _editQuantity(Map<String, dynamic> product) async {
    final id = _id(product);
    if (id.isEmpty) return;
    final initial = (_selected[id]?['_quantity'] as num?)?.toString() ?? '1';
    final controller = TextEditingController(text: initial);
    final quantity = await showDialog<double>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(product['name']?.toString() ?? 'Товар'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Количество (${(product['uom'] is Map ? (product['uom'] as Map)['name'] : null) ?? 'шт'})',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(
                controller.text.trim().replaceAll(',', '.'),
              );
              Navigator.pop(dialogContext, value);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || quantity == null) return;
    if (quantity <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Количество должно быть больше нуля.')),
      );
      return;
    }
    setState(() {
      _selected[id] = {...product, '_quantity': quantity};
      _manualStoreId = null;
    });
  }

  Future<void> _sendOrder() async {
    if (_organizationId.isEmpty ||
        _counterpartyId.isEmpty ||
        _priceTypeId.isEmpty ||
        _selected.isEmpty ||
        _effectiveStoreId == null) {
      return;
    }
    final missingPrice = _selected.values.any((product) => _price(product) == null);
    if (missingPrice) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Для одного из товаров нет цены в выбранном прайсе.'),
        ),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Отправить заказ?'),
        content: Text(
          'Будет создан непроведённый заказ покупателя в МойСклад. '
          'Товаров: ${_selected.length}. Сумма: ${_money(_total)}. '
          'Склад: ${_storeName(_effectiveStoreId)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Создать заказ'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _sending = true);
    try {
      final result = await _api.createDraftCustomerOrder(
        organizationId: _organizationId,
        counterpartyId: _counterpartyId,
        storeId: _effectiveStoreId!,
        lines: [
          for (final entry in _selected.entries)
            {
              'productId': entry.key,
              'quantity': entry.value['_quantity'],
              'price': _price(entry.value)!.round(),
              'vat': entry.value['vat'],
              'vatEnabled': entry.value['vatEnabled'],
            },
        ],
      );
      if (!mounted) return;
      final name = result['name']?.toString().trim();
      final label = name?.isNotEmpty == true ? name! : result['id']?.toString() ?? '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            label.isEmpty
                ? 'Непроведённый заказ покупателя создан.'
                : 'Непроведённый заказ покупателя $label создан.',
          ),
        ),
      );
      Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось создать заказ: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final commonStoreId = _commonStockStoreId;
    final needsManualStore = _selected.isNotEmpty && commonStoreId == null;
    final effectiveStoreName = _storeName(_effectiveStoreId);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Взял товар'),
        actions: [
          IconButton(
            tooltip: 'Обновить товары и остатки',
            onPressed: _loading || _sending ? null : _load,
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
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _InfoLine(
                                label: 'Организация',
                                value: _organizationName.isEmpty
                                    ? 'Не выбрана в настройках'
                                    : _organizationName,
                              ),
                              const SizedBox(height: 6),
                              _InfoLine(
                                label: 'Контрагент',
                                value: _counterpartyName.isEmpty
                                    ? 'Не выбран в настройках'
                                    : _counterpartyName,
                              ),
                              const SizedBox(height: 6),
                              _InfoLine(
                                label: 'Прайс',
                                value: _priceTypeName.isEmpty
                                    ? 'Не выбран в настройках'
                                    : _priceTypeName,
                              ),
                              if (needsManualStore) ...[
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String>(
                                  initialValue: _manualStoreId,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Выберите склад вручную',
                                    prefixIcon: Icon(Icons.warehouse_outlined),
                                  ),
                                  items: [
                                    for (final store in _stores)
                                      if (_id(store).isNotEmpty)
                                        DropdownMenuItem(
                                          value: _id(store),
                                          child: Text(
                                            store['name']?.toString() ?? 'Склад',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                  ],
                                  onChanged: (value) =>
                                      setState(() => _manualStoreId = value),
                                ),
                              ] else if (commonStoreId != null) ...[
                                const SizedBox(height: 8),
                                _InfoLine(
                                  label: 'Склад по остаткам',
                                  value: _storeName(commonStoreId),
                                ),
                              ],
                              if (_organizationId.isEmpty ||
                                  _counterpartyId.isEmpty ||
                                  _priceTypeId.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Text(
                                    'Заполните организацию, контрагента и прайс в настройках рабочего места.',
                                    style: TextStyle(color: colors.error),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        controller: _searchController,
                        decoration: const InputDecoration(
                          hintText: 'Поиск товара',
                          prefixIcon: Icon(Icons.search),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                        itemCount: _visibleProducts.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final product = _visibleProducts[index];
                          final id = _id(product);
                          final selected = _selected[id];
                          final price = _price(product);
                          final quantity =
                              (selected?['_quantity'] as num?)?.toDouble();
                          final unit = product['uom'] is Map
                              ? (product['uom'] as Map)['name']?.toString() ?? 'шт'
                              : 'шт';
                          return Card(
                            child: ListTile(
                              title: Text(
                                product['name']?.toString() ?? 'Без названия',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${price == null ? 'Цена не задана' : _money(price)} за $unit'
                                '${quantity == null ? '' : ' • В заказе: $quantity $unit'}${quantity == null || price == null ? '' : ' • Сумма: ${_money(price * quantity)}'}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (selected != null)
                                    IconButton(
                                      tooltip: 'Убрать из заказа',
                                      onPressed: _sending
                                          ? null
                                          : () => setState(() {
                                                _selected.remove(id);
                                                _manualStoreId = null;
                                              }),
                                      icon: const Icon(Icons.remove_circle_outline),
                                    ),
                                  IconButton(
                                    tooltip: selected == null
                                        ? 'Добавить'
                                        : 'Изменить количество',
                                    onPressed: _sending
                                        ? null
                                        : () => _editQuantity(product),
                                    icon: Icon(
                                      selected == null
                                          ? Icons.add_circle_outline
                                          : Icons.edit_outlined,
                                      color: colors.primary,
                                    ),
                                  ),
                                ],
                              ),
                              onTap: _sending ? null : () => _editQuantity(product),
                            ),
                          );
                        },
                      ),
                    ),
                    if (_selected.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surface,
                            border: Border(
                              top: BorderSide(color: colors.outlineVariant),
                            ),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Text('Позиций: ${_selected.length}'),
                                  const Spacer(),
                                  Text(
                                    'Итого: ${_money(_total)}',
                                    style: Theme.of(context).textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w800),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _sending ||
                                          _organizationId.isEmpty ||
                                          _counterpartyId.isEmpty ||
                                          _priceTypeId.isEmpty ||
                                          _effectiveStoreId == null
                                      ? null
                                      : _sendOrder,
                                  icon: _sending
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.send_outlined),
                                  label: Text(_sending ? 'Создание заказа…' : 'Отправить заказ'),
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

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ],
      );
}
