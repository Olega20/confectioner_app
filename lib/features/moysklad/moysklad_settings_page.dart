import 'package:flutter/material.dart';

import 'moysklad_api_client.dart';

class MoySkladSettingsPage extends StatefulWidget {
  const MoySkladSettingsPage({super.key});

  @override
  State<MoySkladSettingsPage> createState() => _MoySkladSettingsPageState();
}

class _MoySkladSettingsPageState extends State<MoySkladSettingsPage> {
  final _controller = TextEditingController();
  final _api = MoySkladApiClient();
  bool _configured = false;
  bool _saving = false;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final configured = await _api.isConfigured;
    if (mounted) setState(() => _configured = configured);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final token = _controller.text.trim();
    if (token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введи токен или выбери удаление сохранённого токена.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.saveToken(token);
      if (!mounted) return;
      setState(() {
        _configured = true;
        _controller.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Токен сохранён в защищённом хранилище устройства.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить токен: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkConnection() async {
    setState(() => _saving = true);
    try {
      final inventories = await _api.getInventories();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Подключение работает. Найдено инвентаризаций: ${inventories.length}.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Проверка подключения: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _deleteToken() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить токен?'),
        content: const Text('После удаления для работы с МойСклад потребуется ввести токен заново.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _api.clearToken();
    if (mounted) setState(() => _configured = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Подключение МойСклад')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.security_rounded, color: colors.primary),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Токен хранится в защищённом хранилище Android и не записывается в базу приложения или GitHub. Прямое подключение предназначено для первого этапа; для постоянной эксплуатации безопаснее использовать сервер-посредник.',
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _configured ? 'Токен уже сохранён' : 'Введите токен API',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Токен МойСклад',
              hintText: 'Вставь токен сюда',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Показать токен' : 'Скрыть токен',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Сохранить токен'),
          ),
          if (_configured) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _saving ? null : _checkConnection,
              icon: const Icon(Icons.wifi_tethering_rounded),
              label: const Text('Проверить подключение'),
            ),
            TextButton.icon(
              onPressed: _saving ? null : _deleteToken,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Удалить сохранённый токен'),
            ),
          ],
          if (_saving) const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
        ],
      ),
    );
  }
}
