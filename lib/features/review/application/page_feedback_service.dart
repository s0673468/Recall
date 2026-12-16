import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/page_feedback_api.dart';

class _Page {
  int readers = 0;
  String? confirmed;
  bool ready = false;
  bool writing = false;
}

/// Shared by the reader pane and pushed routes. Closing the last view releases
/// its state, except for a write still awaiting the actual server response.
class PageFeedbackService extends ChangeNotifier {
  PageFeedbackService({
    required this.api,
    required this.currentOwner,
    required Stream<String?> owners,
    required Stream<bool> connectivity,
  }) : _owner = currentOwner() {
    _auth = owners.listen(_changeOwner, onError: (_) => _changeOwner(null));
    _network = connectivity.listen(
      _setOnline,
      onError: (_) => _setOnline(false),
    );
  }

  final PageFeedbackApi api;
  final String? Function() currentOwner;
  late final StreamSubscription<String?> _auth;
  late final StreamSubscription<bool> _network;
  final _pages = <String, _Page>{};
  String? _owner;
  bool _online = false;
  int _session = 0;
  int _connection = 0;

  void _changeOwner(String? owner) {
    if (_owner == owner) return;
    _owner = owner;
    _session++;
    for (final page in _pages.values) {
      page.confirmed = null;
    }
    _refresh();
  }

  void _setOnline(bool online) {
    if (_online == online) return;
    _online = online;
    _refresh();
  }

  void _refresh() {
    _connection++;
    _pages.forEach((node, page) {
      page.ready = false;
      if (!page.writing) _load(node, page);
    });
    notifyListeners();
  }

  void open(String node) {
    final page = _pages.putIfAbsent(node, _Page.new);
    if (++page.readers == 1 && !page.writing) _load(node, page);
  }

  void close(String node) {
    final page = _pages[node]!;
    if (--page.readers == 0 && !page.writing) _pages.remove(node);
  }

  String? reason(String node) =>
      _owner == currentOwner() ? _pages[node]?.confirmed : null;

  bool enabled(String node) {
    final page = _pages[node];
    return _online &&
        _owner != null &&
        _owner == currentOwner() &&
        page != null &&
        page.readers > 0 &&
        page.ready &&
        !page.writing;
  }

  Future<void> _load(String node, _Page page) async {
    final owner = _owner;
    if (!_online || owner == null || owner != currentOwner()) return;
    final connection = _connection;
    try {
      final reason = await api.read(owner, node);
      if (_pages[node] != page ||
          connection != _connection ||
          owner != currentOwner()) {
        return;
      }
      page.confirmed = reason;
      page.ready = true;
      notifyListeners();
    } catch (_) {
      // Offline, inaccessible or not yet deployed. Stay disabled until a
      // reconnect or the next open. No choice can be made from an unknown row.
    }
  }

  Future<void> choose(String node, String choice) async {
    if (!enabled(node)) return;
    final page = _pages[node]!;
    final owner = _owner!;
    final session = _session;
    final connection = _connection;
    final next = page.confirmed == choice ? null : choice;
    page.writing = true;
    notifyListeners();
    try {
      // Future.timeout would release the lock while the POST can still land.
      final saved = await api.save(owner, node, next);
      if (session == _session && owner == currentOwner()) {
        page.confirmed = saved;
      }
    } on PostgrestException catch (error) {
      if (const {'404', 'PGRST205', '42P01', '42501'}.contains(error.code)) {
        page.ready = false;
      }
    } catch (_) {
      // Never display an unconfirmed choice or replay a failed request.
    } finally {
      page.writing = false;
      if (page.readers == 0) {
        _pages.remove(node);
      } else if (_pages[node] == page) {
        if (connection != _connection) {
          _load(node, page);
        }
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _auth.cancel();
    _network.cancel();
    _pages.clear();
    super.dispose();
  }
}
