import 'package:flutter/material.dart';

import '../../app_theme.dart';
import '../../data/database_helper.dart';
import 'delivery_calendar_page.dart';

/// Compact weekly calendar for the home screen, expandable to a monthly view.
class HomeWeekCalendar extends StatefulWidget {
  const HomeWeekCalendar({super.key});

  @override
  State<HomeWeekCalendar> createState() => _HomeWeekCalendarState();
}

class _HomeWeekCalendarState extends State<HomeWeekCalendar> {
  static const _weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
  static const _months = [
    'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];

  DateTime _selectedDate = DateTime.now();
  DateTime _visibleMonth = DateTime(DateTime.now().year, DateTime.now().month);
  Map<String, int> _dateCounts = {};
  bool _expanded = false;
  bool _loading = true;

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String _formatDate(DateTime date) =>
      '${date.day} ${_months[date.month - 1].toLowerCase()}';

  @override
  void initState() {
    super.initState();
    _loadCounts();
  }

  Future<void> _loadCounts() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.rawQuery('''
        SELECT pi.delivery_date, COUNT(*) AS total
        FROM purchase_items pi
        INNER JOIN purchases p ON p.id = pi.purchase_id
        WHERE p.status = 'completed'
          AND pi.delivery_date IS NOT NULL
          AND pi.is_received = 0
        GROUP BY pi.delivery_date
      ''');
      final counts = <String, int>{};
      for (final row in rows) {
        final key = row['delivery_date']?.toString();
        final total = row['total'];
        if (key != null && total is int) counts[key] = total;
      }
      if (!mounted) return;
      setState(() {
        _dateCounts = counts;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  DateTime _startOfWeek(DateTime date) =>
      DateTime(date.year, date.month, date.day - date.weekday + 1);

  void _selectDate(DateTime date) {
    setState(() {
      _selectedDate = date;
      _visibleMonth = DateTime(date.year, date.month);
    });
  }

  Future<void> _openSelectedDate() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DeliveryCalendarPage(initialDate: _selectedDate),
      ),
    );
    if (mounted) _loadCounts();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final architecture = theme.extension<AppLayoutTheme>()?.architecture ?? AppArchitecture.cards;
    final compactLayout = architecture == AppArchitecture.operational;
    final spaciousLayout = architecture == AppArchitecture.cards;
    final expressiveLayout = architecture == AppArchitecture.expressive;
    final today = DateTime.now();
    final todayKey = _dateKey(today);
    final weekStart = _startOfWeek(today);
    final firstWeekday =
        DateTime(_visibleMonth.year, _visibleMonth.month, 1).weekday - 1;
    final daysInMonth =
        DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final cellCount = ((firstWeekday + daysInMonth + 6) ~/ 7) * 7;

    return Card(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compactLayout ? 8 : (spaciousLayout ? 19 : 14),
          compactLayout ? 7 : (spaciousLayout ? 18 : 12),
          compactLayout ? 8 : (spaciousLayout ? 19 : 14),
          compactLayout ? 8 : (spaciousLayout ? 18 : 14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.calendar_month_rounded, color: colors.primary),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    _expanded
                        ? '${_months[_visibleMonth.month - 1]} ${_visibleMonth.year}'
                        : 'Эта неделя',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (_expanded) ...[
                  IconButton(
                    tooltip: 'Предыдущий месяц',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _visibleMonth = DateTime(
                        _visibleMonth.year,
                        _visibleMonth.month - 1,
                      );
                    }),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  IconButton(
                    tooltip: 'Следующий месяц',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _visibleMonth = DateTime(
                        _visibleMonth.year,
                        _visibleMonth.month + 1,
                      );
                    }),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
                IconButton(
                  tooltip: _expanded ? 'Свернуть календарь' : 'Развернуть календарь',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    _expanded = !_expanded;
                    if (_expanded) {
                      _visibleMonth =
                          DateTime(_selectedDate.year, _selectedDate.month);
                    }
                  }),
                  icon: Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const LinearProgressIndicator(minHeight: 2)
            else if (!_expanded)
              Row(
                children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: _WeekDayCell(
                        label: _weekdays[i],
                        date: weekStart.add(Duration(days: i)),
                        count: _dateCounts[
                                _dateKey(weekStart.add(Duration(days: i)))] ??
                            0,
                        selected: _dateKey(_selectedDate) ==
                            _dateKey(weekStart.add(Duration(days: i))),
                        today: todayKey ==
                            _dateKey(weekStart.add(Duration(days: i))),
                        compactLayout: compactLayout,
                        spaciousLayout: spaciousLayout,
                        onTap: () =>
                            _selectDate(weekStart.add(Duration(days: i))),
                      ),
                    ),
                ],
              )
            else ...[
              Row(
                children: [
                  for (final weekday in _weekdays)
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
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  mainAxisSpacing: compactLayout ? 2 : (spaciousLayout ? 6 : 4),
                  crossAxisSpacing: compactLayout ? 2 : (spaciousLayout ? 6 : 4),
                  childAspectRatio: compactLayout ? 1.05 : (expressiveLayout ? 0.72 : 0.82),
                ),
                itemBuilder: (context, index) {
                  final dayNumber = index - firstWeekday + 1;
                  if (dayNumber < 1 || dayNumber > daysInMonth) {
                    return const SizedBox.shrink();
                  }
                  final date =
                      DateTime(_visibleMonth.year, _visibleMonth.month, dayNumber);
                  final key = _dateKey(date);
                  final count = _dateCounts[key] ?? 0;
                  final selected = _dateKey(_selectedDate) == key;
                  final isToday = todayKey == key;
                  final overdue = date.isBefore(
                        DateTime(today.year, today.month, today.day),
                      ) &&
                      count > 0;
                  final markerColor =
                      overdue ? colors.error : colors.primary;
                  return InkWell(
                    borderRadius: BorderRadius.circular(compactLayout ? 7 : (expressiveLayout ? 18 : 12)),
                    onTap: () => _selectDate(date),
                    child: Container(
                      decoration: BoxDecoration(
                        color: selected ? colors.primaryContainer : null,
                        borderRadius: BorderRadius.circular(compactLayout ? 7 : (expressiveLayout ? 18 : 12)),
                        border: Border.all(
                          color: selected
                              ? colors.primary
                              : isToday
                                  ? colors.outline
                                  : Colors.transparent,
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '$dayNumber',
                            style: TextStyle(
                              fontWeight: selected || isToday
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                              color: selected ? colors.onPrimaryContainer : null,
                            ),
                          ),
                          const SizedBox(height: 3),
                          if (count > 0)
                            Container(
                              width: count > 9 ? 18 : 6,
                              height: 6,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: markerColor,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: count > 9
                                  ? Text(
                                      '$count',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 7,
                                      ),
                                    )
                                  : null,
                            )
                          else
                            const SizedBox(height: 6),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.circle, size: 8, color: colors.primary),
                  const SizedBox(width: 5),
                  Text('Ожидаются', style: theme.textTheme.labelSmall),
                  const SizedBox(width: 14),
                  Icon(Icons.circle, size: 8, color: colors.error),
                  const SizedBox(width: 5),
                  Text('Просрочены', style: theme.textTheme.labelSmall),
                ],
              ),
            ],
            const SizedBox(height: 10),
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _openSelectedDate,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _dateKey(_selectedDate) == todayKey
                                ? 'Сегодня, ${_formatDate(_selectedDate)}'
                                : _formatDate(_selectedDate),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            (_dateCounts[_dateKey(_selectedDate)] ?? 0) == 0
                                ? 'Поставок не ожидается'
                                : 'Ожидается строк: ${_dateCounts[_dateKey(_selectedDate)]}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: _openSelectedDate,
                      child: const Text('Открыть'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekDayCell extends StatelessWidget {
  const _WeekDayCell({
    required this.label,
    required this.date,
    required this.count,
    required this.selected,
    required this.today,
    required this.compactLayout,
    required this.spaciousLayout,
    required this.onTap,
  });

  final String label;
  final DateTime date;
  final int count;
  final bool selected;
  final bool today;
  final bool compactLayout;
  final bool spaciousLayout;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dateOnly = DateTime(date.year, date.month, date.day);
    final todayOnly = DateTime.now();
    final overdue = dateOnly.isBefore(
          DateTime(todayOnly.year, todayOnly.month, todayOnly.day),
        ) &&
        count > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(vertical: compactLayout ? 5 : (spaciousLayout ? 12 : 9)),
          decoration: BoxDecoration(
            color: selected ? colors.primaryContainer : null,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: selected
                  ? colors.primary
                  : today
                      ? colors.outline
                      : Colors.transparent,
            ),
          ),
          child: Column(
            children: [
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                '${date.day}',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: selected || today
                      ? FontWeight.w800
                      : FontWeight.w600,
                  color: selected ? colors.onPrimaryContainer : null,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                width: count > 0 ? 7 : 4,
                height: 4,
                decoration: BoxDecoration(
                  color: count == 0
                      ? colors.outlineVariant
                      : overdue
                          ? colors.error
                          : colors.primary,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
