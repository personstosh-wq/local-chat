import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Everything the in-app updater remembers, in ONE small JSON file of its own
/// (`<app support dir>/updater.json`), separate from the app's sync or
/// delivery settings. Every change is written to disk at once and read back,
/// so a password typed on Windows survives the next launch (Oct 28 2026:
/// prefs saved "on collapse" were being lost). The file is private to the
/// app on every platform; the password is stored as typed.
class UpdateStore {
  UpdateStore._();

  static Map<String, dynamic> _m = {};
  static File? _file;
  static bool _loaded = false;
  static Future<void>? _loading;
  static Future<void> _chain = Future.value(); // writes run one after another
  /// Why the last load or save went wrong ('' = fine); the tile shows it.
  static String lastError = '';

  /// Fires after every successful write (UI refresh).
  static final ValueNotifier<int> version = ValueNotifier(0);

  static String get path => _file?.path ?? '';
  static bool get loaded => _loaded;

  static Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  static Future<void> _load() async {
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File(p.join(dir.path, 'updater.json'));
      // The file, else the backup kept from the previous good save (a write
      // that was cut short must never cost the password).
      for (final f in [_file!, File('${_file!.path}.bak')]) {
        if (!await f.exists()) continue;
        try {
          final j = jsonDecode(await f.readAsString());
          if (j is Map) {
            _m = Map<String, dynamic>.from(j);
            if (f != _file) lastError = 'updater.json was unreadable; restored from backup';
            break;
          }
        } catch (e) {
          lastError = 'updater.json unreadable: $e';
          debugPrint('[updater] store load ${f.path}: $e');
        }
      }
    } catch (e) {
      lastError = 'No settings folder: $e';
      debugPrint('[updater] store load: $e');
    }
    _loaded = true;
  }

  /// True when a password is on file (shown in the tile, read from the
  /// store itself so a blank field and a blank file can be told apart).
  static bool get hasPassword => str('password').isNotEmpty;

  static String str(String key, [String def = '']) => (_m[key] ?? def).toString();
  static bool flag(String key, [bool def = true]) => _m[key] is bool ? _m[key] as bool : def;

  /// Set one or more values and write the file now. Returns an error text or
  /// '' (the tile shows it, so a failed save is never silent again).
  static Future<String> put(Map<String, Object?> values) {
    // One write at a time: a typing autosave and a check result landing
    // together used to race on the same temp file.
    final done = _chain.then((_) => _put(values));
    _chain = done.then((_) {}, onError: (_) {});
    return done;
  }

  static Future<String> _put(Map<String, Object?> values) async {
    await load();
    values.forEach((k, v) {
      if (v == null) {
        _m.remove(k);
      } else {
        _m[k] = v;
      }
    });
    final f = _file;
    if (f == null) return lastError = 'No writable folder for updater.json';
    try {
      await f.parent.create(recursive: true);
      final text = const JsonEncoder.withIndent('  ').convert(_m);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      // Read the temp file back before it replaces anything.
      final back = jsonDecode(await tmp.readAsString());
      if (back is! Map || back.length != _m.length) return lastError = 'updater.json did not read back correctly';
      if (await f.exists()) {
        final bak = File('${f.path}.bak');
        if (await bak.exists()) await bak.delete();
        await f.rename(bak.path); // last good copy
      }
      await tmp.rename(f.path);
      lastError = '';
      version.value++;
      return '';
    } catch (e) {
      debugPrint('[updater] store save: $e');
      return lastError = 'Could not save updater.json: $e';
    }
  }
}
