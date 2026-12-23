// Throwaway: a pretend phone, network and server, driven like a person would,
// checked against a small ledger of what should have been saved.
//
//   FROM, TO     seeds
//   MODE         phone (native locks and the background sender) | web | both
//   STORAGE      1: the phone's storage also fails now and then
//   REFRESH      0: never "Refresh" while an Undo is still running
//   TRACE        print the whole story of one seed
//   OUT          a folder for the stories of the first runs of each mismatch
//
// The ledger never looks inside the app. It knows what was tapped, what the
// screen then showed, and which requests left the phone.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show User;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

import 'support/recall_test_harness.dart';

final _t0 = DateTime.utc(2026, 10, 26, 12);
const _me = 'invented-owner';
const _cards = 14;

// ---------------------------------------------------------------- the server

class Row {
  Row(this.id, this.state, this.s, this.d, this.due, this.last, this.reps);
  final int id;
  int state;
  double? s, d;
  DateTime? due, last;
  int reps;
  int lapses = 0;
  Row copy() => Row(id, state, s, d, due, last, reps)..lapses = lapses;
}

class Server {
  final rows = <int, Row>{};
  final log = <({int card, int rating, DateTime at, String event})>[];
  final flags =
      <({int card, String reason, String event, bool mine, List<bool> open})>[];

  int applyReview(Map<String, dynamic> e) {
    final card = (e['card_id'] as num).toInt();
    final event = e['client_id'] as String;
    final seen = log.indexWhere((r) => r.card == card && r.event == event);
    if (seen >= 0) return seen + 1;
    final at = DateTime.parse(e['last_review'] as String).toUtc();
    final row = rows[card]!;
    row.reps++;
    if (e['lapsed'] == true) row.lapses++;
    if (row.last == null || at.isAfter(row.last!)) {
      row
        ..s = (e['stability'] as num?)?.toDouble()
        ..d = (e['difficulty'] as num?)?.toDouble()
        ..due = DateTime.parse(e['due'] as String).toUtc()
        ..state = (e['state'] as num).toInt()
        ..last = at;
    }
    log.add((card: card, rating: (e['rating'] as num).toInt(), at: at, event: event));
    return log.length;
  }

  // An insert that ignores a copy, and an update that only finds open rows.
  void applyFlag(Map<String, dynamic> e, {bool mine = true}) {
    final card = (e['card_id'] as num).toInt();
    final event = e['client_id'] as String;
    if (flags.any((f) => f.card == card && f.event == event)) return;
    flags.add((card: card, reason: e['reason'] as String, event: event, mine: mine, open: [true]));
  }

  void dismiss(int card, String event) {
    for (final f in flags) {
      if (f.card == card && f.event == event) f.open[0] = false;
    }
  }

  Set<int> get hidden => {for (final f in flags) if (f.open[0]) f.card};
}

// ------------------------------------------------- the phone and its network

class Engine {
  Engine(this.name, this.proc);
  final String name;
  final Proc proc;
  late final Zone zone;
  bool get dead => proc.dead;
  static Engine? get here => Zone.current[#engine] as Engine?;
}

class Proc {
  bool dead = false;
  late final Engine ui;
  late final ReviewController c;
  late final Api api;
  bool ready = false, active = false;
}

Future<T> never<T>() => Completer<T>().future;

Future<void> quietly(Future<void> work) async {
  try {
    await work;
  } catch (_) {}
}

class Net {
  Net(this.w);
  final World w;
  bool up = true, hangs = false, clean = false;
  int lag = 60; // typical ms one way
  double drop = 0, lostReply = 0;
  final flying = <({Engine e, void Function(bool land) settle})>{};
  final left = <String>{}; // ratings whose request has left the phone

  Future<T> call<T>(String what, T Function() serve, {int weight = 1}) {
    final e = Engine.here!;
    if (e.dead) return never();
    final r = w.rnd;
    final done = Completer<T>();
    void fail(int ms) => Timer(Duration(milliseconds: ms), () {
      if (!e.dead) done.completeError(StateError('invented network: $what'));
    });
    int ms(int typical) => clean ? 5 : 1 + r.nextInt(typical * 2 * weight);
    if (!up && !hangs) {
      fail(ms(50));
      return done.future;
    }
    var landed = false;
    late final ({Engine e, void Function(bool land) settle}) flight;
    flight = (
      e: e,
      settle: (land) {
        if (landed) return;
        landed = true;
        flying.remove(flight);
        if (land) serve();
      },
    );
    flying.add(flight);
    Timer(Duration(milliseconds: ms(lag)), () {
      if (landed) return;
      landed = true;
      flying.remove(flight);
      if (!up || (!clean && r.nextDouble() < drop)) {
        fail(hangs ? 5000 + r.nextInt(40000) : ms(200));
        return;
      }
      final T reply = serve();
      Timer(Duration(milliseconds: ms(lag)), () {
        if (e.dead) return;
        if (!up || (!clean && r.nextDouble() < lostReply)) {
          w.say('      reply lost: $what');
          fail(hangs ? 5000 + r.nextInt(40000) : ms(200));
        } else {
          done.complete(reply);
        }
      });
    });
    return done.future;
  }
}

class Api extends FakeRecallApi {
  Api(this.w) : super(const []) {
    user = User(
      id: _me, appMetadata: const {}, userMetadata: const {},
      aud: 'authenticated', createdAt: '',
    );
  }
  final World w;
  Net get net => w.net;
  Server get s => w.server;

  static String key(int card, DateTime at) => '$card@${at.toIso8601String()}';

  @override
  Future<int?> applyReview(Map<String, dynamic> e) {
    final entry = Map<String, dynamic>.from(e);
    final card = (e['card_id'] as num).toInt();
    if (!Engine.here!.dead) {
      net.left.add(key(card, DateTime.parse(e['last_review'] as String).toUtc()));
      w.say('      sending rating of $card (${e['rating']}) from ${Engine.here!.name}');
    }
    return net.call('rating $card', () {
      w.say('      server has rating of $card (${e['rating']})');
      return s.applyReview(entry);
    });
  }

