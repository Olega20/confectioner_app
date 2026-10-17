/// Расчёт ближайшей даты поставки после завершения заказа.
DateTime nextDeliveryDate(DateTime completedAt, String schedule) {
  final days = schedule
      .split(',')
      .map((value) => int.tryParse(value.trim()))
      .whereType<int>()
      .where((day) => day >= DateTime.monday && day <= DateTime.sunday)
      .toSet();

  var candidate = DateTime(
    completedAt.year,
    completedAt.month,
    completedAt.day,
  ).add(const Duration(days: 1));

  if (days.isEmpty) return candidate;

  for (var i = 0; i < DateTime.daysPerWeek; i++) {
    if (days.contains(candidate.weekday)) return candidate;
    candidate = candidate.add(const Duration(days: 1));
  }

  // Для расписания с корректным днём недели этот путь недостижим,
  // но сохраняем безопасное поведение на случай будущих изменений.
  return candidate;
}
