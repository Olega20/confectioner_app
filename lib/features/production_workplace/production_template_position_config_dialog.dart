import 'package:material_ui/material_ui.dart';

class ProductionTemplatePositionConfigDialog {
  static Future<Map<String, dynamic>?> show({
    required BuildContext context,
    required String itemName,
    required Map<String, dynamic> config,
    required List<Map<String, dynamic>> organizations,
    required List<Map<String, dynamic>> stores,
    required bool isProcessing,
    required bool isWriteoff,
    required String defaultOrganizationId,
  }) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PositionConfigDialog(
        itemName: itemName,
        config: config,
        organizations: organizations,
        stores: stores,
        isProcessing: isProcessing,
        isWriteoff: isWriteoff,
        defaultOrganizationId: defaultOrganizationId,
      ),
    );
  }
}

class _PositionConfigDialog extends StatefulWidget {
  const _PositionConfigDialog({
    required this.itemName,
    required this.config,
    required this.organizations,
    required this.stores,
    required this.isProcessing,
    required this.isWriteoff,
    required this.defaultOrganizationId,
  });

  final String itemName;
  final Map<String, dynamic> config;
  final List<Map<String, dynamic>> organizations;
  final List<Map<String, dynamic>> stores;
  final bool isProcessing;
  final bool isWriteoff;
  final String defaultOrganizationId;

  @override
  State<_PositionConfigDialog> createState() => _PositionConfigDialogState();
}

class _PositionConfigDialogState extends State<_PositionConfigDialog> {
  late final TextEditingController _multiplier;
  late final TextEditingController _entry;
  late final TextEditingController _output;
  late final TextEditingController _defaultQuantity;
  String? _organization;
  String? _productsStore;
  String? _materialsStore;
  late bool _needsMoySklad;

  @override
  void initState() {
    super.initState();
    final config = widget.config;
    _multiplier = TextEditingController(
      text: (config['piecesPerWhole'] ?? 1).toString(),
    );
    _entry = TextEditingController(
      text: config['entryUnit']?.toString() ?? 'шт',
    );
    _output = TextEditingController(
      text: config['outputUnit']?.toString() ?? 'шт',
    );
    _defaultQuantity = TextEditingController(
      text: (config['defaultQuantity'] ?? 0).toString(),
    );
    _organization = config['organizationId']?.toString();
    if (_organization == null || _organization!.isEmpty) {
      _organization = widget.defaultOrganizationId.isNotEmpty
          ? widget.defaultOrganizationId
          : null;
    }
    _productsStore = _nonEmpty(config['productsStoreId']);
    _materialsStore = _nonEmpty(config['materialsStoreId']);
    _needsMoySklad = config['needsMoySklad'] != false;
  }

  String? _nonEmpty(Object? value) {
    final text = value?.toString();
    return text == null || text.isEmpty ? null : text;
  }

  String _id(Map<String, dynamic> row) {
    final value = row['id']?.toString();
    if (value != null && value.isNotEmpty) return value;
    final meta = row['meta'];
    if (meta is Map) {
      final parts = (meta['href']?.toString() ?? '')
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList();
      return parts.isEmpty ? '' : parts.last;
    }
    return '';
  }

