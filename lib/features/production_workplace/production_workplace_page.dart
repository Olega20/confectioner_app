import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_theme.dart';
import 'production_calendar_page.dart';
import 'production_processing_page.dart';
import 'production_favorites_page.dart';
import 'production_writeoff_page.dart';
import 'production_take_product_page.dart';
import 'production_templates_page.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_settings_page.dart';
import '../../widgets/app_date_picker.dart';

class ProductionWorkplacePage extends StatefulWidget {
  const ProductionWorkplacePage({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  State<ProductionWorkplacePage> createState() =>
      _ProductionWorkplacePageState();
}

class _ProductionWorkplacePageState extends State<ProductionWorkplacePage> {
  static const _roles = <String>['Кондитер', 'Сборщик'];
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();

  bool _loading = true;
  String _firstName = '';
  String _lastName = '';
  String _role = _roles.first;
  DateTime _selectedDate = DateTime.now();
  int _pendingSync = 0;
  int _pendingReports = 0;
  String _apiStatus = 'unknown';
  DateTime? _apiCheckedAt;
  Timer? _statusRefreshTimer;
  bool _statusRefreshInProgress = false;
  bool _developerMode = false;
  int _developerTapCount = 0;

  String get _employeeName => [
        _firstName.trim(),
        _lastName.trim(),
      ].where((part) => part.isNotEmpty).join(' ');

  @override
  void initState() {
    super.initState();
    _loadProfile();
    _loadStatusCounts();
    _statusRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _loadStatusCounts(),
    );
  }

  @override
  void dispose() {
    _statusRefreshTimer?.cancel();
    super.dispose();
  }

  static const String _developerPassword = 'Restart';

  void _handleDeveloperTap() {
    if (_developerMode) return;
    _developerTapCount++;
    if (_developerTapCount < 10) return;
    _developerTapCount = 0;
    _askDeveloperPassword();
  }

  Future<void> _askDeveloperPassword() async {
    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Режим разработчика'),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: true,
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          decoration: const InputDecoration(
            labelText: 'Введите пароль',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Войти'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || password == null) return;
    if (password == _developerPassword) {
      setState(() => _developerMode = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Режим разработчика активирован.')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Неверный пароль.')),
      );
    }
  }

  Future<void> _loadProfile() async {
    try {
      final profile = await _repository.loadProfile();
      _firstName = profile['firstName'] as String? ?? '';
      _lastName = profile['lastName'] as String? ?? '';
      final savedRole = profile['role'] as String?;
      if (savedRole != null && _roles.contains(savedRole)) {
        _role = savedRole;
      }
    } catch (_) {
      // A malformed or absent profile must not prevent opening the workplace.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveProfile({
    required String firstName,
    required String lastName,
    required String role,
  }) async {
    await _repository.saveProfile({
      'firstName': firstName.trim(),
      'lastName': lastName.trim(),
      'role': role,
    });
    if (!mounted) return;
    setState(() {
      _firstName = firstName.trim();
      _lastName = lastName.trim();
      _role = role;
    });
  }

  Future<void> _editProfile() async {
    if (!_developerMode) return;
    final firstNameController = TextEditingController(text: _firstName);
    final lastNameController = TextEditingController(text: _lastName);
    var selectedRole = _role;

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Профиль сотрудника'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: firstNameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Имя',
                    hintText: 'Например, Вера',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: lastNameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Фамилия',
                    hintText: 'Например, Фёдоровна',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedRole,
                  decoration: const InputDecoration(labelText: 'Должность'),
                  items: [
                    for (final role in _roles)
                      DropdownMenuItem(value: role, child: Text(role)),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selectedRole = value);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );

