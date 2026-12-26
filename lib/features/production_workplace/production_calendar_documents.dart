import 'dart:convert';

import '../moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';
import 'production_item_sync_status.dart';

typedef _Row = Map<String, dynamic>;

const _pendingEditContextKey = '_calendarPendingEditContext';

String _text(Object? value) => value?.toString().trim() ?? '';
_Row _config(Map item) => jsonDecode(item['config_json'] ?? '{}') as _Row;
String _href(dynamic ref) => _text(ref?['meta']?['href']).split('?').first;
String _entityId(String href, String type) {
  final segments = Uri.tryParse(href)?.pathSegments ?? const <String>[];
  if (segments.length < 2 || segments[segments.length - 2] != type) {
    return '';
  }
  return segments.last;
}
double _positive(dynamic value) {
  if (value is! num || !value.isFinite || value <= 0) {
    throw const FormatException('Количество должно быть больше нуля.');
  }
  return value.toDouble();
}

class CalendarReview {
  CalendarReview._(this.recordId, this._version, this.documents);
  final int recordId;
  final String _version;
  final List<CalendarDocument> documents;
}

class CalendarDocument {
  CalendarDocument._(this.items, this.data, this.loss, this.id, this.code)
      : description = data['description']?.toString() ?? '';
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic> data;
  final bool loss;
  final String id;
  final String code;
  String description;
  final quantities = <int, double>{};
  final _original = <int, double>{};
  final _positions = <int, _Row>{};
  static bool _inTrash(_Row row) =>
      row['isDeleted'] == true || row['deleted'] == true ||
      DateTime.tryParse(_text(row['deleted'])) != null;

  bool get removed => _inTrash(data);
  String get label => '${loss ? "Списание" : "Техоперация"} №${data["name"] ?? id}';
  // Editing quantities/comments must not change the document's business
  // identity. Use references, not presentation names.
  String get _contextIdentity => jsonEncode([
    data['applicable'],
    data['moment'],
    for (final field in [
      'organization', 'store', 'materialsStore', 'productsStore', 'processingPlan',
    ])
      [_href(data[field]), _text(data[field]?['meta']?['type'])],
  ]);

  String _positionIdentity(_Row row) => jsonEncode([
    _href(row['assortment']),
    _text(row['assortment']?['meta']?['type']),
    _href(row['uom']),
    _href(row['assortment']?['uom']),
    if (loss) row['reason'] ?? '',
  ]);

  // Durable expected context for an in-place mutation. Child IDs and
  // quantities are deliberately excluded: they can change in a valid edit.
  // Stable assortment/UOM references, loss reasons and multiplicity must not change.
  // Include a format version for future compatibility.
  String get _editContextFingerprint => jsonEncode([
    1,
    id,
    code,
    loss,
    _contextIdentity,
    for (final field in loss ? ['positions'] : ['products', 'materials'])
      [field, _rows(field).map(_positionIdentity).toList()..sort()],
  ]);

  String get _version => jsonEncode([
    id, code, data['updated'], _contextIdentity,
    data['description'], data['quantity'], removed,
    for (final key in ['positions', 'products', 'materials'])
      if (!removed && data[key] != null)
        for (final row in _rows(key))
          [row['id'], _positionIdentity(row), row['quantity']],
  ]);

  List<_Row> _rows(String key) {
    final block = data[key];
    final rows = block?['rows'];
    if (rows is! List || rows.isEmpty || block['meta']?['size'] != rows.length ||
        rows.any((row) => _text(row['id']).isEmpty) ||
        rows.map((row) => row['id']).toSet().length != rows.length) {
      throw const FormatException('Не удалось проверить все позиции документа.');
    }
    return rows.cast<_Row>();
  }

