import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/moysklad/moysklad_api_client.dart';

void main() {
  group('MoySkladApiClient transport boundary', () {
    test('sends a lightweight authenticated API probe', () async {
      var requestCount = 0;
      Map<String, String>? capturedHeaders;
      Uri? capturedUri;

      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          capturedHeaders = headers;
          capturedUri = uri;
          expect(method, 'GET');
          expect(body, isNull);
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[]}',
          );
        },
      );

      await api.checkConnection();

      expect(requestCount, 1);
      expect(
        capturedHeaders?.entries
            .singleWhere((entry) => entry.key.toLowerCase() == 'authorization')
            .value,
        'Bearer test-token',
      );
      expect(capturedUri?.path, '/api/remap/1.2/entity/organization');
      expect(capturedUri?.queryParameters['limit'], '1');
    });

    test('classifies an invalid token without retrying', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'invalid-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          return const MoySkladTransportResponse(
            statusCode: 401,
            headers: {'content-type': 'application/json'},
            body: '{"errors":[{"error":"Токен недействителен"}]}',
          );
        },
      );

      await expectLater(
        api.checkConnection(),
        throwsA(
          isA<MoySkladApiException>()
              .having((error) => error.statusCode, 'statusCode', 401)
              .having((error) => error.message, 'message', 'Токен недействителен'),
        ),
      );
      expect(requestCount, 1);
    });

    test('retries a rate-limited request using MoySklad retry milliseconds', () async {
      var requestCount = 0;
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async {
          requestCount++;
          if (requestCount == 1) {
            return const MoySkladTransportResponse(
              statusCode: 429,
              headers: {
                'content-type': 'application/json',
                'X-Lognex-Retry-After': '1',
              },
              body: '{"errors":[{"error":"rate limit"}]}',
            );
          }
          return const MoySkladTransportResponse(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{"rows":[]}',
          );
        },
      );

      await api.checkConnection();

      expect(requestCount, 2);
    });

    test('rejects malformed JSON instead of treating it as a successful probe', () async {
      final api = MoySkladApiClient(
        tokenReader: () async => 'test-token',
        transport: ({
          required method,
          required uri,
          required headers,
          body,
          required connectionTimeout,
          required requestTimeout,
        }) async =>
            const MoySkladTransportResponse(
          statusCode: 200,
          headers: {'content-type': 'text/html'},
          body: '<html>proxy error</html>',
        ),
      );

      await expectLater(
        api.checkConnection(),
        throwsA(
          isA<MoySkladApiException>()
              .having((error) => error.statusCode, 'statusCode', 200)
              .having((error) => error.message, 'message', contains('невалидный JSON')),
        ),
      );
    });
  });
}
