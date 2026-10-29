import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  String? _organizationId;
  String _organizationName = '';
  List<Map<String, dynamic>> _organizations = [];
  String? _organizationError;

  String _organizationIdOf(Map<String, dynamic> organization) {
    final id = organization['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final meta = organization['meta'];
    if (meta is Map) {
      final href = meta['href']?.toString() ?? '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final configured = await _api.isConfigured;
    final saved = await _api.getDefaultOrganizationSetting();
    List<Map<String, dynamic>> organizations = [];
    String? organizationError;
    if (configured) {
      try {
        organizations = await _api.getOrganizations();
      } catch (error) {
        organizationError = 'Не удалось загрузить организации: $error';
      }
    }
    if (!mounted) return;
    setState(() {
      _configured = configured;
      _organizationId = saved['id']?.isNotEmpty == true ? saved['id'] : null;
      _organizationName = saved['name'] ?? '';
      _organizations = organizations
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _organizationError = organizationError;
    });
  }

  Future<void> _saveDefaultOrganization(String? id) async {
    final selected = _organizations.where(
      (organization) => _organizationIdOf(organization) == id,
    );
    final name = selected.isNotEmpty
        ? selected.first['name']?.toString() ?? ''
        : '';
    setState(() {
      _organizationId = id;
      _organizationName = name;
      _saving = true;
    });
    try {
      await _api.saveDefaultOrganization(id: id ?? '', name: name);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(id == null
              ? 'Организация по умолчанию сброшена.'
              : 'Организация по умолчанию сохранена: $name'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить организацию: $error')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
      await _loadStatus();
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

  Future<void> _showApiDiagnostics() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final logs = await _api.getRecentDiagnosticLogs(limit: 30);
      if (!mounted) return;
      final report = logs.isEmpty
          ? 'Журнал пока пуст. Открой раздел инвентаризаций и нажми обновление, затем вернись сюда.'
          : logs.map((log) {
              final date = log['created_at']?.toString() ?? '';
              final method = log['method']?.toString() ?? '';
              final path = log['path']?.toString() ?? '';
              final status = log['status_code']?.toString() ?? 'нет HTTP-кода';
              final error = log['error']?.toString();
              final requestBody = log['request_body']?.toString();
              final responseBody = log['response_body']?.toString();
              return [
                '[$date] $method $path',
                'HTTP: $status',
                if (error != null && error.isNotEmpty) 'ОШИБКА: $error',
                if (requestBody != null && requestBody.isNotEmpty) 'ТЕЛО ЗАПРОСА: $requestBody',
                if (responseBody != null && responseBody.isNotEmpty) 'ТЕЛО ОТВЕТА: $responseBody',
              ].join('\n');
            }).join('\n\n----------------------------------------\n\n');
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Журнал API (${logs.length} записей)'),
          content: SizedBox(
            width: 700,
            child: SingleChildScrollView(
              child: SelectableText(report),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: report));
                if (!dialogContext.mounted) return;
                Navigator.of(dialogContext).pop();
                messenger.showSnackBar(
                  const SnackBar(content: Text('Журнал API скопирован. Токен доступа в журнал не записывается.')),
                );
              },
              icon: const Icon(Icons.copy),
              label: const Text('Скопировать журнал'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Не удалось прочитать журнал API: $error')),
      );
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
            const SizedBox(height: 24),
            Text(
              'Организация по умолчанию для LZakup',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text(
              'Будет указываться во всех документах, которые приложение создаёт в МойСклад. Позже можно будет выбирать организацию отдельно для конкретных операций.',
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _organizationId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Организация',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.business_outlined),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Не выбрана'),
                ),
                if (_organizationId != null &&
                    !_organizations.any((item) => _organizationIdOf(item) == _organizationId))
                  DropdownMenuItem<String?>(
                    value: _organizationId,
                    child: Text(
                      _organizationName.isEmpty ? 'Сохранённая организация' : _organizationName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                for (final organization in _organizations)
                  if (_organizationIdOf(organization).isNotEmpty)
                    DropdownMenuItem<String?>(
                      value: _organizationIdOf(organization),
                      child: Text(
                        organization['name']?.toString() ?? 'Без названия',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
              ],
              onChanged: _saving ? null : _saveDefaultOrganization,
            ),
            if (_organizationError != null) ...[
              const SizedBox(height: 8),
              Text(
                _organizationError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colors.error,
                ),
              ),
              TextButton.icon(
                onPressed: _saving ? null : _loadStatus,
                icon: const Icon(Icons.refresh),
                label: const Text('Повторить загрузку организаций'),
              ),
            ],
            const SizedBox(height: 8),
          ],
          if (_configured) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _saving ? null : _checkConnection,
              icon: const Icon(Icons.wifi_tethering_rounded),
              label: const Text('Проверить подключение'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _saving ? null : _showApiDiagnostics,
              icon: const Icon(Icons.article_outlined),
              label: const Text('Журнал запросов МойСклад'),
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
