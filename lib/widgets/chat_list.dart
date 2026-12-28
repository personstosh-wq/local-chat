import 'dart:async';

import 'package:flutter/material.dart';

import '../look.dart';

import '../services/chats.dart';
import 'message.dart';

String whenText(num? at) {
  if (at == null) return '';
  final d = DateTime.fromMillisecondsSinceEpoch((at * 1000).round()), now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inHours / 24;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  if (days < 0.5) return '${(d.hour + 11) % 12 + 1}:${'${d.minute}'.padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  if (days < 1.5) return 'Yesterday';
  return '${months[d.month - 1]} ${d.day}${d.year == now.year ? '' : ', ${d.year}'}';
}

Future<void> renameChat(BuildContext context, String id, String title) async {
  final box = TextEditingController(text: title);
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Rename chat'),
      content: TextField(controller: box, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, box.text), child: const Text('Rename')),
      ],
    ),
  );
  if (name == null || name.trim().isEmpty) return;
  final wrong = await Chats.I.rename(id, name.trim());
  if (context.mounted) say(context, wrong);
}

Future<void> deleteChat(BuildContext context, String id, String title) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete this chat?'),
      content: Text('"$title" goes from this device and from the computer it is on.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  );
  if (yes != true) return;
  final wrong = await Chats.I.delete(id);
  if (context.mounted) say(context, wrong);
}

/// Every chat, newest first.
class ChatList extends StatelessWidget {
  final VoidCallback onSettings;
  final bool inDrawer;
  const ChatList({super.key, required this.onSettings, this.inDrawer = false});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ListenableBuilder(
      listenable: Chats.I,
      builder: (context, _) {
        final c = Chats.I;
        final chats = [for (final x in c.list) if ((x['count'] as num? ?? 0) > 0) x];
        void close() {
          if (inDrawer) Navigator.of(context).pop();
        }

        return Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: () {
                  close();
                  c.fresh();
                },
                icon: const Icon(Icons.add_comment_outlined),
                label: const Text('New chat'),
              ),
            ),
          ),
          Expanded(
            child: chats.isEmpty
                ? Center(child: Text('Your chats will be listed here.', style: t.textTheme.bodySmall))
                : ListView.builder(
                    itemCount: chats.length,
                    itemBuilder: (context, i) {
                      final x = chats[i];
                      final id = '${x['id']}', title = '${x['title'] ?? ''}';
                      return ListTile(
                        dense: true,
                        selected: c.id == id,
                        title: Text(title.isEmpty ? 'Untitled' : title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(c.runChat == id
                            ? 'Writing an answer...'
                            : '${whenText(x['updated'] as num?)}${c.many ? ' \u00b7 ${c.boxOf('${x['at']}')?.name ?? ''}' : ''}'),
                        onTap: () {
                          close();
                          c.open(id);
                        },
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Rename or delete',
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'rename', child: Text('Rename')),
                            PopupMenuItem(value: 'delete', child: Text('Delete')),
                          ],
                          onSelected: (v) => v == 'rename' ? renameChat(context, id, title) : deleteChat(context, id, title),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          _Computers(close: close, onSettings: onSettings),
        ]);
      },
    );
  }
}

/// Green for a computer that answers, red for one that does not. No color on E-ink or before the first try.
Color? _mark(bool? online) =>
    Look.eink || online == null ? null : online ? const Color(0xFF2EAD4B) : const Color(0xFFE5484D);

String _word(bool? online) => online == null ? 'Connecting...' : online ? 'Connected' : 'Disconnected';

/// One line per computer. While it answers: how busy its processor, graphics card and memory are, in green, asked
/// afresh every few seconds while this is on screen. Before that or with an older service: Connected. Red when it
/// does not answer. A tap opens Settings.
class _Computers extends StatefulWidget {
  final VoidCallback close, onSettings;
  const _Computers({required this.close, required this.onSettings});

  @override
  State<_Computers> createState() => _ComputersState();
}

class _ComputersState extends State<_Computers> with WidgetsBindingObserver {
  Timer? _timer;
  bool _front = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Chats.I.testing) return;
    Chats.I.seeUse();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_front) Chats.I.seeUse();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _front = state == AppLifecycleState.resumed;

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _meter(IconData icon, String what, int? v, Color? color) => v == null
      ? const SizedBox.shrink()
      : Tooltip(
          message: what,
          child: Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 3),
              Text('$v%', style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            ]),
          ),
        );

  Widget _state(Box b) {
    final color = _mark(b.online);
    if (b.waking) return Text('Waking...', style: TextStyle(color: color, fontWeight: FontWeight.w600));
    if (b.online != true || b.use.isEmpty) return Text(_word(b.online), style: TextStyle(color: color, fontWeight: FontWeight.w600));
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _meter(Icons.developer_board, 'Processor', b.use['cpu'], color),
      _meter(Icons.monitor, 'Graphics card', b.use['gpu'], color),
      _meter(Icons.sd_storage_outlined, 'Memory', b.use['ram'], color),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = Chats.I;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      for (final b in c.boxes)
        ListTile(
          dense: true,
          visualDensity: c.many ? const VisualDensity(vertical: -3) : null,
          leading: Icon(b.online == false ? Icons.cloud_off_outlined : Icons.laptop, color: _mark(b.online)),
          title: c.many ? Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis) : _state(b),
          subtitle: c.many ? _state(b) : null,
          trailing: b == c.boxes.last ? const Icon(Icons.settings_outlined, size: 20) : null,
          onTap: () {
            widget.close();
            widget.onSettings();
          },
        ),
    ]);
  }
}
