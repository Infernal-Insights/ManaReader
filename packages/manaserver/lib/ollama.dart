import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Only the server can reach the Compose service. Never send library metadata,
/// forward credentials, follow redirects or download a model during a probe.
class Ollama {
  Ollama(String address)
    : _tags = Uri.parse(address).replace(path: '/api/tags') {
    if (_tags.scheme != 'http' ||
        _tags.host.isEmpty ||
        _tags.userInfo.isNotEmpty ||
        _tags.hasQuery ||
        _tags.hasFragment) {
      throw const FormatException('Invalid Ollama endpoint');
    }
  }

  final Uri _tags;

  /// An empty model list is healthy. A null count means the API is unavailable.
  Future<int?> modelCount() async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      return await _request(client).timeout(const Duration(seconds: 3));
    } on Exception {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<int?> _request(HttpClient client) async {
    final request = await client.getUrl(_tags);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) return null;
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 4 << 20) return null;
      bytes.addAll(chunk);
    }
    final result = jsonDecode(utf8.decode(bytes));
    if (result case {'models': final List models}) return models.length;
    return null;
  }
}
