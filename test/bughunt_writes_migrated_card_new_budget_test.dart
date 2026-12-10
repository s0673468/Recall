// Bug hunt 2026-12-10 (writes): a card that already has desktop-Anki history
// (lifetime reps carried in `cards.reps`, no Recall review_log rows) is not a
// new card. Its first review in Recall must not use up one of today's
// new-card slots. Health's Recall collector already treats such cards as not
// new (`reps - review_log rows > 0`); the app's daily budget does not.
//
// Invented data only. Card 7 is a mature card imported with 30 desktop reps;
// it was reviewed once in Recall today (cards.reps is now 31, one log row).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/data/recall_api.dart';

http.Response _json(http.BaseRequest request, Object body) => http.Response(
  jsonEncode(body),
  200,
  request: request,
  headers: {'content-type': 'application/json'},
);

void main() {
  test(
    'reviewing a migrated mature card for the first time in Recall does not '
    'consume a new-card slot',
    () async {
      final requests = <http.BaseRequest>[];
      final migratedCard = {
        'id': 7,
        'guid': 'invented-guid-7',
        'stability': 120.0,
        'difficulty': 5.0,
        'due': '2027-03-01T12:00:00.000Z',
        'state': 2,
        'reps': 31, // 30 desktop reps + today's Recall review
        'lapses': 2,
        'last_review': '2026-12-10T12:00:00.000Z',
        'cloud_seen': true,
        'notes': {
          'front': 'invented front',
          'back': 'invented back',
          'has_latex': false,
          'deck_id': 1,
          'latex_svg': null,
          'tags': '',
        },
      };
      final client = SupabaseClient(
        'https://example.supabase.co',
        'anon-key',
        httpClient: MockClient((request) async {
          requests.add(request);
          final url = request.url;
          final query = url.query;
          if (url.path.endsWith('/review_log')) {
            // Keyset follow-up page: nothing more.
            if (url.queryParameters.containsKey('id')) {
              return _json(request, <Object>[]);
            }
            // Prior-day history for today's cards: none in Recall.
            if (query.contains('card_id=in.') &&
                query.contains('rating_at=lt.') &&
                !query.contains('rating_at=gte.')) {
              return _json(request, <Object>[]);
            }
            // Today's rows, or the card's full Recall history: one review.
            // Like PostgREST, embed the card's counters only when the select
            // asks for them.
            final embedsReps = (url.queryParameters['select'] ?? '').contains(
              'reps',
            );
            return _json(request, [
              {
                'id': 100,
                'card_id': 7,
                'rating': 3,
                if (embedsReps) 'cards': {'reps': migratedCard['reps']},
              },
            ]);
          }
          if (url.path.endsWith('/cards')) {
            // The due and new queue reads are empty; a lookup of card 7
            // itself returns its counters.
            if (url.queryParameters.containsKey('state')) {
              return _json(request, <Object>[]);
            }
            if (query.contains('id=in.') || query.contains('id=eq.7')) {
              return _json(request, [migratedCard]);
            }
          }
          return _json(request, <Object>[]);
        }),
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      addTearDown(client.dispose);

      await RecallApi(
        client,
        clock: () => DateTime.utc(2026, 12, 10, 18),
      ).fetchQueue(newLimit: 20);

      final newRequest = requests.singleWhere(
        (request) =>
            request.url.path.endsWith('/cards') &&
            request.url.queryParameters['state'] == 'eq.0',
        orElse: () => throw TestFailure(
          'No new-card page was requested: the whole budget was consumed.\n'
          '${requests.map((r) => r.url).join('\n')}',
        ),
      );
      expect(
        newRequest.url.queryParameters['limit'],
        '20',
        reason:
            'Card 7 has 30 desktop reps; its first Recall review is not an '
            'introduction, so all 20 new-card slots should remain.',
      );
    },
  );

  test('in a selected deck, a truly new card still uses a slot beside a '
      'migrated card', () async {
    // Card 8 is new in Recall: two reviews today, reps 2. Card 7 keeps its
    // 30 desktop reps. Only card 8 is an introduction.
    final requests = <http.BaseRequest>[];
    final client = SupabaseClient(
      'https://example.supabase.co',
      'anon-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        final url = request.url;
        if (url.path.endsWith('/review_log')) {
          final query = url.queryParameters;
          if (query.containsKey('id') || query.containsKey('card_id')) {
            return _json(request, <Object>[]);
          }
          expect(query['select'], contains('reps'));
          expect(query['cards.notes.deck_id'], 'eq.1');
          return _json(request, [
            {
              'id': 100,
              'card_id': 7,
              'cards': {'reps': 31},
            },
            {
              'id': 101,
              'card_id': 8,
              'cards': {'reps': 2},
            },
            {
              'id': 102,
              'card_id': 8,
              'cards': {'reps': 2},
            },
          ]);
        }
        return _json(request, <Object>[]);
      }),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);

    await RecallApi(
      client,
      clock: () => DateTime.utc(2026, 12, 10, 18),
    ).fetchQueue(deckId: 1, newLimit: 20);

    final newRequest = requests.singleWhere(
      (request) =>
          request.url.path.endsWith('/cards') &&
          request.url.queryParameters['state'] == 'eq.0',
    );
    expect(newRequest.url.queryParameters['limit'], '19');
  });

  test('a desktop card reset with Forget still uses a new-card slot', () async {
    // Card 9 was reset with Anki's Forget: state 0 with 5 desktop reps kept.
    // Recall served it as new; today's first review landed in Learning.
    final requests = <http.BaseRequest>[];
    final client = SupabaseClient(
      'https://example.supabase.co',
      'anon-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        final url = request.url;
        if (url.path.endsWith('/review_log')) {
          final query = url.queryParameters;
          if (query.containsKey('id') || query.containsKey('card_id')) {
            return _json(request, <Object>[]);
          }
          expect(query['select'], contains('state_after'));
          return _json(request, [
            {
              'id': 200,
              'card_id': 9,
              'state_after': 1,
              'cards': {'reps': 7},
            },
            {
              'id': 201,
              'card_id': 9,
              'state_after': 2,
              'cards': {'reps': 7},
            },
          ]);
        }
        return _json(request, <Object>[]);
      }),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);

    await RecallApi(
      client,
      clock: () => DateTime.utc(2026, 12, 10, 18),
    ).fetchQueue(newLimit: 20);

    final newRequest = requests.singleWhere(
      (request) =>
          request.url.path.endsWith('/cards') &&
          request.url.queryParameters['state'] == 'eq.0',
    );
    expect(newRequest.url.queryParameters['limit'], '19');
  });
}
