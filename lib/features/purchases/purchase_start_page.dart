
import 'package:flutter/material.dart';
import '../../data/database_helper.dart';
import 'purchase_product_page.dart';

class PurchaseStartPage extends StatefulWidget {
  const PurchaseStartPage({
    super.key,
    required this.operationType,
  });

  final String operationType;

  @override
  State<PurchaseStartPage> createState() => _PurchaseStartPageState();
}

class _PurchaseStartPageState extends State<PurchaseStartPage> {
  List<Map<String, Object?>> _warehouses = [];
  final Set<int> _selectedIds = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadWarehouses();
  }

  Future<void> _loadWarehouses() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');

    if (!mounted) return;
    setState(() {
      _warehouses = rows;
      _loading = false;
    });
  }

    void _continue() {
    if (_selectedIds.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выбери хотя бы один склад.')),
        );
        return;
    }

    final selected = _warehouses
        .where((w) => _selectedIds.contains(w['id'] as int))
        .toList();

    Navigator.of(context).push(
        MaterialPageRoute<void>(
        builder: (_) => PurchaseProductPage(
            warehouses: selected,
            operationType: widget.operationType,
        ),
        ),
    );
    }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Новый ${widget.operationType.toLowerCase()}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _warehouses.isEmpty
              ? const Center(
                  child: Text(
                    'Складов пока нет.\nСначала добавь склады в справочнике.',
                    textAlign: TextAlign.center,
                  ),
                )
              : Column(
                  children: [
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Выбери склады для закупки',
                        style: TextStyle(fontSize: 18),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final warehouse in _warehouses)
                            CheckboxListTile(
                              title: Text(warehouse['name'] as String),
                              value: _selectedIds.contains(
                                warehouse['id'] as int,
                              ),
                              onChanged: (checked) {
                                setState(() {
                                  final id = warehouse['id'] as int;
                                  if (checked == true) {
                                    _selectedIds.add(id);
                                  } else {
                                    _selectedIds.remove(id);
                                  }
                                });
                              },
                            ),
                        ],
                      ),
                    ),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: _continue,
                            child: const Text('Далее'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

class PurchaseProductsPlaceholder extends StatelessWidget {
  const PurchaseProductsPlaceholder({
    super.key,
    required this.warehouses,
    required this.operationType,
  });

  final List<Map<String, Object?>> warehouses;
  final String operationType;

  @override
  Widget build(BuildContext context) {
    final names = warehouses.map((w) => w['name']).join('\n');

    return Scaffold(
      appBar: AppBar(title: Text(operationType)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Выбраны склады:\n\n$names\n\n'
            'Следующим этапом добавим последовательный ввод товаров.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