  void _readQuantities() {
    if (removed) return;
    if (!loss) {
      _rows('products');
      _rows('materials');
    }
    final positions = loss ? _rows('positions').toList() : <_Row>[];
    for (final item in items) {
      final config = _config(item);
      final key = item['id'] as int;
      double quantity;
      if (loss) {
        final expected = config['_writeoffSnapshot']?['assortmentHref'] ??
            config['sourceMeta']?['href'];
        final matches = positions.where((row) {
          final href = _href(row['assortment']);
          return href.isNotEmpty && (expected != null
              ? href == expected
              : href.endsWith('/product/${item["moysklad_plan_id"]}'));
        }).toList();
        if (matches.length != 1) {
          throw const FormatException('Неоднозначное соответствие товаров списания.');
        }
        final row = matches.single;
        positions.remove(row);
        _positions[key] = row;
        quantity = _positive(row['quantity']) / _positive(config['piecesPerWhole'] ?? 1);
      } else {
        if (items.length != 1 || _text(item['moysklad_plan_id']).isEmpty ||
            !_href(data['processingPlan']).endsWith('/processingplan/${item["moysklad_plan_id"]}')) {
          throw const FormatException('Техкарта документа не совпадает с записью.');
        }
        quantity = _positive(data['quantity']);
        if (item['item_type'] != 'processing') {
          quantity /= _positive(config['piecesPerWhole'] ?? 1);
        }
      }
      quantities[key] = _original[key] = quantity;
    }
    if (positions.isNotEmpty) {
      throw const FormatException('В списании есть дополнительные товары. Операция остановлена.');
    }
  }

  _Row _patch() {
    final result = <String, dynamic>{};
    if (description != (data['description'] ?? '')) result['description'] = description;
    if (!_original.keys.any((key) => _positive(quantities[key]) != _original[key])) {
      return result;
    }
    if (loss) {
      result['positions'] = [
        for (final item in items)
          _scaled(_positions[item['id']]!,
              quantities[item['id']]! / _original[item['id']]!),
      ];
    } else {
      final factor = quantities.values.single / _original.values.single;
      result['quantity'] = _positive(data['quantity'] * factor);
      for (final key in ['products', 'materials']) {
        result[key] = [for (final row in _rows(key)) _scaled(row, factor)];
      }
    }
    return result;
  }

  _Row _scaled(_Row row, double factor) => {
    'id': row['id'],
    'assortment': {'meta': row['assortment']['meta']},
    'quantity': _positive(row['quantity'] * factor),
    // Keep the existing writable reason of each loss position; the
    // calendar edits the quantity/document comment, not its audit reason.
    if (loss && row['reason'] is String) 'reason': row['reason'],
  };

  bool _matches(CalendarDocument actual, _Row patch) {
    if (actual.removed || actual.id != id || actual.code != code ||
        actual.loss != loss || actual._contextIdentity != _contextIdentity ||
        actual.description != description) {
      return false;
    }
    for (final key in quantities.keys) {
      if ((actual.quantities[key]! - quantities[key]!).abs() > 0.000001) return false;
    }
    // A PUT of child collections may be represented by new row IDs on
    // read-back. The parent document ID/code/type have already been verified
    // by _read. Verify the complete multiset of stable assortment references,
    // units, loss reasons and quantities, consuming each returned row exactly once.
    // Even a description-only edit must leave the other rows unchanged.
    for (final field in loss ? ['positions'] : ['products', 'materials']) {
      final original = _rows(field);
      int byQuantity(_Row a, _Row b) =>
          _positive(a['quantity']).compareTo(_positive(b['quantity']));
      final expectedRows = (patch.containsKey(field)
          ? (patch[field] as List).cast<_Row>() : original).toList()
        ..sort(byQuantity);
      final unmatched = actual._rows(field).toList()..sort(byQuantity);
      if (unmatched.length != expectedRows.length) return false;
      for (final expected in expectedRows) {
        final before = original.singleWhere((row) => row['id'] == expected['id']);
        final href = _href(expected['assortment']);
        if (href.isEmpty) return false;
        final expectedIdentity = _positionIdentity(before);
        final index = unmatched.indexWhere((row) =>
            _href(row['assortment']) == href &&
            _positionIdentity(row) == expectedIdentity &&
            (_positive(row['quantity']) - _positive(expected['quantity'])).abs() <= 0.000001);
        if (index < 0) return false;
        unmatched.removeAt(index);
      }
    }
    return true;
  }

