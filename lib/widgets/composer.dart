import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../look.dart';
import '../services/api.dart';
import '../services/chats.dart';
import '../services/store.dart';
import '../services/system.dart';
import 'message.dart';

/// Ctrl+V: words as usual; a copied file or picture is attached instead.
class _Paste extends Action<PasteTextIntent> {
  final Future<void> Function() take;
  _Paste(this.take);
  @override
  Object? invoke(PasteTextIntent intent) {
    unawaited(take());
    return null;
  }
}

/// The box to write in, with files, web search, the microphone and Send.
class Composer extends StatefulWidget {
  const Composer({super.key});
  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> with WidgetsBindingObserver {
  static DateTime _photoOk = DateTime(2000);
  final _box = TextEditingController();
  late final FocusNode _focus;
  AudioRecorder? _mic;
  Timer? _clock;
  int _seconds = 0;
  bool _hearing = false, _reading = false;

  bool get _desktop => Platform.isWindows;

  bool _hadFocus = false;

  /// On a phone, leaving the app with the keyboard up and coming back left the keyboard's space on screen with no
  /// keyboard in it: the message box still had the cursor, so nothing asked for the keyboard again. The box lets go
  /// of the cursor on the way out and takes it back on return, which brings the keyboard up afresh.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_desktop) return;
    if (state == AppLifecycleState.resumed) {
      if (!_hadFocus) return;
      _hadFocus = false;
      // Android only shows a keyboard for a window that is in front; a moment after resuming it is.
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _focus.requestFocus();
      });
    } else if (_focus.hasFocus) {
      _hadFocus = true;
      _focus.unfocus();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus = FocusNode(onKeyEvent: (_, e) {
      // At a keyboard Enter sends and Shift+Enter starts a new line. On a phone the arrow button sends.
      if (!_desktop || e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.enter) return KeyEventResult.ignored;
      if (HardwareKeyboard.instance.isShiftPressed || _box.value.composing.isValid) return KeyEventResult.ignored;
      _send();
      return KeyEventResult.handled;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _mic?.dispose();
    _box.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _insert(String words) {
    if (words.isEmpty) return;
    final v = _box.value;
    final s = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    _box.value = TextEditingValue(
      text: v.text.replaceRange(s.start, s.end, words),
      selection: TextSelection.collapsed(offset: s.start + words.length),
    );
  }

  Future<void> _paste() async {
    final words = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (words.isNotEmpty) return _insert(words.replaceAll('\r\n', '\n'));
    try {
      await _attach(await Device.pasted());
    } catch (_) {
      if (mounted) say(context, 'The clipboard could not be read.');
    }
  }

  Future<void> _attach(List<File> files) async {
    for (final f in files) {
      unawaited(Chats.I.attach(f).then((wrong) {
        if (mounted) say(context, wrong);
      }));
    }
  }

  Future<void> _pick(FileType type) async {
    try {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: type);
      await _attach([for (final f in r?.files ?? const <PlatformFile>[]) if (f.path != null) File(f.path!)]);
    } catch (_) {
      if (mounted) say(context, 'The file could not be opened.');
    }
  }

  Future<void> _camera() async {
    try {
      final f = await Device.camera();
      if (f != null) await _attach([f]);
    } on PlatformException catch (e) {
      if (mounted) say(context, e.message ?? 'The camera could not be used.');
    }
  }

  /// On the computer that runs the models, asks before the model slows down an open photo program. The phone never asks.
  Future<bool> _cardIsOurs() async {
    if (!Chats.I.cur.m.local || DateTime.now().isBefore(_photoOk)) return true;
    List<String> open;
    try {
      open = [for (final x in (await Chats.I.api.call('GET', '/photo-apps'))['open'] as List) '$x'];
    } on ApiError {
      return true; // sending will say what is wrong
    }
    if (open.isEmpty || !mounted) return open.isEmpty;
    final names = open.join(' and '), one = open.length == 1;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('$names ${one ? 'is' : 'are'} open'),
        content: Text('The model uses the same graphics card and will slow ${one ? 'it' : 'them'} down.'),
        actions: [
          TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Run it anyway')),
        ],
      ),
    );
    if (yes == true) _photoOk = DateTime.now().add(const Duration(minutes: 30));
    return yes == true;
  }

  Future<void> _send() async {
    final c = Chats.I;
    final text = _box.text.trim();
    if (c.running || c.sending || _hearing || _reading || (text.isEmpty && c.pending.isEmpty)) return;
    if (!await _cardIsOurs()) return;
    final wrong = await c.send(text, web: AppStore.web && c.webReady, think: AppStore.think && c.thinks);
    if (!mounted) return;
    if (wrong.isEmpty) {
      if (_box.text.trim() == text) _box.clear();
    } else {
      say(context, wrong);
    }
  }

  // ---- speaking -------------------------------------------------------------------------
  Future<void> _speak() async {
    if (_reading) return;
    if (_hearing) return _heard();
    try {
      final mic = _mic ??= AudioRecorder();
      if (!await mic.hasPermission()) {
        if (mounted) say(context, 'Local Chat is not allowed to use the microphone. Allow it in the settings for Local Chat.');
        return;
      }
      final dir = await getTemporaryDirectory();
      await mic.start(
        RecordConfig(encoder: _desktop ? AudioEncoder.wav : AudioEncoder.aacLc, bitRate: 48000, sampleRate: 16000, numChannels: 1),
        path: p.join(dir.path, 'spoken${DateTime.now().millisecondsSinceEpoch}.${_desktop ? 'wav' : 'm4a'}'),
      );
      if (!mounted) {
        await mic.stop();
        return;
      }
      unawaited(Chats.I.api.call('POST', '/voice/ready').then((_) {}, onError: (_) {})); // loads while they speak
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() => _seconds++);
        if (_seconds >= 300) _heard();
      });
      setState(() {
        _hearing = true;
        _seconds = 0;
      });
    } catch (_) {
      if (mounted) say(context, 'The microphone could not be started.');
    }
  }

  Future<void> _heard({bool keep = true}) async {
    if (!_hearing) return;
    _clock?.cancel();
    setState(() {
      _hearing = false;
      _reading = keep;
    });
    File? f;
    try {
      final path = await _mic?.stop();
      if (path != null) f = File(path);
      if (!keep || f == null) return;
      final d = await Chats.I.api.call('POST', '/voice', q: {'type': _desktop ? 'wav' : 'm4a'}, file: f, wait: const Duration(minutes: 5));
      final words = '${d['text'] ?? ''}'.trim();
      if (!mounted) return;
      if (words.isEmpty) {
        say(context, 'No speech was heard.');
      } else {
        final before = _box.text;
        _insert('${before.isNotEmpty && !before.endsWith(' ') && !before.endsWith('\n') ? ' ' : ''}$words');
      }
    } on ApiError catch (e) {
      if (mounted) say(context, e.text);
    } catch (_) {
      if (mounted) say(context, 'The recording could not be used.');
    } finally {
      try {
        await f?.delete();
      } catch (_) {}
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([Chats.I, AppStore.version]),
      builder: (context, _) {
        final c = Chats.I;
        final web = AppStore.web && c.webReady;
        final think = AppStore.think && c.thinks;
        // A narrow screen (the Mudita) has no room for two chips with their marks: there a chip is its word, filled when on.
        final tight = MediaQuery.sizeOf(context).width < 360;
        const tightPad = EdgeInsets.symmetric(horizontal: 4);
        return Container(
          margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
          decoration: BoxDecoration(
            color: Look.eink ? cs.surface : cs.surfaceContainerHigh,
            border: Border.all(color: Look.eink ? cs.onSurface : cs.outlineVariant),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (c.pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
                child: Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final f in c.pending)
                    InputChip(
                      avatar: f.state != 'ready'
                          ? const BusyMark(size: 14)
                          : Icon(f.kind == 'photo' ? Icons.image_outlined : Icons.description_outlined, size: 18),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 210),
                        child: Text(
                            f.state == 'sending' ? '${f.name}, sending' : f.state == 'working' ? '${f.stage}: ${f.name}' : f.name,
                            overflow: TextOverflow.ellipsis),
                      ),
                      onDeleted: () => c.drop(f),
                      deleteButtonTooltipMessage: 'Remove',
                    ),
                ]),
              ),
            if (_hearing)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                child: Row(children: [
                  Icon(Icons.mic, color: Look.eink ? cs.onSurface : cs.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Listening  ${_seconds ~/ 60}:${'${_seconds % 60}'.padLeft(2, '0')}', style: t.textTheme.bodyLarge)),
                  TextButton(onPressed: () => _heard(keep: false), child: const Text('Cancel')),
                  FilledButton(onPressed: _heard, child: const Text('Done')),
                ]),
              )
            else
              Actions(
                actions: _desktop ? {PasteTextIntent: _Paste(_paste)} : const {},
                child: TextField(
                  controller: _box,
                  focusNode: _focus,
                  autofocus: _desktop,
                  minLines: 1,
                  maxLines: 7,
                  textCapitalization: TextCapitalization.sentences,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    hintText: _reading ? 'Writing down what you said...' : 'Message',
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                ),
              ),
            Row(children: [
              PopupMenuButton<String>(
                tooltip: 'Attach',
                icon: const Icon(Icons.add),
                itemBuilder: (_) => [
                  if (Platform.isAndroid) const PopupMenuItem(value: 'camera', child: Text('Take a photo')),
                  const PopupMenuItem(value: 'photo', child: Text('Choose photos')),
                  const PopupMenuItem(value: 'file', child: Text('Choose files or recordings')),
                ],
                onSelected: (v) => switch (v) {
                  'camera' => _camera(),
                  'photo' => _pick(FileType.image),
                  _ => _pick(FileType.any),
                },
              ),
              FilterChip(
                label: const Text('Web'),
                avatar: web || tight ? null : const Icon(Icons.public, size: 17),
                showCheckmark: !tight,
                labelPadding: tight ? tightPad : null,
                tooltip: c.webReady ? 'Let the model search the web' : 'Web search is not set up on that computer',
                selected: web,
                onSelected: c.webReady ? (v) => AppStore.save({'web': v ? 'yes' : 'no'}) : null,
              ),
              SizedBox(width: tight ? 4 : 6),
              FilterChip(
                label: const Text('Think'),
                avatar: think || tight ? null : const Icon(Icons.psychology_outlined, size: 17),
                showCheckmark: !tight,
                labelPadding: tight ? tightPad : null,
                tooltip: c.thinks ? 'Let the model reason before it answers. Slower.' : 'This model cannot think first',
                selected: think,
                onSelected: c.thinks ? (v) => AppStore.save({'think': v ? 'yes' : 'no'}) : null,
              ),
              const Spacer(),
              if (_reading)
                const Padding(padding: EdgeInsets.all(14), child: BusyMark())
              else if (!_hearing)
                IconButton(tooltip: 'Speak', onPressed: _speak, icon: const Icon(Icons.mic_none)),
              const SizedBox(width: 2),
              if (c.running)
                IconButton.filled(
                  tooltip: 'Stop',
                  onPressed: () async {
                    final wrong = await c.stop();
                    if (context.mounted) say(context, wrong);
                  },
                  icon: const Icon(Icons.stop),
                )
              else
                IconButton.filled(
                  tooltip: 'Send',
                  onPressed: c.sending || _hearing || _reading ? null : _send,
                  icon: c.sending ? const BusyMark() : const Icon(Icons.arrow_upward),
                ),
            ]),
          ]),
        );
      },
    );
  }
}
