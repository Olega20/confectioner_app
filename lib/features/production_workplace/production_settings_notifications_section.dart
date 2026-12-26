import 'package:material_ui/material_ui.dart';

/// Isolated synchronization-notification preferences for workplace settings.
class ProductionSettingsNotificationsSection extends StatelessWidget {
  const ProductionSettingsNotificationsSection({
    super.key,
    required this.enabled,
    required this.mismatchEnabled,
    required this.firstReminderMinutes,
    required this.repeatReminderMinutes,
    required this.busy,
    required this.onEnabledChanged,
    required this.onMismatchChanged,
    required this.onFirstReminderChanged,
    required this.onRepeatReminderChanged,
    required this.onSave,
  });

  final bool enabled;
  final bool mismatchEnabled;
  final int firstReminderMinutes;
  final int repeatReminderMinutes;
  final bool busy;
  final ValueChanged<bool> onEnabledChanged;
  final ValueChanged<bool> onMismatchChanged;
  final ValueChanged<int> onFirstReminderChanged;
  final ValueChanged<int> onRepeatReminderChanged;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Уведомления о синхронизации',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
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
                  subtitle: const Text(
                    'Отключает только напоминания. Отправка запускается вручную; фоновых и автоматических повторов нет.',
                  ),
                  value: enabled,
                  onChanged: onEnabledChanged,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Уведомлять о расхождениях с МойСклад'),
                  value: mismatchEnabled,
                  onChanged: enabled ? onMismatchChanged : null,
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  isExpanded: true,
                  initialValue: firstReminderMinutes,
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
                  onChanged: enabled
                      ? (value) {
                          if (value != null) onFirstReminderChanged(value);
                        }
                      : null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  isExpanded: true,
                  initialValue: repeatReminderMinutes,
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
                  onChanged: enabled
                      ? (value) {
                          if (value != null) onRepeatReminderChanged(value);
                        }
                      : null,
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: busy ? null : onSave,
                    icon: const Icon(Icons.notifications_active_outlined),
                    label: const Text('Сохранить настройки уведомлений'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}
