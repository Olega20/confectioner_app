import 'package:material_ui/material_ui.dart';

import '../../widgets/app_date_picker.dart';
import '../moysklad/moysklad_api_client.dart';
import 'production_calendar_quantity_format.dart';
import 'production_orders_data.dart';
import 'production_orders_service.dart';

typedef OrdersListLoader = Future<List<ProductionOrderList>> Function();
typedef OrdersDataLoader = Future<ProductionOrdersData> Function(
  DateTime date,
  ProductionOrderList list, {
  required bool refresh,
});

class ProductionOrdersPage extends StatefulWidget {
  const ProductionOrdersPage({
    super.key,
    this.now,
    this.loadLists,
    this.loadOrders,
  });
  final DateTime Function()? now;
  final OrdersListLoader? loadLists;
  final OrdersDataLoader? loadOrders;

  @override
  State<ProductionOrdersPage> createState() => _ProductionOrdersPageState();
}

class _ProductionOrdersPageState extends State<ProductionOrdersPage> {
  final _service = ProductionOrdersService();
  late DateTime _date;
  List<ProductionOrderList> _lists = [];
  ProductionOrderList? _selected;
  ProductionOrdersData? _data;
  String? _error;
  bool _loading = true;
  int _request = 0;

  DateTime _now() => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    final now = _now();
    _date = DateTime(now.year, now.month, now.day + 1);
    _loadLists();
  }

  String _dateLabel(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

  String _qty(double value, String unit) =>
      ProductionCalendarQuantityFormat.formatQuantity(value, unit);

  String _explain(Object error) {
    if (error is MoySkladApiException) {
      switch (error.statusCode) {
        case 401:
          return 'Токен МойСклад недействителен. Проверьте настройки.';
        case 403:
          return 'Нет прав на чтение отгрузок или данных точек в МойСклад.';
        case 429:
          return 'МойСклад ограничил запросы. Попробуйте позже.';
      }
    }
    return 'Не удалось загрузить данные. Проверьте подключение и повторите.';
  }

  Future<void> _loadLists() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
      _selected = null;
      _data = null;
    });
    try {
      final rows = await (widget.loadLists ?? _service.getLists)();
      if (!mounted || request != _request) return;
      setState(() {
        _lists = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = _explain(error);
        _loading = false;
      });
    }
  }

  Future<void> _load(ProductionOrderList list, {required bool refresh}) async {
    final request = ++_request;
    final date = _date;
    setState(() {
      _loading = true;
      _error = null;
      _selected = list;
      _data = null;
    });
    try {
      final data = await (widget.loadOrders ?? _service.getOrders)(
        date,
        list,
        refresh: refresh,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = _explain(error);
        _loading = false;
      });
    }
  }

  void _backToLists() {
    ++_request;
    setState(() {
      _selected = null;
      _data = null;
      _error = null;
      _loading = false;
    });
  }

  Future<void> _chooseDate() async {
    final date = await showAppDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      title: 'Дата заявок',
    );
    if (date == null || !mounted || DateUtils.isSameDay(date, _date)) return;
    setState(() => _date = date);
    final selected = _selected;
    if (selected != null) await _load(selected, refresh: true);
  }

  Future<void> _refresh() async {
    final list = _selected;
    if (list == null)
      await _loadLists();
    else
      await _load(list, refresh: true);
  }

  void _details(ProductionOrderProduct row) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(row.name),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Всего: ${_qty(row.quantity, row.unit)}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (row.points.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Нет отгрузок по товару.'),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: row.points.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final point = row.points[index];
                      final duplicates =
                          row.points.where((p) => p.name == point.name).length >
                          1;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              point.name,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (point.realName.isNotEmpty &&
                                point.realName != point.name)
                              Text(point.realName),
                            if (duplicates)
                              Text(
                                'ID: ${point.id.length > 8 ? point.id.substring(point.id.length - 8) : point.id}',
                              ),
                            Text(_qty(point.quantity, row.unit)),
                            if (point.draftQuantity > 0)
                              Text(
                                'Черновик: ${_qty(point.draftQuantity, row.unit)}',
                              ),
                            if (point.unresolved)
                              const Text('Данные точки неполны.'),
                            if (point.alternativeUnavailable)
                              const Text('Альтернативное название недоступно.'),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Widget _errorPanel() => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_error!),
        const SizedBox(height: 8),
        FilledButton(onPressed: _refresh, child: const Text('Обновить')),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final data = _data;
    final titleStyle = Theme.of(context).textTheme.titleMedium;
    return Scaffold(
      appBar: AppBar(title: const Text('Заявки')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _chooseDate,
                    icon: const Icon(Icons.calendar_today_outlined, size: 18),
                    label: Text(_dateLabel(_date)),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Обновить',
                  onPressed: _loading ? null : _refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          if (selected != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _backToLists,
                  icon: const Icon(Icons.chevron_left),
                  label: const Text('Списки'),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? ListView(children: [_errorPanel()])
                : selected == null
                ? ListView(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                    children: [
                      if (_lists.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text(
                            'Сначала создайте список или добавьте техкарты в избранное.',
                          ),
                        ),
                      for (final list in _lists)
                        Card(
                          child: ListTile(
                            title: Text(list.name, style: titleStyle),
                            subtitle: Text('Техкарт: ${list.plans.length}'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _load(list, refresh: false),
                          ),
                        ),
                    ],
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                    children: [
                      Text(selected.name, style: titleStyle),
                      const Text(
                        'Все созданные отгрузки за день, включая черновики.',
                      ),
                      if (data != null) ...[
                        if (data.snapshotAt != null)
                          Text(
                            'Снимок: ${_dateLabel(data.snapshotAt!)} '
                            '${data.snapshotAt!.hour.toString().padLeft(2, '0')}:${data.snapshotAt!.minute.toString().padLeft(2, '0')}',
                          ),

                        if (data.unresolvedPlans.isNotEmpty)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Text(
                                'Не удалось определить продукцию: ${data.unresolvedPlans.join(', ')}. Данные могут быть неполными.',
                              ),
                            ),
                          ),
                        if (data.products.isEmpty &&
                            data.unresolvedPlans.isEmpty)
                          const Text('Нет продукции в списке.'),
                        for (final row in data.products)
                          Card(
                            child: InkWell(
                              onTap: () => _details(row),
                              child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(row.name, style: titleStyle),
                                    if (row.planNames.length > 1 ||
                                        row.planNames.singleOrNull != row.name)
                                      Text(row.planNames.join(', ')),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _qty(row.quantity, row.unit),
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleLarge
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                        ),
                                        const Icon(
                                          Icons.chevron_right,
                                          size: 20,
                                        ),
                                      ],
                                    ),
                                    if (row.draftQuantity > 0)
                                      Text(
                                        'Черновики: ${_qty(row.draftQuantity, row.unit)}',
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
