import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

/// One computer's side of things: its chats, its models, and what it holds in memory.
class Box {
  Machine m;
  Box(this.m);
  Api get api => Api(m, said);

  /// The name it gave for itself, once it has answered.
  String said = '';
  String get name => m.name.isNotEmpty ? m.name : said.isNotEmpty ? said : m.host;

  List<Map<String, dynamic>> list = [];
  List<Map<String, dynamic>> models = [];
  List<int> contexts = const [8192, 16384, 32768];
  bool webReady = false;

  /// null until it has been asked once.
  bool? online;
  String offlineWhy = '';

  /// The models in its memory: name, size (bytes), gpu (bytes on the graphics card).
  List<Map<String, dynamic>> loaded = [];

  /// The model being read into memory because this or another device asked; empty when none is.
  String loading = '';
  bool unloading = false;
  String switchError = '';

  /// False with an older service, which does not say what is in memory: the app then shows none of that.
  bool canSwitch = false;
  bool watching = false;
  bool get switching => loading.isNotEmpty || unloading;
  bool isLoaded(String name) => loaded.any((x) => x['name'] == name);
  bool has(String model) => models.any((x) => x['name'] == model);

  /// The models offered in the menu: all but the ones hidden in Settings. `keep` (the one in use) always stays.
  List<Map<String, dynamic>> offered([String keep = '']) {
    final h = AppStore.hidden;
    final out = [for (final x in models) if (x['name'] == keep || !h.contains('${m.id}\t${x['name']}')) x];
    return out.isEmpty ? models : out;
  }

  /// True when its service can hand out a whole chat and take one in (1.6 on), so chats can be carried to and from it.
  bool carries = false;

  /// True when its service can send the wake signal for another computer (1.9 on).
  bool wakes = false;

  /// True from the moment a wake signal was sent for it until it answers or the wait runs out.
  bool waking = false;

  /// True when the last wake signal sent for it got no answer; cleared when it answers.
  bool wakeFailed = false;

  /// True when it did not answer at all (asleep, off, or out of reach), not when it answered with an error.
  bool unreached = false;

  /// Its network card addresses, remembered from when it last answered: what another computer needs to wake it.
  List<String> get cards => AppStore.macs[m.id] ?? const [];

  /// How busy it is, each a percent: cpu, gpu, ram. Empty when it does not say (an older service) or is not reached.
  Map<String, int> use = {};

  /// False once it has answered that it does not measure this.
  bool measures = true;

  void busy(Object? u) => use = {
        if (u is Map)
          for (final k in ['cpu', 'gpu', 'ram'])
            if (u[k] is num) k: (u[k] as num).round(),
      };

  void memory(Map<String, dynamic> s) {
    if (s.containsKey('use')) busy(s['use']);
    canSwitch = s['loaded'] is List;
    loaded = [for (final x in s['loaded'] as List? ?? const []) (x as Map).cast<String, dynamic>()];
    loading = '${s['loading'] ?? ''}';
    unloading = s['unloading'] == true;
    switchError = '${s['switch_error'] ?? ''}';
    // "Loading" is only said while a model is really being read in, never for one that is already there.
    if (isLoaded(loading)) loading = '';
  }
}

/// Everything the screens show. The computers hold the chats; this keeps a copy of what was last seen, for reading
/// while a computer is asleep.
class Chats extends ChangeNotifier {
  Chats._();
  static final Chats I = Chats._();

  bool testing = false;

  // ---- the computers ------------------------------------------------------------------
  final List<Box> _boxes = [];
  int _seenSettings = -1;

  /// One per computer in Settings, in that order. Never empty: before any is set up there is one that cannot answer.
  List<Box> get boxes {
    if (_seenSettings != AppStore.version.value || _boxes.isEmpty) {
      _seenSettings = AppStore.version.value;
      var all = AppStore.machines;
      if (all.isEmpty) all = [Machine(id: '')];
      final old = {for (final b in _boxes) b.m.id: b};
      _boxes
        ..clear()
        ..addAll([for (final m in all) (old[m.id]?..m = m) ?? Box(m)]);
    }
    return _boxes;
  }

