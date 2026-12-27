import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// What the app asks of the device itself.
class Device {
  static const _ch = MethodChannel('com.tosh.local_chat/system');

  /// Opens a web address in the browser. Only http and https: a model writes these.
  static Future<bool> browse(String url) async {
    final u = Uri.tryParse(url.trim());
    if (u == null || u.host.isEmpty || (u.scheme != 'http' && u.scheme != 'https')) return false;
    try {
      if (Platform.isAndroid) return await _ch.invokeMethod<bool>('browse', {'url': u.toString()}) ?? false;
      await Process.start('rundll32', ['url.dll,FileProtocolHandler', u.toString()], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// One photo from the camera, or null. Throws a PlatformException with a sentence to show.
  static Future<File?> camera() async {
    final path = await _ch.invokeMethod<String>('camera');
    return path == null ? null : File(path);
  }

  /// Windows: files or a picture on the clipboard, as files. Empty when it holds text or nothing.
  static Future<List<File>> pasted() async {
    if (!Platform.isWindows) return const [];
    final dir = await Directory.systemTemp.createTemp('local_chat_paste');
    final out = p.join(dir.path, 'pasted picture.png').replaceAll("'", "''");
    final script = 'Add-Type -AssemblyName System.Windows.Forms,System.Drawing;'
        '[Console]::OutputEncoding=[Text.Encoding]::UTF8;'
        r'$c=[Windows.Forms.Clipboard];'
        r'if($c::ContainsFileDropList()){$c::GetFileDropList()|ForEach-Object{$_}}'
        "elseif(\$c::ContainsImage()){\$c::GetImage().Save('$out');'$out'}";
    final r = await Process.run('powershell', ['-NoProfile', '-STA', '-Command', script], stdoutEncoding: const SystemEncoding());
    return [
      for (final l in '${r.stdout}'.split(RegExp(r'[\r\n]+')))
        if (l.trim().isNotEmpty && FileSystemEntity.isFileSync(l.trim())) File(l.trim())
    ];
  }
}
