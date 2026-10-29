import 'package:flutter/material.dart';
import '../purchases/quantity_keyboard.dart';
import 'moysklad_api_client.dart';

class InventoryCountDraftPage extends StatefulWidget {
  const InventoryCountDraftPage({super.key, required this.api, required this.products, required this.storeId, required this.organizationId, required this.description, this.stockByProductId = const {}});
  final MoySkladApiClient api;
  final List<Map<String, dynamic>> products;
  final String storeId;
  final String organizationId;
  final String description;
  final Map<String, double> stockByProductId;
  @override
  State<InventoryCountDraftPage> createState() => _InventoryCountDraftPageState();
}

class _InventoryCountDraftPageState extends State<InventoryCountDraftPage> {
  final _controller = TextEditingController();
  final Map<String, double?> _quantities = {};
  int _index = 0;
  bool _creating = false;

  String _id(Map<String, dynamic> row) {
    final id = row['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  void _load() => _controller.text = _quantities[_id(widget.products[_index])]?.toString() ?? '';
  void _changed() {
    final text = _controller.text.trim();
    final value = text.isEmpty ? null : double.tryParse(text.replaceAll(',', '.'));
    _quantities[_id(widget.products[_index])] = value != null && value.isFinite && value >= 0 ? value : null;
    setState(() {});
  }

  bool _save() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _quantities[_id(widget.products[_index])] = null;
      return true;
    }
    final value = double.tryParse(text.replaceAll(',', '.'));
    if (value == null || !value.isFinite || value < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Введи корректное неотрицательное количество.')));
      return false;
    }
    _quantities[_id(widget.products[_index])] = value;
    return true;
  }

  void _move(int delta) {
    if (_creating || !_save()) return;
    final next = _index + delta;
    if (next < 0 || next >= widget.products.length) return;
    setState(() => _index = next);
    _load();
  }

  Future<void> _finish() async {
    if (_creating || !_save()) return;
    final missing = widget.products.where((row) => _quantities[_id(row)] == null).toList();
    final zeros = <String>{};
    if (missing.isNotEmpty) {
      final result = await showDialog<Set<String>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Пропущенные товары'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Отметь галочкой товары, которых фактически нет. Для них будет записан 0. Неотмеченные товары не попадут в инвентаризацию.'),
                  SizedBox(height: 360, child: ListView(
                    shrinkWrap: true,
                    children: [for (final row in missing) CheckboxListTile(
                      dense: true,
                      value: zeros.contains(_id(row)),
                      title: Text(row['name']?.toString() ?? 'Товар'),
                      controlAffinity: ListTileControlAffinity.leading,
                      onChanged: (value) => setDialogState(() {
                        if (value == true) { zeros.add(_id(row)); } else { zeros.remove(_id(row)); }
                      }),
                    )],
                  )),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Назад')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, zeros), child: const Text('Продолжить')),
            ],
          ),
        ),
      );
      if (result == null || !mounted) return;
      for (final id in result) { _quantities[id] = 0; }
    }
    final included = widget.products.where((row) => _quantities[_id(row)] != null).toList();
    if (included.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нет пересчитанных товаров. Документ не создан.')));
      return;
    }
    final quantities = <String, double>{for (final row in included) _id(row): _quantities[_id(row)]!};
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Создать инвентаризацию?'),
        content: Text('В МойСклад будут отправлены ${included.length} позиций. С нулевым количеством: ${quantities.values.where((value) => value == 0).length}. Документ останется непроведённым.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Создать документ')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await widget.api.createInventoryForProducts(
        storeId: widget.storeId,
        organizationId: widget.organizationId,
        products: included,
        quantitiesByProductId: quantities,
        description: widget.description,
      );
      if (!mounted) return;
      final name = created['name']?.toString() ?? 'Новая инвентаризация';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Создана непроведённая инвентаризация «$name»: ${included.length} позиций.')));
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось создать инвентаризацию: $error'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  void initState() {
    super.initState();
    for (final row in widget.products) { _quantities[_id(row)] = null; }
    _load();
  }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final row = widget.products[_index];
    final directUnit = row['uom'];
    final assortment = row['assortment'] as Map?;
    final assortmentUnit = assortment?['uom'];
    final unitMap = directUnit is Map
        ? directUnit
        : assortmentUnit is Map
            ? assortmentUnit
            : null;
    final unit = unitMap?['name']?.toString() ?? 'шт';
    final filled = _quantities.values.where((value) => value != null).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Пересчёт товаров')),
      body: SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Row(children: [
          Expanded(child: Text('Товар ${_index + 1} из ${widget.products.length}')),
          Text('Заполнено: $filled/${widget.products.length}'),
        ])),
        Expanded(child: Center(child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(row['name']?.toString() ?? 'Товар', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 8),
            Text(
              'Единица измерения: $unit',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Остаток на выбранном складе: ${(widget.stockByProductId[_id(row)] ?? 0).toString()} $unit',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 18),
            SizedBox(width: 280, child: TextField(
              controller: _controller, readOnly: true, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 30),
              decoration: InputDecoration(labelText: 'Количество ($unit)', hintText: 'Пусто — пропустить', border: const OutlineInputBorder()),
            )),
          ]),
        ))),
        QuantityKeyboard(controller: _controller, enabled: !_creating, onChanged: _changed, height: 250),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Row(children: [
          Expanded(child: OutlinedButton(onPressed: _creating || _index == 0 ? null : () => _move(-1), child: const Text('Назад'))),
          const SizedBox(width: 8),
          Expanded(child: FilledButton(onPressed: _creating || _index == widget.products.length - 1 ? null : () => _move(1), child: const Text('Далее'))),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: SizedBox(width: double.infinity, child: FilledButton.icon(
          onPressed: _creating ? null : _finish,
          icon: _creating ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_outlined),
          label: Text(_creating ? 'Создание…' : 'Завершить и создать инвентаризацию'),
        ))),
      ])),
    );
  }
}