  @override
  Future<void> applyFlag(Map<String, dynamic> e) {
    final entry = Map<String, dynamic>.from(e);
    return net.call('flag ${e['card_id']}', () {
      w.say('      server has ${e['reason']} of ${e['card_id']}');
      s.applyFlag(entry);
    });
  }

  @override
  Future<void> dismissFlag({required int cardId, required String clientEventId}) =>
      net.call('withdraw $cardId', () {
        w.say('      server withdraws the flag of $cardId');
        s.dismiss(cardId, clientEventId);
      });

  @override
  Future<Set<int>> fetchHiddenCardIds() async =>
      {for (final f in await fetchHiddenFlags()) f.cardId};

  @override
  Future<Set<HiddenFlag>> fetchHiddenFlags() => net.call(
    'hidden cards',
    () => {for (final f in s.flags) if (f.open[0]) (cardId: f.card, clientId: f.event)},
  );

  @override
  Future<List<Map<String, dynamic>>> fetchLikedFlags({int? cardId}) =>
      net.call('likes', () => <Map<String, dynamic>>[]);

  @override
  Future<List<DeckRow>> fetchDecks() =>
      net.call('decks', () => const [DeckRow(deckId: 1, name: 'Invented')]);

  @override
  Future<FsrsSettings?> fetchFsrsSettings() => net.call('fsrs', () => null);

  @override
  Future<Map<int, ({int due, int neu})>> fetchDeckCounts() => net.call(
    'counts',
    () => {1: (due: s.rows.values.where((r) => r.state != 0 && !r.due!.isAfter(w.now)).length, neu: 0)},
  );

  @override
  Future<List<ReviewLogEntry>> fetchReviewLog({int days = 190}) => net.call(
    'log',
    () => [
      for (final e in s.log)
        ReviewLogEntry(at: e.at.toLocal(), rating: e.rating, cardId: e.card, clientEventId: e.event, device: 'test'),
    ],
  );

  @override
  Future<List<({int deckId, DateTime due})>> fetchDeckDueDates({
    required Set<int> includedDeckIds,
    Set<int> excludeCardIds = const {},
    bool Function()? stopped,
  }) => net.call('due dates', () => const []);

  @override
  Future<List<ReviewCard>> fetchQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int newLimit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) {
    queueFetches++;
    final without = {...excludeCardIds};
    return net.call('queue', () => w.serverQueue(without), weight: w.slowQueue);
  }
}

final _watch = {
  for (final s in const String.fromEnvironment('WATCH').split(',')) ?int.tryParse(s),
};

class Disk extends SharedPreferencesStorePlatform {
  Disk(this.w);
  final World w;
  final data = <String, Object>{};

  Future<T> _io<T>(T Function() commit, {bool write = false}) async {
    final e = Engine.here;
    if (e == null) return commit();
    if (e.dead) return never();
    final r = w.rnd;
    Future<void> pause() async {
      if (w.net.clean || r.nextBool()) return;
      await Future<void>.delayed(Duration(milliseconds: r.nextInt(w.diskLag) + 1));
    }

    await pause();
    if (e.dead) return never();
    final undoing = w.tap?.kind == 'undo' && !w.tap!.done && e.name == 'app';
    if (!write && undoing && w.storageFails && !w.net.clean && r.nextInt(6) == 0) {
      w.say('      storage can’t be read');
      throw PlatformException(code: 'invented');
    }
    if (write && w.storageFails && !w.net.clean && r.nextInt(undoing ? 4 : 14) == 0) {
      switch (r.nextInt(3)) {
        case 0:
          w.say('      storage refuses');
          return false as T;
        case 1:
          w.say('      storage throws, nothing written');
          throw PlatformException(code: 'invented');
        default:
          commit();
          w.say('      storage throws, but it was written');
          throw PlatformException(code: 'invented');
      }
    }
    final result = commit();
    await pause();
    if (e.dead) return never();
    return result;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) => _io(() {
    data[key] = value;
    if (_watch.contains(w.seed) && key.contains('snapshot')) {
      w.say('      saved queue: ${[
        for (final x in (jsonDecode(value as String) as Map)['queue'] as List)
          '${x['card_id'] ?? x['id']}${x['state'] == 2 ? '' : 's${x['state']}'}'
              '(${(x['stability'] as num?)?.toStringAsFixed(1)})',
      ].join(' ')}');
    }
    return true;
  }, write: true);

  @override
  Future<bool> remove(String key) => _io(() {
    data.remove(key);
    return true;
  });

  @override
  Future<bool> clear() => throw UnimplementedError();

  @override
  Future<Map<String, Object>> getAll() =>
      getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: 'flutter.')));

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters p) => _io(() => {
    for (final e in data.entries)
      if (e.key.startsWith(p.filter.prefix) &&
          (p.filter.allowList == null || p.filter.allowList!.contains(e.key)))
        e.key: e.value,
  });
}

/// ReviewEngineLocks.kt: one storage lock, one two-minute sending lease.
class Locks {
  Locks(this.w);
  final World w;
  Engine? owner;
  final waiting = <(Engine, Completer<void>)>[];
  final drainWaiting = <(Engine, Completer<int?>)>[];
  ({Engine e, int token, DateTime until})? lease;
  var next = 0;

  ({Engine e, int token, DateTime until})? get live {
    if (lease != null && !w.now.isBefore(lease!.until)) lease = null;
    return lease;
  }

  int? take(Engine e) {
    if (live != null) return null;
    lease = (e: e, token: ++next, until: w.now.add(const Duration(minutes: 2)));
    return next;
  }

  void grant() {
    if (live == null && drainWaiting.isNotEmpty) {
      final (e, done) = drainWaiting.removeAt(0);
      done.complete(take(e));
    }
    if (drainWaiting.isNotEmpty && lease != null) {
      Timer(lease!.until.difference(w.now), grant);
    }
  }

  void release(Engine e) {
    if (!identical(owner, e)) return;
    owner = null;
    if (waiting.isNotEmpty) {
      final (next, done) = waiting.removeAt(0);
      owner = next;
      done.complete();
    }
  }

  void kill() {
    owner = null;
    waiting.clear();
    drainWaiting.clear();
    lease = null;
  }

