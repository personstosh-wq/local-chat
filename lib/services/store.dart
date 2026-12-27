import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// This device's settings, in one JSON file in the app's own folder.
class AppStore {
  /// The laptop's name in Tailscale. The Windows app on the laptop talks to the service directly.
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

  /// On the laptop itself the access code is read from the service's own folder, so nobody types it.
  static void readLocalCode() {
    if (!Platform.isWindows) return;
    try {
      final home = Platform.environment['USERPROFILE'] ?? '';
      final f = File(p.join(home, 'Apps', 'Local Chat Service', 'data', 'service.json'));
      final j = jsonDecode(f.readAsStringSync());
      _localCode = '${(j as Map)['code'] ?? ''}';
    } catch (_) {
      _localCode = '';
    }
  }

  /// For tests: a folder of its own and nothing saved.
  static void forTest(Directory dir, [Map<String, dynamic> values = const {}]) {
    _dir = dir;
    _file = null;
    _m = Map<String, dynamic>.of(values);
  }

  static String get(String k, [String d = '']) {
    final v = _m[k];
    return v is String && v.isNotEmpty ? v : d;
  }

  static String get localCode => _localCode;

  /// True on the laptop that runs the service.
  static bool get onLaptop => _localCode.isNotEmpty && get('address').isEmpty;

  static String get address {
    var a = get('address', onLaptop ? localAddress : defaultPhoneAddress).trim().replaceAll(RegExp(r'/+$'), '');
    if (!a.contains('://')) a = 'http://$a';
    return a;
  }

  static String get code => get('code', _localCode);
  static bool get configured => code.isNotEmpty;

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
