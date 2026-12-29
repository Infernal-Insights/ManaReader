part of 'wifi_sync.dart';

// A small unicast reply to a LAN broadcast provides a second discovery path
// for Fire tablets and networks where mDNS service resolution is unreliable.
// Neither an address nor the short display ID grants any access to the server.
// Keep the on-wire v1 name for older tablets. Translate discovery results at
// the boundary so the app always shows and matches the same server name.
const _probe = 'Mana Reader / find ManaShelf / 1';
String _advertisedName(String pin) => 'ManaShelf ${shortId(pin)}';

final _serverNamePrefix = RegExp(r'^Mana(?:Shelf| ?Server) ');
String? _discoveredName(String name) => _serverNamePrefix.hasMatch(name)
    ? name.replaceFirst(_serverNamePrefix, 'Mana Server ')
    : null;

final _replyPattern = RegExp(
  r'^Mana(?:Shelf| ?Server) ([0-9A-F]{6}) ([0-9]{1,5})$',
);

class _LanProbe {
  RawDatagramSocket? _socket;
  Timer? _timer;
  bool _closed = false;

  Future<void> start({
    String? label,
    int? port,
    void Function(String, String)? found,
  }) async {
    final host = label != null;
    if (!host && Platform.isIOS) return;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        host ? shelfPort : 0,
        reuseAddress: false,
      );
      if (_closed) {
        socket.close();
        return;
      }
      _socket = socket;
      socket.writeEventsEnabled = false;
      if (!host) socket.broadcastEnabled = true;
      final clock = Stopwatch()..start();
      int responses = 0;
      socket.listen((event) {
        if (event != RawSocketEvent.read || _closed) return;
        final message = socket.receive();
        if (message == null || message.data.length > 64) return;
        try {
          final ip = message.address.address;
          localAddress(ip);
          final text = ascii.decode(message.data);
          if (host) {
            if (text != _probe || message.port == 0) return;
            if (clock.elapsedMilliseconds >= 1000) {
              clock.reset();
              responses = 0;
            }
            if (++responses <= 24) {
              socket.send(
                ascii.encode('$label $port'),
                message.address,
                message.port,
              );
            }
          } else {
            final match = _replyPattern.firstMatch(text);
            if (match != null) {
              found!(
                localAddress('$ip:${match[2]}').authority,
                'Mana Server ${match[1]}',
              );
            }
          }
        } on FormatException {
          return;
        } on SocketException {
          return;
        }
      }, onError: (Object _) {});
      if (!host) {
        ask();
        _timer = Timer.periodic(const Duration(seconds: 5), (timer) {
          if (timer.tick <= 4 || timer.tick % 12 == 0) ask();
        });
      }
    } on SocketException {
      close();
    }
  }

  void ask() {
    if (_closed) return;
    try {
      _socket?.send(
        ascii.encode(_probe),
        InternetAddress('255.255.255.255'),
        shelfPort,
      );
    } on SocketException {
      // mDNS and the saved endpoint continue working without broadcast.
    }
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _socket?.close();
    _socket = null;
  }
}
