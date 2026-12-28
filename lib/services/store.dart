import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A computer that runs models for this app: the laptop, the desktop with the big graphics card, and so on.
class Machine {
  final String id;

  /// The name typed in Settings; empty means "use the computer's own name".
  String name;
  String address;
  String code;

  /// This very computer: the Windows app found the service installed beside it and reads its code by itself.
  final bool local;
  Machine({required this.id, this.name = '', this.address = '', this.code = '', this.local = false});

  Map<String, String> toJson() => {'id': id, 'name': name, 'address': address, 'code': code};

  String get url {
    var a = address.trim().replaceAll(RegExp(r'/+$'), '');
    if (a.isEmpty) a = AppStore.defaultPhoneAddress;
    if (!a.contains('://')) a = 'http://$a';
    return a;
  }

  /// What to call it before it has said its own name: the name in its address.
  String get host {
    try {
      final h = Uri.parse(url).host;
      return h.isEmpty ? 'Computer' : h;
    } catch (_) {
      return 'Computer';
    }
  }
}

/// This device's settings, in one JSON file in the app's own folder.
class AppStore {
  /// The first computer's name in Tailscale, offered as the address until another is typed. The Windows app on a
  /// computer that runs the service talks to it directly.
  static const defaultPhoneAddress = 'http://charmingomen:8484';
  static const localAddress = 'http://127.0.0.1:8484';
  static const defaultTheme = 'dark_blue';

  static Map<String, dynamic> _m = {};
  static File? _file;
  static Directory? _dir;
  static String _localCode = '';

  /// Bumped on every save, so screens can rebuild.
  static final ValueNotifier<int> version = ValueNotifier(0);

  static Directory get dir => _dir!;

  static Future<void> load() async {
    _dir = await getApplicationSupportDirectory();
    _file = File(p.join(_dir!.path, 'local_chat.json'));
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map<String, dynamic>) _m = j;
      }
    } catch (_) {
      _m = {};
    }
    readLocalCode();
  }

  /// On a computer that runs the service the access code is read from the service's own folder, so nobody types it.
  static void readLocalCode() {
    if (!Platform.isWindows) return;
    final before = _localCode;
    try {
      final home = Platform.environment['USERPROFILE'] ?? '';
      final f = File(p.join(home, 'Apps', 'Local Chat Service', 'data', 'service.json'));
      final j = jsonDecode(f.readAsStringSync());
      _localCode = '${(j as Map)['code'] ?? ''}';
    } catch (_) {
      _localCode = '';
    }
    if (_localCode != before) version.value++;   // the service was installed or removed while the app was open
  }

  /// For tests: a folder of its own and nothing saved.
  static void forTest(Directory dir, [Map<String, dynamic> values = const {}]) {
    _dir = dir;
    _file = null;
    _m = Map<String, dynamic>.of(values);
    version.value++;
  }

  static String get(String k, [String d = '']) {
    final v = _m[k];
    return v is String && v.isNotEmpty ? v : d;
  }

  static String get localCode => _localCode;

  /// Every computer this app talks to. This computer comes first when the service is installed on it. Settings from
  /// before there could be two (one address, one code) count as the first computer.
  static List<Machine> get machines {
    final out = <Machine>[];
    if (_localCode.isNotEmpty) out.add(Machine(id: 'local', address: localAddress, code: _localCode, local: true));
    final saved = _m['machines'];
    if (saved is String && saved.isNotEmpty) {
      try {
        for (final x in jsonDecode(saved) as List) {
          final j = (x as Map).cast<String, dynamic>();
          out.add(Machine(id: '${j['id']}', name: '${j['name'] ?? ''}', address: '${j['address'] ?? ''}', code: '${j['code'] ?? ''}'));
        }
      } catch (_) {}
    } else if (get('code').isNotEmpty && !(_localCode.isNotEmpty && get('address').isEmpty)) {
      out.add(Machine(id: 'm1', address: get('address'), code: get('code')));
    }
    return out;
  }

  /// Saves the computers typed in Settings (never this computer itself, which is found, not typed).
  static Future<void> saveMachines(List<Machine> all) =>
      save({'machines': jsonEncode([for (final m in all) if (!m.local) m.toJson()])});

  static bool get configured => machines.isNotEmpty;

  /// Models left out of the model menu on this device, as "computer id, tab, model name".
  static Set<String> get hidden {
    try {
      return {for (final x in jsonDecode(get('hidden', '[]')) as List) '$x'};
    } catch (_) {
      return {};
    }
  }

  /// Chats carried to another computer by this device: chat id to the id of the computer it went to.
  static Map<String, String> get moved {
    try {
      return {for (final e in (jsonDecode(get('moved', '{}')) as Map).entries) '${e.key}': '${e.value}'};
    } catch (_) {
      return {};
    }
  }

  static Future<void> setMoved(String chat, String machine) {
    final m = moved..[chat] = machine;
    while (m.length > 300) {
      m.remove(m.keys.first);
    }
    return save({'moved': jsonEncode(m)});
  }

  /// Each computer's network card addresses, as it last gave them: what another computer needs to wake it.
  static Map<String, List<String>> get macs {
    try {
      return {
        for (final e in (jsonDecode(get('macs', '{}')) as Map).entries) '${e.key}': [for (final x in e.value as List) '$x']
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> setMacs(String machine, List<String> cards) =>
      save({'macs': jsonEncode(macs..[machine] = cards)});

  static bool isHidden(String machine, String model) => hidden.contains('$machine\t$model');

  static Future<void> setHidden(String machine, String model, bool hide) {
    final h = hidden;
    hide ? h.add('$machine\t$model') : h.remove('$machine\t$model');
    return save({'hidden': jsonEncode(h.toList()..sort())});
  }
  static String get machine => get('machine');

  static String get theme => get('theme', defaultTheme);
  static bool get themeChosen => _m['theme'] is String;
  static String get textSize => get('text_size', 'medium');
  static double get textScale => switch (textSize) { 'small' => 0.9, 'large' => 1.2, _ => 1.0 };

  static String get model => get('model');
  static int get ctx => int.tryParse(get('ctx')) ?? 16384;
  static bool get web => get('web') == 'yes';
  static bool get think => get('think') == 'yes';

  static Future<void> save(Map<String, String> changes) async {
    _m.addAll(changes);
    final f = _file;
    if (f != null) {
      final tmp = File('${f.path}.new');
      await tmp.writeAsString(jsonEncode(_m), flush: true);
      await tmp.rename(f.path);
    }
    version.value++;
  }
}
