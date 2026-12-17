import 'package:material_ui/material_ui.dart';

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
  List<Map<String, dynamic>> _demands = [];
  DateTime _selectedDate = DateUtils.dateOnly(DateTime.now());
  bool _calendarMode = true;
  bool _loading = true;
  String? _error;
  final Map<String, List<Map<String, dynamic>>> _positionsByDemand = {};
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
      final demands =
          await _api.getDemandsForCounterparty(widget.counterpartyId);
      if (!mounted) return;
      setState(() {
        _demands = demands;
        _positionsByDemand.clear();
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

  Future<void> _loadPositions(String demandId) async {
    if (demandId.isEmpty ||
        _positionsByDemand.containsKey(demandId) ||
        _loadingPositions.contains(demandId)) {
      return;
    }
    setState(() {
      _loadingPositions.add(demandId);
      _positionErrors.remove(demandId);
    });
    try {
      final positions = await _api.getDemandPositions(demandId);
      if (!mounted) return;
      setState(() {
        _positionsByDemand[demandId] = positions;
        _loadingPositions.remove(demandId);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingPositions.remove(demandId);
        _positionErrors[demandId] = error.toString();
      });
    }
  }

  DateTime? _moment(Map<String, dynamic> demand) {
    final raw = demand['moment']?.toString() ?? demand['created']?.toString();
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

  List<Map<String, dynamic>> get _demandsForSelectedDate => _demands.where((demand) {
        final moment = _moment(demand);
        return moment != null && DateUtils.isSameDay(moment, _selectedDate);
      }).toList();

  Set<DateTime> get _demandDates => _demands
      .map(_moment)
      .whereType<DateTime>()
      .map(DateUtils.dateOnly)
      .toSet();

  Widget _demandCard(Map<String, dynamic> demand) {
    final moment = _moment(demand);
    final demandId = demand['id']?.toString().trim() ?? '';
    final positions = _positionsByDemand[demandId] ?? const [];
    final loadingPositions = _loadingPositions.contains(demandId);
    final positionError = _positionErrors[demandId];
    final number = demand['name']?.toString().trim();
    const status = 'Документ создан';
    return Card(
      child: ExpansionTile(
        onExpansionChanged: (expanded) {
          if (expanded) _loadPositions(demandId);
        },
        leading: const Icon(Icons.shopping_bag_outlined),
        title: Text(
          number?.isNotEmpty == true ? 'Отгрузка №$number' : 'Отгрузка',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${moment == null ? 'Дата не указана' : '${_date(moment)} ${_time(moment)}'}'
          ' • $status • ${_money(demand['sum'])}',
        ),
        children: [
          if (loadingPositions)
            const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (positionError != null)
            ListTile(
              title: Text('Не удалось загрузить состав отгрузки: $positionError'),
              trailing: IconButton(
                tooltip: 'Повторить',
                onPressed: () => _loadPositions(demandId),
                icon: const Icon(Icons.refresh),
              ),
            )
          else if (!_positionsByDemand.containsKey(demandId))
            const ListTile(title: Text('Откройте отгрузку, чтобы загрузить позиции'))
          else if (positions.isEmpty)
            const ListTile(title: Text('В отгрузке нет позиций'))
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
        title: const Text('История отгрузок'),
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
                      child: _demands.isEmpty
                          ? const Center(
                              child: Text('Отгрузок по этому контрагенту пока нет.'),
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
                                          'Отгрузки за ${_date(_selectedDate)}',
                                          style: Theme.of(context).textTheme.titleMedium,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: _demandsForSelectedDate.isEmpty
                                          ? const Center(child: Text('На эту дату отгрузок нет.'))
                                          : ListView(
                                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                                              children: _demandsForSelectedDate
                                                  .map(_demandCard)
                                                  .toList(),
                                            ),
                                    ),
                                  ],
                                )
                              : ListView(
                                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                                  children: [
                                    for (final date in (_demandDates.toList()..sort((a, b) => b.compareTo(a)))) ...[
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
                                        child: Text(
                                          _date(date),
                                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                        ),
                                      ),
                                      for (final demand in _demands.where((item) {
                                        final moment = _moment(item);
                                        return moment != null && DateUtils.isSameDay(moment, date);
                                      }))
                                        _demandCard(demand),
                                    ],
                                  ],
                                ),
                    ),
                  ],
                ),
    );
  }
}
