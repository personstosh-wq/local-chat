import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'api.dart';
import 'store.dart';

/// A file on its way to the model.
class Pending {
  final String name;
  String id = '';
  String state = 'sending'; // sending, working (being transcribed), ready, failed
  String stage = '';
  String kind = '';
  String image = '';
  bool dropped = false;
  Pending(this.name);
}

/// Everything the screens show. The laptop holds the chats; this keeps a copy of what was last seen, for reading
/// while the laptop is asleep.
class Chats extends ChangeNotifier {
  Chats._();
  static final Chats I = Chats._();

  bool testing = false;
  List<Map<String, dynamic>> list = [];
  List<Map<String, dynamic>> models = [];
  List<int> contexts = const [8192, 16384, 32768];
  bool webReady = false;

  // ---- what the laptop has in memory -------------------------------------------------
  /// The models in the laptop's memory: name, size (bytes), gpu (bytes on the graphics card).
  List<Map<String, dynamic>> loaded = [];

  /// The model being read into memory because this or another device asked; empty when none is.
  String loading = '';
  bool unloading = false;
  String switchError = '';

  /// False with an older service, which does not say what is in memory: the app then shows none of this.
  bool canSwitch = false;
  bool get switching => loading.isNotEmpty || unloading;
  bool isLoaded(String name) => loaded.any((m) => m['name'] == name);

  void _memory(Map<String, dynamic> s) {
    canSwitch = s['loaded'] is List;
    loaded = [for (final m in s['loaded'] as List? ?? const []) (m as Map).cast<String, dynamic>()];
    loading = '${s['loading'] ?? ''}';
    unloading = s['unloading'] == true;
    switchError = '${s['switch_error'] ?? ''}';
    // "Loading" is only said while a model is really being read in, never for one that is already there.
    if (isLoaded(loading)) loading = '';
  }

  /// Asks the laptop afresh what it holds: a model leaves its memory by itself after sitting idle.
  Future<void> seeMemory() async {
    if (testing || !canSwitch) return;
    try {
      _memory(await Api.call('GET', '/status'));
      notifyListeners();
    } on ApiError catch (e) {
      _down(e);
    }
  }

  /// Makes [name] the one model in the laptop's memory; with '' empties the memory. The laptop answers at once and
  /// does the work after, so this then watches until it is done.
  Future<String> switchTo(String name) async {
    if (testing || !canSwitch) return '';
    return _do(() async {
      final r = await Api.call('POST', '/model', json: {'model': name, 'ctx': ctx});
      loading = '${r['loading'] ?? ''}';
      if (isLoaded(loading)) loading = '';
      unloading = r['unloading'] == true;
      switchError = '';
      unawaited(_watchSwitch());
    });
  }

  bool _watching = false;
  Future<void> _watchSwitch() async {
    if (_watching) return;
    _watching = true;
    try {
      for (var i = 0; i < 450; i++) {   // a cold model can take minutes
        _memory(await Api.call('GET', '/status'));
        notifyListeners();
        if (!switching) break;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    } on ApiError catch (e) {
      loading = '';
      unloading = false;
      _down(e);
    } finally {
      _watching = false;
      notifyListeners();
    }
  }

  /// null until the laptop has been asked once.
  bool? online;
  String offlineWhy = '';

  /// The open chat; null means a new one that has not been sent yet.
  Map<String, dynamic>? chat;
  bool opening = false;

  final List<Pending> pending = [];

  // the answer being written
  String runChat = '';
  String reply = '';

  /// The model's reasoning as it arrives, when Think is on.
  String thought = '';

  /// Whether the chosen model can reason before it answers.
  bool get thinks => models.any((m) => m['name'] == model && m['thinks'] == true);
  String info = '';
  List<String> notes = [];
  bool sending = false;

  bool get running => runChat.isNotEmpty && runChat == chat?['id'];
  String get id => '${chat?['id'] ?? ''}';
  List<Map<String, dynamic>> get shown => [for (final i in (chat?['shown'] as List? ?? const [])) (i as Map).cast<String, dynamic>()];
  int get used => (chat?['used'] as num?)?.toInt() ?? 0;

  String get model {
    final names = [for (final m in models) '${m['name']}'];
    for (final m in ['${chat?['model'] ?? ''}', AppStore.model]) {
      if (m.isNotEmpty && (names.isEmpty || names.contains(m))) return m;
    }
    return names.isEmpty ? '' : names.first;
  }

  int get ctx => (chat != null && (chat!['shown'] as List).isNotEmpty ? (chat!['ctx'] as num?)?.toInt() : null) ?? AppStore.ctx;

  /// Choosing another model also asks the laptop to put it in memory in place of the one there, so only one is
  /// ever held and the first answer does not wait for the swap. Returns what went wrong, or ''.
  Future<String> choose({String? model, int? ctx}) async {
    if (model != null) chat?['model'] = model;
    if (ctx != null) chat?['ctx'] = ctx;
    await AppStore.save({if (model != null) 'model': model, if (ctx != null) 'ctx': '$ctx'});
    notifyListeners();
    if (model == null || online != true || running || testing || !canSwitch) return '';
    await seeMemory();   // what this app last saw may be old
    if (online != true || loading == model || (isLoaded(model) && loaded.length == 1)) return '';
    return switchTo(model);
  }

  // ---- the copy on this device ----------------------------------------------------
  File _copy(String name) => File(p.join(AppStore.dir.path, 'seen', '$name.json'));

  Future<void> _keep(String name, Object value) async {
    if (testing) return;
    try {
      final f = _copy(name);
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(value));
    } catch (_) {}
  }

