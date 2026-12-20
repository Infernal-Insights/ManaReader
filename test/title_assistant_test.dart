import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/title_assistant.dart';

void main() {
  late Directory root;
  late Manager m;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-assistant-');
    m = Manager(root);
    m.files.add(DesktopFile('Awkward_Name_v2.cbz', 15, 1, 'Local'));
  });
  tearDown(() {
    m.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester t, {Size size = const Size(1200, 760)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(theme: readerTheme, home: DesktopManager(m, Shelf(root))),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String text) async {
    final target = find.text(text).last;
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  testWidgets(
    'Review starts a batch, accepts a subscription reply and waits for approval',
    (t) async {
      await show(t);
      expect(find.text('AI cleanup'), findsNothing);
      await tap(t, 'Review');
      await tap(t, 'Title settings');
      expect(find.text('On this PC'), findsOneWidget);
      expect(find.text('API key for this session'), findsNothing);
      expect(m.automatic, isFalse);
      await tap(t, 'On this PC');
      await tap(t, 'Copy and paste');
      await tap(t, 'Save settings');
      await tap(t, 'Check 1 title');
      await tap(t, 'Review reply');
      expect(m.pending, isEmpty);
      await t.enterText(
        find.widgetWithText(TextField, 'Paste reply'),
        '[{"id":0,"series":"Clean title","issue":"Vol. 2"}]',
      );
      await tap(t, 'Review reply');
      expect(m.approved, isEmpty);
      expect(m.pending.values.single.series, 'Clean title');
      expect(m.editingSuggestions, isFalse);
      expect(find.textContaining('Suggested  ·  Clean title'), findsOneWidget);
      await tap(t, 'Use suggested');
      await t.pumpAndSettle();
      expect(m.pending, isEmpty);
      expect(m.approved.values.single.series, 'Clean title');
      expect(m.unreviewed, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'No sign-in or request is needed to choose a provider on narrow windows',
    (t) async {
      await show(t, size: const Size(385, 720));
      await tap(t, 'Connections');
      await tap(t, 'Title settings');
      await tap(t, 'On this PC');
      if (planPreview) {
        await tap(t, 'ChatGPT');
        expect(find.text('Continue with ChatGPT'), findsOneWidget);
        expect(m.chat.connected, isFalse);
        await tap(t, 'ChatGPT');
      } else {
        expect(find.text('ChatGPT'), findsNothing);
      }
      await tap(t, 'Claude Desktop');
      expect(find.text('Copy Claude request'), findsNothing);
      await tap(t, 'Save settings');
      final next = Manager(root);
      addTearDown(next.dispose);
      expect(next.method, TitleMethod.claude);
      expect(next.automatic, isFalse);
      expect(m.editingSuggestions, isFalse);
      expect(t.takeException(), isNull);
    },
  );
  test('An incomplete reply cannot silently mark part of a batch reviewed', () {
    m.files.add(DesktopFile('Blue River.cbz', 41, 1, 'Local'));
    expect(
      () =>
          m.applyReply(m.files, '[{"id":0,"series":"Blue River","issue":""}]'),
      throwsFormatException,
    );
    expect(m.pending, isEmpty);
    expect(m.reviewed, isEmpty);
  });
  test('Only opt-in local scans can survive a restart', () {
    m.automatic = true;
    m.save();
    final local = Manager(root);
    addTearDown(local.dispose);
    expect(local.automatic, isTrue);
    m.method = TitleMethod.chatgpt;
    m.save();
    final saved = jsonDecode(m.settings.readAsStringSync());
    expect(saved['localOnScan'], isFalse);
    final cloud = Manager(root);
    addTearDown(cloud.dispose);
    expect(cloud.automatic, isFalse);
  });
}
