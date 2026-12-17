import 'package:material_ui/material_ui.dart';

/// Shared application calendar picker, styled like the calendar on the home screen.
/// Monday is always the first weekday.
Future<DateTime?> showAppDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String title = 'Выберите дату',
}) {
  final first = DateUtils.dateOnly(firstDate);
  final last = DateUtils.dateOnly(lastDate);
  var selectedDate = DateUtils.dateOnly(initialDate);
  if (selectedDate.isBefore(first)) selectedDate = first;
  if (selectedDate.isAfter(last)) selectedDate = last;
  var visibleMonth = DateTime(selectedDate.year, selectedDate.month);

  const weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
  const months = [
    'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];

  return showDialog<DateTime>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final firstWeekday =
            DateTime(visibleMonth.year, visibleMonth.month, 1).weekday - 1;
        final daysInMonth =
            DateTime(visibleMonth.year, visibleMonth.month + 1, 0).day;
        final cellCount = ((firstWeekday + daysInMonth + 6) ~/ 7) * 7;
        final previousMonth = DateTime(visibleMonth.year, visibleMonth.month - 1);
        final nextMonth = DateTime(visibleMonth.year, visibleMonth.month + 1);
        final canGoPrevious = !DateTime(
          previousMonth.year,
          previousMonth.month + 1,
          0,
        ).isBefore(DateTime(first.year, first.month, 1));
        final canGoNext = !DateTime(
          nextMonth.year,
          nextMonth.month,
          1,
        ).isAfter(DateTime(last.year, last.month, 1));

        return AlertDialog(
          title: Text(
            title,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Предыдущий месяц',
                      visualDensity: VisualDensity.compact,
                      onPressed: canGoPrevious
                          ? () => setDialogState(() {
                                visibleMonth = previousMonth;
                              })
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          '${months[visibleMonth.month - 1]} ${visibleMonth.year}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Следующий месяц',
                      visualDensity: VisualDensity.compact,
                      onPressed: canGoNext
                          ? () => setDialogState(() {
                                visibleMonth = nextMonth;
                              })
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded),
                    ),
                  ],
                ),
                Row(
                  children: [
                    for (final weekday in weekdays)
                      Expanded(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 5),
                            child: Text(
                              weekday,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: cellCount,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 7,
                    mainAxisSpacing: 4,
                    crossAxisSpacing: 4,
                    childAspectRatio: 0.92,
                  ),
                  itemBuilder: (context, index) {
                    final dayNumber = index - firstWeekday + 1;
                    if (dayNumber < 1 || dayNumber > daysInMonth) {
                      return const SizedBox.shrink();
                    }
                    final date = DateTime(
                      visibleMonth.year,
                      visibleMonth.month,
                      dayNumber,
                    );
                    final enabled =
                        !date.isBefore(first) && !date.isAfter(last);
                    final selected = DateUtils.isSameDay(date, selectedDate);
                    final today = DateUtils.isSameDay(date, DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: enabled
                          ? () => setDialogState(() => selectedDate = date)
                          : null,
                      child: Container(
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected
                                ? colors.primary
                                : today
                                    ? colors.outline
                                    : Colors.transparent,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '$dayNumber',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: selected || today
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: !enabled
                                ? colors.onSurfaceVariant.withValues(alpha: 0.35)
                                : selected
                                    ? colors.onPrimaryContainer
                                    : null,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(selectedDate),
              child: const Text('Выбрать'),
            ),
          ],
        );
      },
    ),
  );
}
