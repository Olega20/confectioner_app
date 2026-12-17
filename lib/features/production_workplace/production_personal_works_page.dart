import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'production_workplace_repository.dart';

class ProductionPersonalWorksPage extends StatefulWidget {
  const ProductionPersonalWorksPage({super.key});
  @override
  State<ProductionPersonalWorksPage> createState() => _ProductionPersonalWorksPageState();
}

class _ProductionPersonalWorksPageState extends State<ProductionPersonalWorksPage> {
  final _repository = ProductionWorkplaceRepository();
  static const _key = 'production_personal_works';
  List<Map<String, dynamic>> _works = [];
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final raw = await _repository.loadSetting(_key);
    final rows = <Map<String, dynamic>>[];
    try {
      final value = jsonDecode(raw ?? '[]');
      if (value is List) {
        for (final item in value) {
          if (item is Map) rows.add(Map<String, dynamic>.from(item));
        }
      }
    } catch (_) {}
    if (mounted) setState(() { _works = rows; _loading = false; });
  }

  Future<void> _save() => _repository.saveSetting(_key, jsonEncode(_works));

  Future<void> _edit({Map<String, dynamic>? work}) async {
    final name = TextEditingController(text: work?['name']?.toString() ?? '');
    final unit = TextEditingController(text: work?['unit']?.toString() ?? 'шт');
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(work == null ? 'Новая личная работа' : 'Изменить личную работу'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Название')),
          const SizedBox(height: 16),
        TextField(controller: unit, decoration: const InputDecoration(labelText: 'Единица измерения')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
      ],
    ));
    if (ok == true && name.text.trim().isNotEmpty && unit.text.trim().isNotEmpty) {
      setState(() {
        if (work == null) {
          _works.add({'id': DateTime.now().microsecondsSinceEpoch.toString(), 'name': name.text.trim(), 'unit': unit.text.trim()});
        } else {
          final i = _works.indexWhere((x) => x['id'] == work['id']);
          if (i >= 0) _works[i] = {..._works[i], 'name': name.text.trim(), 'unit': unit.text.trim()};
        }
        _works.sort((a,b) => a['name'].toString().toLowerCase().compareTo(b['name'].toString().toLowerCase()));
      });
      await _save();
    }
    name.dispose(); unit.dispose();
  }

  Future<void> _delete(Map<String, dynamic> work) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Удалить личную работу?'),
      content: Text('«${work['name']}» будет удалена из списка. Записи календаря сохранятся.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
      ],
    ));
    if (ok != true) return;
    setState(() => _works.removeWhere((x) => x['id'] == work['id']));
    await _save();
  }

  String _dateKey(DateTime d) => '${d.year.toString().padLeft(4,'0')}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';

  Future<void> _record(Map<String, dynamic> work) async {
    final profile = await _repository.loadProfile();
    if (!mounted) return;
    final employee = [profile['firstName']?.toString().trim() ?? '', profile['lastName']?.toString().trim() ?? ''].where((x) => x.isNotEmpty).join(' ');
    if (employee.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала заполни профиль сотрудника.')));
      return;
    }
    final quantity = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(work['name'].toString()),
      content: TextField(controller: quantity, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: 'Количество', suffixText: work['unit']?.toString())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Добавить')),
      ],
    ));
    final amount = double.tryParse(quantity.text.trim().replaceAll(',', '.')) ?? 0;
    quantity.dispose();
    if (ok != true || amount <= 0 || !amount.isFinite) return;
    await _repository.createRecord(
      workDate: _dateKey(DateTime.now()), recordType: 'manual', title: work['name'].toString(),
      employeeName: employee, employeeRole: profile['role']?.toString() ?? 'Кондитер',
      syncStatus: 'not_required',
      items: [{
        'item_type': 'manual', 'item_name': work['name'], 'quantity': amount,
        'quantity_unit': work['unit'], 'sync_status': 'not_required',
        'config': {'needsMoySklad': false, 'personalWorkId': work['id']},
      }],
    );
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Работа добавлена в календарь и отчёт. В МойСклад не отправляется.')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Личные работы')),
    floatingActionButton: FloatingActionButton.extended(onPressed: _loading ? null : () => _edit(), icon: const Icon(Icons.add), label: const Text('Добавить работу')),
    body: _loading ? const Center(child: CircularProgressIndicator()) : _works.isEmpty
      ? const Center(child: Text('Личных работ пока нет. Нажми «Добавить работу».'))
      : ListView.separated(
        padding: const EdgeInsets.fromLTRB(16,12,16,96), itemCount: _works.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, i) {
          final work = _works[i];
          return Card(child: ListTile(
            leading: const Icon(Icons.edit_note), title: Text(work['name']?.toString() ?? ''),
            subtitle: Text('Единица: ${work['unit']}'), onTap: () => _record(work),
            trailing: PopupMenuButton<String>(
              onSelected: (v) { if (v == 'edit') _edit(work: work); if (v == 'delete') _delete(work); },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('Редактировать')),
                PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
            ),
          ));
        },
      ),
  );
}


