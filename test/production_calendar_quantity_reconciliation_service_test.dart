import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';
import 'package:confectioner_app/features/production_workplace/production_calendar_quantity_reconciliation_service.dart';

class FakeGateway implements ProductionCalendarReconciliationGateway {
  int requests = 0, shown = 0, cleared = 0;
  final expectedCodes = <String>[];
  Future<List<Map<String, dynamic>>> Function(Map<String, dynamic>)? handler;
  @override
  Future<List<Map<String, dynamic>>> getCurrentProcessingProducts(
    Map<String, dynamic> item, {
    required String expectedExternalCode,
  }) {
    requests++;
    expectedCodes.add(expectedExternalCode);
    return handler?.call(item) ?? Future.value([{'quantity': item['quantity']}]);
  }
  @override
  Future<void> showMismatchNotification({required String itemName, required String expected, required String actual, required String workDate, required int recordId, required int notificationId}) async { shown++; }
  @override
  Future<void> clearMismatchNotification(int itemId) async { cleared++; }
}
Map<String, dynamic> record(int id) => {'id':id,'record_type':'production','work_date':'2026-11-11','items':[{'id':id,'item_type':'production','sync_status':'synced','moysklad_document_id':'doc-$id','sync_uuid':'item-uuid-$id','quantity':1,'quantity_unit':'шт'}]};
void main() {
 group('ProductionCalendarQuantityReconciliationService', () {
  late FakeGateway gateway; late DateTime now; late ProductionCalendarQuantityReconciliationService service;
  setUp(() { gateway=FakeGateway(); now=DateTime(2026,11,11,12); service=ProductionCalendarQuantityReconciliationService(gateway:gateway,onChanged:(){},clock:()=>now); });
  test('passes the record-specific externalCode and ignores write-off rows', () async {
    final row = record(7);
    (row['items'] as List).add({
      'id': 70,
      'item_type': 'writeoff',
      'sync_status': 'synced',
      'moysklad_document_id': 'loss-70',
      'quantity': 99,
      'quantity_unit': 'шт',
    });
    await service.check([row], fallbackWorkDate: '2026-11-11');
    expect(gateway.requests, 1);
    expect(gateway.expectedCodes, ['lzakup-workplace-item-item-uuid-7']);
  });

  test('limits each pass to five requests', () async { await service.check(List.generate(8,(i)=>record(i+1)),fallbackWorkDate:'2026-11-11'); expect(gateway.requests,5); });
  test('deduplicates concurrent checks of the same item', () async {
    final gate=Completer<List<Map<String,dynamic>>>(); gateway.handler=(_)=>gate.future;
    final first=service.check([record(1)],fallbackWorkDate:'2026-11-11'); await Future<void>.delayed(Duration.zero);
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.requests,1);
    gate.complete([{'quantity':1}]); await first; expect(service.isChecking(1),isFalse);
  });
  test('backs off after transient API error and retries after expiry', () async {
    gateway.handler=(_) async { if(gateway.requests==1) throw const MoySkladApiException('offline',statusCode:503); return [{'quantity':1}]; };
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.requests,1);
    now=now.add(const Duration(minutes:2,seconds:1)); await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.requests,2);
  });
  test('sends one mismatch notification and clears it when reconciled', () async {
    var mismatch=true; gateway.handler=(_) async => [{'quantity':mismatch?2:1}];
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.shown,1);
    now=now.add(const Duration(minutes:6)); await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.shown,1);
    mismatch=false; now=now.add(const Duration(minutes:6)); await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.cleared,1);
  });
  test('clears a stale notification after the first verified matching check', () async {
    gateway.handler = (_) async => [{'quantity': 1}];
    await service.check([record(1)], fallbackWorkDate: '2026-11-11');
    expect(gateway.shown, 0);
    expect(gateway.cleared, 1);
  });
  test('stores permanent API errors and allows later checks', () async {
    gateway.handler=(_) async => throw const MoySkladApiException('bad request',statusCode:400);
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(service.errors[1],contains('bad request'));
    now=now.add(const Duration(minutes:6)); gateway.handler=(_) async => [{'quantity':1}];
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(gateway.requests,2); expect(service.errors,isEmpty);
  });
  test('treats timeout as transient and always releases item lock', () async {
    gateway.handler=(_) async => throw TimeoutException('timed out');
    await service.check([record(1)],fallbackWorkDate:'2026-11-11'); expect(service.isChecking(1),isFalse); expect(service.errors[1],contains('timed out'));
    final before=gateway.requests; await service.check([record(2)],fallbackWorkDate:'2026-11-11'); expect(gateway.requests,before);
  });
 });
}