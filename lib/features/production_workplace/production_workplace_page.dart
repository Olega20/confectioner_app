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
  bool _developerMode = false;
  bool _showProductionLists = true;
  bool _showProcessing = true;
  bool _showTakeProduct = true;
  bool _showWriteoff = true;
  int _developerTapCount = 0;

  String get _employeeName => [
        _firstName.trim(),
        _lastName.trim(),
      ].where((part) => part.isNotEmpty).join(' ');

  @override
  void initState() {
    super.initState();
    _loadProfile();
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
      final menuSettings = await _repository.loadSettings(const [
        'production_menu_show_lists',
        'production_menu_show_processing',
        'production_menu_show_take_product',
        'production_menu_show_writeoff',
      ]);
      _showProductionLists = menuSettings['production_menu_show_lists'] != 'false';
      _showProcessing = menuSettings['production_menu_show_processing'] != 'false';
      _showTakeProduct = menuSettings['production_menu_show_take_product'] != 'false';
      _showWriteoff = menuSettings['production_menu_show_writeoff'] != 'false';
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
  }

  Future<void> _openCalendar() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionCalendarPage(initialDate: DateTime.now()),
      ),
    );
  }

  Future<void> _openDayReport() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionCalendarPage(
          initialDate: DateTime.now(),
          sendDayReportOnOpen: true,
        ),
      ),
    );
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
    await _loadProfile();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = _employeeName;
    final profileComplete = name.isNotEmpty;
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
                      if (_showProductionLists)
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
                      if (_showProductionLists && (_showProcessing || _showWriteoff || _showTakeProduct))
                        const Divider(height: 1),
                      if (_showProcessing)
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
                      if (_showProcessing && (_showWriteoff || _showTakeProduct))
                        const Divider(height: 1),
                      if (_showWriteoff)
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
                      if (_showWriteoff && _showTakeProduct)
                        const Divider(height: 1),
                      if (_showTakeProduct)
                        ListTile(
                          leading: const Icon(Icons.shopping_bag_outlined),
                          title: const Text('Взял товар'),
                          subtitle: const Text('Зафиксировать получение товара'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => const ProductionTakeProductPage(),
                            ),
                          ),
                        ),
                      if (_showProductionLists || _showProcessing || _showWriteoff || _showTakeProduct)
                        const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.calendar_month_outlined),
                        title: const Text('Календарь и история'),
                        subtitle: const Text('Посмотреть и при необходимости исправить записи'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _openCalendar,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.send_outlined),
                        title: const Text('Отправить работы за день'),
                        subtitle: const Text('Сформировать и передать общий отчёт за день'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _openDayReport,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

              ],
            ),
    );
  }
}

