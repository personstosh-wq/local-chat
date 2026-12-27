// The app's side of the wire, against a stand-in for the laptop's service.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_chat/services/chats.dart';
import 'package:local_chat/services/store.dart';

void main() {
  late HttpServer srv;
  late Directory dir;
  final sends = <Map<String, dynamic>>[];
  final froms = <String>[];
  var refuseSend = false;
  Map<String, dynamic> chat(List<Object> shown, {bool running = false}) => {
        'id': 'abcdef1234', 'title': 'Hello', 'updated': 1, 'model': 'gemma', 'ctx': 16384, 'web': false, 'used': 50,
        'shown': shown, 'running': running, 'run': running ? 'run1' : '',
      };
  var now = chat([]);

  setUp(() async {
    sends.clear();
    froms.clear();
    refuseSend = false;
    now = chat([]);
    dir = await Directory.systemTemp.createTemp('lc_test');
    srv = await HttpServer.bind('127.0.0.1', 0);
    AppStore.forTest(dir, {'address': 'http://127.0.0.1:${srv.port}', 'code': 'ABCD'});
    srv.listen((r) async {
      final body = await utf8.decodeStream(r);
      void out(Object o, [int status = 200]) {
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(o));
        r.response.close();
      }

      if (r.headers.value('authorization') != 'Bearer ABCD') return out({'error': 'The access code is not right.'}, 401);
      final path = r.uri.path;
      if (path == '/v1/status') {
        return out({'models': [{'name': 'gemma', 'sees': true}], 'contexts': [8192, 16384], 'web': true});
      }
      if (path == '/v1/chats' && r.method == 'GET') return out({'chats': [{'id': 'abcdef1234', 'title': 'Hello', 'updated': 1, 'count': 2}]});
      if (path == '/v1/chats') return out(now);
      if (path.endsWith('/send')) {
        sends.add(jsonDecode(body) as Map<String, dynamic>);
        if (refuseSend) return out({'error': 'The laptop is still writing another answer.'}, 409);
        now = chat([{'role': 'user', 'text': 'hi'}], running: true);
        return out(now);
      }
      if (path.endsWith('/events')) {
        froms.add(r.uri.queryParameters['from']!);
        final all = ['{"t":"info","s":"Loading"}', '{"t":"piece","s":"Hel"}', '{"t":"piece","s":"lo"}', '{"t":"done"}'];
        if (froms.length == 1) {
          // the signal is lost after two events
          // Written by hand: a reply that says more is coming, then the line goes dead.
          final part = '${all[0]}\n${all[1]}\n';
          final s = await r.response.detachSocket(writeHeaders: false);
          s.write('HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ntransfer-encoding: chunked\r\n\r\n');
          s.write('${utf8.encode(part).length.toRadixString(16)}\r\n$part\r\n');
          await s.flush();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          s.destroy();
          return;
        }
        now = chat([{'role': 'user', 'text': 'hi'}, {'role': 'assistant', 'text': 'Hello'}]);
        for (final l in all.skip(int.parse(froms.last))) {
          r.response.write('$l\n');
        }
        await r.response.close();
        return;
      }
      if (path.startsWith('/v1/chats/')) return out(now);
      out({'error': 'no'}, 404);
    });
  });
  tearDown(() async {
    Chats.I.fresh();
    await srv.close(force: true);
  });

  test('an answer is picked up where it broke off', () async {
    final c = Chats.I;
    await c.refresh();
    expect(c.online, true);
    var longest = '';
    void watch() => longest = c.reply.length > longest.length ? c.reply : longest;
    c.addListener(watch);
    expect(await c.send('hi'), '');
    for (var i = 0; i < 100 && c.runChat.isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    c.removeListener(watch);
    expect(froms, ['0', '2']);
    expect(longest, 'Hello');
    expect(c.shown.last['text'], 'Hello');
    expect(c.running, false);
  });

  test('a message that failed keeps its key, a new one gets another', () async {
    final c = Chats.I;
    refuseSend = true;
    expect(await c.send('same words'), contains('still writing'));
    expect(await c.send('same words'), contains('still writing'));
    expect(await c.send('other words'), contains('still writing'));
    expect(sends[0]['key'], sends[1]['key']);
    expect(sends[2]['key'], isNot(sends[0]['key']));
  });

  test('a wrong code and a sleeping laptop are said in words', () async {
    final c = Chats.I;
    await AppStore.save({'code': 'WRONG'});
    await c.refresh();
    expect(c.online, false);
    expect(c.offlineWhy, contains('access code'));
    await srv.close(force: true);
    await c.refresh();
    expect(c.offlineWhy, contains('cannot be reached'));
  });
}
