import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/desktop_access.dart';

// flutter_tester has no sandboxed Runner to answer picker and storage calls.
void stubMacAccess(WidgetTester tester) {
  if (!Platform.isMacOS) return;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    MacLibraryAccess.channel,
    (call) async => switch (call.method) {
      'freeBytes' => 8 << 30,
      'remember' => true,
      'prune' => null,
      _ => throw UnsupportedError(call.method),
    },
  );
}