  Box? boxOf(String mid) {
    for (final b in boxes) {
      if (b.m.id == mid) return b;
    }
    return null;
  }

  /// The computer in use: the one the open chat lives on, or for a new chat the one last chosen.
  /// A new chat does not start on a computer that is off while another one answers.
  Box get cur {
    final own = boxOf('${chat?['at'] ?? ''}');
    if (own != null) return own;
    final want = boxOf(AppStore.machine) ?? boxes.first;
    if (want.online == false) {
      for (final b in boxes) {
        if (b.online == true) return b;
      }
    }
    return want;
  }

  /// Another computer that answers and can take the open chat, when there is one.
  Box? get elsewhere {
    final here = cur;
    for (final b in boxes) {
      if (b != here && b.online == true && b.carries) return b;
    }
    return null;
  }
  Api get api => cur.api;
  bool get many => boxes.length > 1;

  // ---- waking a sleeping computer -----------------------------------------------------
  // Dec 28 2026, the owner: no button. When a computer is asked and does not answer, try to wake it.
  /// How long to wait for a woken computer, how often to ask, and how soon a second try may follow. A test
  /// shortens these.
  Duration wakeStep = const Duration(seconds: 5);
  int wakeTries = 18;
  Duration wakeAgain = const Duration(minutes: 3);
  final Map<String, DateTime> _wokeAt = {};

  /// The computer that can wake [b]: one that answers and has a service new enough. Null when [b] is up, is
  /// awake with only its service stopped, was never seen (its card addresses are not known) or nobody can do it.
  Box? wakerFor(Box b) {
    if (b.online != false || !b.unreached || b.m.local || b.cards.isEmpty || b.m.code.isEmpty) return null;
    for (final o in boxes) {
      if (o != b && o.online == true && o.wakes) return o;
    }
    return null;
  }

  /// True for the computer the person is using: the one the open chat lives on, or the one chosen for new chats.
  /// Only that one is woken; a computer nobody asked for is left asleep.
  bool _wanted(Box b) {
    final at = '${chat?['at'] ?? ''}';
    if (at.isNotEmpty) return b.m.id == at;
    return b == (boxOf(AppStore.machine) ?? boxes.first);
  }

  /// Called whenever [b] did not answer. Has another computer in the house send the wake signal, then keeps
  /// asking [b] until it answers or the wait runs out. Does nothing when a try is under way or was made just now.
  Future<void> _autoWake(Box b) async {
    if (testing) return;
    final by = wakerFor(b);
    if (by == null || b.waking || !_wanted(b)) return;
    final last = _wokeAt[b.m.id];
    if (last != null && DateTime.now().difference(last) < wakeAgain) return;
    _wokeAt[b.m.id] = DateTime.now();
    b.waking = true;
    b.wakeFailed = false;
    notifyListeners();
    var up = false;
    try {
      await by.api.call('POST', '/wake', json: {'mac': b.cards});
      for (var i = 0; i < wakeTries && !up; i++) {
        await Future<void>.delayed(wakeStep);
        await _refreshBox(b);
        up = b.online == true;
      }
    } on ApiError {
      // the one that was to send the signal stopped answering: nothing more to do
    } finally {
      b.waking = false;
      b.wakeFailed = !up;
      notifyListeners();
    }
    if (up) unawaited(refresh());
  }

  /// The computer a chat in the list lives on.
  Box _home(String cid) {
    if (id == cid) return cur;
    for (final b in boxes) {
      if (b.list.any((c) => c['id'] == cid)) return b;
    }
    return cur;
  }

  // What the screens read is the computer in use. (The setters are for tests.)
  List<Map<String, dynamic>> get models => cur.models;
  set models(List<Map<String, dynamic>> v) => cur.models = v;
  List<int> get contexts => cur.contexts;
  bool get webReady => cur.webReady;
  set webReady(bool v) => cur.webReady = v;
  bool? get online => cur.online;
  set online(bool? v) => cur.online = v;
  String get offlineWhy => cur.offlineWhy;
  List<Map<String, dynamic>> get loaded => cur.loaded;
  set loaded(List<Map<String, dynamic>> v) => cur.loaded = v;
  String get loading => cur.loading;
  bool get unloading => cur.unloading;
  bool get canSwitch => cur.canSwitch;
  set canSwitch(bool v) => cur.canSwitch = v;
  bool get switching => cur.switching;
  bool isLoaded(String name) => cur.isLoaded(name);