  Future<Object?> call(MethodCall m) async {
    final e = Engine.here!;
    if (e.dead) return never();
    switch (m.method) {
      case 'acquireOutbox':
        if (owner == null) {
          owner = e;
        } else {
          final done = Completer<void>();
          waiting.add((e, done));
          await done.future;
        }
      case 'releaseOutbox':
        release(e);
      case 'acquireDrain':
        final token = take(e);
        if (token != null) return token;
        if (e.name == 'app' && live!.e.name != 'app') {
          final done = Completer<int?>();
          drainWaiting.add((e, done));
          grant();
          return done.future;
        }
        return null;
      case 'renewDrain':
        final now = live;
        if (now == null || !identical(now.e, e) || now.token != m.arguments) return false;
        lease = (e: e, token: now.token, until: w.now.add(const Duration(minutes: 2)));
        return true;
      case 'releaseDrain':
        if (live != null && identical(lease!.e, e) && lease!.token == m.arguments) lease = null;
        grant();
    }
    return null;
  }
}

// ----------------------------------------------------- what should be saved

enum Fate { stands, takenBack, either }

class Step {
  Step.rate(this.card, this.value, this.at, this.proc) : reason = null;
  Step.hide(this.card, this.reason, this.at, this.proc) : value = 0;
  final int card, value;
  final String? reason;
  final DateTime at;
  final Proc? proc;
  Fate fate = Fate.either;
  String why = '';
  Step? orElse; // exactly one of the two is saved
  bool get isRating => reason == null;
  @override
  String toString() =>
      '${isRating ? 'rate $card=$value' : '$reason $card'} ${fate.name}${why.isEmpty ? '' : ' ($why)'}';
}

class Tap {
  Tap(this.kind, this.step);
  final String kind; // rate, hide, undo
  final Step step;
  bool done = false;
  int reviewed = 0;
  Object? error;
  String? noticeBefore;
  int? front;
}

class World {
  World(this.seed, this.async, {required this.phone, required this.storageFails, required this.refreshInUndo})
    : rnd = Random(seed) {
    net = Net(this);
    disk = Disk(this);
    locks = Locks(this);
  }
  final int seed;
  final FakeAsync async;
  final bool phone, storageFails, refreshInUndo;
  final Random rnd;
  final server = Server();
  late final Net net;
  late final Disk disk;
  late final Locks locks;
  final base = <int, Row>{};
  final steps = <Step>[];
  final story = <String>[];
  final faults = <String>{};
  final notes = <String>{};
  int slowQueue = 1, diskLag = 6;
  Proc? proc;
  Tap? tap;
  int? backInFront; // the card the last Undo brought back
  String? script;
  int kills = 0, undos = 0, uploads = 0;

  DateTime get now => _t0.add(async.elapsed);
  ReviewController get c => proc!.c;
  bool chance(double p) => rnd.nextDouble() < p;
  void say(String what) =>
      story.add('${(async.elapsed.inMilliseconds / 1000).toStringAsFixed(3).padLeft(9)} $what');
  void fault(String what, [String detail = '']) {
    faults.add(what);
    say('  !!!! $what $detail');
  }

  void note(String what, [String detail = '']) {
    notes.add(what);
    say('  ---- $what $detail');
  }

  void wait(int ms) => async.elapse(Duration(milliseconds: ms));

  List<ReviewCard> serverQueue(Set<int> without) {
    final due = [
      for (final r in server.rows.values)
        if (!without.contains(r.id) && r.state != 0 && !r.due!.isAfter(now)) r,
    ]..sort((a, b) => a.due!.compareTo(b.due!) != 0 ? a.due!.compareTo(b.due!) : a.id - b.id);
    final rest = [
      for (final r in server.rows.values)
        if (!without.contains(r.id) &&
            (r.state == 0 || ((r.state == 1 || r.state == 3) && r.due!.isAfter(now))))
          r,
    ];
    return [for (final r in [...due, ...rest]) card(r)];
  }

  ReviewCard card(Row r) => testCard(
    id: r.id, state: r.state, stability: r.s, difficulty: r.d, due: r.due,
    lastReview: r.last, reps: r.reps, lapses: r.lapses,
  );

  // ---- processes

