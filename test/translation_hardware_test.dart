import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/local_librarian.dart';

const target = LocalLibrarian.translationModel;
const unrelated = 'unrelated:latest';
const digests = {target: LocalLibrarian.translationDigest, unrelated: 'other'};

class _Ollama {
  var installed = {target, unrelated};
  var vram = {target: 100, unrelated: 100};
  var offline = false;
  String? loaded;
  final prompts = <String>[], loads = <String>[], unloads = <String>[];
  final options = <Map>[];
  http.Response json(Object value) =>
      http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
  http.Client client() => MockClient((req) async {
    expect(req.url.host, '127.0.0.1');
    if (offline) throw const SocketException('offline');
    if (req.url.path == '/api/tags') {
      return json({
        'models': [
          for (final tag in installed) {'name': tag, 'digest': digests[tag]},
        ],
      });
    }
    if (req.url.path == '/api/ps') {
      return json({
        'models': [
          if (loaded != null)
            {
              'name': loaded,
              'digest': digests[loaded],
              'size': 100,
              'size_vram': vram[loaded],
              'context_length': 16384,
            },
        ],
      });
    }
    expect(req.url.path, '/api/generate');
    final body = jsonDecode(req.body);
    final name = body['model'] as String;
    if (body['keep_alive'] == 0 && body['prompt'] == null) {
      unloads.add(name);
      loaded = null;
      return json({'done': true});
    }
    options.add(body['options']);
    expect(name, target);
    if (body['prompt'] == null) {
      loaded = name;
      loads.add(name);
      return json({'model': name, 'done': true, 'done_reason': 'load'});
    }
    prompts.add(name);
    final prompt = body['prompt'] as String;
    return json({
      'model': name,
      'response': prompt.endsWith('行くなって言ったのに。')
          ? 'I told you not to go.'
          : prompt.contains('15分')
          ? '15 minutes.'
          : 'See you tomorrow.',
    });
  });
  LocalLibrarian model() => LocalLibrarian(client: client());
}

void main() {
  const gpu = TranslationDevice.gpu;
  if (!Platform.isWindows) return;
  late Directory root;
  late _Ollama server;
  TranslationHardware hardware([String adapter = 'A']) {
    final h = TranslationHardware(
      root,
      adapters: () => [adapter],
      factory: server.model,
    );
    addTearDown(h.dispose);
    return h;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-hardware-');
    server = _Ollama();
    addTearDown(() => root.deleteSync(recursive: true));
  });
  test('one benchmark per PC and model set, with a forced recheck', () async {
    final h = hardware();
    await Future.wait([h.start(), h.start()]);
    expect(server.loads, [target]);
    expect(server.unloads, server.loads);
    expect(server.prompts, [target, target, target]);
    expect(h.retry, isFalse);
    expect(h.device, gpu);
    final cached = hardware();
    await cached.start();
    expect(cached.device, h.device);
    expect(server.loads, hasLength(1));
    await cached.start(force: true);
    expect(server.loads, hasLength(2));
    await hardware('B').start();
    expect(server.loads, hasLength(3));
    server.installed.remove(unrelated);
    await hardware('B').start();
    expect(server.loads, hasLength(3));
    expect(root.listSync(), hasLength(1));
    final data = (root.listSync().single as File).readAsStringSync();
    expect(data, isNot(contains('tomorrow')));
    expect(data, isNot(contains('行く')));
  });
  test('CPU PC automatically uses the 4B CPU path', () async {
    server.vram[target] = 0;
    final h = hardware();
    await h.start();
    expect(h.device, TranslationDevice.cpu);
    expect(server.loads, [target]);
    final m = LocalLibrarian(client: server.client(), automatic: h);
    addTearDown(m.close);
    await m.translateJapanese('明日');
    expect(server.options.last['num_gpu'], 0);
  });
  test('4B can use partial acceleration', () async {
    server.vram[target] = 80;
    final h = hardware();
    await h.start();
    expect(h.device, TranslationDevice.mixed);
    expect(server.loads, [target]);
    expect(h.cpuOnly, isFalse);
  });
  test(
    'busy, offline and empty Ollama do not download, unload or cache',
    () async {
      final h = hardware();
      server.loaded = 'someone-else';
      await h.start();
      expect(server.loaded, 'someone-else');
      server.loaded = null;
      server.offline = true;
      await h.start();
      server.offline = false;
      server.installed.clear();
      await h.start();
      expect(server.loads, isEmpty);
      expect(server.unloads, isEmpty);
      expect(h.retry, isTrue);
      expect(root.listSync(), isEmpty);
      server.installed.add(target);
      await h.start();
      expect(h.device, gpu);
    },
  );
  test(
    'unrelated installed models never receive a prompt or load request',
    () async {
      server.installed.remove(target);
      final h = hardware();
      await h.start();
      expect(h.retry, isTrue);
      expect(h.details, contains('4B'));
      expect(server.loads, isEmpty);
      final translator = LocalLibrarian(client: server.client(), automatic: h);
      addTearDown(translator.close);
      await expectLater(
        translator.translateJapanese('明日'),
        throwsFormatException,
      );
      expect(server.prompts, isEmpty);
    },
  );
  test('old hardware profiles cannot select a retired translator', () async {
    final cache = File('${root.path}/.translation-device.json');
    await cache.writeAsString(
      jsonEncode({
        'key': 'outdated',
        'device': 'retired',
        'details': 'retired',
      }),
    );
    final h = hardware();
    await h.start();
    expect(h.device, gpu);
    expect(server.loads, [target]);
    expect(await cache.readAsString(), isNot(contains('retired')));
  });
}
