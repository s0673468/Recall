import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:health_anki_flutter/features/review/data/page_feedback_api.dart';

void main() {
  PageFeedbackApi api(Future<http.Response> Function(http.Request) respond) {
    final client = SupabaseClient(
      'https://synthetic.invalid',
      'synthetic-placeholder',
      httpClient: MockClient(respond),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);
    return PageFeedbackApi(client);
  }

  http.Response jsonResponse(http.Request request, Object value) =>
      http.Response(
        jsonEncode(value),
        200,
        request: request,
        headers: {'content-type': 'application/json'},
      );

  test(
    'page reads and clears pin the owner and never send card fields',
    () async {
      final requests = <http.Request>[];
      final remote = api((request) async {
        requests.add(request);
        final saved = {'reason': 'wrong'};
        return jsonResponse(request, request.method == 'GET' ? [saved] : saved);
      });
      final read = await remote.read('one', 'topic');
      expect(read, 'wrong');
      final receipt = await remote.save('one', 'topic', null);
      expect(receipt, read);
      expect(
        requests.last.headers['Prefer'],
        contains('return=representation'),
      );
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.url.path, '/rest/v1/page_feedback');
        expect(request.url.queryParameters['select'], 'reason');
      }
      expect(requests.first.url.queryParameters['user_id'], 'eq.one');
      expect(requests.first.url.queryParameters['node_id'], 'eq.topic');
      expect(
        requests.last.url.queryParameters['on_conflict'],
        'user_id,node_id',
      );
      expect(jsonDecode(requests.last.body), {
        'user_id': 'one',
        'node_id': 'topic',
        'reason': null,
      });
    },
  );

  test(
    'a missing page table fails reads and never acknowledges the write',
    () async {
      final remote = api(
        (request) async => http.Response(
          jsonEncode({'code': 'PGRST205', 'message': 'Table unavailable'}),
          404,
          request: request,
          headers: {'content-type': 'application/json'},
        ),
      );
      // maybeSingle wraps a missing table in an HTTP error. The upsert
      // preserves PostgREST's structured error code.
      await expectLater(
        remote.read('one', 'topic'),
        throwsA(isA<PostgrestException>().having((e) => e.code, 'code', '404')),
      );
      await expectLater(
        remote.save('one', 'topic', 'helpful'),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', 'PGRST205'),
        ),
      );
    },
  );

  test('missing feedback receipts never confirm a clear', () async {
    for (final row in [
      <String, dynamic>{},
      {'reason': 'unknown'},
      {'reason': 1},
    ]) {
      final remote = api((request) async => jsonResponse(request, row));
      await expectLater(remote.save('one', 'topic', null), throwsA(anything));
    }
  });
}