  _Row _local(_Row item) {
    final config = _config(item)..remove(_pendingEditContextKey);
    final key = item['id'];
    var quantity = quantities[key]!;
    if (loss && config['_writeoffSnapshot'] is Map) {
      config['_writeoffSnapshot']['quantity'] =
          _positive(quantity * _positive(config['piecesPerWhole'] ?? 1));
    }
    final values = <String, dynamic>{'sync_status': 'synced', 'sync_error': null};
    if (item['item_type'] == 'processing') {
      final materials = config['materials'];
      final plan = materials is List && materials.isNotEmpty
          ? materials.first['planQuantity'] : null;
      final input = config['processingMaterialQuantity'] ?? config['sourceQuantity'];
      final old = config['_calendarScale'] ??
          (plan != null && input != null ? _positive(input) / _positive(plan) : _original[key]);
      final factor = quantity / _positive(old);
      quantity = _positive(item['quantity']) * factor;
      for (final field in ['sourceQuantity', 'processingMaterialQuantity']) {
        if (config[field] is num) config[field] *= factor;
      }
      for (final output in config['outputs'] ?? const []) {
        output['quantity'] *= factor;
      }
      config['_calendarScale'] = quantities[key];
      if (config['sourceQuantity'] != null) values['source_quantity'] = config['sourceQuantity'];
      if (config['outputs'] != null) values['outputs_json'] = jsonEncode(config['outputs']);
    }
    config['_calendarDescription'] = description;
    return {...values, 'quantity': quantity, 'config_json': jsonEncode(config)};
  }
}

class CalendarDocuments {
  CalendarDocuments(this.repository, this.api);
  final ProductionWorkplaceRepository repository;
  final MoySkladApiClient api;

  static bool protectedStatus(Object? status) =>
      ProductionItemSyncStatus.fromStorage(status).calendarOnly;
  static bool hasHistory(Map item) =>
      _text(item['moysklad_document_id']).isNotEmpty ||
      !const {'local', 'not_required'}.contains(item['sync_status']);

  Future<_Row> _record(int id) async {
    final record = await repository.getRecordById(id);
    if (record == null || (record['deletion_state'] ?? 'active') != 'active') {
      throw const FormatException('Запись недоступна.');
    }
    final journals = await repository.getPendingRemoteOperationJournals();
    if (journals.any((j) => j['record_id'] == id)) {
      throw const FormatException('Сначала завершите сверку предыдущей отправки.');
    }
    return record;
  }

  String _version(_Row record) => jsonEncode([
    record['sync_uuid'], record['work_date'], record['items'],
  ]);

  Future<CalendarReview> prepare(int id) async {
    final record = await _record(id);
    final groups = <String, List<_Row>>{};
    for (final item in (record['items'] as List).cast<_Row>()) {
      if (item['sync_status'] == 'remote_deleted' || item['item_type'] == 'manual') continue;
      final doc = _text(item['moysklad_document_id']);
      if (doc.isEmpty && item['sync_status'] == 'not_required') continue;
      if (!RegExp(r'^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$').hasMatch(doc) ||
          !(item['sync_status'] == 'synced' || protectedStatus(item['sync_status']))) {
        throw const FormatException('Не у всех позиций подтверждён документ МС. Проверьте отправку.');
      }
      (groups[doc] ??= []).add(item);
    }
    if (groups.isEmpty) throw const FormatException('Нет подтверждённых документов МС.');
    final documents = <CalendarDocument>[];
    for (final entry in groups.entries) {
      documents.add(await _read(record, entry.key, entry.value));
    }
    return CalendarReview._(id, _version(record), documents);
  }