    if (result == true) {
      try {
        await _saveProfile(
          firstName: firstNameController.text,
          lastName: lastNameController.text,
          role: selectedRole,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Профиль сохранён на устройстве')),
          );
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось сохранить профиль: $error')),
          );
        }
      }
    }
    firstNameController.dispose();
    lastNameController.dispose();
  }

  Future<void> _loadStatusCounts() async {
    if (_statusRefreshInProgress) return;
    _statusRefreshInProgress = true;
    try {
      final values = await Future.wait<Object?>([
        _repository.getStatusCounts(),
        _repository.loadSetting('production_moysklad_api_status'),
        _repository.loadSetting('production_moysklad_api_checked_at'),
      ]);
      final counts = values[0] as Map<String, int>;
      if (!mounted) return;
      setState(() {
        _pendingSync = counts['pending_sync'] ?? 0;
        _pendingReports = counts['pending_reports'] ?? 0;
        _apiStatus = values[1]?.toString() ?? 'unknown';
        _apiCheckedAt = DateTime.tryParse(values[2]?.toString() ?? '');
      });
    } catch (_) {
      // Status indicators should not prevent access to the workplace.
    } finally {
      _statusRefreshInProgress = false;
    }
  }

  Future<void> _openTemplates({required String type, required String title}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => switch (type) {
          'processing' => const ProductionProcessingPage(),
          'production' => const ProductionFavoritesPage(),
          'writeoff' => const ProductionWriteoffPage(),
          _ => ProductionTemplatesPage(
              templateType: type,
              title: title,
            ),
        },
      ),
    );
    await _loadStatusCounts();
  }

  Future<void> _openCalendar() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionCalendarPage(initialDate: _selectedDate),
      ),
    );
    await _loadStatusCounts();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionWorkplaceSettingsPage(
          themeController: widget.themeController,
          developerMode: _developerMode,
        ),
      ),
    );
    await _loadStatusCounts();
  }

  Future<void> _chooseDate() async {
    final now = DateTime.now();
    final selected = await showAppDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 3),
      title: 'Выберите дату работ',
    );
    if (selected != null && mounted) {
      setState(() => _selectedDate = selected);
    }
  }

  String _formatDate(DateTime date) {
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day.$month.${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = _employeeName;
    final profileComplete = name.isNotEmpty;
    final apiStatusTitle = switch (_apiStatus) {
      'online' => 'МойСклад доступен',
      'auth_error' => 'Ошибка авторизации МойСклад',
      'not_configured' => 'Токен МойСклад не настроен',
      'service_unavailable' => 'МойСклад временно не отвечает',
      'unavailable' => 'Нет соединения с API МойСклад',
      _ => 'Состояние МойСклад не проверено',
    };
    final apiStatusSubtitle = switch (_apiStatus) {
      'online' => 'Связь с API подтверждена. Синхронизация доступна.',
      'auth_error' => 'Проверь токен и права доступа в настройках МойСклад.',
      'not_configured' => 'Добавь токен в настройках, чтобы синхронизировать операции.',
      'service_unavailable' || 'unavailable' =>
        'Сохранённые данные остаются доступны. Новые операции с настроенными складами можно сохранить локально.',
      _ => 'Приложение проверит API при следующем запуске фонового мониторинга.',
    };
    final apiStatusIcon = switch (_apiStatus) {
      'online' => Icons.cloud_done_outlined,
      'auth_error' => Icons.lock_outline,
      'not_configured' => Icons.key_off_outlined,
      'service_unavailable' || 'unavailable' => Icons.cloud_off_outlined,
      _ => Icons.cloud_queue_outlined,
    };
    final apiStatusColor = switch (_apiStatus) {
      'online' => colors.primary,
      'auth_error' => colors.error,
      'not_configured' => colors.tertiary,
      'service_unavailable' || 'unavailable' => colors.tertiary,
      _ => colors.onSurfaceVariant,
    };
    final checkedLabel = _apiCheckedAt == null
        ? null
        : 'Проверено: ${_apiCheckedAt!.toLocal().hour.toString().padLeft(2, '0')}:${_apiCheckedAt!.toLocal().minute.toString().padLeft(2, '0')}';

    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(
          onTap: _handleDeveloperTap,
          child: const Text('Рабочее место цеха'),
        ),
        actions: [
          IconButton(
            tooltip: 'Настройки рабочего места',
            onPressed: _loading ? null : _openSettings,
            icon: const Icon(Icons.tune_outlined),
          ),
          if (_developerMode)
            IconButton(
              tooltip: 'Профиль сотрудника',
              onPressed: _loading ? null : _editProfile,
              icon: const Icon(Icons.manage_accounts_outlined),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CircleAvatar(
                          radius: 26,
                          backgroundColor: colors.primaryContainer,
                          child: Icon(
                            Icons.badge_outlined,
                            color: colors.onPrimaryContainer,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                profileComplete ? name : 'Профиль не заполнен',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleLarge
                                    ?.copyWith(fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                profileComplete
                                    ? _role
                                    : 'Укажите имя, фамилию и должность сотрудника',
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(color: colors.onSurfaceVariant),
                              ),
                              const SizedBox(height: 12),
                              if (_developerMode)
                                OutlinedButton.icon(
                                  onPressed: _editProfile,
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  label: Text(
                                    profileComplete
                                        ? 'Изменить профиль'
                                        : 'Заполнить профиль',
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Рабочие разделы',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.playlist_add_check_outlined),
                        title: const Text('Списки производства'),
                        subtitle: const Text('Избранные техкарты и необязательные списки'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _openTemplates(
                          type: 'production',
                          title: 'Мои техкарты и подборки',
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.sync_alt_outlined),
                        title: const Text('Переработка'),
                        subtitle: const Text('Выбери техкарту и сразу запусти технологическую операцию'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _openTemplates(
                          type: 'processing',
                          title: 'Шаблоны переработки',
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.remove_circle_outline),
                        title: const Text('Списания'),
                        subtitle: const Text('Выбор товаров, одиночное списание и необязательные списки'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _openTemplates(
                          type: 'writeoff',
                          title: 'Списки списаний',
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.shopping_bag_outlined),
                        title: const Text('Взял товар'),
                        subtitle: const Text('Сформировать заказ покупателя в МойСклад'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => const ProductionTakeProductPage(),
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.calendar_month_outlined),
                        title: const Text('Календарь и история'),
                        subtitle: const Text('Записи работ, статусы и отчёты'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _openCalendar,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Работы по дате',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.calendar_month_outlined),
                    title: Text(_formatDate(_selectedDate)),
                    subtitle: const Text(
                      'Открыть календарь записей за выбранную дату',
                    ),
                    trailing: const Icon(Icons.edit_calendar_outlined),
                    onTap: _chooseDate,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Состояние синхронизации',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: ListTile(
                    leading: Icon(apiStatusIcon, color: apiStatusColor),
                    title: Text(apiStatusTitle),
                    subtitle: Text(
                      checkedLabel == null
                          ? apiStatusSubtitle
                          : '$apiStatusSubtitle\\n$checkedLabel',
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _StatusCard(
                  icon: _pendingSync == 0
                      ? Icons.cloud_done_outlined
                      : Icons.cloud_upload_outlined,
                  title: _pendingSync == 0
                      ? 'Нет ожидающих операций'
                      : 'Не синхронизировано: $_pendingSync',
                  subtitle: _pendingSync == 0
                      ? 'Локальные записи и документы МойСклад синхронизированы.'
                      : 'Есть позиции, которые ещё нужно отправить в МойСклад. Ошибки будут показаны в календаре.',
                  isWarning: _pendingSync > 0,
                  onTap: _openCalendar,
                ),
                const SizedBox(height: 8),
                _StatusCard(
                  icon: _pendingReports == 0
                      ? Icons.mark_chat_read_outlined
                      : Icons.mark_chat_unread_outlined,
                  title: _pendingReports == 0
                      ? 'Нет неотправленных отчётов'
                      : 'Отчёты требуют внимания: $_pendingReports',
                  subtitle: _pendingReports == 0
                      ? 'Отчёты, созданные в приложении, отмечены как отправленные.'
                      : 'Передача в Telegram/SMS сама по себе не считается отправкой — статус можно подтвердить в календаре.',
                  isWarning: _pendingReports > 0,
                  onTap: _openCalendar,
                ),

              ],
            ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isWarning,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool isWarning;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = isWarning ? colors.error : colors.primary;
    return Card(
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: onTap == null ? null : const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