class ProductionPersonalWorksSection extends StatefulWidget {
  const ProductionPersonalWorksSection({super.key});
  @override
  State<ProductionPersonalWorksSection> createState() => _ProductionPersonalWorksSectionState();
}

class _ProductionPersonalWorksSectionState extends State<ProductionPersonalWorksSection> {
  final _repository = ProductionWorkplaceRepository();
  static const _key = 'production_personal_works';
  List<Map<String, dynamic>> _works = [];
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final raw = await _repository.loadSetting(_key);
    final rows = <Map<String, dynamic>>[];
    try {
      final value = jsonDecode(raw ?? '[]');
      if (value is List) {
        for (final item in value) {
          if (item is Map) rows.add(Map<String, dynamic>.from(item));
        }
      }
    } catch (_) {}
    if (mounted) setState(() { _works = rows; _loading = false; });
  }

  Future<void> _save() => _repository.saveSetting(_key, jsonEncode(_works));

  Future<void> _edit({Map<String, dynamic>? work}) async {
    final name = TextEditingController(text: work?['name']?.toString() ?? '');
    final unit = TextEditingController(text: work?['unit']?.toString() ?? 'шт');
    try {
      final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(work == null ? 'Новая личная работа' : 'Изменить личную работу'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Название')),
          const SizedBox(height: 16),
          TextField(controller: unit, decoration: const InputDecoration(labelText: 'Единица измерения')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
        ],
      ));
      if (ok != true || name.text.trim().isEmpty || unit.text.trim().isEmpty) return;
      setState(() {
        if (work == null) {
          _works.add({'id': DateTime.now().microsecondsSinceEpoch.toString(), 'name': name.text.trim(), 'unit': unit.text.trim()});
        } else {
          final i = _works.indexWhere((x) => x['id'] == work['id']);
          if (i >= 0) _works[i] = {..._works[i], 'name': name.text.trim(), 'unit': unit.text.trim()};
        }
        _works.sort((a, b) => a['name'].toString().toLowerCase().compareTo(b['name'].toString().toLowerCase()));
      });
      await _save();
    } finally { name.dispose(); unit.dispose(); }
  }

  Future<void> _delete(Map<String, dynamic> work) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Удалить личную работу?'),
      content: Text('«${work['name']}» будет удалена из списка. Записи календаря сохранятся.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
      ],
    ));
    if (ok != true || !mounted) return;
    setState(() => _works.removeWhere((x) => x['id'] == work['id']));
    await _save();
  }

  String _dateKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _record(Map<String, dynamic> work) async {
    final profile = await _repository.loadProfile();
    if (!mounted) return;
    final employee = [profile['firstName']?.toString().trim() ?? '', profile['lastName']?.toString().trim() ?? ''].where((x) => x.isNotEmpty).join(' ');
    if (employee.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала заполни профиль сотрудника.')));
      return;
    }
    final quantity = TextEditingController();
    try {
      final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(work['name'].toString()),
        content: TextField(controller: quantity, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Количество', suffixText: work['unit']?.toString())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Добавить')),
        ],
      ));
      final amount = double.tryParse(quantity.text.trim().replaceAll(',', '.')) ?? 0;
      if (ok != true || amount <= 0 || !amount.isFinite) return;
      await _repository.createRecord(
        workDate: _dateKey(DateTime.now()), recordType: 'manual',
        title: work['name'].toString(), employeeName: employee,
        employeeRole: profile['role']?.toString() ?? 'Кондитер',
        syncStatus: 'not_required',
        items: [{
          'item_type': 'manual', 'item_name': work['name'], 'quantity': amount,
          'quantity_unit': work['unit'], 'sync_status': 'not_required',
          'config': {'needsMoySklad': false, 'personalWorkId': work['id']},
        }],
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Работа добавлена в календарь и отчёт. В МойСклад не отправляется.')),
        );
      }
    } finally { quantity.dispose(); }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        leading: const Icon(Icons.edit_note),
        title: const Text('Личные работы'),
        children: [
          Align(alignment: Alignment.centerLeft, child: Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: TextButton.icon(
              onPressed: _loading ? null : () => _edit(),
              icon: const Icon(Icons.add), label: const Text('Добавить'),
            ),
          )),
          if (_loading)
            const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
          else if (_works.isEmpty)
            const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Align(alignment: Alignment.centerLeft, child: Text('Личных работ пока нет.')))
          else
            for (final work in _works)
              ListTile(
                leading: const Icon(Icons.edit_note_outlined),
                title: Text(work['name']?.toString() ?? ''),
                subtitle: Text('Единица: ${work['unit']}'),
                onTap: () => _record(work),
                trailing: PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'edit') _edit(work: work);
                    if (value == 'delete') _delete(work);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Редактировать')),
                    PopupMenuItem(value: 'delete', child: Text('Удалить')),
                  ],
                ),
              ),
        ],
      ),
    ),
  );
}
