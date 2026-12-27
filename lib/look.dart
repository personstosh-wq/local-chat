import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'color_themes.dart';
import 'services/store.dart';

/// How the app is drawn on this device: in color, or for an e-ink screen.
class Look {
  Look._();
  static bool einkDevice = false;

  static String get themeKey => !AppStore.themeChosen && einkDevice ? 'eink' : AppStore.theme;
  static ColorTheme get theme => ColorTheme.find(themeKey) ?? ColorTheme.shared.first;
  static bool get eink => theme.eink;

  static Future<void> load() async {
    if (!Platform.isAndroid) return;
    try {
      final m = await const MethodChannel('com.tosh.local_chat/system').invokeMethod('maker');
      final s = '${m ?? ''}'.toLowerCase();
      einkDevice = s.contains('mudita') || s.contains('kompakt');
    } catch (_) {}
  }
}

/// "Something is being worked on": a spinner in color, a still hourglass on e-ink.
class BusyMark extends StatelessWidget {
  final double size;
  const BusyMark({super.key, this.size = 16});
  @override
  Widget build(BuildContext context) => Look.eink
      ? Icon(Icons.hourglass_top, size: size + 2)
      : SizedBox(width: size, height: size, child: const CircularProgressIndicator(strokeWidth: 2));
}