  void _verifyLocalContext(_Row record, CalendarDocument document) {
    final data = document.data;
    final workDate = _text(record['work_date']);
    final moment = _text(data['moment']);
    if (workDate.isNotEmpty &&
        (moment.length < 10 || moment.substring(0, 10) != workDate)) {
      throw const FormatException(
        'Дата документа в МС не совпадает с датой работы. '
        'Изменение заблокировано.',
      );
    }

    void checkReference(
      String field,
      String type,
      String label,
      Object? savedId, {
      Object? savedHref,
    }) {
      final expectedId = _text(savedId);
      final expectedHref = _text(savedHref);
      // Older records may not have these fields. Never guess a default
      // organization or warehouse from today's settings.
      if (expectedId.isEmpty && expectedHref.isEmpty) return;
      final ref = data[field];
      final actualId = _entityId(_href(ref), type);
      final actualType = _text(ref?['meta']?['type']);
      if (actualId.isEmpty ||
          (actualType.isNotEmpty && actualType != type) ||
          (expectedId.isNotEmpty && expectedId != actualId) ||
          (expectedHref.isNotEmpty && _entityId(expectedHref, type) != actualId)) {
        throw FormatException(
          '$label в МС не совпадает с сохранёнными данными. '
          'Изменение заблокировано.',
        );
      }
    }

    String? actualFingerprint;
    for (final item in document.items) {
      final config = _config(item);
      final snapshot = config['_writeoffSnapshot'];
      checkReference('organization', 'organization', 'Организация', config['organizationId'],
          savedHref: document.loss && snapshot is Map ? snapshot['organizationHref'] : null);
      if (document.loss) {
        checkReference('store', 'store', 'Склад', config['productsStoreId'],
            savedHref: snapshot is Map ? snapshot['storeHref'] : null);
      } else {
        checkReference('materialsStore', 'store', 'Склад материалов', config['materialsStoreId']);
        checkReference('productsStore', 'store', 'Склад продукции', config['productsStoreId']);
      }
      if (config.containsKey(_pendingEditContextKey)) {
        actualFingerprint ??= document._editContextFingerprint;
        if (config[_pendingEditContextKey] != actualFingerprint) {
          throw const FormatException(
            'Реквизиты, товары, единицы измерения или причина списания изменились после прошлой попытки. '
            'Сначала проверьте исходный документ в МС.',
          );
        }
      }
    }
  }

  Future<CalendarDocument> _read(_Row record, String id, List<_Row> items,
      {String? acknowledgedDelete}) async {
    final loss = items.first['item_type'] == 'writeoff';
    if (items.any((i) => (i['item_type'] == 'writeoff') != loss)) {
      throw const FormatException('Типы документов не совпадают.');
    }
    final codes = <String>{};
    if (items.length == 1 && _text(items.single['sync_uuid']).isNotEmpty) {
      codes.add('lzakup-workplace-item-${items.single["sync_uuid"]}');
    }
    if (loss && _text(record['sync_uuid']).isNotEmpty) {
      final prefix = 'lzakup-workplace-record-${record["sync_uuid"]}-writeoff';
      final config = _config(items.first);
      final snapshot = config['_writeoffSnapshot'];
      final org = _text(config['organizationId']).isNotEmpty
          ? config['organizationId'] : _text(snapshot?['organizationHref']).split('/').last;
      codes.add(snapshot == null ? prefix : '$prefix-store-${config["productsStoreId"]}-org-$org');
    }
    if (codes.isEmpty) throw const FormatException('Нет ключа подтверждения документа.');
    _Row data;
    try {
      data = await api.readCalendarDocument(id, loss: loss);
    } on MoySkladApiException catch (error) {
      if (error.statusCode != 404) rethrow;
      // A 404 alone proves nothing. A successful DELETE on the verified ID
      // followed by a 404 also covers accounts with no trash access.
      if (acknowledgedDelete != null && codes.contains(acknowledgedDelete)) {
        return CalendarDocument._(items, {'isDeleted': true}, loss, id, acknowledgedDelete);
      }
      final trashed = <_Row>[];
      for (final code in codes) {
        final rows = loss ? await api.findTrashedLossByExternalCode(code)
            : await api.findTrashedProcessingByExternalCode(code);
        trashed.addAll(rows.where((row) => row['id'] == id && CalendarDocument._inTrash(row)));
      }
      if (trashed.length != 1) {
        throw const FormatException('Документ не найден. Удаление не подтверждено.');
      }
      data = trashed.single;
    }
    final code = _text(data['externalCode']);
    if (data['id'] != id || !codes.contains(code) ||
        data['meta']?['type'] != (loss ? 'loss' : 'processing')) {
      throw const FormatException('ID, тип или ключ документа МС не совпадает. Изменения запрещены.');
    }
    final document = CalendarDocument._(items, data, loss, id, code);
    if (!document.removed && _text(data['updated']).isEmpty) {
      throw const FormatException('МС не вернул версию документа.');
    }
    if (!document.removed) _verifyLocalContext(record, document);
    document._readQuantities();
    return document;
  }

