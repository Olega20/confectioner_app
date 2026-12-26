import 'package:material_ui/material_ui.dart';

import '../moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';
import 'production_take_product_history_page.dart';

/// Employee shopping flow: creates a posted shipment in MoySklad.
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
  String _search = '';
  String _organizationId = '';
  String _organizationName = '';
  String _counterpartyId = '';
  String _counterpartyName = '';
  String _priceTypeId = '';
  String _priceTypeName = '';
  String _productsStoreId = '';
  String _productsStoreName = '';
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

  String? get _effectiveStoreId =>
      _productsStoreId.isEmpty ? null : _productsStoreId;

  String _storeName(String? id) {
    if (id == null) return '';
    for (final store in _stores) {
      if (_id(store) == id) return store['name']?.toString() ?? '';
    }
    return id == _productsStoreId ? _productsStoreName : '';
  }

  String _unitName(Map<String, dynamic> product) {
    final uom = product['uom'];
    if (uom is Map) {
      final name = uom['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) return name;
    }
    return 'ед.';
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
        _api.getUnitsOfMeasureCatalog(),
        _repository.loadSetting('production_workplace_default_organization_id'),
        _repository.loadSetting('production_workplace_default_organization_name'),
        _repository.loadSetting('production_workplace_default_counterparty_id'),
        _repository.loadSetting('production_workplace_default_counterparty_name'),
        _repository.loadSetting('production_workplace_default_price_type_id'),
        _repository.loadSetting('production_workplace_default_price_type_name'),
        _repository.loadSetting('production_workplace_default_products_store_id'),
        _repository.loadSetting('production_workplace_default_products_store_name'),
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
      final units = values[2] as List<Map<String, dynamic>>;
      final unitsById = {
        for (final unit in units)
          if (_id(unit).isNotEmpty) _id(unit): unit,
      };
      for (final product in products) {
        final rawUom = product['uom'];
        if (rawUom is Map) {
          final unit = Map<String, dynamic>.from(rawUom);
          final unitId = _id(unit);
          if ((unit['name'] == null || unit['name'].toString().isEmpty) &&
              unitsById.containsKey(unitId)) {
            product['uom'] = unitsById[unitId];
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _products = products;
        _stores = stores;
        _organizationId = values[3]?.toString().trim() ?? '';
        _organizationName = values[4]?.toString().trim() ?? '';
        _counterpartyId = values[5]?.toString().trim() ?? '';
        _counterpartyName = values[6]?.toString().trim() ?? '';
        _priceTypeId = values[7]?.toString().trim() ?? '';
        _priceTypeName = values[8]?.toString().trim() ?? '';
        _productsStoreId = values[9]?.toString().trim() ?? '';
        _productsStoreName = values[10]?.toString().trim() ?? '';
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
    final unitName = _unitName(product);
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
            labelText: 'Количество ($unitName)',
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
    });
  }

  Future<void> _createShipment() async {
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
        title: const Text('Создать отгрузку?'),
        content: Text(
          'Будет создана и проведена отгрузка в МойСклад. Остатки на складе уменьшатся сразу. '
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
            child: const Text('Создать отгрузку'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _sending = true);
    try {
      final result = await _api.createPostedDemand(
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
                ? 'Документ создан.'
                : 'Отгрузка $label создана. Документ создан.',
          ),
        ),
      );
      Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подтвердить создание отгрузки: $error. Если произошёл обрыв связи или таймаут, сначала обнови историю и проверь МойСклад, чтобы не создать дубль.')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Взял товар'),
        actions: [
          IconButton(
            tooltip: 'История отгрузок',
            onPressed: _loading || _sending || _counterpartyId.isEmpty
                ? null
                : () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => ProductionTakeProductHistoryPage(
                          counterpartyId: _counterpartyId,
                          counterpartyName: _counterpartyName,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.calendar_month_outlined),
          ),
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
                              const SizedBox(height: 8),
                              _InfoLine(
                                label: 'Склад продукции по умолчанию',
                                value: _productsStoreId.isEmpty
                                    ? 'Не выбран в настройках'
                                    : _storeName(_productsStoreId),
                              ),
                              if (_organizationId.isEmpty ||
                                  _counterpartyId.isEmpty ||
                                  _priceTypeId.isEmpty ||
                                  _productsStoreId.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Text(
                                    'Заполните организацию, контрагента, прайс и склад продукции в настройках рабочего места.',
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
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final product = _visibleProducts[index];
                          final id = _id(product);
                          final selected = _selected[id];
                          final price = _price(product);
                          final quantity =
                              (selected?['_quantity'] as num?)?.toDouble();
                          final unit = _unitName(product);
                          return Card(
                            child: ListTile(
                              title: Text(
                                product['name']?.toString() ?? 'Без названия',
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
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 12,
                                runSpacing: 4,
                                children: [
                                  Text('Позиций: ${_selected.length}'),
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
                                      : _createShipment,
                                  icon: _sending
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.send_outlined),
                                  label: Text(_sending ? 'Создание отгрузки…' : 'Создать отгрузку'),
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
