import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../look.dart';
import '../services/chats.dart';
import '../services/export.dart';
import '../services/store.dart';
import '../widgets/chat_list.dart';
import '../widgets/composer.dart';
import '../widgets/message.dart';

String shortModel(String name) => name.replaceFirst(':latest', '');



/// How fast a model wrote its last answer on its computer, as "42 tok/s"; empty until it has answered once.
String speedOf(Map<String, dynamic> m) {
  final v = m['speed'];
  if (v is! num || v <= 0) return '';
  return '${v >= 10 ? v.round() : v.toStringAsFixed(1)} tok/s';
}

/// One line on what a computer holds in memory, for the model menu.
String memoryLine(Box b) {
  if (b.online == false) return 'Disconnected';
  if (b.loading.isNotEmpty) return 'Loading ${shortModel(b.loading)}...';
  if (b.unloading) return 'Unloading...';
  if (b.switchError.isNotEmpty) return b.switchError;
  if (!b.canSwitch) return b.online == null ? 'Connecting...' : 'Connected';
  if (b.loaded.isEmpty) return 'No model in memory';
  return 'In memory: ${[for (final m in b.loaded) shortModel('${m['name']}')].join(', ')}';
}

class ChatScreen extends StatefulWidget {
  final VoidCallback onSettings;
  final bool showMenu;
  const ChatScreen({super.key, required this.onSettings, required this.showMenu});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _scroll = ScrollController();
  bool _stick = true;
  String _lastId = '';