  /// Reconcile an edit with bounded, read-only verification. Never replay a
  /// PUT: even a lost response may have already changed stock remotely.
  Future<void> _verifyEdit(
    _Row record,
    CalendarDocument doc,
    _Row patch, {
    required Future<void> Function() guard,
    Object? writeFailure,
  }) async {
    Object? lastReadFailure;
    for (final delay in const [
      Duration.zero,
      Duration(milliseconds: 350),
      Duration(milliseconds: 700),
    ]) {
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      await guard();
      try {
        final actual = await _read(record, doc.id, doc.items);
        if (doc._matches(actual, patch)) return;
        lastReadFailure = null;
      } on MoySkladApiException catch (error) {
        // Authentication/permission failures and the rate-limit/gateway
        // retries already handled by the HTTP client must not start another
        // retry loop. A transport timeout or transient 500 may recover.
        if (error.statusCode != null && error.statusCode != 500) rethrow;
        lastReadFailure = error;
      }
      // Ownership/identity/type/plan or malformed data errors from _read
      // are intentionally not caught here. They are unsafe to accept.
    }
    final detail = lastReadFailure ?? writeFailure;
    throw FormatException(
      'Результат изменения не подтверждён. '
      'Повторите сверку через меню МС.'
      '${detail == null ? "" : " $detail"}',
    );
  }