  Engine engine(String name, Proc p) {
    final e = Engine(name, p);
    e.zone = Zone.current.fork(
      zoneValues: {#engine: e},
      specification: ZoneSpecification(
        handleUncaughtError: (_, _, _, error, stack) {
          if (e.dead) return;
          final own = '$error'.contains('invented') || '$error'.contains('refused') ||
              error is LocalOutboxWriteException;
          if (storageFails && own) {
            note('error reported by the app');
          } else {
            fault('CRASH', '$error\n${'$stack'.split('\n').take(8).join('\n')}');
          }
        },
      ),
    );
    return e;
  }

  LocalReviewStore openStore() {
    SharedPreferences.resetStatic();
    return LocalReviewStore(androidLocks: phone);
  }

  void start() {
    final p = proc = Proc();
    p.ui = engine('app', p);
    p.ui.zone.run(() async {
      final store = openStore();
      p.api = Api(this);
      p.c = ReviewController(
        api: p.api, engine: FsrsEngine(clock: () => now), store: store, clock: () => now,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
        reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
      )..addListener(() {});
      p.ready = true;
      while (true) {
        try {
          await store.activateOwner(_me);
          p.active = true;
          break;
        } catch (_) {}
      }
      quietly(p.c.load());
    });
    say('app opens');
  }

  void kill() {
    final p = proc!;
    // The account's one-time move holds a static lock, which a real kill would
    // take with it and this one would not.
    for (var i = 0; !p.active && i < 1000; i++) {
      wait(5);
    }
    settleTapAtKill();
    backInFront = null;
    for (final s in steps) {
      // Nobody can know what such a phone kept.
      if (identical(s.proc, p) && s.why == 'told: try again' && s.fate == Fate.stands &&
          !(s.isRating && net.left.contains(Api.key(s.card, s.at)))) {
        s.fate = Fate.either;
      }
    }
    say('APP KILLED${tap == null || tap!.done ? '' : ' during ${tap!.kind}'}');
    tap = null;
    kills++;
    p.dead = true;
    locks.kill();
    for (final f in [...net.flying]) {
      f.settle(rnd.nextBool()); // it was on its way: it lands or it doesn't
    }
    if (p.ready) p.ui.zone.run(p.c.dispose);
    proc = null;
  }

  /// The phone's own sender: android_review_upload.dart with this network.
  void upload() {
    final p = proc ?? (Proc()..ready = false);
    final e = engine('background', p);
    uploads++;
    say('background sender');
    e.zone.run(() async {
      final store = openStore();
      final api = Api(this);
      final scope = LocalReviewStore.reviewScopeForOwner(_me);
      final cutoff = now.subtract(ReviewController.interactiveReviewSyncDelay);
      final held = <Object?>{};
      DateTime? at(Map<String, dynamic> e) => DateTime.tryParse('${e['last_review']}');
      try {
        await ReviewOutboxDrain(store).run(
          ownerScope: scope, ownsSession: () => true, applyReview: api.applyReview,
          timeout: const Duration(seconds: 15), clock: () => now, parked: {},
          onPending: (pending) {
            final recent = pending.where((e) => e['delivery_attempted'] == false);
            if (recent.any((e) => at(e)?.isAfter(cutoff) == true)) {
              held.addAll(recent.toList().reversed
                  .take(ReviewController.interactiveReviewUndoLimit)
                  .map((e) => e['client_id']));
            }
          },
          canSend: (e) =>
              e['delivery_attempted'] == true ||
              (!held.contains(e['client_id']) && at(e) != null && !at(e)!.isAfter(cutoff)),
          canBatchMark: (_) => false,
        );
      } catch (_) {}
    });
    if (proc == null) {
      wait(60000);
      p.dead = true;
      locks.kill();
      for (final f in [...net.flying]) {
        f.settle(rnd.nextBool());
      }
    }
  }

  // ---- a person's taps

  bool get cardOnScreen {
    if (proc == null || !proc!.ready) return false;
    final s = c.state;
    return s.current != null && !s.loading && !(s.error != null && s.queue.isEmpty);
  }

  bool get busy => c.undoInFlight || c.rateInFlight || (tap != null && !tap!.done && tap!.kind != 'undo');

  String get screen {
    final s = c.state;
    return '[${s.queue.skip(s.index).map((x) => x.id).join(' ')}]${s.loading ? ' loading' : ''}'
        '${s.offline ? ' offline' : ''}${c.canUndo ? ' undo' : ''}${c.flagNotice == null ? '' : ' "${c.flagNotice}"'}';
  }

  void run(Tap t, Future<void> Function() action) {
    tap = t;
    backInFront = null;
    final p = proc!;
    t
      ..reviewed = c.state.reviewedThisSession
      ..noticeBefore = c.flagNotice
      ..front = c.state.current?.id;
    p.ui.zone.run(() {
      void finish(Object? error) {
        if (p.dead) return;
        t
          ..done = true
          ..error = error;
        settle(t);
      }

      action().then((_) => finish(null), onError: (Object e) => finish(e));
    });
  }

  void flip() {
    if (cardOnScreen && !c.state.showBack) proc!.ui.zone.run(c.flip);
  }

  Step? doubtful(int card) {
    for (final s in steps.reversed) {
      if (s.isRating && s.card == card && identical(s.proc, proc)) {
        return s.why == 'told: could not confirm' ? s : null;
      }
    }
    return null;
  }

  void rate(Rating rating) {
    final card = c.state.current!.id;
    final step = Step.rate(card, rating.value, now, proc)..orElse = doubtful(card);
    steps.add(step);
    say('rate $card ${rating.name}   $screen');
    checkCopy(c.state.current!);
    run(Tap('rate', step), () => c.rate(rating));
  }

  void hide(String reason) {
    final step = Step.hide(c.state.current!.id, reason, now, proc);
    steps.add(step);
    say('$reason ${step.card}   $screen');
    run(Tap('hide', step), () => c.hideCurrent(reason));
  }

  bool get undoOffered => proc != null && proc!.ready && c.canUndo && !c.undoInFlight && !busy;

  void undo() {
    final mine = steps.where((s) => identical(s.proc, proc) &&
        (s.fate == Fate.stands || s.why == 'said again after a doubt'));
    if (mine.isEmpty) {
      fault('UNDO OFFERED FOR NOTHING', screen);
      return;
    }
    if (_undoWords.contains(c.flagNotice)) wait(3100); // he reads that line first
    if (!undoOffered) return;
    undos++;
    final target = mine.last;
    say('UNDO (${target.isRating ? 'rating' : target.reason} of ${target.card})   $screen');
    run(Tap('undo', target), c.undo);
  }

  static const _undoWords = {
    ReviewController.undoneNotice, ReviewController.undoSentNotice,
    ReviewController.undoMaybeSentNotice, ReviewController.undoNotSavedNotice,
  };

  void refresh() {
    say('refresh   $screen');
    if (!c.undoInFlight) backInFront = null;
    proc!.ui.zone.run(() => quietly(c.refresh()));
  }

  void resume() {
    say('back to the app');
    if (!c.undoInFlight) backInFront = null;
    proc!.ui.zone.run(() {
      quietly(c.syncPending(preserveUndo: true));
      quietly(c.refreshIfIdle(maxAge: phone ? const Duration(minutes: 15) : Duration.zero));
    });
  }

  void reconnect() {
    if (proc?.ready != true) return;
    proc!.ui.zone.run(() => quietly(c.syncPending(preserveUndo: true)));
  }

  void settle(Tap t) {
    final s = t.step;
    switch (t.kind) {
      case 'rate':
        if (c.state.reviewedThisSession > t.reviewed) {
          s.fate = Fate.stands;
          if (s.orElse != null) {
            s.fate = Fate.either;
            s.orElse!.fate = Fate.either;
            s.why = 'said again after a doubt';
          }
        } else if (c.flagNotice == ReviewController.saveUnconfirmedNotice) {
          s
            ..fate = Fate.either
            ..why = 'told: could not confirm';
        } else {
          s
            ..fate = Fate.takenBack
            ..why = c.flagNotice == ReviewController.saveRefusedNotice ? 'told: not saved' : 'tap ignored';
          note(s.why, screen);
        }
      case 'hide':
        final told = c.flagNotice == 'Marked for deletion' || c.flagNotice == 'Hidden until Sunday review';
        if (told && t.error == null) {
          s.fate = Fate.stands;
        } else if (c.flagNotice == ReviewController.saveUnconfirmedNotice) {
          s
            ..fate = Fate.either
            ..why = 'told: could not confirm';
        } else {
          s
            ..fate = Fate.takenBack
            ..why = 'hide not accepted';
          note(s.why, screen);
        }
      case 'undo':
        // Done, too late or not saved: nothing else is allowed.
        final sent = s.isRating && net.left.contains(Api.key(s.card, s.at));
        final said = c.flagNotice == t.noticeBefore ? null : c.flagNotice;
        final front = c.state.current?.id;
        if (front == s.card && !_undoWords.contains(said)) {
          s
            ..fate = Fate.takenBack
            ..why = 'Undo';
          backInFront = s.card;
          if (sent) {
            s.fate = Fate.stands;
            fault('UNDO SHOWS A CARD WHOSE RATING STANDS', screen);
          }
        } else if (said == ReviewController.undoneNotice) {
          s
            ..fate = Fate.takenBack
            ..why = 'Undo, said so';
          if (!server.flags.any((f) => !f.mine && f.card == s.card)) {
            fault('UNDO KEEPS THE CARD AWAY', screen);
          }
          if (sent) fault('UNDO SAYS DONE BUT THE RATING STANDS', screen);
        } else if (said == ReviewController.undoSentNotice || said == ReviewController.undoMaybeSentNotice) {
          s.why = 'told: sent';
          if (!sent) fault('UNDO SAYS SENT AND IT IS NOT', screen);
        } else if (said == ReviewController.undoNotSavedNotice) {
          s.why = 'told: try again';
          if (!storageFails) fault('UNDO FAILS ON A HEALTHY PHONE', screen);
          if (!sent && !c.canUndo) fault('UNDO SAYS TRY AGAIN WITHOUT A BUTTON', screen);
        } else {
          fault('UNDO ENDS IN SILENCE', screen);
          if (!sent) {
            s
              ..fate = Fate.either
              ..why = 'silent Undo';
          }
        }
        final shown = c.state.current?.id;
        if (shown != null && !c.state.loading && c.hiddenCardIds.contains(shown)) {
          fault('HIDDEN CARD SHOWN AFTER UNDO', '$shown $screen');
        }
    }
    say('   -> $s   $screen');
  }

  /// What he rates must be the card as the ratings that stand have left it.
  void checkCopy(ReviewCard shown) {
    final mine = steps.where((s) => s.isRating && s.card == shown.id && s.at.isBefore(now)).toList();
    if (base[shown.id]!.state != 2 || mine.any((s) => s.fate == Fate.either)) return;
    final want = replay(shown.id, [
      for (final s in mine) if (s.fate == Fate.stands && !identical(s, steps.last)) (s.value, s.at),
    ]);
    if ((shown.stability! - want.s!).abs() > 1e-6) {
      fault('RATED FROM AN OUT-OF-DATE COPY', '${shown.id}: s ${shown.stability}/${want.s} '
          'last ${shown.lastReview}/${want.last} state ${shown.state}/${want.state}');
    }
  }

  /// The plain fsrs package, fed with ratings in the order he gave them.
  Row replay(int id, List<(int, DateTime)> ratings) {
    final scheduler = fsrs.Scheduler(enableFuzzing: false);
    final want = base[id]!.copy();
    for (final (value, at) in ratings) {
      final next = scheduler.reviewCard(
        fsrs.Card(
          cardId: id, state: want.state == 2 ? fsrs.State.review : fsrs.State.relearning,
          step: want.state == 3 ? 0 : null, stability: want.s, difficulty: want.d, due: want.due, lastReview: want.last,
        ),
        Rating.values.firstWhere((r) => r.value == value),
        reviewDateTime: at,
      ).card;
      want
        ..s = next.stability
        ..d = next.difficulty
        ..due = next.due
        ..state = next.state == fsrs.State.review ? 2 : 3
        ..last = at;
    }
    return want;
  }

  void settleTapAtKill() {
    final t = tap;
    if (t == null || t.done) return;
    final s = t.step;
    switch (t.kind) {
      case 'rate' when c.state.reviewedThisSession > t.reviewed:
        s.fate = s.orElse == null ? Fate.stands : Fate.either;
      case 'hide' when c.flagNotice != t.noticeBefore && c.state.current?.id != s.card:
        s.fate = Fate.stands;
      case 'undo' when c.state.current?.id == s.card && (t.front != s.card || !c.undoInFlight):
        s.fate = Fate.takenBack;
      default:
        s
          ..fate = Fate.either
          ..why = 'killed during ${t.kind}';
        if (t.kind == 'undo' && s.isRating && net.left.contains(Api.key(s.card, s.at))) {
          s.fate = Fate.stands;
        }
    }
  }

  // ---- checks

  static bool mayComeBackSoon(int stateBefore, int rating) => switch (stateBefore) {
    2 => rating == 1,
    3 => rating <= 2,
    _ => rating != 4,
  };

  /// Nothing running: what is in front of him must fit the ledger.
  void look() {
    if (!cardOnScreen || busy) return;
    final ahead = {for (final x in c.state.queue.skip(c.state.index)) x.id};
    final hiddenNow = c.hiddenCardIds;
    if (hiddenNow.contains(c.state.current!.id)) {
      final here = c.state.current!.id;
      server.flags.any((f) => !f.mine && f.card == here)
          ? note('known, not Undo: a card hidden on another device still shows', screen)
          : fault('HIDDEN CARD ON SCREEN', screen);
    }
    final back = backInFront;
    if (back != null && c.state.current!.id != back && !server.flags.any((f) => !f.mine && f.card == back)) {
      fault('CARD THAT CAME BACK IS NOT IN FRONT', '$back $screen');
      backInFront = null;
    }
    for (final id in base.keys) {
      final mine = steps.where((s) => s.card == id && s.isRating && s.fate == Fate.stands);
      final unsure = steps.any((s) => s.card == id && s.fate == Fate.either);
      final hiddenByMe = steps.any((s) => s.card == id && !s.isRating && s.fate == Fate.stands);
      final elsewhere = server.flags.any((f) => !f.mine && f.card == id);
      if (hiddenByMe && ahead.contains(id)) fault('CARD HE HID IS IN THE QUEUE', '$id $screen');
      if (mine.isNotEmpty) {
        final last = mine.last;
        final soon = mine.length > 1 || base[id]!.state != 2 || mayComeBackSoon(2, last.value);
        if (!soon && ahead.contains(id)) note('rated card is ahead again', '$id $screen');
      } else if (!hiddenByMe && !elsewhere && !unsure && !hiddenNow.contains(id) && !ahead.contains(id)) {
        final undone = steps.any((s) => s.card == id && s.fate == Fate.takenBack && s.why.startsWith('Undo'));
        undone && !storageFails
            ? fault('CARD HE TOOK BACK IS MISSING', '$id $screen')
            : note(undone ? 'after a save error the card he took back waits for the next load'
                  : 'waiting card missing until the next load', '$id $screen');
      }
    }
  }

  void verify() {
    // Ratings: which stand, their value, their order.
    final seen = <String, int>{};
    for (final e in server.log) {
      seen.update(Api.key(e.card, e.at), (n) => n + 1, ifAbsent: () => 1);
    }
    final known = <String>{};
    for (final s in steps.where((s) => s.isRating)) {
      final key = Api.key(s.card, s.at);
      known.add(key);
      final n = seen[key] ?? 0;
      if (n > 1) fault('RATING DOUBLED', '$s');
      if (s.fate == Fate.stands && n == 0) fault('RATING LOST', '$s');
      if (s.fate == Fate.takenBack && n > 0) fault('RATING SENT AFTER IT WAS TAKEN BACK', '$s');
      if (s.orElse != null && s.why.startsWith('said again')) {
        final both = n + (seen[Api.key(s.orElse!.card, s.orElse!.at)] ?? 0);
        if (both != 1) fault(both == 0 ? 'RATING LOST' : 'RATING DOUBLED', '$s or ${s.orElse}');
      }
      for (final e in server.log) {
        if (Api.key(e.card, e.at) == key && e.rating != s.value) fault('RATING WRONG', '$s got ${e.rating}');
      }
    }
    for (final e in server.log) {
      if (!known.contains(Api.key(e.card, e.at))) fault('RATING FROM NOWHERE', '$e');
    }
    for (var i = 1; i < server.log.length; i++) {
      final e = server.log[i];
      if (server.log.take(i).any((x) => x.card == e.card && x.at.isAfter(e.at))) {
        fault('RATINGS OF ONE CARD OUT OF ORDER', '$e');
      } else if (e.at.isBefore(server.log[i - 1].at)) {
        note('ratings of different cards arrive in another order', '$e');
      }
    }
    // Hidden cards and deletions.
    for (final id in base.keys) {
      final mine = steps.where((s) => !s.isRating && s.card == id);
      final must = mine.where((s) => s.fate == Fate.stands).toList();
      final may = mine.where((s) => s.fate == Fate.either).toList();
      final open = [for (final f in server.flags) if (f.mine && f.open[0] && f.card == id) f.reason];
      final rest = [...open];
      for (final s in must) {
        if (!rest.remove(s.reason)) fault('HIDE OR DELETION VANISHED', '$s');
      }
      for (final s in may) {
        rest.remove(s.reason);
      }
      if (rest.isNotEmpty) {
        fault('HIDE OR DELETION STAYS AFTER IT WAS TAKEN BACK', '$id $rest ${mine.toList()}');
      }
    }
    // Scheduling: the plain fsrs package, fed with what the server logged.
    final scheduler = fsrs.Scheduler(enableFuzzing: false);
    for (final row in server.rows.values) {
      final want = base[row.id]!.copy();
      final mine = server.log.where((e) => e.card == row.id).toList()..sort((a, b) => a.at.compareTo(b.at));
      var checkable = want.state == 2;
      for (final e in mine) {
        if (e.rating == 1 && (want.state == 2 || want.state == 3)) want.lapses++;
        want.reps++;
        if (checkable) {
          final next = scheduler.reviewCard(
            fsrs.Card(
              cardId: row.id, state: want.state == 2 ? fsrs.State.review : fsrs.State.relearning,
              step: want.state == 3 ? 0 : null, stability: want.s, difficulty: want.d, due: want.due, lastReview: want.last,
            ),
            Rating.values.firstWhere((r) => r.value == e.rating),
            reviewDateTime: e.at,
          ).card;
          want
            ..s = next.stability
            ..d = next.difficulty
            ..due = next.due
            ..state = next.state == fsrs.State.review ? 2 : 3;
        }
        want.last = e.at;
      }
      bool near(double? a, double? b) => a == b || (a != null && b != null && (a - b).abs() < 1e-6);
      if (row.reps != want.reps || row.last != want.last || row.lapses != want.lapses && checkable ||
          checkable && (row.state != want.state || !near(row.s, want.s) || !near(row.d, want.d) ||
              row.due!.difference(want.due!).inMinutes.abs() > 1441)) {
        fault('SCHEDULE WRONG', '${row.id}: reps ${row.reps}/${want.reps} state ${row.state}/${want.state} '
            's ${row.s}/${want.s} due ${row.due}/${want.due}');
      }
    }
  }

  void verifyFreshStart() {
    final open = server.hidden;
    if (!setEquals(open, c.hiddenCardIds)) fault('HIDDEN HERE AND THERE DIFFER', '$open ${c.hiddenCardIds}');
    final ahead = {for (final x in c.state.queue.skip(c.state.index)) x.id};
    for (final r in server.rows.values) {
      final waits = !open.contains(r.id) && (r.state == 0 || !r.due!.isAfter(now));
      if (waits && !ahead.contains(r.id)) fault('WAITING CARD SKIPPED FOR GOOD', '${r.id} $screen');
      if (!waits && ahead.contains(r.id)) fault('CARD IN THE QUEUE THAT SHOULD NOT BE', '${r.id} $screen');
    }
  }

  // ---- one run

  void go() {
    SharedPreferencesStorePlatform.instance = disk;
    if (phone) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.german.ankiReview/reviewLocks'), locks.call,
      );
    }
    for (var id = 1; id <= _cards; id++) {
      final state = id == _cards ? 0 : id == _cards - 1 ? 3 : 2;
      base[id] = state == 0
          ? Row(id, 0, null, null, null, null, 0)
          : Row(id, state, 4.0 + id, 4.0 + id / 5, _t0.subtract(Duration(hours: 60 - id)),
              _t0.subtract(Duration(days: 6 + id)), 3);
    }
    for (final id in [91, 92]) {
      base[id] = Row(id, 2, 9, 5, _t0.subtract(const Duration(days: 1)), _t0.subtract(const Duration(days: 10)), 3);
    }
    for (final r in base.values) {
      server.rows[r.id] = r.copy();
    }
    net
      ..lag = [30, 30, 150, 800, 3000, 7000][rnd.nextInt(6)]
      ..drop = [0.0, 0.0, 0.08, 0.2][rnd.nextInt(4)]
      ..lostReply = [0.0, 0.0, 0.1, 0.25][rnd.nextInt(4)];
    slowQueue = [1, 1, 3, 8][rnd.nextInt(4)];
    diskLag = [3, 10, 60, 250][rnd.nextInt(4)];
    say('seed $seed phone=$phone lag ${net.lag} drop ${net.drop} lost replies ${net.lostReply} slow queue $slowQueue disk $diskLag');

