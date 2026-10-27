import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';

class ProductionCatalogBrowserPage extends StatefulWidget {
  const ProductionCatalogBrowserPage({
    super.key,
    required this.catalogType,
  });

  final String catalogType;

  @override
  State<ProductionCatalogBrowserPage> createState() =>
      _ProductionCatalogBrowserPageState();
}

class _ProductionCatalogBrowserPageState
    extends State<ProductionCatalogBrowserPage> {
  final MoySkladApiClient _api = MoySkladApiClient();
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _error;
  String _search = '';

  bool get _isAssortment => widget.catalogType == 'assortment';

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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        throw const MoySkladApiException(
          'В LZakup не настроен токен МойСклад.',
        );
      }
      _rows = _isAssortment
          ? await _api.getAssortmentCatalog()
          : await _api.getProcessingPlans();
      _rows = _rows.where((row) => row['archived'] != true).toList();
      _rows.sort((a, b) => (a['name']?.toString() ?? '')
          .toLowerCase()
          .compareTo((b['name']?.toString() ?? '').toLowerCase()));
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _filteredRows {
    final query = _search.toLowerCase();
    return _rows.where((row) {
      final name = row['name']?.toString().toLowerCase() ?? '';
      final code = row['code']?.toString().toLowerCase() ?? '';
      final article = row['article']?.toString().toLowerCase() ?? '';
      return query.isEmpty ||
          name.contains(query) ||
          code.contains(query) ||
          article.contains(query);
    }).toList();
  }

  String _subtitle(Map<String, dynamic> row) {
    final parts = <String>[];
    if ((row['code']?.toString() ?? '').isNotEmpty) {
      parts.add('Код: ${row['code']}');
    }
    if (_isAssortment) {
      final uom = row['uom'];
      if (uom is Map && (uom['name']?.toString() ?? '').isNotEmpty) {
        parts.add('Ед.: ${uom['name']}');
      }
      if ((row['article']?.toString() ?? '').isNotEmpty) {
        parts.add('Артикул: ${row['article']}');
      }
    } else if ((row['pathName']?.toString() ?? '').isNotEmpty) {
      parts.add(row['pathName'].toString());
    }
    return parts.join(' • ');
  }

  Future<void> _showDetails(Map<String, dynamic> row) async {
    final name = row['name']?.toString() ?? 'Без названия';
    final details = <String>[
      if ((row['code']?.toString() ?? '').isNotEmpty)
        'Код: ${row['code']}',
      if ((row['article']?.toString() ?? '').isNotEmpty)
        'Артикул: ${row['article']}',
      if ((row['pathName']?.toString() ?? '').isNotEmpty)
        'Группа: ${row['pathName']}',
      if (row['uom'] is Map && ((row['uom'] as Map)['name']?.toString() ?? '').isNotEmpty)
        'Единица измерения: ${(row['uom'] as Map)['name']}',
      if ((row['description']?.toString() ?? '').isNotEmpty)
        'Описание: ${row['description']}',
    ];
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(name),
        content: Text(details.isEmpty ? 'Дополнительных сведений нет.' : details.join('\n')),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filteredRows;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isAssortment ? 'Каталог товаров' : 'Технологические карты'),
        actions: [
          IconButton(
            tooltip: 'Обновить каталог',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                labelText: _isAssortment
                    ? 'Поиск товара'
                    : 'Поиск технологической карты',
                prefixIcon: const Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
            child: _loading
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
                              FilledButton(
                                onPressed: _load,
                                child: const Text('Повторить'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : rows.isEmpty
                        ? const Center(child: Text('Ничего не найдено.'))
                        : ListView.separated(
                            itemCount: rows.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final row = rows[index];
                              return ListTile(
                                leading: Icon(
                                  _isAssortment
                                      ? Icons.inventory_2_outlined
                                      : Icons.receipt_long_outlined,
                                ),
                                title: Text(row['name']?.toString() ?? 'Без названия'),
                                subtitle: Text(_subtitle(row)),
                                onTap: () => _showDetails(row),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