  Future<String> apply(CalendarReview review, {
    required bool delete, required bool Function() cancelled,
  }) async {
    final id = review.recordId;
    final owner = 'calendar-$id-${DateTime.now().microsecondsSinceEpoch}';
    if (!await repository.tryAcquireSyncOperationLocks(
        recordId: id, globalOwnerToken: owner, recordOwnerToken: owner)) {
      throw const FormatException('Запись занята. Дождитесь окончания операции.');
    }
    Future<void> guard() async {
      if (cancelled() || await repository.isSyncEmergencyStopped() ||
          !await repository.renewSyncOperationLocks(
              recordId: id, globalOwnerToken: owner, recordOwnerToken: owner)) {
        throw const FormatException('Операция остановлена.');
      }
    }

    final completed = <String>[];
    try {
      final record = await _record(id);
      if (_version(record) != review._version) {
        throw const FormatException('Локальная запись изменилась. Откройте её заново.');
      }
      final patches = <CalendarDocument, _Row>{};
      for (final doc in review.documents) {
        if (!delete && doc.removed) {
          throw const FormatException('Документ в корзине. Подтвердите удаление через меню МС.');
        }
        patches[doc] = delete ? {} : doc._patch();
      }
      for (final doc in review.documents) {
        Future<void> save(_Row Function(_Row) values) => repository.saveCalendarDocument(
          recordId: id, owner: owner, documentId: doc.id,
          changes: {for (final item in doc.items) item['id'] as int: values(item)},
        );
        var editAwaitingVerification = false;
        try {
          await guard();
          final current = await _read(record, doc.id, doc.items);
          if (current._version != doc._version) {
            throw const FormatException('Данные в МС изменились. Откройте запись заново.');
          }
          final patch = patches[doc]!;
          if (!current.removed && (delete || patch.isNotEmpty)) {
            await guard();
            final fingerprint = delete ? null : doc._editContextFingerprint;
            await save((item) {
              final values = <String, dynamic>{
                'sync_status': delete ? 'remote_delete_check' : 'remote_edit_check',
                'sync_error': null,
              };
              if (fingerprint != null) {
                final config = _config(item)..[_pendingEditContextKey] = fingerprint;
                values['config_json'] = jsonEncode(config);
              }
              return values;
            });
            editAwaitingVerification = !delete;
            await guard();
            Object? failure;
            try {
              if (delete) {
                await api.deleteCalendarDocument(doc.id, loss: doc.loss);
              } else if (doc.loss) {
                await api.updateLoss(documentId: doc.id, payload: patch);
              } else {
                await api.updateProcessing(documentId: doc.id, payload: patch);
              }
            } catch (error) {
              failure = error;
            }
            // Read back even after a timeout. Never replay a mutation.
            if (delete) {
              final actual = await _read(record, doc.id, doc.items,
                  acknowledgedDelete: failure == null ? doc.code : null);
              if (!actual.removed || actual.code != doc.code) {
                throw FormatException(failure?.toString() ??
                    'Результат не подтверждён. Повторите сверку через меню МС.');
              }
            } else {
              await _verifyEdit(record, doc, patch, guard: guard, writeFailure: failure);
            }
          }
          await save((item) {
            if (!delete) return doc._local(item);
            final values = <String, dynamic>{
              'sync_status': 'remote_deleted', 'sync_error': null,
            };
            // Old trash-only records may have an unreadable legacy config.
            // Do not make a confirmed remote deletion depend on optional
            // cleanup of edit metadata that was never present.
            if (_text(item['config_json']).contains(_pendingEditContextKey)) {
              final config = _config(item);
              if (config.containsKey(_pendingEditContextKey)) {
                config.remove(_pendingEditContextKey);
                values['config_json'] = jsonEncode(config);
              }
            }
            return values;
          });
          completed.add(doc.label);
        } catch (error) {
          final detail = error is FormatException ? error.message : error.toString();
          final explanation = editAwaitingVerification
              ? 'Изменение могло сохраниться в МС. '
                  'Сначала откройте сверку через меню МС. $detail'
              : detail;
          if (editAwaitingVerification) {
            // The protected marker was stored before PUT. Keep both that
            // marker and the reason visible; ordinary resend must not touch
            // this document. The transaction still checks lock ownership
            // and the exact local ID-to-document link.
            try {
              await save((_) => {
                'sync_status': 'remote_edit_check',
                'sync_error': explanation,
              });
            } catch (_) {
              // The initial protected marker remains durable if the lease
              // or database is no longer available.
            }
          }
          return [
            if (completed.isNotEmpty) 'Подтверждено: ${completed.join(", ")}.',
            '${doc.label}: $explanation',
            'Остальные документы не изменялись.',
          ].join('\n');
        }
      }
      return '${delete ? "Удалено из МС" : "Сверено с МС"}: ${completed.length}.';
    } finally {
      try {
        await repository.refreshRecordSyncStatus(id);
      } finally {
        try {
          await repository.releaseSyncLock(id, owner);
        } finally {
          await repository.releaseGlobalSyncLock(owner);
        }
      }
    }
  }
}
