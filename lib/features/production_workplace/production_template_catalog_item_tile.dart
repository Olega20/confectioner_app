import 'package:material_ui/material_ui.dart';

class ProductionTemplateCatalogItemTile extends StatelessWidget {
  const ProductionTemplateCatalogItemTile({
    super.key,
    required this.item,
    required this.selected,
    required this.coefficient,
    required this.onSelectionChanged,
    required this.onConfigure,
  });

  final Map<String, dynamic> item;
  final bool selected;
  final Object? coefficient;
  final ValueChanged<bool> onSelectionChanged;
  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Checkbox(
          value: selected,
          onChanged: (value) => onSelectionChanged(value == true),
        ),
        title: Text(item['name']?.toString() ?? 'Без названия'),
        subtitle: Text([
          if ((item['code']?.toString() ?? '').isNotEmpty)
            'Код: ${item['code']}',
          if (selected) 'Коэффициент: ${coefficient ?? 1}',
        ].join(' • ')),
        trailing: selected
            ? IconButton(
                tooltip: 'Настроить позицию',
                onPressed: onConfigure,
                icon: const Icon(Icons.tune),
              )
            : null,
        onTap: () => onSelectionChanged(!selected),
      ),
    );
  }
}
