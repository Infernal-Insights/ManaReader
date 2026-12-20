import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/local_librarian.dart';
import 'package:mana_reader/local_setup.dart';

class _FakeLocal extends Fake implements LocalLibrarian {
  var installedAlready = false;
  var offline = false;
  var incompatible = false;
  var checks = 0;
  var downloads = 0;
  late final completed = Completer<void>();
  void Function(double)? progress;

  @override
  Future<bool> installed() async {
    checks++;
    if (offline) throw const SocketException('offline');
    if (incompatible) throw const FormatException('unverified model');
    return installedAlready;
  }

  @override
  Future<void> install({void Function(double)? onProgress}) {
    downloads++;
    progress = onProgress;
    return completed.future;
  }
}

void main() {
  late _FakeLocal client;
  late List<bool> readiness;
  late List<bool> automatic;

  setUp(() {
    client = _FakeLocal();
    readiness = [];
    automatic = [];
  });

  Widget dialog({double width = 540, double scale = 1}) => MaterialApp(
    theme: readerTheme,
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Center(
          child: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: StatefulBuilder(
                builder: (_, update) => LocalSetup(
                  client: client,
                  automatic: automatic.lastOrNull ?? false,
                  onReady: (ready) => update(() => readiness.add(ready)),
                  onAutomatic: (value) => update(() => automatic.add(value)),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'local scan suggestions are opt-in and controlled by the parent',
    (t) async {
      client.installedAlready = true;
      await t.pumpWidget(dialog());
      await t.pumpAndSettle();
      expect(readiness, [true]);
      expect(find.text('Qwen 3 0.6B is ready'), findsOneWidget);
      expect(find.textContaining('every unchecked title'), findsOneWidget);
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await t.tap(find.text('Suggest titles on each scan'));
      await t.pumpAndSettle();
      expect(automatic, [true]);
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      expect(client.checks, 1);
      expect(client.downloads, 0);
    },
  );

  testWidgets('missing model needs an explicit download and shows progress', (
    t,
  ) async {
    await t.pumpWidget(dialog(width: 232, scale: 1.3));
    await t.pumpAndSettle();
    expect(readiness, [false]);
    expect(find.textContaining('523 MB'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(client.downloads, 0);
    await t.tap(find.text('Download model'));
    await t.pump();
    expect(client.downloads, 1);
    client.progress!(0.63);
    await t.pump();
    expect(find.textContaining('63%'), findsOneWidget);
    expect(
      t
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.63,
    );
    client.completed.complete();
    await t.pumpAndSettle();
    expect(readiness, [false, true]);
    expect(automatic, isEmpty);
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'offline probe offers an action and checks again without launching a process',
    (t) async {
      client.offline = true;
      await t.pumpWidget(dialog());
      await t.pumpAndSettle();
      expect(readiness, [false]);
      expect(find.textContaining('Ollama', findRichText: true), findsWidgets);
      expect(find.byType(OutlinedButton), findsOneWidget);
      expect(find.text('Download model'), findsNothing);
      client.offline = false;
      client.installedAlready = true;
      await t.tap(find.text('Check again'));
      await t.pumpAndSettle();
      expect(readiness, [false, true]);
      expect(client.downloads, 0);
    },
  );

  testWidgets('an unverified model never offers a replacement download', (
    t,
  ) async {
    client.incompatible = true;
    await t.pumpWidget(dialog());
    await t.pumpAndSettle();
    expect(readiness, [false]);
    expect(find.textContaining('verify'), findsOneWidget);
    expect(find.text('Download model'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(client.downloads, 0);
  });

  testWidgets('dismissal detaches progress and ready callbacks', (t) async {
    await t.pumpWidget(dialog());
    await t.pumpAndSettle();
    await t.tap(find.text('Download model'));
    await t.pumpWidget(const SizedBox());
    client.progress!(1);
    client.completed.complete();
    await t.pumpAndSettle();
    expect(readiness, [false]);
    expect(t.takeException(), isNull);
  });

  testWidgets('a failed download leaves automatic scans unavailable', (
    t,
  ) async {
    await t.pumpWidget(dialog());
    await t.pumpAndSettle();
    await t.tap(find.text('Download model'));
    client.completed.completeError(const SocketException('interrupted'));
    await t.pumpAndSettle();
    expect(find.textContaining('Download interrupted'), findsOneWidget);
    expect(readiness.last, isFalse);
    expect(find.byType(SwitchListTile), findsNothing);
    await t.tap(find.text('Check again'));
    await t.pumpAndSettle();
    expect(find.text('Download model'), findsOneWidget);
    expect(client.downloads, 1);
  });
}