    // What the phone kept from last time: a saved queue, maybe unsent ratings.
    final before = Proc();
    final setup = engine('app', before);
    final wasClean = net.clean;
    net.clean = true;
    setup.zone.run(() async {
      final store = openStore();
      await store.activateOwner(_me);
      await store.saveSnapshot(
        decks: const [DeckRow(deckId: 1, name: 'Invented')],
        queue: [for (var id = 1; id <= _cards; id++) card(base[id]!)],
      );
      for (final id in [91, 92].take(script != null ? 0 : rnd.nextInt(3))) {
        final at = _t0.subtract(Duration(minutes: 100 - id));
        final value = 1 + rnd.nextInt(4);
        final rating = Rating.values.firstWhere((r) => r.value == value);
        final entry = Api(this).reviewEntry(card(base[id]!), FsrsEngine().review(card(base[id]!), rating, now: at));
        entry['client_id'] = await store.newEventId();
        await store.enqueueReview(entry);
        steps.add(Step.rate(id, value, at, before)..fate = Fate.stands);
      }
    });
    wait(200);
    before.dead = true;
    locks.kill();
    net.clean = wasClean;

    if (script != null) return play(script!);
    start();
    for (var i = 0; i < 26; i++) {
      wait(switch (rnd.nextInt(20)) {
        < 11 => 30 + rnd.nextInt(900),
        < 18 => 900 + rnd.nextInt(6000),
        18 => 15000 + rnd.nextInt(60000),
        _ => rnd.nextInt(5) == 0 ? 650000 : 2,
      });
      if (proc == null) {
        if (phone && chance(.3)) upload();
        start();
        continue;
      }
      look();
      final dice = rnd.nextInt(100);
      if (dice < 40) {
        if (cardOnScreen && !busy) {
          flip();
          wait(rnd.nextInt(700));
          if (cardOnScreen && !busy && c.state.showBack) {
            rate(Rating.values[const [0, 0, 1, 2, 2, 2, 3][rnd.nextInt(7)]]);
            wait([0, 1, 4, 700][rnd.nextInt(4)]);
          }
        }
      } else if (dice < 54) {
        if (cardOnScreen && !busy) {
          if (rnd.nextBool()) flip();
          hide(c.state.showBack && rnd.nextBool() ? 'dislike' : 'delete');
          wait([0, 1, 4, 700][rnd.nextInt(4)]);
        }
      } else if (dice < 82) {
        for (var n = 1 + rnd.nextInt(3); n > 0 && undoOffered; n--) {
          undo();
          switch (rnd.nextInt(12)) {
            case 0 || 1: // the connection goes in the middle of it
              wait(rnd.nextInt(net.lag * 2 + 4));
              drop();
            case 2 when refreshInUndo:
              wait(rnd.nextInt(net.lag * 2 + 4));
              refresh();
            case 3:
              wait(rnd.nextInt(30));
              flip();
            case 4:
              wait(rnd.nextInt(net.lag * 2 + 4));
              kill();
            case 5:
              wait(rnd.nextInt(net.lag + 4));
              resume();
            case 6 when phone:
              upload();
          }
          if (proc == null) break;
          wait([0, 3, 400, 5000, 40000][rnd.nextInt(5)]);
          look();
        }
      } else if (dice < 85) {
        if (refreshInUndo || !busy) refresh();
      } else if (dice < 88) {
        if (refreshInUndo || !busy) resume();
      } else if (dice < 92) {
        net.up ? drop() : restore();
      } else if (dice < 95) {
        final id = 1 + rnd.nextInt(_cards);
        final mine = server.flags.where((f) => !f.mine && f.open[0]).toList();
        if (mine.isNotEmpty && rnd.nextInt(3) == 0) {
          say('the other device shows ${mine.first.card} again');
          mine.first.open[0] = false;
        } else {
          say('another device hides $id');
          server.applyFlag({'card_id': id, 'client_id': 'other-$i', 'reason': 'dislike'}, mine: false);
        }
      } else if (dice < 97) {
        if (phone) upload();
      } else {
        kill();
      }
    }

