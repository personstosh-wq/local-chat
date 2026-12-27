import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'update_store.dart';
import 'webdav_client.dart';

// ===== Per-app lines. Everything below this block is identical in all seven apps. =====
const String kUpdateAppKey = 'local-chat';       // key in apps.json
const String kUpdateAppName = 'Local Chat';        // shown in the banner / messages
const String kUpdateChannel = 'com.tosh.local_chat/updater'; // MethodChannel in MainActivity.kt
const String? kUpdateWindowsExe = 'local_chat.exe';
// =====================================================================================

/// In-app updater (Oct 28 2026). The box's staging script writes
/// `builds folder/apps.json` on the NAS after every build:
///
///   `{"apps": {"key": {"version": "1.0.22", "notes": "...",`
///       `"android": {"path": "app/latest/X.apk", "size", "sha256"},`
///       `"windows": {"path": "...zip", "size", "sha256", "exe": "x.exe"}}}}`
///
/// The updater has its OWN login (UpdateStore), never the app's sync or
/// delivery credentials. The server field is a list of addresses (LAN first,
/// Tailscale second by default): a 4 s TCP probe picks the first that
/// answers and remembers it. The builds folder is automatic unless typed:
/// `home/Claude Files` (Synology) then `claude_files` (Linux box share).
///
/// Android: the APK goes to the cache and the system installer takes it
/// (one-time "install unknown apps" permission). Windows: the zip is
/// downloaded, a .cmd waits for this process to exit, unpacks over the
/// install folder (UAC only when that folder is not writable) and relaunches.
class UpdateInfo {
  final String version;
  final String notes;
  final String date;
  final String path; // relative to the builds folder
  final int size;
  final String sha256;
  final String? exe;
  const UpdateInfo({required this.version, required this.notes, required this.date, required this.path, required this.size, required this.sha256, this.exe});
}

enum UpdatePhase { idle, checking, downloading, verifying, installing, failed }

class UpdateService {
  static const _channel = MethodChannel(kUpdateChannel);

  static const defaultUrls = 'https://192.168.68.107:5006, https://100.97.5.23:5006'; // Synology: LAN, then Tailscale
  static const defaultUser = 'tpersons';
  static const defaultCertName = 'passageandlight.synology.me';
  static const autoBases = ['home/Claude Files', 'claude_files'];

  /// Newer build on the NAS, or null. Null also while unknown.
  static final ValueNotifier<UpdateInfo?> available = ValueNotifier(null);
  /// Version seen on the NAS at the last successful check ('' = never).
  static final ValueNotifier<String> nasVersion = ValueNotifier('');
  static final ValueNotifier<UpdatePhase> phase = ValueNotifier(UpdatePhase.idle);
  static final ValueNotifier<double> progress = ValueNotifier(0); // 0..1 while downloading
  static final ValueNotifier<String> error = ValueNotifier('');
  /// Version hidden with "Later".
  static final ValueNotifier<String> dismissed = ValueNotifier('');

  static String _installed = '0';
  /// What this build is, in the same shape as the NAS version (e.g. 1.0.27).
  static String get installedVersion => _installed;

  /// Optional gate the app sets when it pins the process to a camera Wi-Fi:
  /// return false if the network is not usable for the NAS right now.
  static Future<bool> Function()? waitReady;

  static void _log(String m) => debugPrint('[updater] $m');