  Future<Object?> _kept(String name) async {
    try {
      return jsonDecode(await _copy(name).readAsString());
    } catch (_) {
      return null;
    }
  }

  // ---- talking to the laptop --------------------------------------------------------
  void _down(ApiError e) {
    if (!e.offline && e.status != 401 && e.status != 502) return;
    online = false;
    offlineWhy = e.text;
    notifyListeners();
  }

  Future<void> start() async {
    final kept = await _kept('list');
    if (kept is List && list.isEmpty) list = [for (final c in kept) (c as Map).cast<String, dynamic>()];
    notifyListeners();
    await refresh();
    final last = AppStore.get('open');
    if (chat == null && last.isNotEmpty && list.any((c) => c['id'] == last)) await open(last);
  }

  Future<void> refresh() async {
    if (testing) return;
    if (!AppStore.configured) {
      online = false;
      offlineWhy = 'Enter the access code in Settings to connect to the laptop.';
      notifyListeners();
      return;
    }
    try {
      final s = await Api.call('GET', '/status');
      models = [for (final m in s['models'] as List) (m as Map).cast<String, dynamic>()];
      contexts = [for (final c in s['contexts'] as List) (c as num).toInt()];
      webReady = s['web'] == true;
      _memory(s);
      if (switching) unawaited(_watchSwitch());
      final l = await Api.call('GET', '/chats');
      list = [for (final c in l['chats'] as List) (c as Map).cast<String, dynamic>()];
      online = true;
      offlineWhy = '';
      unawaited(_keep('list', list));
      // While a chat is open, pick up what another device added to it.
      if (chat != null && !running && !sending) await open(id, quiet: true);
      notifyListeners();
    } on ApiError catch (e) {
      _down(e);
    }
  }

  Future<void> open(String cid, {bool quiet = false}) async {
    if (cid.isEmpty) return;
    if (!quiet) {
      if (chat?['id'] != cid) {
        chat = null;
        opening = true;
        notifyListeners();
        final kept = await _kept(cid);
        if (kept is Map && opening) {
          chat = kept.cast<String, dynamic>();
          notifyListeners();
        }
      }
      unawaited(AppStore.save({'open': cid}));
    }
    try {
      final c = await Api.call('GET', '/chats/$cid');
      if (quiet && id != cid) return; // moved on meanwhile
      chat = c;
      online = true;
      unawaited(_keep(cid, c));
      if (c['running'] == true && runChat != cid) unawaited(_follow(cid, '${c['run']}'));
    } on ApiError catch (e) {
      if (e.status == 404) {
        if (id == cid || !quiet) chat = null;
        list.removeWhere((c) => c['id'] == cid);
      }
      _down(e);
    } finally {
      opening = false;
      notifyListeners();
    }
  }

  void fresh() {
    chat = null;
    opening = false;
    unawaited(AppStore.save({'open': ''}));
    notifyListeners();
  }

  String _key = '', _keyText = '';

  /// Sends a message. Returns '' or what went wrong; then the text stays in the box.
  Future<String> send(String text, {bool web = false, bool think = false, bool retry = false}) async {
    if (sending) return '';
    if (pending.any((f) => f.state == 'sending')) return 'A file is still being sent to the laptop.';
    if (pending.any((f) => f.state == 'working')) return 'A recording is still being transcribed.';
    if (pending.any((f) => f.state == 'failed')) return 'Remove the file that failed first.';
    // The same words after a lost signal carry the same key, so the laptop knows it already has them.
    final sign = '$id|$text|${pending.map((f) => f.id).join(',')}';
    if (_keyText != sign || retry) {
      final r = Random.secure();
      _key = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
      _keyText = sign;
    }
    sending = true;
    notifyListeners();
    try {
      final m = model, size = ctx;
      if (chat == null) {
        chat = await Api.call('POST', '/chats');
        _keyText = '$id|$text|${pending.map((f) => f.id).join(',')}';
        unawaited(AppStore.save({'open': id}));
      }
      final cid = id;
      final c = await Api.call('POST', '/chats/$cid/send', json: {
        'text': text, 'model': m, 'ctx': size, 'web': web, 'think': think, 'key': _key, 'retry': retry,
        'files': [for (final f in pending) f.id],
      });
      pending.clear();
      _keyText = '';
      online = true;
      if (id == cid) chat = c;
      if (c['running'] == true) unawaited(_follow(cid, '${c['run']}'));
      return '';
    } on ApiError catch (e) {
      _down(e);
      return e.text;
    } finally {
      sending = false;
      notifyListeners();
    }
  }