    // Everything comes back and settles, without any special push.
    say('--- settling');
    if (proc == null) start();
    net
      ..drop = 0
      ..lostReply = 0
      ..lag = 30;
    slowQueue = 1;
    diskLag = 3;
    restore();
    wait(90000);
    if (tap != null && !tap!.done) fault('STUCK', '${tap!.kind} never ends $screen');
    if (c.undoInFlight || c.rateInFlight || c.state.loading) fault('STUCK', screen);
    look();
    net.clean = true;
    resume();
    wait(130000);
    resume();
    wait(130000);
    final late = net.flying.length;
    if (late > 0) say('still flying: $late');
    say('--- one clean start');
    kill();
    start();
    wait(20000);
    resume();
    wait(20000);
    verify();
    proc!.ui.zone.run(() async {
      final scope = LocalReviewStore.reviewScopeForOwner(_me);
      if ((await c.store.outbox(ownerScope: scope)).isNotEmpty) fault('RATING NEVER SENT');
      if ((await c.store.flagOutbox(ownerScope: scope)).isNotEmpty) fault('HIDE NEVER SENT');
    });
    wait(100);
    verifyFreshStart();
    // And he can go on.
    if (c.state.current != null) {
      final was = c.state.reviewedThisSession;
      flip();
      wait(100);
      proc!.ui.zone.run(() => unawaited(c.rate(Rating.good)));
      wait(1000);
      if (c.state.reviewedThisSession != was + 1) fault('STUCK', 'can’t rate $screen');
    }
    kill();
    async.flushMicrotasks();
  }

  /// Fixed sequences on a healthy disk and network. Letters: a = Again,
  /// g = Good, u = Undo, w = eleven minutes, r = restart, s = one second.
  void play(String keys) {
    net
      ..drop = 0
      ..lostReply = 0
      ..lag = 30;
    slowQueue = 60; // after the restart he is quicker than the fresh queue
    diskLag = 3;
    start();
    wait(8000);
    drop();
    net.hangs = false;
    refresh();
    wait(3000);
    for (final key in keys.split('')) {
      switch (key) {
        case 'a' || 'g':
          flip();
          wait(600);
          rate(key == 'a' ? Rating.again : Rating.good);
          wait(400);
        case 'u':
          if (undoOffered) undo();
          wait(400);
        case 'w':
          wait(660000);
        case 's':
          wait(1000);
        case 'r' || 'R': // R: still without a connection
          kill();
          net.up = key == 'r';
          start();
          wait(700);
      }
    }
    restore();
    wait(90000);
    resume();
    wait(130000);
    slowQueue = 1;
    kill();
    start();
    wait(20000);
    verify();
    kill();
    async.flushMicrotasks();
  }

  void drop() {
    net
      ..up = false
      ..hangs = rnd.nextBool();
    say('connection drops${net.hangs ? ', silently' : ''}');
  }

  void restore() {
    if (!net.up) say('connection is back');
    net.up = true;
    reconnect();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const from = int.fromEnvironment('FROM');
  const to = int.fromEnvironment('TO', defaultValue: 200);
  const mode = String.fromEnvironment('MODE', defaultValue: 'both');
  const storage = bool.hasEnvironment('STORAGE');
  const refresh = String.fromEnvironment('REFRESH', defaultValue: '1');
  const trace = int.fromEnvironment('TRACE', defaultValue: -1);
  const name = String.fromEnvironment('NAME', defaultValue: 'now');
  const out = String.fromEnvironment('OUT');

  const scripts = String.fromEnvironment('SCRIPTS');
  if (scripts.isNotEmpty) {
    test('fixed sequences', () {
      debugPrint = (String? _, {int? wrapWidth}) {};
      for (final keys in scripts.split(',')) {
        World? w;
        fakeAsync((async) {
          w = World(144, async, phone: true, storageFails: false, refreshInUndo: true)..script = keys;
          w!.go();
        });
        // ignore: avoid_print
        print('SCRIPT $name $keys: ${w!.faults} ${w!.notes}');
        if (out.isNotEmpty) File('$out/script-$name-$keys.txt').writeAsStringSync(w!.story.join('\n'));
      }
    });
    return;
  }

  test('ledger $from..$to', () {
    debugPrint = (String? _, {int? wrapWidth}) {};
    final faults = <String, List<int>>{}, notes = <String, List<int>>{};
    var bad = 0, undos = 0, kills = 0, ratings = 0, hides = 0, back = 0, uploads = 0;
    for (var seed = from; seed < to; seed++) {
      World? w;
      fakeAsync((async) {
        w = World(
          seed, async,
          phone: mode == 'phone' || (mode == 'both' && seed.isEven),
          storageFails: storage,
          refreshInUndo: refresh == '1',
        );
        w!.go();
      });
      final done = w!;
      if (done.faults.isNotEmpty) bad++;
      for (final f in done.faults) {
        (faults[f] ??= []).add(seed);
      }
      for (final f in done.notes) {
        (notes[f] ??= []).add(seed);
      }
      if (out.isNotEmpty &&
          [...done.faults, ...done.notes].any((f) => (faults[f] ?? notes[f]!).length <= 4)) {
        File('$out/$name-$mode-$refresh${storage ? '-storage' : ''}-$seed.txt')
            .writeAsStringSync('${done.faults}\n${done.notes}\n${done.story.join('\n')}\n');
      }
      undos += done.undos;
      kills += done.kills - 2;
      uploads += done.uploads;
      ratings += done.steps.where((s) => s.isRating).length;
      hides += done.steps.where((s) => !s.isRating).length;
      back += done.steps.where((s) => s.fate == Fate.takenBack).length;
      if (seed == trace) {
        // ignore: avoid_print
        print(done.story.join('\n'));
      }
    }
    String show(Map<String, List<int>> m) => [
      for (final e in m.entries) '\n    ${e.value.length} x ${e.key}: seeds ${e.value.take(12).join(' ')}',
    ].join();
    // ignore: avoid_print
    print(
      'RESULT $name seeds $from..$to mode $mode${storage ? ' storage fails' : ''} refresh-in-undo $refresh: '
      '$bad of ${to - from} runs differ from the ledger '
      '($ratings ratings, $hides hides, $undos undos, $back taken back, $kills kills, $uploads background sends)'
      '\n  faults:${show(faults)}\n  notes:${show(notes)}',
    );
  }, timeout: const Timeout(Duration(minutes: 9)));
}