  /// Call once at startup (before the first check). [legacy] may hand over
  /// values saved by an earlier build (url/user/password/cert/base/dismissed);
  /// they are used only when updater.json does not exist yet.
  static Future<void> init({required String installedVersion, Future<Map<String, String>?> Function()? legacy}) async {
    _installed = installedVersion.replaceFirst(RegExp(r'^v'), '');
    await UpdateStore.load();
    if (UpdateStore.str('user').isEmpty && legacy != null) {
      try {
        final old = await legacy();
        if (old != null && old.isNotEmpty) {
          await UpdateStore.put({
            if ((old['url'] ?? '').isNotEmpty) 'urls': old['url'],
            if ((old['user'] ?? '').isNotEmpty) 'user': old['user'],
            if ((old['password'] ?? '').isNotEmpty) 'password': old['password'],
            if ((old['cert'] ?? '').isNotEmpty) 'cert': old['cert'],
            if ((old['base'] ?? '').isNotEmpty) 'base': old['base'],
            if ((old['dismissed'] ?? '').isNotEmpty) 'dismissed': old['dismissed'],
          });
          _log('migrated updater settings from the previous build');
        }
      } catch (e) {
        _log('legacy settings: $e');
      }
    }
    nasVersion.value = UpdateStore.str('nasVersion');
    dismissed.value = UpdateStore.str('dismissed');
  }

  // ---- settings (all in UpdateStore) ------------------------------------------
  static String get urls => UpdateStore.str('urls', defaultUrls);
  static String get user => UpdateStore.str('user', defaultUser);
  static String get password => UpdateStore.str('password');
  static String get certName => UpdateStore.str('cert', defaultCertName);
  static String get updateBase => UpdateStore.str('base');
  static String get resolvedBase => UpdateStore.str('resolvedBase');
  static String get resolvedUrl => UpdateStore.str('resolvedUrl');
  static bool get updateChecks => UpdateStore.flag('checks', true);
  static DateTime? get lastCheck => DateTime.tryParse(UpdateStore.str('lastCheck'));

  /// Save the login + folder. Returns an error text or ''.
  static Future<String> saveSettings({String? urls, String? user, String? password, String? certName, String? base, bool? checks}) {
    final newUrls = urls?.trim();
    final newBase = base?.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final serverChanged = (newUrls != null && newUrls != UpdateService.urls) || (user != null && user.trim() != UpdateService.user);
    return UpdateStore.put({
      if (newUrls != null) 'urls': newUrls.isEmpty ? defaultUrls : newUrls,
      if (user != null) 'user': user.trim(),
      if (password != null) 'password': password,
      if (certName != null) 'cert': certName.trim(),
      if (newBase != null) 'base': newBase,
      if (checks != null) 'checks': checks,
      if (serverChanged) 'resolvedBase': null,
      if (serverChanged) 'resolvedUrl': null,
    });
  }

  static bool get configured => serverCandidates.isNotEmpty && user.isNotEmpty && password.isNotEmpty;

  static Future<void> dismiss(String version) async {
    dismissed.value = version;
    await UpdateStore.put({'dismissed': version});
  }

  static List<int> _parse(String v) =>
      v.replaceFirst(RegExp(r'^v'), '').split(RegExp(r'[.+-]')).map((s) => int.tryParse(s) ?? 0).toList();

  /// true when [a] is newer than [b]; every numeric part counts (1.0.3-47 > 1.0.3-46).
  static bool isNewer(String a, String b) {
    final x = _parse(a), y = _parse(b);
    final n = x.length > y.length ? x.length : y.length;
    for (var i = 0; i < n; i++) {
      final xi = i < x.length ? x[i] : 0, yi = i < y.length ? y[i] : 0;
      if (xi != yi) return xi > yi;
    }
    return false;
  }

  static bool get _supported => Platform.isAndroid || (Platform.isWindows && kUpdateWindowsExe != null);

  // ---- server address list -----------------------------------------------------
  static List<String> get serverCandidates =>
      urls.split(RegExp(r'[,\s]+')).map((s) => s.trim().replaceAll(RegExp(r'/+$'), '')).where((s) => s.isNotEmpty).toList();

