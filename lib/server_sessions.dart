import 'package:flutter/foundation.dart';
import 'remote.dart';

/// Live server connections retained until the user disconnects or quits Mana Server.
/// The browser owns a connection by default and takes it back on [release].
class ServerSessions extends ChangeNotifier {
  final _kept = <Server, Remote>{};

  Remote? operator [](Server kind) => _kept[kind];
  String? host(Server kind) => _kept[kind]?.base.host;

  void keep(Remote remote) {
    final previous = _kept[remote.kind];
    if (identical(previous, remote)) return;
    _kept[remote.kind] = remote;
    previous?.close();
    notifyListeners();
  }

  void release(Remote remote) {
    if (!identical(_kept[remote.kind], remote)) return;
    _kept.remove(remote.kind);
    notifyListeners();
  }

  @override
  void dispose() {
    for (final remote in _kept.values) {
      remote.close();
    }
    _kept.clear();
    super.dispose();
  }
}
