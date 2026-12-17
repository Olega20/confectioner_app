import 'package:material_ui/material_ui.dart';

/// Isolated backup/restore controls for the workplace settings screen.
class ProductionSettingsBackupSection extends StatelessWidget {
  const ProductionSettingsBackupSection({
    super.key,
    required this.busy,
    required this.onExport,
    required this.onImport,
  });

  final bool busy;
  final VoidCallback onExport;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
                enabled: !busy,
                onTap: busy ? null : onExport,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.restore_page_outlined),
                title: const Text('Восстановить из резервной копии'),
                subtitle: const Text('Заменить локальные данные из файла DB'),
                enabled: !busy,
                onTap: busy ? null : onImport,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
