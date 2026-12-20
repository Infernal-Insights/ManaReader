import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/remote.dart';
import 'package:mana_reader/server_sessions.dart';

class _Client extends MockClient {
  _Client(super.fn);
  int closes = 0;

  @override
  void close() {
    closes++;
    super.close();
  }
}

void main() {
  const keep = 'Keep connected until I quit';
  late Manager manager;
  late ServerSessions sessions;
  late List<_Client> clients;
  late List<String?> keys;
  late bool reject;

  setUp(() {
    manager = Manager(Directory.systemTemp.createTempSync('mana-connections-'));
    sessions = manager.sessions;
    clients = [];
    keys = [];
    reject = false;
  });
  tearDown(() {
    manager.dispose();
    manager.root.deleteSync(recursive: true);
  });

  http.Client buildClient() {
    final client = _Client((request) async {
      keys.add(request.headers['X-API-Key']);
      if (reject) return http.Response('', 401);
      return http.Response(
        '{"content":[{"name":"Book ${keys.length}.cbz","id":"1"}],"last":true}',
        200,
      );
    });
    clients.add(client);
    return client;
  }

  Future<void> open(WidgetTester t) async {
    t
        .state<NavigatorState>(find.byType(Navigator))
        .push<void>(
          MaterialPageRoute(
            builder: (_) =>
                Browse(Server.komga, manager, clientFactory: buildClient),
          ),
        );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String text) async {
    await t.ensureVisible(find.text(text));
    await t.pumpAndSettle();
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  Future<void> signIn(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    await open(t);
    expect(find.text(keep), findsNothing);
    await tap(t, 'API key');
    await t.enterText(
      find.byType(TextField).first,
      'https://books.example.org',
    );
    await t.enterText(find.byType(TextField).last, 'test-key');
    await tap(t, 'Connect');
    expect(find.text('Book 1.cbz'), findsOneWidget);
    expect(
      t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isFalse,
    );
    expect(sessions.host(Server.komga), isNull);
  }

  test('Quitting closes retained clients and clears all hosts', () {
    final active = ServerSessions();
    for (final kind in [Server.komga, Server.webdav]) {
      active.keep(
        Remote(
          kind,
          Uri.parse('https://books.example.org'),
          '',
          '',
          client: buildClient(),
        ),
      );
    }
    active.dispose();
    expect(clients.map((client) => client.closes), [1, 1]);
    expect(active.host(Server.komga), isNull);
    expect(active.host(Server.webdav), isNull);
  });

  testWidgets('Back closes a server by default and leaves no saved key', (
    t,
  ) async {
    await signIn(t);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(clients.single.closes, 1);
    await open(t);
    expect(find.text('Connect to Komga'), findsOneWidget);
    expect(sessions.host(Server.komga), isNull);
    expect(keys, ['test-key']);
    expect(manager.root.listSync(), isEmpty);
  });

  testWidgets('Opt-in shares one live client until explicit disconnect', (
    t,
  ) async {
    final updates = <String?>[];
    sessions.addListener(() => updates.add(sessions.host(Server.komga)));
    await signIn(t);
    await tap(t, keep);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(sessions.host(Server.komga), 'books.example.org');
    expect(sessions.host(Server.webdav), isNull);
    expect(clients.single.closes, 0);
    await open(t);
    expect(find.text('Book 2.cbz'), findsOneWidget);
    expect(keys, ['test-key', 'test-key']);
    expect(find.byType(TextField), findsNothing);
    await tap(t, 'Disconnect');
    expect(updates, ['books.example.org', null]);
    expect(clients.single.closes, 1);
    expect(find.text('Connect to Komga'), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    expect(manager.root.listSync(), isEmpty);
  });

  testWidgets('Turning off retention releases the client on Back', (t) async {
    await signIn(t);
    await tap(t, keep);
    await tap(t, keep);
    expect(sessions.host(Server.komga), isNull);
    expect(clients.single.closes, 0);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(clients.single.closes, 1);
  });

  testWidgets('An expired retained session returns to sign-in', (t) async {
    await signIn(t);
    await tap(t, keep);
    await t.pageBack();
    await t.pumpAndSettle();
    reject = true;
    await open(t);
    expect(sessions.host(Server.komga), isNull);
    expect(find.textContaining('HTTP 401'), findsOneWidget);
    expect(find.text('Connect to Komga'), findsOneWidget);
    expect(clients.single.closes, 1);
  });
}