  /// Every chat on every computer, newest first. Each carries 'at': the id of its computer.
  List<Map<String, dynamic>> get list {
    // A chat is listed once: a copy left behind on a computer that was off when the chat moved is not shown.
    final newest = <String, Map<String, dynamic>>{};
    for (final b in boxes) {
      for (final x in b.list) {
        final had = newest['${x['id']}'];
        if (had == null || ((x['updated'] as num?) ?? 0) > ((had['updated'] as num?) ?? 0)) newest['${x['id']}'] = x;
      }
    }
    final all = newest.values.toList();
    if (many) all.sort((a, b) => ((b['updated'] as num?) ?? 0).compareTo((a['updated'] as num?) ?? 0));
    return all;
  }

  set list(List<Map<String, dynamic>> v) => cur.list = v;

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
    final own = '${chat?['model'] ?? ''}';
    for (final m in [own, AppStore.get('model@${cur.m.id}'), AppStore.model]) {
      if (m != own && AppStore.isHidden(cur.m.id, m)) continue;   // a hidden model is not a starting choice
      if (m.isNotEmpty && (names.isEmpty || names.contains(m))) return m;
    }
    if (names.isEmpty) return '';
    return '${cur.offered().first['name']}';   // never start on a model that was hidden
  }

  int get ctx => (chat != null && (chat!['shown'] as List).isNotEmpty ? (chat!['ctx'] as num?)?.toInt() : null) ?? AppStore.ctx;

  // ---- what a computer has in memory -------------------------------------------------
  /// Asks afresh what is held: a model leaves memory by itself after sitting idle. All computers, or one.
  Future<void> seeMemory([Box? only]) async {
    if (testing) return;
    await Future.wait([
      for (final b in only == null ? boxes : [only])
        if (b.canSwitch)
          () async {
            try {
              b.memory(await b.api.call('GET', '/status'));
            } on ApiError catch (e) {
              _down(b, e);
            }
          }()
    ]);
    notifyListeners();
  }

  /// Makes [name] the one model in that computer's memory; with '' empties its memory. The computer answers at once
  /// and does the work after, so this then watches until it is done.
  Future<String> switchTo(String name, {Box? on}) async {
    final b = on ?? cur;
    if (testing || !b.canSwitch) return '';
    return _do(b, () async {
      final r = await b.api.call('POST', '/model', json: {'model': name, 'ctx': ctx});
      b.loading = '${r['loading'] ?? ''}';
      if (b.isLoaded(b.loading)) b.loading = '';
      b.unloading = r['unloading'] == true;
      b.switchError = '';
      unawaited(_watchSwitch(b));
    });
  }

  Future<void> _watchSwitch(Box b) async {
    if (b.watching) return;
    b.watching = true;
    try {
      for (var i = 0; i < 450; i++) {   // a cold model can take minutes
        b.memory(await b.api.call('GET', '/status'));
        notifyListeners();
        if (!b.switching) break;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    } on ApiError catch (e) {
      b.loading = '';
      b.unloading = false;
      _down(b, e);
    } finally {
      b.watching = false;
      notifyListeners();
    }
  }

  /// Choosing another model also asks its computer to put it in memory in place of the one there, so only one is
  /// ever held on a computer and the first answer does not wait for the swap. A model on another computer cannot
  /// carry on a chat that lives here, so that starts a new chat there. Returns what to tell the person, or ''.
  Future<String> choose({String? model, int? ctx, String? machine}) async {
    var note = '';
    final to = machine == null ? cur : (boxOf(machine) ?? cur);
    if (model != null && to != cur) {
      final from = cur;
      if (chat != null && shown.isNotEmpty && to.carries && (from.carries || from.online != true)) {
        // The chat goes along to the other computer and carries on there.
        final wrong = await move(id, to);
        if (wrong.isNotEmpty) return wrong;
        note = 'This chat is now on ${to.name}.';
      } else {
        if (chat != null && shown.isNotEmpty) {
          note = 'This chat stays on ${from.name}. A new chat is open on ${to.name}.';
        }
        chat = null;
        opening = false;
        pending.clear();
        await AppStore.save({'machine': to.m.id, 'open': ''});
      }
    }
    if (model != null) chat?['model'] = model;
    if (ctx != null) chat?['ctx'] = ctx;
    await AppStore.save({
      if (model != null) 'model': model,
      if (model != null) 'model@${to.m.id}': model,
      if (model != null) 'machine': to.m.id,
      if (ctx != null) 'ctx': '$ctx',
    });
    notifyListeners();
    if (model == null || to.online != true || running || testing || !to.canSwitch) return note;
    await seeMemory(to);   // what this app last saw may be old
    if (to.online != true || to.loading == model || (to.isLoaded(model) && to.loaded.length == 1)) return note;
    final wrong = await switchTo(model, on: to);
    return wrong.isNotEmpty ? wrong : note;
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

  File _pic(String iid) => File(p.join(AppStore.dir.path, 'seen', 'pics', '$iid.jpg'));

  // ---- a chat carried from one computer to another -------------------------------------
  /// When each chat was last copied whole to this device: chat id to the chat's own "updated".
  Map<String, num> _carried = {};
  bool _carriedRead = false, _carrying = false;

  /// Copies the whole of one chat to this device: what the model sees, not only what is shown, and its pictures.
  /// That copy is what lets the chat go on another computer while this one is off.
  Future<bool> _carry(Box b, String cid) async {
    try {
      final w = await b.api.call('GET', '/chats/$cid/whole', wait: const Duration(minutes: 2));
      final c = w['chat'];
      if (c is! Map) return false;
      for (final i in w['pictures'] as List? ?? const []) {
        final f = _pic('$i');
        if (await f.exists()) continue;
        final bytes = await b.api.image('$i');
        await f.parent.create(recursive: true);
        await f.writeAsBytes(bytes, flush: true);
      }
      await _keep('whole_$cid', w);
      _carried[cid] = (c['updated'] as num?) ?? 0;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Brings this device's whole copies up to date, newest chats first. Only chats that changed are fetched.
  Future<void> _carryAll() async {
    if (_carrying || testing) return;
    _carrying = true;
    try {
      if (!_carriedRead) {
        final k = await _kept('carried');
        if (k is Map) _carried = {for (final e in k.entries) if (e.value is num) '${e.key}': e.value as num};
        _carriedRead = true;
      }
      var n = 0;
      for (final b in [...boxes]) {
        if (b.online != true || !b.carries) continue;
        for (final x in b.list.take(40).toList()) {
          final cid = '${x['id']}';
          if (((x['count'] as num?) ?? 0) == 0 || runChat == cid || _carried[cid] == x['updated']) continue;
          if (await _carry(b, cid)) n++;
        }
      }
      if (n > 0) await _keep('carried', _carried);
    } finally {
      _carrying = false;
    }
  }

  /// Carries a chat to another computer, to go on there: when its own is off, or because a model there was chosen.
  /// The chat keeps its name and everything said. Returns '' or what went wrong; then nothing has changed.
  Future<String> move(String cid, Box to) async {
    final from = _home(cid);
    if (from == to) return '';
    if (runChat == cid || sending) return 'Wait for the answer to finish first.';
    if (to.online != true) return '${to.name} cannot be reached.';
    if (!to.carries) return 'The Local Chat service on ${to.name} is too old to take a chat from another computer.';
    if (from.online == true && from.carries) await _carry(from, cid);   // the newest there is
    final w = await _kept('whole_$cid');
    if (w is! Map || w['chat'] is! Map) {
      return from.online == true
          ? 'The Local Chat service on ${from.name} is too old to hand a chat to another computer.'
          : 'This device has no full copy of this chat, so it cannot carry it over. It can once ${from.name} is back.';
    }
    try {
      for (final i in w['pictures'] as List? ?? const []) {
        final f = _pic('$i');
        if (await f.exists()) await to.api.call('PUT', '/images/$i', file: f, wait: const Duration(minutes: 2));
      }
      final c = await to.api.call('POST', '/chats/import', json: {'chat': w['chat']}, wait: const Duration(minutes: 2));
      c.remove('missing');
      c['at'] = to.m.id;
      from.list.removeWhere((x) => x['id'] == cid);
      to.list.removeWhere((x) => x['id'] == cid);
      to.list.insert(0, {
        'id': cid, 'title': c['title'], 'updated': c['updated'], 'model': c['model'],
        'count': (c['shown'] as List? ?? const []).length, 'at': to.m.id,
      });
      if (id == cid) chat = c;
      await AppStore.setMoved(cid, to.m.id);
      await AppStore.save({'machine': to.m.id});
      unawaited(_keep(cid, c));
      unawaited(_keep('list', list));
      // It lives in one place: the copy left behind goes. If that computer is off, it goes when it is back.
      if (from.online == true) {
        try {
          await from.api.call('DELETE', '/chats/$cid');
        } on ApiError catch (_) {}
      }
      return '';
    } on ApiError catch (e) {
      _down(to, e);
      return e.text;
    } finally {
      notifyListeners();
    }
  }

  /// A chat that was carried on while its first computer was off has an older copy there. Once that computer is
  /// back the older copy is removed from it (the service keeps removed chats in its "deleted" folder).
  Future<void> _oneHome() async {
    final moved = AppStore.moved;
    for (final a in [...boxes]) {
      for (final x in [...a.list]) {
        for (final b in boxes) {
          if (b == a || b.online != true) continue;
          Map<String, dynamic>? y;
          for (final c in b.list) {
            if (c['id'] == x['id']) y = c;
          }
          if (y == null) continue;
          final ta = (x['updated'] as num?) ?? 0, tb = (y['updated'] as num?) ?? 0;
          final went = moved['${x['id']}'];
          final stale = ta < tb || (ta == tb && (went == b.m.id || (went != a.m.id && boxes.indexOf(b) < boxes.indexOf(a))));
          if (!stale) continue;
          a.list.remove(x);
          if (id == x['id'] && chat?['at'] == a.m.id) chat!['at'] = b.m.id;
          if (a.online == true) {
            try {
              await a.api.call('DELETE', '/chats/${x['id']}');
            } on ApiError catch (_) {}
          }
          break;
        }
      }
    }
  }

  Future<Object?> _kept(String name) async {
    try {
      return jsonDecode(await _copy(name).readAsString());
    } catch (_) {
      return null;
    }
  }

  // ---- talking to the computers ------------------------------------------------------
  /// Asks each computer that answers how busy it is. Cheap for it, so the screen asks every few seconds.
  Future<void> seeUse() async {
    if (testing) return;
    await Future.wait([
      for (final b in boxes)
        if (b.online == true && b.measures)
          () async {
            try {
              b.busy((await b.api.call('GET', '/use', wait: const Duration(seconds: 6)))['use']);
            } on ApiError catch (e) {
              b.use = {};
              if (e.status == 404) b.measures = false;   // a service from before it measured
            }
          }()
    ]);
    notifyListeners();
  }

  void _down(Box b, ApiError e) {
    if (!e.offline && e.status != 401 && e.status != 502) return;
    b.online = false;
    b.unreached = e.offline;
    b.use = {};
    b.offlineWhy = e.text;
    notifyListeners();
    unawaited(_autoWake(b));
  }

  Future<void> start() async {
    final kept = await _kept('list');
    if (kept is List && list.isEmpty) {
      for (final c in kept) {
        final x = (c as Map).cast<String, dynamic>();
        (boxOf('${x['at'] ?? ''}') ?? boxes.first).list.add(x);
      }
    }
    notifyListeners();
    await refresh();
    final last = AppStore.get('open');
    if (chat == null && last.isNotEmpty && list.any((c) => c['id'] == last)) await open(last);
  }

  Future<void> _refreshBox(Box b) async {
    if (b.m.code.isEmpty) {
      b.online = false;
      b.offlineWhy = 'Add the computer that runs the models in Settings: its address and access code.';
      return;
    }
    try {
      final s = await b.api.call('GET', '/status');
      b.said = '${s['name'] ?? ''}';
      final v = double.tryParse('${s['version'] ?? ''}') ?? 0;
      b.carries = v >= 1.6;
      b.wakes = v >= 1.9;
      final cards = [for (final x in s['wake'] as List? ?? const []) '$x'];
      if (cards.isNotEmpty && cards.join() != b.cards.join()) await AppStore.setMacs(b.m.id, cards);
      b.models = [for (final m in s['models'] as List) (m as Map).cast<String, dynamic>()];
      b.contexts = [for (final c in s['contexts'] as List) (c as num).toInt()];
      b.webReady = s['web'] == true;
      b.memory(s);
      if (b.switching) unawaited(_watchSwitch(b));
      final l = await b.api.call('GET', '/chats');
      b.list = [for (final c in l['chats'] as List) (c as Map).cast<String, dynamic>()..['at'] = b.m.id];
      b.online = true;
      b.wakeFailed = false;
      b.offlineWhy = '';
    } on ApiError catch (e) {
      _down(b, e);
    }
  }

  Future<void> refresh() async {
    if (testing) return;
    await Future.wait([for (final b in boxes) _refreshBox(b)]);
    // Now that it is known who answers: one that did not may be woken by one that did.
    for (final b in boxes) {
      if (b.online == false) unawaited(_autoWake(b));
    }
    await _oneHome();
    unawaited(_keep('list', list));
    unawaited(_carryAll());
    // While a chat is open, pick up what another device added to it.
    if (chat != null && !running && !sending && cur.online == true) await open(id, quiet: true);
    notifyListeners();
  }

  Future<void> open(String cid, {bool quiet = false}) async {
    if (cid.isEmpty) return;
    final b = _home(cid);
    if (!quiet) {
      if (chat?['id'] != cid) {
        chat = null;
        opening = true;
        pending.clear();
        notifyListeners();
        var kept = await _kept(cid);
        if (kept is! Map) {
          // Never opened on this device, but copied whole: that shows the same.
          final w = await _kept('whole_$cid');
          if (w is Map && w['chat'] is Map) kept = Map<String, dynamic>.of((w['chat'] as Map).cast<String, dynamic>())..remove('messages');
        }
        if (kept is Map && opening) {
          chat = kept.cast<String, dynamic>()..['at'] = b.m.id;
          notifyListeners();
        }
      }
      unawaited(AppStore.save({'open': cid, 'machine': b.m.id}));
    }
    try {
      final c = await b.api.call('GET', '/chats/$cid');
      if (quiet && id != cid) return; // moved on meanwhile
      c['at'] = b.m.id;
      chat = c;
      b.online = true;
      unawaited(_keep(cid, c));
      if (c['running'] == true && runChat != cid) unawaited(_follow(b, cid, '${c['run']}'));
    } on ApiError catch (e) {
      if (e.status == 404) {
        if (id == cid || !quiet) chat = null;
        b.list.removeWhere((c) => c['id'] == cid);
      }
      _down(b, e);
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
    final b = cur;
    if (pending.any((f) => f.state == 'sending')) return 'A file is still being sent to ${b.name}.';
    if (pending.any((f) => f.state == 'working')) return 'A recording is still being transcribed.';
    if (pending.any((f) => f.state == 'failed')) return 'Remove the file that failed first.';
    // The same words after a lost signal carry the same key, so the computer knows it already has them.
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
        chat = (await b.api.call('POST', '/chats'))..['at'] = b.m.id;
        _keyText = '$id|$text|${pending.map((f) => f.id).join(',')}';
        unawaited(AppStore.save({'open': id, 'machine': b.m.id}));
      }
      final cid = id;
      final c = await b.api.call('POST', '/chats/$cid/send', json: {
        'text': text, 'model': m, 'ctx': size, 'web': web, 'think': think, 'key': _key, 'retry': retry,
        'files': [for (final f in pending) f.id],
      });
      c['at'] = b.m.id;
      pending.clear();
      _keyText = '';
      b.online = true;
      if (id == cid) chat = c;
      if (c['running'] == true) unawaited(_follow(b, cid, '${c['run']}'));
      return '';
    } on ApiError catch (e) {
      _down(b, e);
      return e.text;
    } finally {
      sending = false;
      notifyListeners();
    }
  }

  /// Reads the answer as it is written, and comes back to it after a lost connection.
  Future<void> _follow(Box b, String cid, String run) async {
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
        await for (final e in b.api.events(cid, run, seen)) {
          if (runChat != cid) break;   // the person went to an answer on another computer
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
        if (!over && runChat == cid) throw const ApiError('', 0);
      } on ApiError catch (e) {
        if (!e.offline && e.status != 502) break; // finished and gone: the chat has it
        info = 'Reconnecting. ${b.name} keeps writing.';
        notifyListeners();
        if (++misses > 60) break;
        await Future<void>.delayed(Duration(seconds: min(misses, 5)));
      }
    }
    if (id == cid) await open(cid, quiet: true);
    if (runChat == cid) {
      runChat = '';
      reply = '';
      thought = '';
      info = '';
      notes = [];
    }
    notifyListeners();
    unawaited(refresh());
  }

  Future<String> _do(Box b, Future<void> Function() work) async {
    try {
      await work();
      return '';
    } on ApiError catch (e) {
      _down(b, e);
      return e.text;
    } finally {
      notifyListeners();
    }
  }

  Future<String> stop() => _do(cur, () => api.call('POST', '/chats/$id/stop'));

  Future<String> compact() {
    final b = cur;
    return _do(b, () async {
      final c = await b.api.call('POST', '/chats/$id/compact');
      c['at'] = b.m.id;
      chat = c;
      if (c['running'] == true) unawaited(_follow(b, id, '${c['run']}'));
    });
  }

  Future<String> rename(String cid, String title) {
    final b = _home(cid);
    return _do(b, () async {
      await b.api.call('PUT', '/chats/$cid', json: {'title': title});
      if (id == cid) chat!['title'] = title;
      for (final c in b.list) {
        if (c['id'] == cid) c['title'] = title;
      }
    });
  }

  Future<String> delete(String cid) {
    final b = _home(cid);
    return _do(b, () async {
      await b.api.call('DELETE', '/chats/$cid');
      b.list.removeWhere((c) => c['id'] == cid);
      if (id == cid) fresh();
      for (final f in [_copy(cid), _copy('whole_$cid')]) {
        try {
          await f.delete();
        } catch (_) {}
      }
      _carried.remove(cid);
    });
  }

  // ---- files --------------------------------------------------------------------------
  Future<String> attach(File file, {String? name}) async {
    final f = Pending(name ?? p.basename(file.path));
    final b = cur;
    pending.add(f);
    notifyListeners();
    return _do(b, () async {
      try {
        var d = await b.api.call('POST', '/files', q: {'name': f.name}, file: file, wait: const Duration(minutes: 5));
        f.id = '${d['id']}';
        _file(f, d);
        while (f.state == 'working' && !f.dropped) {
          await Future<void>.delayed(const Duration(seconds: 2));
          try {
            d = await b.api.call('GET', '/files/${f.id}');
            _file(f, d);
          } on ApiError catch (e) {
            if (!e.offline) rethrow; // a lost signal is not a lost recording
          }
        }
        if (f.dropped) await b.api.call('DELETE', '/files/${f.id}');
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
    final b = cur;
    if (f.id.isNotEmpty && f.state != 'working') unawaited(_do(b, () => b.api.call('DELETE', '/files/${f.id}')));
  }

  // ---- pictures, kept in memory while the app is open -------------------------------------
  final Map<String, Future<Uint8List>> _pics = {};
  Future<Uint8List> picture(String iid) {
    final b = cur, key = '${b.m.id}/$iid';
    return _pics.putIfAbsent(key, () async {
      try {
        final f = _pic(iid);   // kept on this device with the chat's whole copy: shows while its computer is off
        if (!testing && await f.exists()) return await f.readAsBytes();
        return await b.api.image(iid);
      } catch (_) {
        unawaited(Future<void>.delayed(const Duration(seconds: 5), () => _pics.remove(key)));
        rethrow;
      }
    });
  }

  /// For tests.
  void changed() => notifyListeners();
}
