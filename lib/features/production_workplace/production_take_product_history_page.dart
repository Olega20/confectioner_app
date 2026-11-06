import 'package:flutter/material.dart';

import '../moysklad/moysklad_api_client.dart';

class ProductionTakeProductHistoryPage extends StatefulWidget {
  const ProductionTakeProductHistoryPage({
    super.key,
    required this.counterpartyId,
    required this.counterpartyName,
  });

  final String counterpartyId;
  final String counterpartyName;

  @override
  State<ProductionTakeProductHistoryPage> createState() =>
      _ProductionTakeProductHistoryPageState();
}

class _ProductionTakeProductHistoryPageState
    extends State<ProductionTakeProductHistoryPage> {
  final MoySkladApiClient _api = MoySkladApiClient();
  List<Map<String, dynamic>> _orders = [];
  DateTime _selectedDate = DateUtils.dateOnly(DateTime.now());
  bool _calendarMode = true;
  bool _loading = true;
  String? _error;
  final Map<String, List<Map<String, dynamic>>> _positionsByOrder = {};
  final Set<String> _loadingPositions = {};
  final Map<String, String> _positionErrors = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final orders =
          await _api.getCustomerOrdersForCounterparty(widget.counterpartyId);
      if (!mounted) return;
      setState(() {
        _orders = orders;
        _positionsByOrder.clear();
        _loadingPositions.clear();
        _positionErrors.clear();
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadPositions(String orderId) async {
    if (orderId.isEmpty ||
        _positionsByOrder.containsKey(orderId) ||
        _loadingPositions.contains(orderId)) {
      return;
    }
    setState(() {
      _loadingPositions.add(orderId);
      _positionErrors.remove(orderId);
    });
    try {
      final positions = await _api.getCustomerOrderPositions(orderId);
      if (!mounted) return;
      setState(() {
        _positionsByOrder[orderId] = positions;
        _loadingPositions.remove(orderId);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingPositions.remove(orderId);
        _positionErrors[orderId] = error.toString();
      });
    }
  }

  DateTime? _moment(Map<String, dynamic> order) {
    final raw = order['moment']?.toString() ?? order['created']?.toString();
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  String _date(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}.${value.month.toString().padLeft(2, '0')}.${value.year}';

  String _time(DateTime? value) => value == null
      ? ''
      : '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

  String _money(dynamic raw) {
    final amount = raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '') ?? 0;
    return '${(amount / 100).toStringAsFixed(2)} ₽';
  }

  List<Map<String, dynamic>> get _ordersForSelectedDate => _orders.where((order) {
        final moment = _moment(order);
        return moment != null && DateUtils.isSameDay(moment, _selectedDate);
      }).toList();

  Set<DateTime> get _orderDates => _orders
      .map(_moment)
      .whereType<DateTime>()
      .map(DateUtils.dateOnly)
      .toSet();

  Widget _orderCard(Map<String, dynamic> order) {
    final moment = _moment(order);
    final orderId = order['id']?.toString().trim() ?? '';
    final positions = _positionsByOrder[orderId] ?? const [];
    final loadingPositions = _loadingPositions.contains(orderId);
    final positionError = _positionErrors[orderId];
    final number = order['name']?.toString().trim();
    final status = order['applicable'] == true ? 'Проведён' : 'Не проведён';
    return Card(
      child: ExpansionTile(
        onExpansionChanged: (expanded) {
          if (expanded) _loadPositions(orderId);
        },
        leading: const Icon(Icons.shopping_bag_outlined),
        title: Text(
          number?.isNotEmpty == true ? 'Заказ №$number' : 'Заказ покупателя',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${moment == null ? 'Дата не указана' : '${_date(moment)} ${_time(moment)}'}'
          ' • $status • ${_money(order['sum'])}',
        ),
        children: [
          if (loadingPositions)
            const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (positionError != null)
            ListTile(
              title: Text('Не удалось загрузить состав заказа: $positionError'),
              trailing: IconButton(
                tooltip: 'Повторить',
                onPressed: () => _loadPositions(orderId),
                icon: const Icon(Icons.refresh),
              ),
            )
          else if (!_positionsByOrder.containsKey(orderId))
            const ListTile(title: Text('Откройте заказ, чтобы загрузить позиции'))
          else if (positions.isEmpty)
            const ListTile(title: Text('В заказе нет позиций'))
          else
            for (final position in positions)
              Builder(builder: (context) {
                final assortment = position['assortment'];
                final name = assortment is Map
                    ? assortment['name']?.toString() ?? 'Товар'
                    : 'Товар';
                final uom = assortment is Map && assortment['uom'] is Map
                    ? (assortment['uom'] as Map)['name']?.toString() ?? ''
                    : '';
                final quantity = position['quantity'] ?? 0;
                return ListTile(
                  dense: true,
                  title: Text(name),
                  subtitle: Text(
                    '$quantity${uom.isEmpty ? '' : ' $uom'} × ${_money(position['price'])}',
                  ),
                );
              }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('История заказов'),
        actions: [
          IconButton(
            tooltip: 'Календарь',
            onPressed: () => setState(() => _calendarMode = true),
            icon: Icon(Icons.calendar_month,
                color: _calendarMode ? Theme.of(context).colorScheme.primary : null),
          ),
          IconButton(
            tooltip: 'Список по датам',
            onPressed: () => setState(() => _calendarMode = false),
            icon: Icon(Icons.view_list,
                color: !_calendarMode ? Theme.of(context).colorScheme.primary : null),
          ),
          IconButton(
            tooltip: 'Обновить историю',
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
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Контрагент: ${widget.counterpartyName}',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _orders.isEmpty
                          ? const Center(
                              child: Text('Заказов по этому контрагенту пока нет.'),
                            )
                          : _calendarMode
                              ? Column(
                                  children: [
                                    CalendarDatePicker(
                                      initialDate: _selectedDate,
                                      firstDate: DateTime(2020),
                                      lastDate: DateTime(2100),
                                      onDateChanged: (date) => setState(
                                        () => _selectedDate = DateUtils.dateOnly(date),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Заказы за ${_date(_selectedDate)}',
                                          style: Theme.of(context).textTheme.titleMedium,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: _ordersForSelectedDate.isEmpty
                                          ? const Center(child: Text('На эту дату заказов нет.'))
                                          : ListView(
                                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                                              children: _ordersForSelectedDate
                                                  .map(_orderCard)
                                                  .toList(),
                                            ),
                                    ),
                                  ],
                                )
                              : ListView(
                                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                                  children: [
                                    for (final date in (_orderDates.toList()..sort((a, b) => b.compareTo(a)))) ...[
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
                                        child: Text(
                                          _date(date),
                                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                        ),
                                      ),
                                      for (final order in _orders.where((item) {
                                        final moment = _moment(item);
                                        return moment != null && DateUtils.isSameDay(moment, date);
                                      }))
                                        _orderCard(order),
                                    ],
                                  ],
                                ),
                    ),
                  ],
                ),
    );
  }
}
