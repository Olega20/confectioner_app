import 'package:flutter/material.dart';

import 'moysklad_api_client.dart';

/// Read-only list of all inventory documents in MoySklad.
class InventoryListPage extends StatefulWidget {
  const InventoryListPage({super.key});

  @override
  State<InventoryListPage> createState() => _InventoryListPageState();
}

class _InventoryListPageState extends State<InventoryListPage> {
  final MoySkladApiClient _api = MoySkladApiClient();
  List<Map<String, dynamic>> _inventories = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadInventories();
  }

  Future<void> _loadInventories() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        throw const MoySkladApiException(
          'МойСклад не настроен. Добавь токен в настройках МойСклад.',
        );
      }
      final rows = await _api.getInventories();
      if (!mounted) return;
      setState(() {
        _inventories = rows;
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

  String _documentId(Map<String, dynamic> row) {
    final directId = row['id']?.toString().trim() ?? '';
    if (directId.isNotEmpty) return directId;
    final href = ((row['meta'] as Map?)?['href'])?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? 'ID не указан' : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Просмотр инвентаризаций'),
        actions: [
          IconButton(
            tooltip: 'Обновить список',
            onPressed: _loading ? null : _loadInventories,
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
                        const Icon(Icons.error_outline, size: 40, color: Colors.red),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _loadInventories,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : _inventories.isEmpty
                  ? const Center(child: Text('Инвентаризации не найдены.'))
                  : RefreshIndicator(
                      onRefresh: _loadInventories,
                      child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(12),
                        itemCount: _inventories.length,
                        separatorBuilder: (context, index) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final row = _inventories[index];
                          final number = row['name']?.toString().trim();
                          final displayNumber =
                              number == null || number.isEmpty ? 'Без номера' : number;
                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Номер: $displayNumber',
                                    style: Theme.of(context).textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    'ID: ${_documentId(row)}',
                                    style: Theme.of(context).textTheme.bodyMedium,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
      bottomNavigationBar: !_loading && _error == null
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Всего инвентаризаций: ${_inventories.length}',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            )
          : null,
    );
  }
}