  /// First address whose port answers a 4 s TCP probe (remembered one first).
  static Future<String> _pickUrl() async {
    final cands = serverCandidates;
    if (cands.isEmpty) throw StateError('No update server address');
    if (cands.length == 1) return cands.first;
    final remembered = resolvedUrl;
    final order = [if (cands.contains(remembered)) remembered, ...cands.where((c) => c != remembered)];
    for (final c in order) {
      final u = Uri.tryParse(c);
      if (u == null || u.host.isEmpty) continue;
      try {
        final s = await Socket.connect(u.host, u.hasPort ? u.port : 443, timeout: const Duration(seconds: 4));
        s.destroy();
        if (c != remembered) await UpdateStore.put({'resolvedUrl': c});
        return c;
      } catch (_) {
        _log('update server: $c not reachable');
      }
    }
    throw StateError('No update server reachable (tried ${cands.join(', ')})');
  }

  static Future<WebDavClient> _dav() async =>
      WebDavClient(url: await _pickUrl(), user: user, password: password, certName: certName);

  // ---- device log --------------------------------------------------------------
  /// Write a small text file to `device-logs/<name>` on the update server,
  /// so a log made on the phone can be read without photographing the
  /// screen. The Synology share takes it under the updater's own folder;
  /// the box serves that folder read-only and has a separate writable
  /// share, `device_logs`, for this. Returns an error text or ''.
  static Future<String> pushDeviceLog(String name, String text) async {
    try {
      await UpdateStore.load();
      if (!configured) return 'Update server not set up';
      final dav = await _dav();
      try {
        final base = updateBase.isNotEmpty ? updateBase : (resolvedBase.isNotEmpty ? resolvedBase : autoBases.first);
        Object? lastErr;
        for (final dir in ['$base/device-logs', 'device_logs']) {
          try {
            if (dir != 'device_logs') await dav.ensureDir(dir);
            await dav.putString('$dir/$name', text);
            return '';
          } catch (e) {
            lastErr = e;
          }
        }
        return '$lastErr';
      } finally {
        try {
          dav.close();
        } catch (_) {}
      }
    } catch (e) {
      return '$e';
    }
  }

  // ---- checking ------------------------------------------------------------------
  /// Launch always checks (a fresh process knows nothing); a resume checks at
  /// most once an hour. A failed launch check retries after 30 s, 2 min and
  /// 5 min while Tailscale and the NAS wake up.
  static Future<void> maybeCheck({bool launch = false}) async {
    await UpdateStore.load();
    if (!updateChecks || !configured || !_supported) return;
    if (!launch) {
      final last = lastCheck;
      if (last != null && DateTime.now().difference(last) < const Duration(hours: 1)) return;
    }
    const retries = [Duration(seconds: 30), Duration(minutes: 2), Duration(minutes: 5)];
    var err = await check();
    for (final wait in retries) {
      if (err.isEmpty || !launch) return;
      await Future.delayed(wait);
      if (!updateChecks) return;
      final last = lastCheck;
      if (last != null && DateTime.now().difference(last) < wait) return; // something else succeeded meanwhile
      _log('update check: retrying');
      err = await check();
    }
  }