  // Finished messages are built once, not again for every word of a new answer.
  Object? _builtFor;
  ThemeData? _builtTheme;
  List<Widget> _built = const [];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients) _stick = _scroll.position.extentAfter < 90;
    });
    Chats.I.addListener(_changed);
  }

  @override
  void dispose() {
    Chats.I.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  /// Stays with the newest words, unless they have scrolled up to read.
  void _changed() {
    if (Chats.I.id != _lastId || Chats.I.sending) {
      _lastId = Chats.I.id;
      _stick = true;
    }
    if (!_stick) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  List<Widget> _messages(BuildContext context) {
    final c = Chats.I, t = Theme.of(context);
    final key = (c.chat, c.running);
    if (_builtFor == key && identical(_builtTheme, t)) return _built;
    final items = c.shown;
    _builtFor = key;
    _builtTheme = t;
    return _built = [
      for (var i = 0; i < items.length; i++)
        MessageView(
          items[i],
          key: ValueKey('${c.id}-$i'),
          onRetry: i == items.length - 1 && items[i]['role'] == 'assistant' && !c.running
              ? () async {
                  final wrong = await c.send('', retry: true, web: AppStore.web && c.webReady, think: AppStore.think && c.thinks);
                  if (context.mounted) say(context, wrong);
                }
              : null,
        )
    ];
  }

  Widget _writing(BuildContext context) {
    final c = Chats.I, t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final n in c.notes) Padding(padding: const EdgeInsets.only(bottom: 4), child: Written(n, small: true)),
        // The reasoning as it arrives stays folded away, like it is on a finished answer. A tap opens it.
        if (c.thought.isNotEmpty)
          Theme(
            data: t.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: const ValueKey('live-thinking'),
              dense: true,
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              leading: const Icon(Icons.psychology_outlined, size: 20),
              title: Row(children: [
                Text(c.reply.isEmpty ? 'Thinking...' : 'Thinking', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                if (c.reply.isEmpty && c.info.isEmpty) const Padding(padding: EdgeInsets.only(left: 10), child: BusyMark(size: 12)),
              ]),
              children: [Written(c.thought, small: true)],
            ),
          ),
        if (c.reply.isNotEmpty) Written(c.reply),
        if (c.info.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              const BusyMark(),
              const SizedBox(width: 10),
              Flexible(child: Text(c.info, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant))),
            ]),
          ),
      ]),
    );
  }

  Widget _meter(BuildContext context) {
    final c = Chats.I;
    if (c.used <= 0) return const SizedBox.shrink();
    final full = (c.used / c.ctx).clamp(0.0, 1.0);
    final cs = Theme.of(context).colorScheme;
    final color = Look.eink ? cs.onSurface : full < 0.6 ? Colors.green : full < 0.85 ? Colors.amber : cs.error;
    return Tooltip(
      triggerMode: TooltipTriggerMode.tap,
      message: 'The model\'s memory is ${(full * 100).round()}% full.${full >= 0.6 ? ' Compact makes room.' : ''}',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(value: full, strokeWidth: 4, color: color, backgroundColor: cs.surfaceContainerHighest),
        ),
      ),
    );
  }

  Future<void> _menu(String v) async {
    final c = Chats.I;
    final title = '${c.chat?['title'] ?? ''}';
    switch (v) {
      case 'new':
        c.fresh();
      case 'compact':
        final wrong = await c.compact();
        if (mounted) say(context, wrong);
      case 'rename':
        await renameChat(context, c.id, title);
      case 'copy':
        if (c.chat == null) return;
        await Clipboard.setData(ClipboardData(text: chatAsText(c.chat!, computer: c.cur.name)));
        if (mounted) say(context, 'The whole chat is copied, with its steps and reasoning.');
      case 'save':
        if (c.chat == null) return;
        final name = chatFileName(c.chat!);
        final bytes = Uint8List.fromList(utf8.encode(chatAsText(c.chat!, computer: c.cur.name)));
        try {
          final where = await FilePicker.platform.saveFile(
              dialogTitle: 'Save chat', fileName: name, type: FileType.custom, allowedExtensions: ['md'], bytes: bytes);
          if (where == null) return;
          // Android writes the file itself; on Windows the picker only gives the place.
          if (Platform.isWindows) await File(where.toLowerCase().endsWith('.md') ? where : '$where.md').writeAsBytes(bytes, flush: true);
          if (mounted) say(context, 'Saved $name.');
        } catch (e) {
          if (mounted) say(context, 'The chat could not be saved: $e');
        }
      case 'delete':
        await deleteChat(context, c.id, title);
      case 'settings':
        widget.onSettings();
      default:
        await c.choose(ctx: int.parse(v));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final view = ListenableBuilder(
      listenable: Chats.I,
      builder: (context, _) {
        final c = Chats.I;
        final empty = c.chat == null || c.shown.isEmpty && !c.running;
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 48,
            titleSpacing: widget.showMenu ? 0 : 12,
            automaticallyImplyLeading: false,
            leading: widget.showMenu
                ? IconButton(tooltip: 'Chats', icon: const Icon(Icons.menu), onPressed: () => Scaffold.of(this.context).openDrawer())
                : null,
            // A menu value is "computer id, tab, model name"; no model name means "unload what that computer holds".
            title: PopupMenuButton<String>(
              tooltip: 'Choose a model',
              enabled: c.boxes.any((b) => b.models.isNotEmpty) && !c.running,
              onOpened: c.seeMemory,   // each computer's line and marks follow what comes back
              onSelected: (v) async {
                final cut = v.indexOf('\t'), mid = v.substring(0, cut), m = v.substring(cut + 1);
                final wrong = m.isEmpty ? await c.switchTo('', on: c.boxOf(mid)) : await c.choose(model: m, machine: mid);
                if (context.mounted) say(context, wrong);
              },
              itemBuilder: (_) => [
                for (final b in c.boxes) ...[
                  if (c.many && b != c.boxes.first) const PopupMenuDivider(),
                  if (c.many || b.canSwitch)
                    PopupMenuItem(
                      enabled: false,
                      height: 36,
                      child: ListenableBuilder(
                        listenable: c,
                        builder: (_, __) => Text(c.many ? '${b.name} \u00b7 ${memoryLine(b)}' : memoryLine(b),
                            style: t.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                      ),
                    ),
                  for (final m in b.offered(b == c.cur ? c.model : ''))
                    CheckedPopupMenuItem(
                      value: '${b.m.id}\t${m['name']}',
                      checked: b == c.cur && m['name'] == c.model,
                      child: Row(children: [
                        Flexible(child: Text('${shortModel('${m['name']}')}${m['sees'] == true ? '' : ' (text only)'}')),
                        if (speedOf(m).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Text(speedOf(m), style: t.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                          ),
                        ListenableBuilder(
                          listenable: c,
                          builder: (_, __) => b.isLoaded('${m['name']}')
                              ? const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.memory, size: 18))
                              : const SizedBox.shrink(),
                        ),
                      ]),
                    ),
                  if (b.canSwitch && !c.many) const PopupMenuDivider(),
                  if (b.canSwitch)
                    PopupMenuItem(
                      value: '${b.m.id}\t',
                      enabled: b.loaded.isNotEmpty && !b.switching,
                      child: Text(c.many ? 'Unload from ${b.name}' : 'Unload from memory'),
                    ),
                ],
              ],
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                // The chip mark: the chosen model is in its computer's memory. Busy: one is being loaded or unloaded.
                if (c.canSwitch && c.switching)
                  const Padding(padding: EdgeInsets.only(right: 6), child: BusyMark(size: 14))
                else if (c.canSwitch && c.isLoaded(c.model))
                  const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.memory, size: 18)),
                Flexible(
                  child: Text(c.model.isEmpty ? 'Local Chat' : '${shortModel(c.model)}${c.many ? ' \u00b7 ${c.cur.name}' : ''}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.titleMedium),
                ),
                if (c.boxes.any((b) => b.models.isNotEmpty)) const Icon(Icons.arrow_drop_down),
              ]),
            ),
            actions: [
              _meter(context),
              IconButton(tooltip: 'New chat', icon: const Icon(Icons.add_comment_outlined), onPressed: c.fresh),
              PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: _menu,
                itemBuilder: (_) => [
                  if (!empty && !c.running) const PopupMenuItem(value: 'compact', child: Text('Compact')),
                  if (!empty) const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  if (!empty && !c.running) const PopupMenuItem(value: 'copy', child: Text('Copy whole chat')),
                  if (!empty && !c.running) const PopupMenuItem(value: 'save', child: Text('Save chat as a file')),
                  if (!empty && !c.running) const PopupMenuItem(value: 'delete', child: Text('Delete')),
                  if (!empty) const PopupMenuDivider(),
                  for (final n in c.contexts)
                    CheckedPopupMenuItem(value: '$n', checked: n == c.ctx, child: Text('Memory ${n ~/ 1024}K')),
                  const PopupMenuDivider(),
                  const PopupMenuItem(value: 'settings', child: Text('Settings')),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(children: [
              if (c.online == false)
                Material(
                  color: Look.eink ? cs.surface : cs.errorContainer,
                  child: InkWell(
                    onTap: c.refresh,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Row(children: [
                          Icon(Icons.cloud_off_outlined, size: 18, color: Look.eink ? cs.onSurface : cs.onErrorContainer),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                                c.cur.waking
                                    ? 'Waking ${c.cur.name}. This can take a minute.'
                                    : '${c.offlineWhy}${c.cur.wakeFailed ? ' A wake signal was sent and it did not answer.' : ''} Tap to try again.',
                                style: t.textTheme.bodySmall?.copyWith(color: Look.eink ? cs.onSurface : cs.onErrorContainer)),
                          ),
                        ]),
                        // The chat can go on with another computer that answers.
                        if (c.chat != null && c.shown.isNotEmpty && !c.running && c.elsewhere != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: Look.eink ? cs.onSurface : cs.onErrorContainer),
                              onPressed: () async {
                                final to = c.elsewhere!;
                                final wrong = await c.move(c.id, to);
                                if (context.mounted) say(context, wrong.isEmpty ? 'This chat is now on ${to.name}.' : wrong);
                              },
                              child: Text('Continue on ${c.elsewhere!.name}'),
                            ),
                          ),
                      ]),
                    ),
                  ),
                ),
              Expanded(
                child: c.opening && c.chat == null
                    ? const Center(child: BusyMark(size: 26))
                    : empty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text('Ask anything.',
                                  textAlign: TextAlign.center, style: t.textTheme.titleMedium?.copyWith(color: cs.onSurfaceVariant)),
                            ),
                          )
                        : Scrollbar(
                            controller: _scroll,
                            child: SingleChildScrollView(
                              controller: _scroll,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 820),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    ..._messages(context),
                                    if (c.running) _writing(context),
                                  ]),
                                ),
                              ),
                            ),
                          ),
              ),
              Center(
                heightFactor: 1,
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 860), child: const Composer()),
              ),
            ]),
          ),
        );
      },
    );
    if (!Platform.isWindows) return view;
    return DropTarget(
      onDragDone: (d) {
        for (final f in d.files) {
          Chats.I.attach(File(f.path)).then((wrong) {
            if (context.mounted) say(context, wrong);
          });
        }
      },
      child: view,
    );
  }
}
