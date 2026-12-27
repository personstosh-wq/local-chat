import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'store.dart';

/// Something to show the person, in plain words. [status] is 0 when the computer could not be reached at all.
class ApiError implements Exception {
  final String text;
  final int status;
  const ApiError(this.text, this.status);
  bool get offline => status == 0;
  @override
  String toString() => text;
}

/// The wire to the service on one computer.
class Api {
  final Machine m;

  /// The name the computer gave for itself, when it has; messages then use it.
  final String said;
  const Api(this.m, [this.said = '']);
  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 20);

  Uri _uri(String path, [Map<String, String>? q]) {
    final base = Uri.parse('${m.url}/v1$path');
    return q == null ? base : base.replace(queryParameters: q);
  }

  Map<String, String> get headers => {'Authorization': 'Bearer ${m.code}'};

  /// The name to say in a message: the one typed in Settings, else its own, else the one in its address.
  String get _who => m.name.isNotEmpty ? m.name : said.isNotEmpty ? said : m.host;

  ApiError _unreachable() => ApiError(
      m.local
          ? 'The Local Chat service is not running on this computer.'
          : '$_who cannot be reached. It may be asleep or off, or Tailscale may be off on this device.',
      0);

  Future<HttpClientResponse> _open(String verb, String path,
      {Map<String, String>? q, Object? json, File? file, Duration wait = const Duration(seconds: 40)}) async {
    try {
      final r = await _http.openUrl(verb, _uri(path, q));
      headers.forEach(r.headers.set);
      if (file != null) {
        r.contentLength = await file.length();
        await r.addStream(file.openRead());
      } else {
        final body = json == null ? const <int>[] : utf8.encode(jsonEncode(json));
        if (json != null) r.headers.contentType = ContentType.json;
        if (verb != 'GET') r.contentLength = body.length;
        if (body.isNotEmpty) r.add(body);
      }
      return await r.close().timeout(wait);
    } on FileSystemException {
      throw const ApiError('That file could not be read.', 1);
    } catch (_) {
      throw _unreachable();
    }
  }

  Future<Uint8List> _bytes(HttpClientResponse r) async {
    final b = BytesBuilder(copy: false);
    try {
      await for (final chunk in r.timeout(const Duration(seconds: 60))) {
        b.add(chunk);
      }
    } on Exception {
      throw _unreachable();
    }
    return b.takeBytes();
  }

  Never _fail(int status, List<int> body) {
    var text = '$_who answered with error $status.';
    try {
      final j = jsonDecode(utf8.decode(body));
      if (j is Map && j['error'] is String) text = j['error'] as String;
    } catch (_) {
      // Tailscale answers for the computer when the service behind it is not running.
      if (status == 502) text = '$_who is awake, but the Local Chat service on it is not running.';
    }
    throw ApiError(text, status);
  }

  Future<Map<String, dynamic>> call(String verb, String path,
      {Map<String, String>? q, Object? json, File? file, Duration wait = const Duration(seconds: 40)}) async {
    final r = await _open(verb, path, q: q, json: json, file: file, wait: wait);
    final body = await _bytes(r);
    if (r.statusCode != 200) _fail(r.statusCode, body);
    try {
      return jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    } catch (_) {
      throw ApiError('$_who sent something this app does not understand. The address may be wrong.', 1);
    }
  }

  Future<Uint8List> image(String id) async {
    final r = await _open('GET', '/images/$id');
    final body = await _bytes(r);
    if (r.statusCode != 200) _fail(r.statusCode, body);
    return body;
  }

  /// The answer as it is written. The service sends something at least every ten seconds, so a longer silence
  /// means the connection is gone.
  Stream<Map<String, dynamic>> events(String chat, String run, int from) async* {
    final r = await _open('GET', '/chats/$chat/events', q: {'run': run, 'from': '$from'});
    if (r.statusCode != 200) _fail(r.statusCode, await _bytes(r));
    try {
      await for (final line in r.timeout(const Duration(seconds: 25)).transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        yield jsonDecode(line) as Map<String, dynamic>;
      }
    } on Exception {
      throw _unreachable();
    }
  }
}