  /// Reads the answer as it is written, and comes back to it after a lost connection.
  Future<void> _follow(String cid, String run) async {
    if (runChat == cid) return;
    runChat = cid;
    reply = '';
    thought = '';
    info = 'Waiting for the model...';
    notes = [];
    notifyListeners();
    var seen = 0, misses = 0;
    var over = false;
    while (!over && runChat == cid) {
      try {
        await for (final e in Api.events(cid, run, seen)) {
          misses = 0;
          if (e['t'] == 'wait') continue;
          seen++;
          switch (e['t']) {
            case 'piece':
              reply += '${e['s']}';
              info = '';
            case 'clear':
              reply = '';
            case 'thought':
              thought += '${e['s']}';
            case 'info':
              info = '${e['s']}';
            case 'note':
              notes.add('${e['s']}');
            case 'done' || 'error':
              over = true;
          }
          notifyListeners();
        }
        if (!over) throw const ApiError('', 0);
      } on ApiError catch (e) {
        if (!e.offline && e.status != 502) break; // finished and gone: the chat has it
        info = 'Reconnecting. The laptop keeps writing.';
        notifyListeners();
        if (++misses > 60) break;
        await Future<void>.delayed(Duration(seconds: min(misses, 5)));
      }
    }
    if (id == cid) await open(cid, quiet: true);
    runChat = '';
    reply = '';
    thought = '';
    info = '';
    notes = [];
    notifyListeners();
    unawaited(refresh());
  }

  Future<String> _do(Future<void> Function() work) async {
    try {
      await work();
      return '';
    } on ApiError catch (e) {
      _down(e);
      return e.text;
    } finally {
      notifyListeners();
    }
  }

  Future<String> stop() => _do(() => Api.call('POST', '/chats/$id/stop'));

  Future<String> compact() => _do(() async {
        final c = await Api.call('POST', '/chats/$id/compact');
        chat = c;
        if (c['running'] == true) unawaited(_follow(id, '${c['run']}'));
      });

  Future<String> rename(String cid, String title) => _do(() async {
        await Api.call('PUT', '/chats/$cid', json: {'title': title});
        if (id == cid) chat!['title'] = title;
        for (final c in list) {
          if (c['id'] == cid) c['title'] = title;
        }
      });

  Future<String> delete(String cid) => _do(() async {
        await Api.call('DELETE', '/chats/$cid');
        list.removeWhere((c) => c['id'] == cid);
        if (id == cid) fresh();
        try {
          await _copy(cid).delete();
        } catch (_) {}
      });

  // ---- files --------------------------------------------------------------------------
  Future<String> attach(File file, {String? name}) async {
    final f = Pending(name ?? p.basename(file.path));
    pending.add(f);
    notifyListeners();
    return _do(() async {
      try {
        var d = await Api.call('POST', '/files', q: {'name': f.name}, file: file, wait: const Duration(minutes: 5));
        f.id = '${d['id']}';
        _file(f, d);
        while (f.state == 'working' && !f.dropped) {
          await Future<void>.delayed(const Duration(seconds: 2));
          try {
            d = await Api.call('GET', '/files/${f.id}');
            _file(f, d);
          } on ApiError catch (e) {
            if (!e.offline) rethrow; // a lost signal is not a lost recording
          }
        }
        if (f.dropped) await Api.call('DELETE', '/files/${f.id}');
        if (f.state == 'failed') {
          pending.remove(f);
          throw ApiError('${f.name} could not be transcribed: ${d['error']}', 1);
        }
      } on ApiError {
        pending.remove(f);
        rethrow;
      }
    });
  }

  void _file(Pending f, Map<String, dynamic> d) {
    f.state = '${d['state']}';
    f.stage = '${d['stage'] ?? ''}';
    f.kind = '${d['kind'] ?? ''}';
    final pics = d['images'] as List? ?? const [];
    f.image = pics.isEmpty ? '' : '${pics.first}';
    notifyListeners();
  }

  void drop(Pending f) {
    f.dropped = true;
    pending.remove(f);
    notifyListeners();
    if (f.id.isNotEmpty && f.state != 'working') unawaited(_do(() => Api.call('DELETE', '/files/${f.id}')));
  }

  // ---- pictures, kept in memory while the app is open -------------------------------------
  final Map<String, Future<Uint8List>> _pics = {};
  Future<Uint8List> picture(String iid) => _pics.putIfAbsent(iid, () async {
        try {
          return await Api.image(iid);
        } catch (_) {
          unawaited(Future<void>.delayed(const Duration(seconds: 5), () => _pics.remove(iid)));
          rethrow;
        }
      });

  /// For tests.
  void changed() => notifyListeners();
}
