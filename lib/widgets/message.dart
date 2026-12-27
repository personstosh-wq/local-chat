import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../look.dart';
import '../services/chats.dart';
import '../services/system.dart';

void say(BuildContext context, String text) {
  if (text.isEmpty || !context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating, duration: Duration(seconds: text.length > 60 ? 7 : 3)));
}

Future<void> openLink(BuildContext context, String? url) async {
  if (url == null || url.isEmpty) return;
  final ok = await Device.browse(url);
  if (!ok && context.mounted) say(context, 'That link could not be opened: $url');
}

/// What the model wrote, with its headings, lists, tables, code and links. A picture address is shown as words:
/// fetching it would tell a stranger's server about this chat.
class Written extends StatelessWidget {
  final String text;
  final bool small;
  const Written(this.text, {super.key, this.small = false});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final body = (small ? t.textTheme.bodySmall! : t.textTheme.bodyLarge!).copyWith(height: 1.4, color: small ? cs.onSurfaceVariant : null);
    return MarkdownBody(
      data: text,
      selectable: !small,
      softLineBreak: true,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      onTapLink: (_, href, __) => openLink(context, href),
      imageBuilder: (uri, title, alt) => Text('[picture: ${alt ?? uri}]', style: body),
      styleSheet: MarkdownStyleSheet.fromTheme(t).copyWith(
        p: body,
        listBullet: body,
        a: body.copyWith(color: Look.eink ? cs.onSurface : cs.primary, decoration: TextDecoration.underline),
        code: body.copyWith(fontFamily: 'monospace', fontSize: (body.fontSize ?? 15) * 0.9, backgroundColor: cs.surfaceContainerHighest),
        codeblockPadding: const EdgeInsets.all(12),
        codeblockDecoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
        blockquoteDecoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(8)),
        tableColumnWidth: const IntrinsicColumnWidth(),
      ),
    );
  }
}

/// A picture that was sent, fetched from the computer the chat is on. Tap to see it large.
class Sent extends StatelessWidget {
  final String id;
  final double size;
  final bool opens;
  const Sent(this.id, {super.key, this.size = 150, this.opens = true});

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
        future: Chats.I.picture(id),
        builder: (context, s) {
          final cs = Theme.of(context).colorScheme;
          final data = s.data;
          final Widget inner = data == null
              ? Container(
                  width: size,
                  height: size,
                  color: cs.surfaceContainerHighest,
                  child: Center(child: s.hasError ? const Icon(Icons.image_not_supported_outlined) : const BusyMark()))
              : Image.memory(data, width: size, height: size, fit: BoxFit.cover, cacheWidth: (size * 3).round());
          final pic = ClipRRect(borderRadius: BorderRadius.circular(10), child: inner);
          if (data == null || !opens) return pic;
          return InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog.fullscreen(
                backgroundColor: Colors.black,
                child: Stack(children: [
                  Positioned.fill(child: InteractiveViewer(maxScale: 6, child: Image.memory(data))),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: SafeArea(
                      child: IconButton.filledTonal(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                    ),
                  ),
                ]),
              ),
            ),
            child: pic,
          );
        },
      );
}

/// One thing said, by either side.
class MessageView extends StatelessWidget {
  final Map<String, dynamic> item;
  final VoidCallback? onRetry;
  const MessageView(this.item, {super.key, this.onRetry});

  @override
  Widget build(BuildContext context) => switch (item['role']) {
        'user' => _mine(context),
        'compact' => _compact(context),
        _ => _reply(context),
      };

  List<String> get _notes => [for (final n in (item['notes'] as List? ?? const [])) '$n'];

  Widget _mine(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final files = [for (final f in (item['files'] as List? ?? const [])) (f as Map).cast<String, dynamic>()];
    final text = '${item['text'] ?? ''}';
    final pictures = [for (final f in files) if (f['kind'] == 'photo') for (final i in (f['images'] as List? ?? const [])) '$i'];
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.fromLTRB(44, 10, 0, 6),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Look.eink ? cs.surface : cs.primaryContainer,
          border: Look.eink ? Border.all(color: cs.onSurface) : null,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (pictures.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: text.isEmpty ? 0 : 8),
              child: Wrap(spacing: 6, runSpacing: 6, children: [for (final i in pictures) Sent(i)]),
            ),
          for (final f in files)
            if (f['kind'] != 'photo')
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(f['kind'] == 'recording' ? Icons.graphic_eq : Icons.description_outlined, size: 18, color: cs.onPrimaryContainer),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text('${f['name']} (${f['kind']}${'${f['note'] ?? ''}'.isEmpty ? '' : ', ${f['note']}'})',
                        style: t.textTheme.bodySmall?.copyWith(color: cs.onPrimaryContainer)),
                  ),
                ]),
              ),
          if (text.isNotEmpty)
            SelectableText(text, style: t.textTheme.bodyLarge?.copyWith(height: 1.35, color: Look.eink ? cs.onSurface : cs.onPrimaryContainer)),
          for (final n in _notes) Text(n, style: t.textTheme.bodySmall?.copyWith(color: cs.error)),
        ]),
      ),
    );
  }

  Widget _reply(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final text = '${item['text'] ?? ''}';
    final error = '${item['error'] ?? ''}';
    final thinking = '${item['thinking'] ?? ''}';
    final seconds = (item['seconds'] as num?)?.round();
    final under = [
      '${item['model'] ?? ''}',
      if (seconds != null) seconds < 90 ? '$seconds s' : '${(seconds / 60).toStringAsFixed(1)} min',
      if (item['stopped'] == true) 'stopped',
    ].where((s) => s.isNotEmpty).join('  ·  ');
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final n in _notes) Padding(padding: const EdgeInsets.only(bottom: 4), child: Written(n, small: true)),
        if (thinking.isNotEmpty)
          Theme(
            data: t.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              dense: true,
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              leading: const Icon(Icons.psychology_outlined, size: 20),
              title: Text('Thinking', style: t.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              children: [Written(thinking, small: true)],
            ),
          ),
        if (text.isNotEmpty) Written(text),
        if (error.isNotEmpty) Text(error, style: t.textTheme.bodyMedium?.copyWith(color: cs.error)),
        Row(children: [
          Flexible(
            child: Text(under, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
          ),
          if (text.isNotEmpty)
            IconButton(
              tooltip: 'Copy',
              iconSize: 17,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.copy_outlined),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) say(context, 'Copied');
              },
            ),
          if (onRetry != null)
            IconButton(tooltip: 'Try again', iconSize: 19, visualDensity: VisualDensity.compact, icon: const Icon(Icons.refresh), onPressed: onRetry),
        ]),
      ]),
    );
  }

  Widget _compact(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: const Icon(Icons.compress),
          title: const Text('Compacted here'),
          subtitle: Text(_notes.join(' ')),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [Written('${item['text'] ?? ''}')],
        ),
      ),
    );
  }
}
