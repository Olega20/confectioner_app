import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';
import 'inventory_entry_page.dart';

class InventoryListPage extends StatefulWidget {
  const InventoryListPage({super.key});

  @override
  State<InventoryListPage> createState() => _InventoryListPageState();
}

class _InventoryListPageState extends State<InventoryListPage> {
  final _api = MoySkladApiClient();
  List<Map<String, dynamic>> _inventories = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const MoySkladSettingsPage()),
    );
    if (mounted) await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final inventories = await _api.getInventories();
      if (!mounted) return;
      setState(() {
        _inventories = inventories;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Theme.of(context).colorScheme.error,
          content: Text('Ошибка загрузки инвентаризаций: $error'),
          duration: const Duration(seconds: 8),
        ),
      );
    }
  }

  String _inventoryId(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    final configuredFuture = _api.isConfigured;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Инвентаризация'),
        actions: [
          IconButton(
            tooltip: 'Настройки МойСклад',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
          IconButton(
            tooltip: 'Обновить список',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: FutureBuilder<bool>(
        future: configuredFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done || _loading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.data != true) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 48),
                    const SizedBox(height: 12),
                    const Text('Сначала подключи МойСклад и сохрани токен.'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _openSettings,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Настроить подключение'),
                    ),
                  ],
                ),
              ),
            );
          }
          if (_error != null) {
            final errorText = 'Не удалось загрузить инвентаризации из МойСклад.\n\n$_error';
            final errorColors = Theme.of(context).colorScheme;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: errorColors.errorContainer,
                    border: Border.all(color: errorColors.error, width: 1.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.error_outline_rounded, color: errorColors.error),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Ошибка загрузки',
                              style: TextStyle(
                                color: errorColors.onErrorContainer,
                                fontWeight: FontWeight.bold,
                                fontSize: 17,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SelectableText(
                        errorText,
                        style: TextStyle(color: errorColors.onErrorContainer),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Повторить'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(ClipboardData(text: errorText));
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Текст ошибки скопирован.')),
                              );
                            },
                            icon: const Icon(Icons.copy_rounded),
                            label: const Text('Скопировать ошибку'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          if (_inventories.isEmpty) {
            return const Center(child: Text('В МойСклад нет доступных инвентаризаций.'));
          }
          return RefreshIndicator(
            onRefresh: _load,
            child: ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _inventories.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final inventory = _inventories[index];
                final name = inventory['name']?.toString().trim().isNotEmpty == true
                    ? inventory['name'].toString()
                    : 'Инвентаризация ${inventory['code'] ?? ''}';
                final store = (inventory['store'] as Map?)?['name']?.toString() ?? 'Склад не указан';
                final moment = inventory['moment']?.toString() ?? '';
                return Card(
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.fact_check_outlined)),
                    title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('$store${moment.isEmpty ? '' : '\n$moment'}'),
                    isThreeLine: moment.isNotEmpty,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () {
                      final id = _inventoryId(inventory);
                      if (id.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('У документа отсутствует идентификатор API.')),
                        );
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => InventoryEntryPage(
                            inventoryId: id,
                            inventoryName: name,
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

