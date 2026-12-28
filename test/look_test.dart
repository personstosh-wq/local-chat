// Draws the screens on a phone, in a window and on e-ink, and checks that nothing overflows.
// Set LOOK_DIR to a folder to also save the pictures there.
import 'dart:convert';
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
      c.models = [
        {'name': 'gemma4:26b-a4b-it-qat', 'sees': true, 'thinks': true, 'speed': 41.6},
        {'name': 'gpt-oss:20b', 'sees': false},
      ];
      c.webReady = true;
      c.canSwitch = true;
      c.loaded = [{'name': 'gemma4:26b-a4b-it-qat', 'size': 17400000000, 'gpu': 9000000000}];
      c.online = true;
      c.cur.use = {'cpu': 12, 'gpu': 80, 'ram': 61};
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
      // While an answer is being reasoned out, the reasoning is folded away behind one line; a tap opens it.
      c.runChat = 'aaaaaaaa1';
      c.thought = 'Weighing the two lenses step by step.';
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      c.notifyListeners();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Thinking...'), findsOneWidget);
      expect(find.textContaining('Weighing', findRichText: true), findsNothing);
      await tester.ensureVisible(find.text('Thinking...'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Thinking...'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Weighing', findRichText: true), findsWidgets);
      await picture('thinking');
      c.runChat = '';
      c.thought = '';
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      c.notifyListeners();
      await tester.pump(const Duration(milliseconds: 300));
      // The chosen model is in memory: its mark is in the bar, and the model menu says so and offers to unload it.
      expect(find.byIcon(Icons.memory), findsOneWidget);
      await tester.tap(find.byTooltip('Choose a model'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('In memory: gemma4:26b-a4b-it-qat'), findsOneWidget);
      expect(find.text('Unload from memory'), findsOneWidget);
      expect(find.text('42 tok/s'), findsOneWidget);   // the speed of its last answer, on the model's own line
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
      // The computer's line: how busy it is instead of the word Connected. A tap on it still opens Settings.
      expect(find.text('Connected'), findsNothing);
      expect(find.text('12%'), findsOneWidget);
      expect(find.text('80%'), findsOneWidget);
      expect(find.text('61%'), findsOneWidget);
      await tester.tap(find.byTooltip('Processor'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Access code'), findsWidgets);
      await picture('settings');
      // Each computer lists its models: a box to keep one in the menu, its speed, and whether it can think.
      await tester.ensureVisible(find.text('Models in the menu'));
      await tester.pump();
      await tester.tap(find.text('Models in the menu'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.ensureVisible(find.text('gpt-oss:20b'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('42 tok/s \u00b7 Can think'), findsOneWidget);
      expect(find.text('No speed yet \u00b7 No thinking \u00b7 Text only'), findsOneWidget);
      expect(find.text('2 of 2 shown'), findsOneWidget);
      await picture('settings-models');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  // Two computers: both in the model menu, in the chat list and in Settings, with nothing running off the screen.
  for (final (name, theme, size) in [
    ('phone', 'dark_blue', const Size(384, 824)),
    ('eink', 'eink', const Size(320, 533)),
    ('window', 'dark_blue', const Size(1280, 800)),
  ]) {
    testWidgets('two computers fit: $name', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      AppStore.forTest(Directory.systemTemp, {
        'theme': theme, 'web': 'yes', 'think': 'yes', 'machine': 'a',
        'machines': jsonEncode([
          {'id': 'a', 'name': '', 'address': 'http://laptop-7:8484', 'code': 'ABCD'},
          {'id': 'b', 'name': '', 'address': 'http://radeon-pc:8484', 'code': 'EFGH'},
        ]),
      });
      final c = Chats.I..testing = true;
      c.chat = null;
      expect(c.boxes.length, 2);
      final one = c.boxes[0], two = c.boxes[1];
      one
        ..said = 'LAPTOP-7'
        ..online = true
        ..use = {'cpu': 34, 'ram': 58}
        ..canSwitch = true
        ..webReady = true
        ..models = [{'name': 'gemma4:26b-a4b-it-qat', 'sees': true, 'thinks': true}, {'name': 'gemma4:e4b', 'sees': true}]
        ..loaded = [{'name': 'gemma4:26b-a4b-it-qat', 'size': 1, 'gpu': 1}]
        ..list = [{'id': 'aaaaaaaa1', 'title': 'Photographing the lighthouse at sunrise with a very long title', 'updated': 1798000000, 'count': 2, 'at': 'a'}];
      two
        ..said = 'RADEON-PC'
        ..online = false
        ..offlineWhy = 'RADEON-PC cannot be reached. It may be asleep or off, or Tailscale may be off on this device.'
        ..canSwitch = true
        ..models = [{'name': 'qwen3-coder:30b', 'sees': false}]
        ..loaded = []
        ..list = [{'id': 'bbbbbbbb1', 'title': 'Generator maintenance', 'updated': 1797000000, 'count': 4, 'at': 'b'}];
      c.chat = {
        'id': 'aaaaaaaa1', 'at': 'a', 'title': 'Lighthouse', 'model': 'gemma4:26b-a4b-it-qat', 'ctx': 16384, 'used': 11000,
        'shown': [
          {'role': 'user', 'text': 'How should I shoot the lighthouse?', 'files': <Object>[], 'notes': <String>[]},
          {'role': 'assistant', 'text': _answer, 'model': 'gemma4:26b-a4b-it-qat', 'seconds': 14.2, 'notes': <String>[]},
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
          await File(p.join(out, 'look-$name-two-$screen.png')).writeAsBytes(png!.buffer.asUint8List());
        });
      }

      await picture('chat');
      await tester.tap(find.byTooltip('Choose a model'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // Each computer has its own line, its own models and its own unload.
      expect(find.text('LAPTOP-7 \u00b7 In memory: gemma4:26b-a4b-it-qat'), findsOneWidget);
      expect(find.text('RADEON-PC \u00b7 Disconnected'), findsOneWidget);
      expect(find.text('Unload from LAPTOP-7'), findsOneWidget);
      expect(find.text('Unload from RADEON-PC'), findsOneWidget);
      expect(find.textContaining('qwen3-coder:30b'), findsOneWidget);
      await picture('models');
      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      if (name != 'window') {
        await tester.tap(find.byTooltip('Chats'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await picture('list');
      }
      // One list for both, each chat marked with its computer; one line per computer at the bottom.
      expect(find.text('Generator maintenance'), findsOneWidget);
      expect(find.textContaining('RADEON-PC', findRichText: true), findsWidgets);
      expect(find.textContaining('Disconnected', findRichText: true), findsWidgets);
      expect(find.text('34%'), findsOneWidget);   // a computer that reports no graphics card figure shows two
      await tester.tap(find.byIcon(Icons.cloud_off_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Computers'), findsOneWidget);
      expect(find.text('Access code'), findsWidgets);
      await picture('settings');
      await tester.drag(find.byType(ListView).last, const Offset(0, -420));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Add a computer'), findsOneWidget);
      await picture('settings-2');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
