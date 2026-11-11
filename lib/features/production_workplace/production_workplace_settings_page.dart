import 'dart:convert';
import 'dart:typed_data';

import '../../data/database_backup_service.dart';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';

import '../../app_theme.dart';
import 'production_hue_color_wheel.dart';

import '../moysklad/moysklad_api_client.dart';
import '../moysklad/moysklad_settings_page.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_notifications.dart';
import 'production_configuration_transfer.dart';

class ProductionWorkplaceSettingsPage extends StatefulWidget {
  const ProductionWorkplaceSettingsPage({
    super.key,
    required this.themeController,
    required this.developerMode,
  });

  final AppThemeController themeController;
  final bool developerMode;

  @override
  State<ProductionWorkplaceSettingsPage> createState() =>
      _ProductionWorkplaceSettingsPageState();
}

class _ProductionWorkplaceSettingsPageState
    extends State<ProductionWorkplaceSettingsPage> {
  final DatabaseBackupService _databaseBackup = DatabaseBackupService();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final MoySkladApiClient _api = MoySkladApiClient();
  final TextEditingController _phoneController = TextEditingController();
  String _channel = 'share';
  String? _organizationId;
  String _organizationName = '';
  List<Map<String, dynamic>> _organizations = [];
  String? _counterpartyId;
  String _counterpartyName = '';
  List<Map<String, dynamic>> _counterparties = [];
  String? _priceTypeId;
  String _priceTypeName = '';
  List<Map<String, dynamic>> _priceTypes = [];
  String? _productsStoreId;
  String _productsStoreName = '';
  String? _materialsStoreId;
  String _materialsStoreName = '';
  List<Map<String, dynamic>> _stores = [];
  String? _organizationLoadError;
  bool _loading = true;
  bool _saving = false;
  bool _notificationsEnabled = true;
  bool _mismatchNotificationsEnabled = true;
  int _firstReminderMinutes = 15;
  int _repeatReminderMinutes = 120;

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

  String _entityIdOf(Map<String, dynamic> entity) {
    final id = entity['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final meta = entity['meta'];
    if (meta is Map) {
      final href = meta['href']?.toString() ?? '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return '';
  }

  String _storeIdOf(Map<String, dynamic> store) {
    final id = store['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final meta = store['meta'];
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
    _load();
  }

  @override
  void dispose() {
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final notificationsEnabled = await _repository.loadSetting(
      'production_notifications_enabled',
    );
    final mismatchNotificationsEnabled =
        await _repository.loadSetting('production_notification_mismatch_enabled');
    final firstReminderMinutes = int.tryParse(
          await _repository.loadSetting(
                'production_notification_first_delay_minutes',
              ) ??
              '15',
        ) ??
        15;
    final repeatReminderMinutes = int.tryParse(
          await _repository.loadSetting(
                'production_notification_repeat_delay_minutes',
              ) ??
              '120',
        ) ??
        120;
    if (!widget.developerMode) {
      if (mounted) {
        setState(() {
          _notificationsEnabled = notificationsEnabled != 'false';
          _mismatchNotificationsEnabled = mismatchNotificationsEnabled != 'false';
          _firstReminderMinutes = firstReminderMinutes;
          _repeatReminderMinutes = repeatReminderMinutes;
          _loading = false;
        });
      }
      return;
    }
    final phone = await _repository.loadSetting(
      'production_workplace_report_phone',
    );
    final channel = await _repository.loadSetting(
      'production_workplace_report_channel',
    );
    final organizationId = await _repository.loadSetting(
      'production_workplace_default_organization_id',
    );
    final organizationName = await _repository.loadSetting(
      'production_workplace_default_organization_name',
    );
    final counterpartyId = await _repository.loadSetting(
      'production_workplace_default_counterparty_id',
    );
    final counterpartyName = await _repository.loadSetting(
      'production_workplace_default_counterparty_name',
    );
    final priceTypeId = await _repository.loadSetting(
      'production_workplace_default_price_type_id',
    );
    final priceTypeName = await _repository.loadSetting(
      'production_workplace_default_price_type_name',
    );
    final productsStoreId = await _repository.loadSetting(
      'production_workplace_default_products_store_id',
    );
    final productsStoreName = await _repository.loadSetting(
      'production_workplace_default_products_store_name',
    );
    final materialsStoreId = await _repository.loadSetting(
      'production_workplace_default_materials_store_id',
    );
    final materialsStoreName = await _repository.loadSetting(
      'production_workplace_default_materials_store_name',
    );
    List<Map<String, dynamic>> organizations = [];
    List<Map<String, dynamic>> stores = [];
    List<Map<String, dynamic>> counterparties = [];
    List<Map<String, dynamic>> priceTypes = [];
    String? organizationLoadError;
    try {
      if (await _api.isConfigured) {
        final values = await Future.wait([
          _api.getOrganizations(),
          _api.getStores(),
          _api.getCounterparties(),
          _api.getPriceTypes(),
        ]);
        organizations = (values[0] as List).cast<Map<String, dynamic>>();
        stores = (values[1] as List).cast<Map<String, dynamic>>();
        counterparties = (values[2] as List).cast<Map<String, dynamic>>();
        priceTypes = (values[3] as List).cast<Map<String, dynamic>>();
      } else {
        organizationLoadError = 'Сначала настрой токен МойСклад, чтобы загрузить организации и склады.';
      }
    } catch (error) {
      organizationLoadError = 'Не удалось загрузить организации и склады: $error';
    }
    if (!mounted) return;
    setState(() {
      _notificationsEnabled = notificationsEnabled != 'false';
      _mismatchNotificationsEnabled = mismatchNotificationsEnabled != 'false';
      _firstReminderMinutes = firstReminderMinutes;
      _repeatReminderMinutes = repeatReminderMinutes;
      _phoneController.text = phone ?? '';
      _channel = switch (channel) {
        'telegram' => 'telegram',
        'sms' => 'sms',
        _ => 'share',
      };
      _organizationId =
          organizationId == null || organizationId.trim().isEmpty
              ? null
              : organizationId;
      _organizationName = organizationName ?? '';
      _organizations = organizations;
      _counterpartyId = counterpartyId?.trim().isEmpty == true ? null : counterpartyId;
      _counterpartyName = counterpartyName ?? '';
      _counterparties = counterparties.where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _priceTypeId = priceTypeId?.trim().isEmpty == true ? null : priceTypeId;
      _priceTypeName = priceTypeName ?? '';
      _priceTypes = priceTypes.where((row) => row['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _productsStoreId = productsStoreId?.trim().isEmpty == true ? null : productsStoreId;
      _productsStoreName = productsStoreName ?? '';
      _materialsStoreId = materialsStoreId?.trim().isEmpty == true ? null : materialsStoreId;
      _materialsStoreName = materialsStoreName ?? '';
      _stores = stores.where((store) => store['archived'] != true).toList()
        ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      _organizationLoadError = organizationLoadError;
      _loading = false;
    });
  }

  Future<void> _saveNotificationSettings() async {
    setState(() => _saving = true);
    try {
      await _repository.saveSetting(
        'production_notifications_enabled',
        _notificationsEnabled ? 'true' : 'false',
      );
      await _repository.saveSetting(
        'production_notification_mismatch_enabled',
        _mismatchNotificationsEnabled ? 'true' : 'false',
      );
      await _repository.saveSetting(
        'production_notification_first_delay_minutes',
        _firstReminderMinutes.toString(),
      );
      await _repository.saveSetting(
        'production_notification_repeat_delay_minutes',
        _repeatReminderMinutes.toString(),
      );
      var remindersScheduled = true;
      try {
        await ProductionWorkplaceNotifications.instance.schedulePendingReminders(
          requestPermission: _notificationsEnabled,
        );
      } catch (_) {
        remindersScheduled = false;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            remindersScheduled
                ? 'Настройки уведомлений сохранены.'
                : 'Настройки сохранены, но напоминания пока не удалось запланировать.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить уведомления: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    if (!widget.developerMode) return;
    setState(() => _saving = true);
    try {
      await _repository.saveSetting(
        'production_workplace_report_phone',
        _phoneController.text.trim(),
      );
      await _repository.saveSetting(
        'production_workplace_report_channel',
        _channel,
      );
      final selected = _organizations.where(
        (organization) => _organizationIdOf(organization) == _organizationId,
      );
      final selectedName = selected.isNotEmpty
          ? selected.first['name']?.toString() ?? ''
          : _organizationName;
      await _repository.saveSetting(
        'production_workplace_default_organization_id',
        _organizationId ?? '',
      );
      await _repository.saveSetting(
        'production_workplace_default_organization_name',
        selectedName,
      );
      final selectedCounterparty = _counterparties.where(
        (item) => _entityIdOf(item) == _counterpartyId,
      );
      final counterpartyName = selectedCounterparty.isNotEmpty
          ? selectedCounterparty.first['name']?.toString() ?? ''
          : _counterpartyName;
      await _repository.saveSetting(
        'production_workplace_default_counterparty_id',
        _counterpartyId ?? '',
      );
      await _repository.saveSetting(
        'production_workplace_default_counterparty_name',
        counterpartyName,
      );
      final selectedPriceType = _priceTypes.where(
        (item) => _entityIdOf(item) == _priceTypeId,
      );
      final priceTypeName = selectedPriceType.isNotEmpty
          ? selectedPriceType.first['name']?.toString() ?? ''
          : _priceTypeName;
      await _repository.saveSetting(
        'production_workplace_default_price_type_id',
        _priceTypeId ?? '',
      );
      await _repository.saveSetting(
        'production_workplace_default_price_type_name',
        priceTypeName,
      );
      String selectedStoreName(List<Map<String, dynamic>> stores, String? id, String fallback) {
        for (final store in stores) {
          if (_storeIdOf(store) == id) return store['name']?.toString() ?? '';
        }
        return fallback;
      }
      final productsName = selectedStoreName(_stores, _productsStoreId, _productsStoreName);
      final materialsName = selectedStoreName(_stores, _materialsStoreId, _materialsStoreName);
      await _repository.saveSetting(
        'production_workplace_default_products_store_id',
        _productsStoreId ?? '',
      );
      await _repository.saveSetting(
        'production_workplace_default_products_store_name',
        productsName,
      );
      await _repository.saveSetting(
        'production_workplace_default_materials_store_id',
        _materialsStoreId ?? '',
      );
      await _repository.saveSetting(
        'production_workplace_default_materials_store_name',
        materialsName,
      );
      if (!mounted) return;
      setState(() {
        _organizationName = selectedName;
        _counterpartyName = counterpartyName;
        _priceTypeName = priceTypeName;
        _productsStoreName = productsName;
        _materialsStoreName = materialsName;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Настройки рабочего места сохранены.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить настройки: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }


  final ProductionConfigurationTransfer _configurationTransfer =
      ProductionConfigurationTransfer();

  Future<void> _exportDatabaseBackup() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final bytes = await _databaseBackup.createBackupBytes();
      final date = DateTime.now();
      final stamp = '${date.year}${date.month.toString().padLeft(2, '0')}${date.day.toString().padLeft(2, '0')}_${date.hour.toString().padLeft(2, '0')}${date.minute.toString().padLeft(2, '0')}';
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить резервную копию базы данных',
        fileName: 'confectioner_backup_$stamp.db',
        type: FileType.custom,
        allowedExtensions: ['db'],
        bytes: bytes,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Резервная копия создана (${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} МБ).',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось создать резервную копию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _importDatabaseBackup() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['db'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null || bytes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось прочитать файл резервной копии.'),
          ),
        );
        return;
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Восстановить резервную копию?'),
          content: const Text(
            'Текущая локальная история, списки, отчёты и настройки будут заменены данными из файла. Токен МойСклад хранится отдельно и не изменится. Если синхронизация или удаление записи выполняется сейчас, восстановление будет отклонено.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Восстановить'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      await _databaseBackup.restoreBackupBytes(bytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Резервная копия восстановлена. Перезапусти рабочее место для обновления открытых экранов.',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось восстановить резервную копию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }


  Future<void> _exportConfiguration() async {
    if (!widget.developerMode || _saving) return;
    setState(() => _saving = true);
    try {
      final data = await _configurationTransfer.createExport();
      final bytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
      );
      final date = DateTime.now();
      final stamp = '${date.year}${date.month.toString().padLeft(2, '0')}${date.day.toString().padLeft(2, '0')}';
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить конфигурацию рабочего места',
        fileName: 'confectioner_config_$stamp.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Экспорт готов: ${data['summary']['templates']} списков и '
            '${data['summary']['settings']} настроек.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось экспортировать настройки: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _importConfiguration() async {
    if (!widget.developerMode || _saving) return;
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null) {
        throw const FormatException('Не удалось прочитать выбранный файл.');
      }
      final data = _configurationTransfer.validateImport(utf8.decode(bytes));
      final templates = data['templates'] as List;
      final settings = data['settings'] as Map;
      final itemCount = templates.fold<int>(
        0,
        (total, template) =>
            total + ((template as Map)['items'] as List).length,
      );
      final exportedAt = DateTime.tryParse(data['exportedAt']?.toString() ?? '');
      final dateLabel = exportedAt == null
          ? 'дата неизвестна'
          : '${exportedAt.toLocal().day.toString().padLeft(2, '0')}.${exportedAt.toLocal().month.toString().padLeft(2, '0')}.${exportedAt.toLocal().year}';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Заменить рабочую конфигурацию?'),
          content: Text(
            'Файл от $dateLabel содержит:\n'
            '• ${templates.length} списков и $itemCount позиций\n'
            '• ${settings.length} настроек и связей\n\n'
            'Текущие сохранённые списки и общие настройки будут заменены. '
            'История календаря, профиль сотрудника, токен МойСклад и '
            'настройки уведомлений на этом телефоне останутся без изменений.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Заменить конфигурацию'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _saving = true);
      await _configurationTransfer.importConfiguration(data);
      if (!mounted) return;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Рабочая конфигурация успешно импортирована.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось импортировать конфигурацию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final organizationExists = _organizationId != null &&
        _organizations.any(
          (organization) =>
              _organizationIdOf(organization) == _organizationId,
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Настройки рабочего места')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(18),
              children: [
                AnimatedBuilder(
                  animation: widget.themeController,
                  builder: (context, _) {
                    final controller = widget.themeController;
                    final dark = controller.darkMode ?? false;
                    final accent = controller.accentColor ??
                        Theme.of(context).colorScheme.primary;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Внешний вид приложения',
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Настройки сохраняются на этом телефоне и применяются сразу.',
                        ),
                        const SizedBox(height: 12),
                        Card(
                          child: SwitchListTile(
                            secondary: Icon(dark ? Icons.dark_mode : Icons.light_mode),
                            title: const Text('Тёмная тема'),
                            subtitle: Text(dark ? 'Включена' : 'Выключена'),
                            value: dark,
                            onChanged: controller.setDarkMode,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Акцентный цвет',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Выбери цвет кнопок, выделений и основных элементов.',
                                ),
                                const SizedBox(height: 12),
                                Center(
                                  child: HueColorWheel(
                                    color: accent,
                                    onChanged: controller.setAccentColor,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 13,
                                      backgroundColor: accent,
                                    ),
                                    const SizedBox(width: 10),
                                    Text('#${accent.toARGB32().toRadixString(16).substring(2).toUpperCase()}'),
                                    const Spacer(),
                                    TextButton(
                                      onPressed: controller.resetAccentColor,
                                      child: const Text('Сбросить'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    );
                  },
                ),
                Text(
                  'Уведомления о синхронизации',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Напоминать о неотправленных работах'),
                          subtitle: const Text('В уведомлении будет кнопка синхронизации с МойСклад.'),
                          value: _notificationsEnabled,
                          onChanged: (value) => setState(
                            () => _notificationsEnabled = value,
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Уведомлять о расхождениях с МойСклад'),
                          value: _mismatchNotificationsEnabled,
                          onChanged: _notificationsEnabled
                              ? (value) => setState(
                                    () => _mismatchNotificationsEnabled = value,
                                  )
                              : null,
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<int>(
                          initialValue: _firstReminderMinutes,
                          decoration: const InputDecoration(
                            labelText: 'Первое напоминание',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(value: 5, child: Text('Через 5 минут')),
                            DropdownMenuItem(value: 15, child: Text('Через 15 минут')),
                            DropdownMenuItem(value: 30, child: Text('Через 30 минут')),
                            DropdownMenuItem(value: 60, child: Text('Через 1 час')),
                          ],
                          onChanged: _notificationsEnabled
                              ? (value) {
                                  if (value != null) {
                                    setState(() => _firstReminderMinutes = value);
                                  }
                                }
                              : null,
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          initialValue: _repeatReminderMinutes,
                          decoration: const InputDecoration(
                            labelText: 'Повторное напоминание',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(value: 60, child: Text('Через 1 час')),
                            DropdownMenuItem(value: 120, child: Text('Через 2 часа')),
                            DropdownMenuItem(value: 360, child: Text('Через 6 часов')),
                            DropdownMenuItem(value: 0, child: Text('Не повторять')),
                          ],
                          onChanged: _notificationsEnabled
                              ? (value) {
                                  if (value != null) {
                                    setState(() => _repeatReminderMinutes = value);
                                  }
                                }
                              : null,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _saving ? null : _saveNotificationSettings,
                            icon: const Icon(Icons.notifications_active_outlined),
                            label: const Text('Сохранить настройки уведомлений'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Резервная копия данных',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Сохранить полную копию локальной базы: историю производства, списки, настройки и статусы синхронизации. Токен МойСклад хранится отдельно и в файл не включается.',
                ),
                const SizedBox(height: 10),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.backup_outlined),
                        title: const Text('Создать резервную копию базы'),
                        subtitle: const Text('Согласованный снимок SQLite в формате DB'),
                        enabled: !_saving,
                        onTap: _saving ? null : _exportDatabaseBackup,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.restore_page_outlined),
                        title: const Text('Восстановить из резервной копии'),
                        subtitle: const Text('Заменить локальные данные из файла DB'),
                        enabled: !_saving,
                        onTap: _saving ? null : _importDatabaseBackup,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                if (widget.developerMode) ...[
                Text(
                  'Перенос конфигурации на другие телефоны',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Экспортируй готовые списки, избранное, связи и рабочие настройки на главный телефон, затем импортируй файл на остальных устройствах. История, профиль сотрудника и токен МойСклад не переносятся.',
                ),
                const SizedBox(height: 10),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.file_upload_outlined),
                        title: const Text('Экспорт конфигурации'),
                        subtitle: const Text('Сохранить общий файл в формате JSON'),
                        enabled: !_saving,
                        onTap: _saving ? null : _exportConfiguration,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.file_download_outlined),
                        title: const Text('Импорт конфигурации'),
                        subtitle: const Text('Заменить списки и рабочие настройки из файла'),
                        enabled: !_saving,
                        onTap: _saving ? null : _importConfiguration,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.cloud_sync_outlined),
                    title: const Text('Подключение МойСклад'),
                    subtitle: const Text('Настроить токен и проверить подключение'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const MoySkladSettingsPage(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Отчёт главному кондитеру',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Отчёт всегда сначала показывается на экране. После подтверждения откроется выбранное приложение или системное меню «Поделиться». Автоматической отправки не будет.',
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Номер для отчёта',
                    hintText: '+7 900 000-00-00',
                    prefixIcon: Icon(Icons.phone_outlined),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _channel,
                  decoration: const InputDecoration(
                    labelText: 'Как передавать отчёт',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'share',
                      child: Text('Системное меню «Поделиться»'),
                    ),
                    DropdownMenuItem(
                      value: 'telegram',
                      child: Text('Telegram'),
                    ),
                    DropdownMenuItem(value: 'sms', child: Text('SMS')),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _channel = value);
                  },
                ),
                const SizedBox(height: 24),
                Text(
                  'Организация по умолчанию',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Будет автоматически указываться в документах по всем техкартам. Ручной выбор организации в каждой техкарте не потребуется.',
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _organizationId != null &&
                          !organizationExists &&
                          _organizationId!.isNotEmpty
                      ? _organizationId
                      : _organizationId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Организация по умолчанию',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.business_outlined),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбрана'),
                    ),
                    if (_organizationId != null && !organizationExists)
                      DropdownMenuItem<String?>(
                        value: _organizationId,
                        child: Text(
                          _organizationName.isEmpty
                              ? 'Сохранённая организация'
                              : _organizationName,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    for (final organization in _organizations)
                      if (_organizationIdOf(organization).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: _organizationIdOf(organization),
                          child: Text(
                            organization['name']?.toString() ??
                                'Без названия',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                  onChanged: (value) =>
                      setState(() => _organizationId = value),
                ),
                const SizedBox(height: 18),
                Text(
                  'Контрагент по умолчанию',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String?>(
                  initialValue: _counterpartyId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Контрагент по умолчанию',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    if (_counterpartyId != null &&
                        !_counterparties.any((item) => _entityIdOf(item) == _counterpartyId))
                      DropdownMenuItem<String?>(
                        value: _counterpartyId,
                        child: Text(_counterpartyName.isEmpty ? 'Сохранённый контрагент' : _counterpartyName),
                      ),
                    for (final item in _counterparties)
                      if (_entityIdOf(item).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: _entityIdOf(item),
                          child: Text(item['name']?.toString() ?? 'Без названия', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => setState(() => _counterpartyId = value),
                ),
                const SizedBox(height: 18),
                Text(
                  'Прайс по умолчанию',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String?>(
                  initialValue: _priceTypeId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Тип цены',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.sell_outlined),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    if (_priceTypeId != null &&
                        !_priceTypes.any((item) => _entityIdOf(item) == _priceTypeId))
                      DropdownMenuItem<String?>(
                        value: _priceTypeId,
                        child: Text(_priceTypeName.isEmpty ? 'Сохранённый прайс' : _priceTypeName),
                      ),
                    for (final item in _priceTypes)
                      if (_entityIdOf(item).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: _entityIdOf(item),
                          child: Text(item['name']?.toString() ?? 'Без названия', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => setState(() => _priceTypeId = value),
                ),
                const SizedBox(height: 24),
                Text(
                  'Склады по умолчанию для рабочего места кондитера',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Эти склады будут использоваться для новых списаний, производства и переработки, если у конкретной техкарты не задан свой склад.',
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _productsStoreId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Склад продукции по умолчанию',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.inventory_2_outlined),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    if (_productsStoreId != null &&
                        !_stores.any((store) => _storeIdOf(store) == _productsStoreId))
                      DropdownMenuItem<String?>(
                        value: _productsStoreId,
                        child: Text(_productsStoreName.isEmpty ? 'Сохранённый склад' : _productsStoreName),
                      ),
                    for (final store in _stores)
                      if (_storeIdOf(store).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: _storeIdOf(store),
                          child: Text(store['name']?.toString() ?? 'Склад', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => setState(() => _productsStoreId = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _materialsStoreId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Склад материалов',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.warehouse_outlined),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    if (_materialsStoreId != null &&
                        !_stores.any((store) => _storeIdOf(store) == _materialsStoreId))
                      DropdownMenuItem<String?>(
                        value: _materialsStoreId,
                        child: Text(_materialsStoreName.isEmpty ? 'Сохранённый склад' : _materialsStoreName),
                      ),
                    for (final store in _stores)
                      if (_storeIdOf(store).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: _storeIdOf(store),
                          child: Text(store['name']?.toString() ?? 'Склад', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => setState(() => _materialsStoreId = value),
                ),
                if (_organizationLoadError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _organizationLoadError!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Загрузить организации повторно'),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _channel == 'sms'
                                ? 'SMS откроет приложение сообщений с подготовленным текстом. Отправить его нужно вручную.'
                                : _channel == 'telegram'
                                    ? 'Попробуем открыть чат Telegram по номеру. Если это не получится, откроется стандартная передача текста.'
                                    : 'Откроется системный выбор приложения: Telegram, SMS и другие доступные варианты.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(_saving ? 'Сохранение…' : 'Сохранить настройки'),
                ),
                ],
              ],
            ),
    );
  }
}
