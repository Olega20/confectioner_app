import 'package:material_ui/material_ui.dart';

import '../../app_theme.dart';
import 'production_settings_backup_section.dart';
import 'production_settings_entity_identity.dart';
import 'production_settings_notifications_section.dart';
import 'production_settings_appearance_section.dart';
import 'production_settings_defaults_section.dart';
import 'production_remote_journal_diagnostics_page.dart';

import '../moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';
import 'production_workplace_settings_service.dart';
import 'production_workplace_notifications.dart';
import 'production_settings_file_transfer_service.dart';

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
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  late final ProductionWorkplaceSettingsService _settingsService =
      ProductionWorkplaceSettingsService(repository: _repository);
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
  bool _showProductionLists = true;
  bool _showProcessing = true;
  bool _showTakeProduct = true;
  bool _showWriteoff = true;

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
    final storedSettings = await _settingsService.loadSettings(const [
      'production_notifications_enabled',
      'production_notification_mismatch_enabled',
      'production_notification_first_delay_minutes',
      'production_notification_repeat_delay_minutes',
      'production_menu_show_lists',
      'production_menu_show_processing',
      'production_menu_show_take_product',
      'production_menu_show_writeoff',
      'production_workplace_report_phone',
      'production_workplace_report_channel',
      'production_workplace_default_organization_id',
      'production_workplace_default_organization_name',
      'production_workplace_default_counterparty_id',
      'production_workplace_default_counterparty_name',
      'production_workplace_default_price_type_id',
      'production_workplace_default_price_type_name',
      'production_workplace_default_products_store_id',
      'production_workplace_default_products_store_name',
      'production_workplace_default_materials_store_id',
      'production_workplace_default_materials_store_name',
    ]);
    final notificationsEnabled = storedSettings['production_notifications_enabled'];
    final mismatchNotificationsEnabled =
        storedSettings['production_notification_mismatch_enabled'];
    final firstReminderMinutes = int.tryParse(
          storedSettings['production_notification_first_delay_minutes'] ?? '15',
        ) ??
        15;
    final repeatReminderMinutes = int.tryParse(
          storedSettings['production_notification_repeat_delay_minutes'] ?? '120',
        ) ??
        120;
    if (!widget.developerMode) {
      if (mounted) {
        setState(() {
          _notificationsEnabled = notificationsEnabled != 'false';
          _mismatchNotificationsEnabled = mismatchNotificationsEnabled != 'false';
          _firstReminderMinutes = firstReminderMinutes;
          _repeatReminderMinutes = repeatReminderMinutes;
          _showProductionLists = storedSettings['production_menu_show_lists'] != 'false';
          _showProcessing = storedSettings['production_menu_show_processing'] != 'false';
          _showTakeProduct = storedSettings['production_menu_show_take_product'] != 'false';
          _showWriteoff = storedSettings['production_menu_show_writeoff'] != 'false';
          _loading = false;
        });
      }
      return;
    }
    final phone = storedSettings['production_workplace_report_phone'];
    final channel = storedSettings['production_workplace_report_channel'];
    final organizationId =
        storedSettings['production_workplace_default_organization_id'];
    final organizationName =
        storedSettings['production_workplace_default_organization_name'];
    final counterpartyId =
        storedSettings['production_workplace_default_counterparty_id'];
    final counterpartyName =
        storedSettings['production_workplace_default_counterparty_name'];
    final priceTypeId =
        storedSettings['production_workplace_default_price_type_id'];
    final priceTypeName =
        storedSettings['production_workplace_default_price_type_name'];
    final productsStoreId =
        storedSettings['production_workplace_default_products_store_id'];
    final productsStoreName =
        storedSettings['production_workplace_default_products_store_name'];
    final materialsStoreId =
        storedSettings['production_workplace_default_materials_store_id'];
    final materialsStoreName =
        storedSettings['production_workplace_default_materials_store_name'];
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
      _showProductionLists = storedSettings['production_menu_show_lists'] != 'false';
      _showProcessing = storedSettings['production_menu_show_processing'] != 'false';
      _showTakeProduct = storedSettings['production_menu_show_take_product'] != 'false';
      _showWriteoff = storedSettings['production_menu_show_writeoff'] != 'false';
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

  Future<void> _saveMenuVisibility(String key, bool value) async {
    try {
      await _settingsService.saveSettings({key: value.toString()});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить отображение меню: $error')),
      );
      await _load();
    }
  }

  Future<void> _saveNotificationSettings() async {
    setState(() => _saving = true);
    try {
      await _settingsService.saveSettings({
        'production_notifications_enabled': _notificationsEnabled ? 'true' : 'false',
        'production_notification_mismatch_enabled':
            _mismatchNotificationsEnabled ? 'true' : 'false',
        'production_notification_first_delay_minutes':
            _firstReminderMinutes.toString(),
        'production_notification_repeat_delay_minutes':
            _repeatReminderMinutes.toString(),
      });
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
    if (!widget.developerMode || _saving) return;
    setState(() => _saving = true);
    try {
      final selectedOrganization = _organizations.where(
        (organization) =>
            ProductionSettingsEntityIdentity.organizationId(organization) ==
            _organizationId,
      );
      final selectedOrganizationName = selectedOrganization.isNotEmpty
          ? selectedOrganization.first['name']?.toString() ?? ''
          : _organizationName;

      final selectedCounterparty = _counterparties.where(
        (item) =>
            ProductionSettingsEntityIdentity.entityId(item) == _counterpartyId,
      );
      final selectedCounterpartyName = selectedCounterparty.isNotEmpty
          ? selectedCounterparty.first['name']?.toString() ?? ''
          : _counterpartyName;

      final selectedPriceType = _priceTypes.where(
        (item) =>
            ProductionSettingsEntityIdentity.entityId(item) == _priceTypeId,
      );
      final selectedPriceTypeName = selectedPriceType.isNotEmpty
          ? selectedPriceType.first['name']?.toString() ?? ''
          : _priceTypeName;

      String selectedStoreName(
        List<Map<String, dynamic>> stores,
        String? id,
        String fallback,
      ) {
        for (final store in stores) {
          if (ProductionSettingsEntityIdentity.storeId(store) == id) {
            return store['name']?.toString() ?? '';
          }
        }
        return fallback;
      }

      final productsName =
          selectedStoreName(_stores, _productsStoreId, _productsStoreName);
      final materialsName =
          selectedStoreName(_stores, _materialsStoreId, _materialsStoreName);

      await _settingsService.saveSettings({
        'production_workplace_report_phone': _phoneController.text.trim(),
        'production_workplace_report_channel': _channel,
        'production_workplace_default_organization_id': _organizationId ?? '',
        'production_workplace_default_organization_name':
            selectedOrganizationName,
        'production_workplace_default_counterparty_id': _counterpartyId ?? '',
        'production_workplace_default_counterparty_name':
            selectedCounterpartyName,
        'production_workplace_default_price_type_id': _priceTypeId ?? '',
        'production_workplace_default_price_type_name': selectedPriceTypeName,
        'production_workplace_default_products_store_id':
            _productsStoreId ?? '',
        'production_workplace_default_products_store_name': productsName,
        'production_workplace_default_materials_store_id':
            _materialsStoreId ?? '',
        'production_workplace_default_materials_store_name': materialsName,
      });

      if (!mounted) return;
      setState(() {
        _organizationName = selectedOrganizationName;
        _counterpartyName = selectedCounterpartyName;
        _priceTypeName = selectedPriceTypeName;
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


  final ProductionSettingsFileTransferService _fileTransfer =
      ProductionSettingsFileTransferService();

  Future<void> _exportDatabaseBackup() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final byteCount = await _fileTransfer.exportDatabaseBackup();
      if (!mounted || byteCount == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Резервная копия создана '
            '(${(byteCount / (1024 * 1024)).toStringAsFixed(1)} МБ).',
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
      final backupFile = await _fileTransfer.pickDatabaseBackup();
      if (backupFile == null || !mounted) return;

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

      await _fileTransfer.restoreDatabaseBackup(backupFile);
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
      final data = await _fileTransfer.exportConfiguration();
      if (!mounted || data == null) return;
      final summary = data['summary'] as Map;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Экспорт готов: ${summary['templates']} списков и '
            '${summary['settings']} настроек.',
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
      final data = await _fileTransfer.pickConfiguration();
      if (data == null || !mounted) return;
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
      await _fileTransfer.importConfiguration(data);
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

  Future<void> _clearAllLocalWorkRecords() async {
    if (_saving) return;

    if (ProductionWorkplaceSyncService.isAnySyncInProgress) {
      final cancelConfirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Отправка выполняется'),
          content: const Text(
            'Сейчас выполняется отправка в МойСклад. '
            'Если продолжить, приложение остановит дальнейшие действия '
            'после завершения текущего запроса и дождётся освобождения блокировок. '
            'Уже принятый МойСкладом запрос отменить задним числом нельзя.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Не отменять'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Отменить отправку'),
            ),
          ],
        ),
      );
      if (cancelConfirmed != true || !mounted) return;

      setState(() => _saving = true);
      try {
        await ProductionWorkplaceSyncService.cancelActiveSyncAndWait();
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось остановить отправку: $error')),
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Вы уверены?'),
        content: const Text(
          'Все локальные записи календаря, их позиции и отчёты будут '
          'безвозвратно удалены с этого устройства.\n\n'
          'Документы, уже созданные в МойСклад, останутся нетронутыми: '
          'приложение не будет отправлять туда запросы на удаление.\n\n'
          'Шаблоны, настройки и журнал API сохранятся.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить все локальные работы'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    try {
      // Close the race where a send started while the confirmation dialog
      // was open. Never delete records underneath a live sync operation.
      if (ProductionWorkplaceSyncService.isAnySyncInProgress) {
        await ProductionWorkplaceSyncService.cancelActiveSyncAndWait();
      }
      final deletedCount = await _repository.clearAllLocalWorkRecords();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Удалено локальных записей: $deletedCount. '
            'Документы МойСклад не изменялись.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось очистить локальные работы: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки рабочего места')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.receipt_long_outlined),
                    title: const Text('Локальный журнал операций'),
                    subtitle: const Text('Незавершённые операции, ошибки и повтор восстановления'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _saving
                        ? null
                        : () => Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(
                                builder: (_) => const ProductionRemoteJournalDiagnosticsPage(),
                              ),
                            ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Icon(
                      Icons.delete_forever_outlined,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: const Text('Очистить все работы'),
                    subtitle: const Text(
                      'Временная функция. Удаляет только локальные записи календаря. '
                      'Документы МойСклад не затрагиваются.',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    enabled: !_saving,
                    onTap: _saving ? null : _clearAllLocalWorkRecords,
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                        child: Text(
                          'Отображаемые пункты меню',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: Text(
                          'Календарь и отправка работ доступны всегда. Здесь можно скрыть ненужные рабочие разделы.',
                        ),
                      ),
                      SwitchListTile(
                        title: const Text('Списки производства'),
                        value: _showProductionLists,
                        onChanged: _saving ? null : (value) {
                          setState(() => _showProductionLists = value);
                          _saveMenuVisibility('production_menu_show_lists', value);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Переработка'),
                        value: _showProcessing,
                        onChanged: _saving ? null : (value) {
                          setState(() => _showProcessing = value);
                          _saveMenuVisibility('production_menu_show_processing', value);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Взял товар'),
                        value: _showTakeProduct,
                        onChanged: _saving ? null : (value) {
                          setState(() => _showTakeProduct = value);
                          _saveMenuVisibility('production_menu_show_take_product', value);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Списания'),
                        value: _showWriteoff,
                        onChanged: _saving ? null : (value) {
                          setState(() => _showWriteoff = value);
                          _saveMenuVisibility('production_menu_show_writeoff', value);
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                ProductionSettingsAppearanceSection(
                  themeController: widget.themeController,
                ),
                ProductionSettingsNotificationsSection(
                  enabled: _notificationsEnabled,
                  mismatchEnabled: _mismatchNotificationsEnabled,
                  firstReminderMinutes: _firstReminderMinutes,
                  repeatReminderMinutes: _repeatReminderMinutes,
                  busy: _saving,
                  onEnabledChanged: (value) =>
                      setState(() => _notificationsEnabled = value),
                  onMismatchChanged: (value) =>
                      setState(() => _mismatchNotificationsEnabled = value),
                  onFirstReminderChanged: (value) =>
                      setState(() => _firstReminderMinutes = value),
                  onRepeatReminderChanged: (value) =>
                      setState(() => _repeatReminderMinutes = value),
                  onSave: _saveNotificationSettings,
                ),
                const SizedBox(height: 20),
                ProductionSettingsBackupSection(
                  busy: _saving,
                  onExport: _exportDatabaseBackup,
                  onImport: _importDatabaseBackup,
                ),
                const SizedBox(height: 20),
                if (widget.developerMode)
                  ProductionSettingsDefaultsSection(
                    busy: _saving,
                    phoneController: _phoneController,
                    channel: _channel,
                    organizationId: _organizationId,
                    organizationName: _organizationName,
                    organizations: _organizations,
                    counterpartyId: _counterpartyId,
                    counterpartyName: _counterpartyName,
                    counterparties: _counterparties,
                    priceTypeId: _priceTypeId,
                    priceTypeName: _priceTypeName,
                    priceTypes: _priceTypes,
                    productsStoreId: _productsStoreId,
                    productsStoreName: _productsStoreName,
                    materialsStoreId: _materialsStoreId,
                    materialsStoreName: _materialsStoreName,
                    stores: _stores,
                    organizationLoadError: _organizationLoadError,
                    onExportConfiguration: _exportConfiguration,
                    onImportConfiguration: _importConfiguration,
                    onChannelChanged: (value) => setState(() => _channel = value),
                    onOrganizationChanged: (value) => setState(() => _organizationId = value),
                    onCounterpartyChanged: (value) => setState(() => _counterpartyId = value),
                    onPriceTypeChanged: (value) => setState(() => _priceTypeId = value),
                    onProductsStoreChanged: (value) => setState(() => _productsStoreId = value),
                    onMaterialsStoreChanged: (value) => setState(() => _materialsStoreId = value),
                    onReload: _load,
                    onSave: _save,
                  ),
              ],
            ),
    );
  }
}
