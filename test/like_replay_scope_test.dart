import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/recall_api.dart';

class _ReplayApi extends RecallApi {
  const _ReplayApi(super.client);

  @override
  Stream<AuthState> get onAuthStateChange => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final missingIdentity in [null, 1, 500]) {
    test(
      'replay likes with missing identity on card $missingIdentity',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = LocalReviewStore();
        for (final (id, reason) in [(500, 'like'), (502, 'delete')]) {
          await store.enqueueFlag({
            'card_id': id,
            'reason': reason,
            'client_id': 'invented-device-$id',
          });
        }

        final writes = <String>[];
        var reconciliationReads = 0;
        var reconciliationRows = 0;
        final client = SupabaseClient(
          'https://replay.invalid',
          '',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            expect(request.url.path, endsWith('/note_flags'));
            final rows = <Map<String, dynamic>>[];
            if (request.method == 'GET') {
              final query = request.url.queryParameters;
              final after = int.parse(query['id']?.substring(3) ?? '0');
              final card = query['card_id'];
              for (var id = after + 1; id <= 1000 && rows.length < 100; id++) {
                if (card != null && card != 'eq.$id') continue;
                rows.add({
                  'id': id,
                  'card_id': id,
                  'client_event_id': id == missingIdentity
                      ? null
                      : 'invented-$id',
                });
              }
              // After the last flag write the controller separately refreshes
              // its account-wide presentation cache. Count only delivery here.
              if (writes.isEmpty) {
                reconciliationReads++;
                reconciliationRows += rows.length;
              }
            } else {
              expect(request.method, 'POST');
              writes.add(jsonDecode(request.body)['reason'] as String);
            }
            return http.Response(
              jsonEncode(rows),
              200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        addTearDown(client.dispose);
        final controller = ReviewController(
          api: _ReplayApi(client),
          engine: FsrsEngine(),
          store: store,
        );
        addTearDown(controller.dispose);

        await controller.syncPending();

        if (missingIdentity == 500) {
          expect(writes, isEmpty);
          expect((await store.flagOutbox()).map((row) => row['reason']), [
            'like',
            'delete',
          ]);
        } else {
          expect(writes, ['delete']);
          expect(await store.flagOutbox(), isEmpty);
          expect((reconciliationReads, reconciliationRows), (2, 1));
        }
      },
    );
  }
}
