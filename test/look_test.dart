// Draws the screens on a phone, in a window and on e-ink, and checks that nothing overflows.
// Set LOOK_DIR to a folder to also save the pictures there.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_chat/app.dart';
import 'package:local_chat/services/chats.dart';
import 'package:local_chat/services/store.dart';
import 'package:path/path.dart' as p;

Future<void> _fonts() async {
  final dir = Directory(p.join(Platform.environment['FLUTTER_ROOT'] ?? '', 'bin', 'cache', 'artifacts', 'material_fonts'));
  if (!dir.existsSync()) return;
  final roboto = FontLoader('Roboto'), icons = FontLoader('MaterialIcons');
  for (final f in dir.listSync().whereType<File>()) {
    final name = p.basename(f.path).toLowerCase();
    final bytes = Future.value(ByteData.view(f.readAsBytesSync().buffer));
    if (name == 'roboto-regular.ttf' || name == 'roboto-medium.ttf' || name == 'roboto-bold.ttf') roboto.addFont(bytes);
    if (name == 'materialicons-regular.otf') icons.addFont(bytes);
  }
  await roboto.load();
  await icons.load();
}

const _answer = '## Two ways\n\nUse the **long lens** and get low. See [the tide table](https://example.com/tides).\n\n'
    '1. Arrive at 5:40\n2. Set `1/500`\n\n| Lens | Reach |\n|---|---|\n| 300 mm | 600 mm |\n\n```\nexiftool -a photo.jpg\n```';

void main() {
  for (final (name, theme, size) in [
    ('phone', 'dark_blue', const Size(384, 824)),
    ('eink', 'eink', const Size(320, 533)),
    ('window', 'dark_blue', const Size(1280, 800)),
  ]) {
    testWidgets('the screens fit: $name', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      AppStore.forTest(Directory.systemTemp, {'theme': theme, 'code': 'ABCD', 'web': 'yes', 'think': 'yes'});
      final c = Chats.I..testing = true;
      c.models = [{'name': 'gemma4:26b-a4b-it-qat', 'sees': true, 'thinks': true}, {'name': 'gpt-oss:20b', 'sees': false}];
      c.webReady = true;
      c.canSwitch = true;
      c.loaded = [{'name': 'gemma4:26b-a4b-it-qat', 'size': 17400000000, 'gpu': 9000000000}];
      c.online = true;
      c.list = [
        {'id': 'aaaaaaaa1', 'title': 'Photographing the lighthouse at sunrise with a very long title', 'updated': 1798000000, 'count': 2},
        {'id': 'aaaaaaaa2', 'title': 'Generator maintenance', 'updated': 1797000000, 'count': 4},
      ];
      c.chat = {
        'id': 'aaaaaaaa1', 'title': 'Lighthouse', 'model': 'gemma4:26b-a4b-it-qat', 'ctx': 16384, 'used': 11000,
        'shown': [
          {'role': 'user', 'text': 'How should I shoot the lighthouse?', 'files': [{'name': 'notes from the scouting trip.pdf', 'kind': 'PDF, 3 pages', 'note': ''}], 'notes': <String>[]},
          {'role': 'assistant', 'text': _answer, 'model': 'gemma4:26b-a4b-it-qat', 'seconds': 14.2, 'thinking': 'The user wants two approaches. Compare lenses first.', 'notes': ['Searched the web for "tides": [example.com](https://example.com)']},
        ],
      };
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(key: key, child: const LocalChatApp()));
      await tester.pump(const Duration(milliseconds: 300));

      Future<void> picture(String screen) async {
        final out = Platform.environment['LOOK_DIR'] ?? '';
        if (out.isEmpty) return;
        await tester.runAsync(() async {
          final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          await File(p.join(out, 'look-$name-$screen.png')).writeAsBytes(png!.buffer.asUint8List());
        });
      }

      await picture('chat');
      expect(find.textContaining('long lens', findRichText: true), findsWidgets);
      expect(find.text('Think'), findsOneWidget);
      expect(find.text('Thinking'), findsOneWidget);
      // The chosen model is in memory: its mark is in the bar, and the model menu says so and offers to unload it.
      expect(find.byIcon(Icons.memory), findsOneWidget);
      await tester.tap(find.byTooltip('Choose a model'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('In memory: gemma4:26b-a4b-it-qat'), findsOneWidget);
      expect(find.text('Unload from memory'), findsOneWidget);
      await picture('models');
      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Unload from memory'), findsNothing);
      if (name != 'window') {
        await tester.tap(find.byTooltip('Chats'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Generator maintenance'), findsOneWidget);
        await picture('list');
      }
      // The computer's line: Connected, not the word Settings. A tap on it still opens Settings.
      expect(find.text('Connected'), findsOneWidget);
      await tester.tap(find.text('Connected'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Access code'), findsWidgets);
      await picture('settings');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
