import 'package:material_ui/material_ui.dart';

import '../moysklad/moysklad_settings_page.dart';
import 'production_settings_entity_identity.dart';

class ProductionSettingsDefaultsSection extends StatelessWidget {
  const ProductionSettingsDefaultsSection({
    super.key,
    required this.busy,
    required this.phoneController,
    required this.channel,
    required this.organizationId,
    required this.organizationName,
    required this.organizations,
    required this.counterpartyId,
    required this.counterpartyName,
    required this.counterparties,
    required this.priceTypeId,
    required this.priceTypeName,
    required this.priceTypes,
    required this.productsStoreId,
    required this.productsStoreName,
    required this.materialsStoreId,
    required this.materialsStoreName,
    required this.stores,
    required this.organizationLoadError,
    required this.onExportConfiguration,
    required this.onImportConfiguration,
    required this.onChannelChanged,
    required this.onOrganizationChanged,
    required this.onCounterpartyChanged,
    required this.onPriceTypeChanged,
    required this.onProductsStoreChanged,
    required this.onMaterialsStoreChanged,
    required this.onReload,
    required this.onSave,
  });

  final bool busy;
  final TextEditingController phoneController;
  final String channel;
  final String? organizationId;
  final String organizationName;
  final List<Map<String, dynamic>> organizations;
  final String? counterpartyId;
  final String counterpartyName;
  final List<Map<String, dynamic>> counterparties;
  final String? priceTypeId;
  final String priceTypeName;
  final List<Map<String, dynamic>> priceTypes;
  final String? productsStoreId;
  final String productsStoreName;
  final String? materialsStoreId;
  final String materialsStoreName;
  final List<Map<String, dynamic>> stores;
  final String? organizationLoadError;
  final VoidCallback onExportConfiguration;
  final VoidCallback onImportConfiguration;
  final ValueChanged<String> onChannelChanged;
  final ValueChanged<String?> onOrganizationChanged;
  final ValueChanged<String?> onCounterpartyChanged;
  final ValueChanged<String?> onPriceTypeChanged;
  final ValueChanged<String?> onProductsStoreChanged;
  final ValueChanged<String?> onMaterialsStoreChanged;
  final VoidCallback onReload;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final organizationExists = organizationId != null &&
        organizations.any(
          (organization) =>
              ProductionSettingsEntityIdentity.organizationId(organization) == organizationId,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
                        enabled: !busy,
                        onTap: busy ? null : onExportConfiguration,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.file_download_outlined),
                        title: const Text('Импорт конфигурации'),
                        subtitle: const Text('Заменить списки и рабочие настройки из файла'),
                        enabled: !busy,
                        onTap: busy ? null : onImportConfiguration,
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
                  controller: phoneController,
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
                  initialValue: channel,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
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
                    if (value != null) onChannelChanged(value);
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
                  initialValue: organizationId != null &&
                          !organizationExists &&
                          organizationId!.isNotEmpty
                      ? organizationId
                      : organizationId,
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
                    if (organizationId != null && !organizationExists)
                      DropdownMenuItem<String?>(
                        value: organizationId,
                        child: Text(
                          organizationName.isEmpty
                              ? 'Сохранённая организация'
                              : organizationName,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    for (final organization in organizations)
                      if (ProductionSettingsEntityIdentity.organizationId(organization).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: ProductionSettingsEntityIdentity.organizationId(organization),
                          child: Text(
                            organization['name']?.toString() ??
                                'Без названия',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                  onChanged: (value) =>
                      onOrganizationChanged(value),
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
                  initialValue: counterpartyId,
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
                    if (counterpartyId != null &&
                        !counterparties.any((item) => ProductionSettingsEntityIdentity.entityId(item) == counterpartyId))
                      DropdownMenuItem<String?>(
                        value: counterpartyId,
                        child: Text(counterpartyName.isEmpty ? 'Сохранённый контрагент' : counterpartyName),
                      ),
                    for (final item in counterparties)
                      if (ProductionSettingsEntityIdentity.entityId(item).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: ProductionSettingsEntityIdentity.entityId(item),
                          child: Text(item['name']?.toString() ?? 'Без названия', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => onCounterpartyChanged(value),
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
                  initialValue: priceTypeId,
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
                    if (priceTypeId != null &&
                        !priceTypes.any((item) => ProductionSettingsEntityIdentity.entityId(item) == priceTypeId))
                      DropdownMenuItem<String?>(
                        value: priceTypeId,
                        child: Text(priceTypeName.isEmpty ? 'Сохранённый прайс' : priceTypeName),
                      ),
                    for (final item in priceTypes)
                      if (ProductionSettingsEntityIdentity.entityId(item).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: ProductionSettingsEntityIdentity.entityId(item),
                          child: Text(item['name']?.toString() ?? 'Без названия', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => onPriceTypeChanged(value),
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
                  initialValue: productsStoreId,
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
                    if (productsStoreId != null &&
                        !stores.any((store) => ProductionSettingsEntityIdentity.storeId(store) == productsStoreId))
                      DropdownMenuItem<String?>(
                        value: productsStoreId,
                        child: Text(productsStoreName.isEmpty ? 'Сохранённый склад' : productsStoreName),
                      ),
                    for (final store in stores)
                      if (ProductionSettingsEntityIdentity.storeId(store).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: ProductionSettingsEntityIdentity.storeId(store),
                          child: Text(store['name']?.toString() ?? 'Склад', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => onProductsStoreChanged(value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: materialsStoreId,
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
                    if (materialsStoreId != null &&
                        !stores.any((store) => ProductionSettingsEntityIdentity.storeId(store) == materialsStoreId))
                      DropdownMenuItem<String?>(
                        value: materialsStoreId,
                        child: Text(materialsStoreName.isEmpty ? 'Сохранённый склад' : materialsStoreName),
                      ),
                    for (final store in stores)
                      if (ProductionSettingsEntityIdentity.storeId(store).isNotEmpty)
                        DropdownMenuItem<String?>(
                          value: ProductionSettingsEntityIdentity.storeId(store),
                          child: Text(store['name']?.toString() ?? 'Склад', overflow: TextOverflow.ellipsis),
                        ),
                  ],
                  onChanged: (value) => onMaterialsStoreChanged(value),
                ),
                if (organizationLoadError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    organizationLoadError!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: onReload,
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
                            channel == 'sms'
                                ? 'SMS откроет приложение сообщений с подготовленным текстом. Отправить его нужно вручную.'
                                : channel == 'telegram'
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
                  onPressed: busy ? null : onSave,
                  icon: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(busy ? 'Сохранение…' : 'Сохранить настройки'),
                ),
      ],
    );
  }
}
