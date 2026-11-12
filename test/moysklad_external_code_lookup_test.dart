import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:confectioner_app/data/database_helper.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';

void main() {
  late DatabaseHelper helper;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    helper = DatabaseHelper.forTesting(databasePath: ':memory:');
  });

  tearDown(() async {
    await helper.close();
  });

  MoySkladTransportResponse response(List<Map<String, dynamic>> rows) =>
      MoySkladTransportResponse(
        statusCode: 200,
        headers: const {'content-type': 'application/json'},
        body: jsonEncode({'rows': rows}),
      );

  test('processing lookup ignores unrelated rows and returns only exact externalCode', () async {
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async => response([
        {'id': 'foreign-processing', 'externalCode': 'another-local-work'},
        {'id': 'exact-processing', 'externalCode': 'expected-local-work'},
      ]),
    );

    final found = await api.findProcessingByExternalCode('expected-local-work');

    expect(found?['id'], 'exact-processing');
    expect(found?['externalCode'], 'expected-local-work');
  });

  test('processing lookup returns null when API results contain no exact externalCode', () async {
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async => response([
        {'id': 'foreign-processing-1', 'externalCode': 'work-1'},
        {'id': 'foreign-processing-2', 'externalCode': 'work-2'},
      ]),
    );

    expect(
      await api.findProcessingByExternalCode('expected-local-work'),
      isNull,
    );
  });

  test('processing lookup rejects duplicate exact externalCode matches', () async {
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async => response([
        {'id': 'duplicate-1', 'externalCode': 'expected-local-work'},
        {'id': 'duplicate-2', 'externalCode': 'expected-local-work'},
      ]),
    );

    await expectLater(
      api.findProcessingByExternalCode('expected-local-work'),
      throwsA(isA<FormatException>()),
    );
  });

  test('loss lookup also requires an exact externalCode match', () async {
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async => response([
        {'id': 'foreign-loss', 'externalCode': 'another-local-work'},
        {'id': 'exact-loss', 'externalCode': 'expected-local-work'},
      ]),
    );

    final found = await api.findLossByExternalCode('expected-local-work');

    expect(found?['id'], 'exact-loss');
    expect(found?['externalCode'], 'expected-local-work');
  });

  test('loss lookup rejects duplicate exact externalCode matches', () async {
    final api = MoySkladApiClient(
      databaseHelper: helper,
      tokenReader: () async => 'test-token',
      transport: ({
        required method,
        required uri,
        required headers,
        body,
        required connectionTimeout,
        required requestTimeout,
      }) async => response([
        {'id': 'duplicate-loss-1', 'externalCode': 'expected-local-work'},
        {'id': 'duplicate-loss-2', 'externalCode': 'expected-local-work'},
      ]),
    );

    await expectLater(
      api.findLossByExternalCode('expected-local-work'),
      throwsA(isA<FormatException>()),
    );
  });
}