  @override
  void dispose() {
    _multiplier.dispose();
    _entry.dispose();
    _output.dispose();
    _defaultQuantity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final organizations = widget.organizations;
    final stores = widget.stores;
    final isProcessing = widget.isProcessing;
    final isWriteoff = widget.isWriteoff;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      titlePadding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      actionsOverflowButtonSpacing: 4,
      title: const Text('Настройки позиции'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.itemName,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (!isProcessing) ...[
                TextField(
                  controller: _multiplier,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                  decoration: InputDecoration(
                    labelText: isWriteoff
                        ? 'Коэффициент списания'
                        : 'Кратность',
                    helperMaxLines: 5,
                    helperText: isWriteoff
                        ? 'Оставь 1, если количество списывается без пересчёта.'
                        : 'Порций на целое изделие (например, 12).',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _entry,
                  decoration: const InputDecoration(
                    labelText: 'Единица ввода',
                    hintText: 'шт',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _output,
                  decoration: const InputDecoration(
                    labelText: 'Единица в МойСклад',
                    hintText: 'кус.',
                  ),
                ),
              ] else
                const Text(
                  'Выходные товары и единицы берутся из раздела «Продукция» выбранной техкарты. Количества будут введены фактически.',
                ),
              if (isWriteoff) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _defaultQuantity,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                  decoration: const InputDecoration(
                    labelText: 'Количество по умолчанию',
                    helperMaxLines: 4,
                    helperText: '0 — спрашивать количество при каждом списании',
                  ),
                ),
              ],
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                initialValue: _organization,
                isExpanded: true,
                itemHeight: null,
                isDense: false,
                decoration: const InputDecoration(labelText: 'Организация'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Не выбрана'),
                  ),
                  if (_organization != null &&
                      !organizations.any((row) => _id(row) == _organization))
                    DropdownMenuItem<String?>(
                      value: _organization,
                      child: Text(
                        config['organizationName']?.toString().isNotEmpty ==
                                true
                            ? config['organizationName'].toString()
                            : 'Сохранённая организация',
                      ),
                    ),
                  for (final row in organizations)
                    DropdownMenuItem<String?>(
                      value: _id(row),
                      child: Text(row['name']?.toString() ?? 'Организация'),
                    ),
                ],
                onChanged: (value) => setState(() => _organization = value),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                initialValue: _productsStore,
                isExpanded: true,
                itemHeight: null,
                isDense: false,
                decoration: const InputDecoration(labelText: 'Склад продукции'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Не выбран'),
                  ),
                  if (_productsStore != null &&
                      !stores.any((row) => _id(row) == _productsStore))
                    DropdownMenuItem<String?>(
                      value: _productsStore,
                      child: Text(
                        config['productsStoreName']?.toString().isNotEmpty ==
                                true
                            ? config['productsStoreName'].toString()
                            : 'Сохранённый склад',
                      ),
                    ),
                  for (final row in stores)
                    DropdownMenuItem<String?>(
                      value: _id(row),
                      child: Text(row['name']?.toString() ?? 'Без названия'),
                    ),
                ],
                onChanged: (value) => setState(() => _productsStore = value),
              ),
              if (!isWriteoff) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _materialsStore,
                  isExpanded: true,
                  itemHeight: null,
                  isDense: false,
                  decoration: const InputDecoration(
                    labelText: 'Склад материалов',
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    if (_materialsStore != null &&
                        !stores.any((row) => _id(row) == _materialsStore))
                      DropdownMenuItem<String?>(
                        value: _materialsStore,
                        child: Text(
                          config['materialsStoreName']?.toString().isNotEmpty ==
                                  true
                              ? config['materialsStoreName'].toString()
                              : 'Сохранённый склад',
                        ),
                      ),
                    for (final row in stores)
                      DropdownMenuItem<String?>(
                        value: _id(row),
                        child: Text(row['name']?.toString() ?? 'Без названия'),
                      ),
                  ],
                  onChanged: (value) => setState(() => _materialsStore = value),
                ),
              ],
              if (!isProcessing) ...[
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Создавать документ в МойСклад'),
                  subtitle: Text(
                    isWriteoff
                        ? 'Если выключено, позиция останется только в календаре.'
                        : 'Если выключено, работу можно записать только в календарь.',
                  ),
                  value: _needsMoySklad,
                  onChanged: (value) => setState(() => _needsMoySklad = value),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, {
            'piecesPerWhole': _multiplier.text,
            'defaultQuantity': _defaultQuantity.text,
            'entryUnit': _entry.text,
            'outputUnit': _output.text,
            'organizationId': _organization,
            'productsStoreId': _productsStore,
            'materialsStoreId': _materialsStore,
            'needsMoySklad': _needsMoySklad,
          }),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
