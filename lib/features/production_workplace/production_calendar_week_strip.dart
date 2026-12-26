import 'package:material_ui/material_ui.dart';

class ProductionCalendarWeekStrip extends StatelessWidget {
  const ProductionCalendarWeekStrip({
    required this.selectedDate,
    required this.onDateSelected,
    super.key,
  });

  final DateTime selectedDate;
  final ValueChanged<DateTime> onDateSelected;

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final monday = selectedDate.subtract(
      Duration(days: selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return Semantics(
                      selected: selected,
                      button: true,
                      label: '${weekdays[index]} ${day.day}.${day.month}',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => onDateSelected(day),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          decoration: BoxDecoration(
                            color: selected ? colors.primaryContainer : null,
                            borderRadius: BorderRadius.circular(12),
                            border: today && !selected
                                ? Border.all(color: colors.primary)
                                : null,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                weekdays[index],
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: selected
                                          ? colors.onPrimaryContainer
                                          : colors.onSurfaceVariant,
                                    ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${day.day}',
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(
                                      fontWeight: selected
                                          ? FontWeight.w800
                                          : FontWeight.w500,
                                      color: selected
                                          ? colors.onPrimaryContainer
                                          : null,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
