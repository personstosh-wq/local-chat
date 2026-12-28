// The app's side of the wire, against stand-ins for the service on one computer and on two.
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
  final switches = <String>[];
  var inMemory = <String>[];
  var statusAsks = 0;
  Map<String, dynamic> chat(List<Object> shown, {bool running = false}) => {
        'id': 'abcdef1234', 'title': 'Hello', 'updated': 1, 'model': 'gemma', 'ctx': 16384, 'web': false, 'used': 50,
        'shown': shown, 'running': running, 'run': running ? 'run1' : '',
      };
  var now = chat([]);

  setUp(() async {
    sends.clear();
    froms.clear();
    refuseSend = false;
    switches.clear();
    inMemory = ['gemma'];
    statusAsks = 0;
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
        statusAsks++;
        // After a switch is asked for, the first look finds the laptop still at it, the next finds it done.
        final busy = switches.isNotEmpty && statusAsks == 1;
        if (switches.isNotEmpty && !busy) inMemory = [if (switches.last.isNotEmpty) switches.last];
        return out({
          'models': [{'name': 'gemma', 'sees': true}, {'name': 'small', 'sees': true}], 'contexts': [8192, 16384], 'web': true,
          'loaded': [for (final m in inMemory) {'name': m, 'size': 9600000000, 'gpu': 9600000000}],
          'loading': busy ? switches.last : '', 'unloading': busy && switches.last.isEmpty, 'switch_error': '',
        });
      }
      if (path == '/v1/use') return out({'use': {'cpu': 7.4, 'gpu': 55, 'ram': 40}});
      if (path == '/v1/model') {
        switches.add('${(jsonDecode(body) as Map)['model']}');
        statusAsks = 0;
        return out({'loading': switches.last, 'unloading': switches.last.isEmpty});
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

  test('choosing another model swaps the one in memory, and unload empties it', () async {
    final c = Chats.I;
    await c.refresh();
    expect(c.canSwitch, true);
    expect(c.isLoaded('gemma'), true);
    Future<void> settled() async {
      for (var i = 0; i < 80 && (c.switching || switches.isEmpty || statusAsks < 2); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    expect(await c.choose(model: 'gemma'), '');   // already there: nothing is asked
    expect(switches, isEmpty);
    expect(await c.choose(model: 'small'), '');
    expect(switches, ['small']);
    expect(c.loading, 'small');
    await settled();
    expect(c.switching, false);
    expect([for (final m in c.loaded) m['name']], ['small']);
    expect(await c.choose(ctx: 8192), '');        // a memory size is not a model: nothing is asked
    expect(switches, ['small']);
    expect(await c.switchTo(''), '');
    expect(switches, ['small', '']);
    expect(c.unloading, true);
    await settled();
    expect(c.loaded, isEmpty);
    expect(c.switching, false);
    // A model loaded behind this app's back (an answer, another device) is not asked for again, nor called loading.
    switches.clear();
    inMemory = ['gemma'];
    expect(c.isLoaded('gemma'), false);
    expect(await c.choose(model: 'gemma'), '');
    expect(switches, isEmpty);
    expect(c.isLoaded('gemma'), true);
    expect(c.loading, '');
  });

  test('two computers: one list, each its own memory, and a model on the other opens a new chat there', () async {
    final asked = <String>[], made = <String>[];
    final two = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => two.close(force: true));
    Map<String, dynamic> theirs(List<Object> shown) => {
          'id': 'new00001', 'title': '', 'updated': 10, 'model': 'big', 'ctx': 16384, 'web': false, 'used': 0,
          'shown': shown, 'running': false, 'run': '',
        };
    two.listen((r) async {
      final body = await utf8.decodeStream(r);
      void out(Object o, [int status = 200]) {
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(o));
        r.response.close();
      }

      if (r.headers.value('authorization') != 'Bearer EFGH') return out({'error': 'The access code is not right.'}, 401);
      final path = r.uri.path;
      if (path == '/v1/status') {
        return out({
          'name': 'RADEON', 'models': [{'name': 'big', 'sees': true}], 'contexts': [8192, 16384], 'web': false,
          'loaded': [if (asked.isNotEmpty && asked.last.isNotEmpty) {'name': asked.last, 'size': 1, 'gpu': 1}],
          'loading': '', 'unloading': false, 'switch_error': '',
        });
      }
      if (path == '/v1/model') {
        asked.add('${(jsonDecode(body) as Map)['model']}');
        return out({'loading': asked.last, 'unloading': false});
      }
      if (path == '/v1/chats' && r.method == 'GET') {
        return out({'chats': [{'id': 'zzzz5678', 'title': 'On the big one', 'updated': 9, 'count': 2}]});
      }
      if (path == '/v1/chats') {
        made.add('new');
        return out(theirs([]));
      }
      if (path.endsWith('/send')) {
        made.add('send');
        return out(theirs([{'role': 'user', 'text': 'hello there'}]));
      }
      if (path.startsWith('/v1/chats/')) return out(theirs([{'role': 'user', 'text': 'hello there'}]));
      out({'error': 'no'}, 404);
    });
    await AppStore.save({
      'machines': jsonEncode([
        {'id': 'a', 'name': '', 'address': 'http://127.0.0.1:${srv.port}', 'code': 'ABCD'},
        {'id': 'b', 'name': '', 'address': 'http://127.0.0.1:${two.port}', 'code': 'EFGH'},
      ]),
    });
    final c = Chats.I;
    await c.refresh();
    // Each says its own name; the one that says none goes by its address.
    expect([for (final b in c.boxes) b.name], ['127.0.0.1', 'RADEON']);
    expect([for (final x in c.list) '${x['id']}@${x['at']}'], ['zzzz5678@b', 'abcdef1234@a']);
    expect(c.boxes[0].isLoaded('gemma'), true);
    expect(c.boxes[1].loaded, isEmpty);
    // How busy each is: one says, the other runs a service from before it measured and is not asked again.
    await c.seeUse();
    expect(c.boxes[0].use, {'cpu': 7, 'gpu': 55, 'ram': 40});
    expect(c.boxes[1].use, isEmpty);
    expect(c.boxes[1].measures, false);

    now = chat([{'role': 'user', 'text': 'hi'}]);
    await c.open('abcdef1234');
    expect(c.cur.m.id, 'a');
    expect(c.model, 'gemma');
    // A model on the other computer: this chat stays, a new one opens there, and only that computer loads anything.
    expect(await c.choose(model: 'big', machine: 'b'), contains('new chat is open on RADEON'));
    expect(c.chat, isNull);
    expect(c.cur.m.id, 'b');
    expect(c.model, 'big');
    expect(asked, ['big']);
    expect(switches, isEmpty);
    for (var i = 0; i < 50 && (c.boxes[1].switching || !c.boxes[1].isLoaded('big')); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(c.boxes[1].isLoaded('big'), true);
    expect(c.boxes[0].isLoaded('gemma'), true);   // the first computer still holds its own
    expect(await c.send('hello there'), '');
    expect(made, ['new', 'send']);
    expect(sends, isEmpty);
    expect(c.chat?['at'], 'b');
    // Unloading one leaves the other alone.
    expect(await c.switchTo('', on: c.boxes[0]), '');
    expect(switches, ['']);
    expect(asked, ['big']);
    for (var i = 0; i < 80 && (c.boxes[0].switching || statusAsks < 2); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // One computer off does not take the other with it, and its chats can still be seen.
    c.fresh();
    await two.close(force: true);
    await c.refresh();
    expect(c.boxes[0].online, true);
    expect(c.boxes[1].online, false);
    expect(c.boxes[1].offlineWhy, contains('RADEON cannot be reached'));
    expect(c.list.any((x) => x['id'] == 'zzzz5678'), true);
  });

  test('a hidden model leaves the menu and is not a starting choice, but a chat that uses it keeps it', () async {
    final c = Chats.I;
    await c.refresh();
    c.fresh();
    final mid = c.cur.m.id;
    expect([for (final m in c.cur.offered()) m['name']], ['gemma', 'small']);
    expect(c.model, 'gemma');
    await AppStore.setHidden(mid, 'gemma', true);
    expect(AppStore.isHidden(mid, 'gemma'), true);
    expect([for (final m in c.cur.offered()) m['name']], ['small']);
    expect(c.model, 'small');
    // Saved as the usual model before it was hidden: still not where a new chat starts.
    await AppStore.save({'model': 'gemma'});
    expect(c.model, 'small');
    // A chat already on it keeps it, and the menu still shows it for that chat.
    now = chat([{'role': 'user', 'text': 'hi'}]);
    await c.open('abcdef1234');
    expect(c.model, 'gemma');
    expect([for (final m in c.cur.offered(c.model)) m['name']], ['gemma', 'small']);
    // Everything hidden would leave nothing to pick: then all are offered.
    await AppStore.setHidden(mid, 'small', true);
    c.fresh();
    expect([for (final m in c.cur.offered()) m['name']], ['gemma', 'small']);
    await AppStore.setHidden(mid, 'gemma', false);
    expect([for (final m in c.cur.offered()) m['name']], ['gemma']);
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