  /// Read apps.json; sets [available] / [nasVersion]. Returns an error text or ''.
  static Future<String> check() async {
    await UpdateStore.load();
    if (!configured) return 'Update server not set up: open Updates and enter the password';
    if (!_supported) return 'Updates run on Android${kUpdateWindowsExe != null ? ' and Windows' : ''} only';
    phase.value = UpdatePhase.checking;
    error.value = '';
    try {
      if (waitReady != null && !await waitReady!()) {
        throw StateError('Camera Wi-Fi link in use - try again when the copy is done');
      }
      final dav = await _dav();
      try {
        final bases = updateBase.isNotEmpty
            ? [updateBase]
            : [if (resolvedBase.isNotEmpty) resolvedBase, ...autoBases.where((b) => b != resolvedBase)];
        String? text;
        String? used;
        Object? lastErr;
        for (final b in bases) {
          try {
            text = await dav.getString('$b/apps.json');
            used = b;
            break;
          } on DavException catch (e) {
            lastErr = e;
            if (e.status != 404 && e.status != 403) rethrow;
            _log('no apps.json under $b (${e.status})');
          }
        }
        if (text == null || used == null) throw lastErr ?? StateError('apps.json not found');
        if (updateBase.isEmpty && used != resolvedBase) await UpdateStore.put({'resolvedBase': used});
        final j = jsonDecode(text);
        final app = (j is Map ? j['apps'] : null)?[kUpdateAppKey];
        if (app is! Map) throw StateError('no "$kUpdateAppKey" entry in apps.json');
        final plat = app[Platform.isAndroid ? 'android' : 'windows'];
        final version = (app['version'] ?? '').toString();
        nasVersion.value = version;
        await UpdateStore.put({'nasVersion': version, 'lastCheck': DateTime.now().toIso8601String()});
        if (plat is! Map || version.isEmpty) {
          available.value = null;
          phase.value = UpdatePhase.idle;
          return '';
        }
        final info = UpdateInfo(
          version: version,
          notes: (app['notes'] ?? '').toString(),
          date: (app['date'] ?? '').toString(),
          path: plat['path'].toString(),
          size: (plat['size'] as num?)?.toInt() ?? 0,
          sha256: (plat['sha256'] ?? '').toString(),
          exe: plat['exe']?.toString(),
        );
        available.value = isNewer(info.version, installedVersion) ? info : null;
        _log('update check: installed $installedVersion, NAS ${info.version} (folder $used)');
        phase.value = UpdatePhase.idle;
        return '';
      } finally {
        dav.close();
      }
    } catch (e) {
      phase.value = UpdatePhase.idle;
      final msg = e is DavException && e.status == 401
          ? 'The update server refused the login (check user and password)'
          : e is DavException && (e.status == 404 || e.status == 403)
              ? 'apps.json not found under ${updateBase.isEmpty ? autoBases.join(' or ') : updateBase}'
              : e.toString().replaceFirst('Bad state: ', '');
      error.value = msg;
      _log('update check failed: $msg');
      return msg;
    }
  }

  // ---- installing ----------------------------------------------------------------
  /// Download, verify and hand over to the platform installer.
  static Future<void> install(UpdateInfo info) async {
    if (phase.value == UpdatePhase.downloading || phase.value == UpdatePhase.installing) return;
    error.value = '';
    progress.value = 0;
    phase.value = UpdatePhase.downloading;
    WebDavClient? dav;
    try {
      if (waitReady != null && !await waitReady!()) {
        throw StateError('Camera Wi-Fi link in use - try again when the copy is done');
      }
      if (Platform.isAndroid) {
        final ok = await _channel.invokeMethod<bool>('canInstall') ?? false;
        if (!ok) {
          await _channel.invokeMethod('openInstallSettings');
          throw StateError('Allow $kUpdateAppName to install apps (the settings page just opened), then tap Update again.');
        }
      }
      dav = await _dav();
      final dir = Directory(p.join((await getTemporaryDirectory()).path, 'updates'));
      await dir.create(recursive: true);
      for (final e in dir.listSync()) {
        try {
          e.deleteSync(recursive: true);
        } catch (_) {}
      }
      final base = updateBase.isNotEmpty ? updateBase : (resolvedBase.isNotEmpty ? resolvedBase : autoBases.first);
      final dest = File(p.join(dir.path, p.posix.basename(info.path)));
      await dav.get('$base/${info.path}', dest, onProgress: (got, total) {
        final t = total > 0 ? total : info.size;
        if (t > 0) progress.value = (got / t).clamp(0.0, 1.0);
      });
      phase.value = UpdatePhase.verifying;
      // Nov 11 2026: no checksum, no install. apps.json always carries one;
      // a build without it is a half-written manifest, not a build.
      if (info.sha256.isEmpty) {
        try {
          await dest.delete();
        } catch (_) {}
        throw StateError('apps.json has no checksum for this build; not installing it.');
      }
      final got = dest.lengthSync();
      if (info.size > 0 && got != info.size) {
        try {
          await dest.delete();
        } catch (_) {}
        throw StateError('Download is $got bytes, apps.json says ${info.size}. Try again.');
      }
      final digest = await sha256.bind(dest.openRead()).first;
      if (digest.toString() != info.sha256.toLowerCase()) {
        try {
          await dest.delete();
        } catch (_) {}
        throw StateError('Download did not match the checksum on the NAS. Try again.');
      }
      phase.value = UpdatePhase.installing;
      if (Platform.isAndroid) {
        await _channel.invokeMethod('installApk', {'path': dest.path});
      } else {
        await _applyWindows(dest, info.exe ?? kUpdateWindowsExe!);
      }
      phase.value = UpdatePhase.idle;
    } catch (e) {
      phase.value = UpdatePhase.failed;
      error.value = e.toString().replaceFirst('Bad state: ', '');
      _log('update failed: $e');
    } finally {
      dav?.close();
    }
  }

  /// Windows: write a helper .cmd next to the zip and let it do the swap
  /// once this process has exited. Quoting is avoided by baking the paths in.
  static Future<void> _applyWindows(File zip, String exe) async {
    final installDir = p.dirname(Platform.resolvedExecutable);
    final work = zip.parent.path;
    final extract = p.join(work, 'extract');
    final script = File(p.join(work, 'apply_update.cmd'));
    final log = p.join(work, 'apply_update.log');
    final cmd = StringBuffer()
      ..writeln('@echo off')
      ..writeln('setlocal')
      ..writeln('echo waiting for $kUpdateAppName (pid $pid) to close > "$log"')
      ..writeln(':wait')
      ..writeln('tasklist /FI "PID eq $pid" 2>nul | find "$pid" >nul')
      ..writeln('if not errorlevel 1 (timeout /t 1 /nobreak >nul & goto wait)')
      ..writeln('if exist "$extract" rmdir /s /q "$extract"')
      ..writeln('powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -LiteralPath \'${zip.path}\' -DestinationPath \'$extract\' -Force" >> "$log" 2>&1')
      ..writeln('if errorlevel 1 (echo unzip failed >> "$log" & pause & exit /b 1)')
      ..writeln('robocopy "$extract" "$installDir" /E /R:5 /W:1 >> "$log"')
      ..writeln('if errorlevel 8 (echo copy failed >> "$log" & pause & exit /b 1)')
      ..writeln('rmdir /s /q "$extract"')
      ..writeln('del "${zip.path}"')
      ..writeln('echo done >> "$log"')
      // Relaunch as the normal user even when this helper runs elevated:
      // explorer.exe starts the app in the desktop session, not as admin,
      // so the app keeps writing its settings to the same profile.
      ..writeln('explorer.exe "${p.join(installDir, exe)}"')
      ..writeln('endlocal');
    await script.writeAsString(cmd.toString());

    var writable = true;
    try {
      final probe = File(p.join(installDir, '.write_probe'));
      await probe.writeAsString('x');
      await probe.delete();
    } catch (_) {
      writable = false;
    }
    if (writable) {
      await Process.start('cmd.exe', ['/c', 'start', '', '/min', script.path], mode: ProcessStartMode.detached);
    } else {
      final ps = "Start-Process -FilePath 'cmd.exe' -ArgumentList '/c \"\"${script.path}\"\"' -Verb RunAs -WindowStyle Minimized";
      final r = await Process.run('powershell', ['-NoProfile', '-Command', ps]);
      if (r.exitCode != 0) {
        throw StateError('Windows refused to elevate the updater (${r.stderr.toString().trim()}). '
            'Move the app out of Program Files, or run the update by hand from the NAS.');
      }
    }
    await Future.delayed(const Duration(milliseconds: 600));
    exit(0);
  }

  static String human(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).round()} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
