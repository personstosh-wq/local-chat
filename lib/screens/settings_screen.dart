import 'dart:math';

import 'package:flutter/material.dart';

import '../build_info.dart';
import '../color_themes.dart';
import '../look.dart';
import 'chat_screen.dart' show memoryLine, shortModel, speedOf;
import '../services/api.dart';
import '../services/chats.dart';
import '../services/store.dart';
import '../widgets/message.dart';
import '../widgets/update_settings.dart';

/// One computer being typed in.
class _Entry {
  final String id;
  final TextEditingController name, address, code;
  _Entry(Machine m)
      : id = m.id,
        name = TextEditingController(text: m.name),
        address = TextEditingController(text: m.address.isEmpty ? '' : m.url),
        code = TextEditingController(text: m.code);
  Machine get machine => Machine(id: id, name: name.text.trim(), address: address.text.trim(), code: code.text.trim());
  bool get blank => address.text.trim().isEmpty && code.text.trim().isEmpty;
  void dispose() {
    name.dispose();
    address.dispose();
    code.dispose();
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final List<_Entry> _entries = [];
  final _rules = TextEditingController();
  bool _busy = false, _haveRules = false;

  /// The computer whose standing instructions are shown: each keeps its own.
  String _rulesOn = '';

  @override
  void initState() {
    super.initState();
    for (final m in AppStore.machines) {
      if (!m.local) _entries.add(_Entry(m));
    }
    // Nothing set up yet: one empty computer to fill in, with the usual address already there.
    if (AppStore.machines.isEmpty) _entries.add(_Entry(Machine(id: _newId(), address: AppStore.defaultPhoneAddress)));
    _rulesOn = Chats.I.cur.m.id;
    if (AppStore.configured && !Chats.I.testing) _loadRules();
  }

  @override
  void dispose() {
    for (final e in _entries) {
      e.dispose();
    }
    _rules.dispose();
    super.dispose();
  }

  String _newId() {
    final r = Random();
    return 'm${List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join()}';
  }

  Box? get _rulesBox => Chats.I.boxOf(_rulesOn) ?? (Chats.I.boxes.isEmpty ? null : Chats.I.boxes.first);

  Future<void> _loadRules() async {
    final b = _rulesBox;
    setState(() => _haveRules = false);
    if (b == null || b.m.code.isEmpty) return;
    try {
      final d = await b.api.call('GET', '/instructions');
      if (!mounted || _rulesBox != b) return;
      _rules.text = '${d['text'] ?? ''}';
      setState(() => _haveRules = true);
    } on ApiError {
      // the line under that computer says why
    }
  }

  Future<void> _connect() async {
    setState(() => _busy = true);
    await AppStore.saveMachines([for (final e in _entries) if (!e.blank) e.machine]);
    await Chats.I.refresh();
    if (!mounted) return;
    if (Chats.I.boxOf(_rulesOn) == null) _rulesOn = Chats.I.cur.m.id;
    await _loadRules();
    if (!mounted) return;
    setState(() => _busy = false);
  }

  /// What one computer said when it was last asked.
  String _state(Box? b) {
    if (b == null) return 'Not connected yet. Press Connect.';
    if (b.online == null) return 'Not asked yet. Press Connect.';
    if (b.online == false) return b.offlineWhy;
    final n = b.models.length;
    return 'Connected. $n model${n == 1 ? '' : 's'}. ${memoryLine(b)}.';
  }

  Widget _head(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 22, 0, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _card(List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(Look.eink ? 0 : 10),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  /// The models of one computer, each with a box to keep it in the model menu or leave it out, its speed, and
  /// whether it can think first.
  List<Widget> _models(Box? b) {
    if (b == null || b.models.isEmpty) return const [];
    final t = Theme.of(context);
    final shown = b.models.where((m) => !AppStore.isHidden(b.m.id, '${m['name']}')).length;
    return [
      Theme(
        data: t.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          dense: true,
          title: Text('Models in the menu', style: t.textTheme.bodyMedium),
          subtitle: Text('$shown of ${b.models.length} shown', style: t.textTheme.bodySmall),
          children: [
            for (final m in b.models)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: !AppStore.isHidden(b.m.id, '${m['name']}'),
                onChanged: (v) => AppStore.setHidden(b.m.id, '${m['name']}', v != true).then((_) => mounted ? setState(() {}) : null),
                title: Text(shortModel('${m['name']}'), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text([
                  speedOf(m).isEmpty ? 'No speed yet' : speedOf(m),
                  m['thinks'] == true ? 'Can think' : 'No thinking',
                  if (m['sees'] != true) 'Text only',
                ].join(' \u00b7 ')),
              ),
          ],
        ),
      ),
    ];
  }

  Color? _color(Box? b) => Look.eink || b?.online == null
      ? null
      : b!.online! ? const Color(0xFF2EAD4B) : const Color(0xFFE5484D);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = Chats.I;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), toolbarHeight: 48),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: c,
              builder: (context, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
                _head('Computers'),
                // This computer runs the models itself: nothing to type, and its code is shown for the other devices.
                for (final b in c.boxes)
                  if (b.m.local)
                    _card([
                      Text('This computer \u00b7 ${b.name}', style: t.textTheme.titleSmall),
                      const SizedBox(height: 4),
                      Text(_state(b), style: t.textTheme.bodySmall?.copyWith(color: _color(b))),
                      const SizedBox(height: 8),
                      const Text('To use it from another device, type this access code into Local Chat there:'),
                      const SizedBox(height: 4),
                      SelectableText(AppStore.localCode,
                          style: t.textTheme.titleLarge?.copyWith(fontFamily: 'monospace', letterSpacing: 1.5)),
                      ..._models(b),
                    ]),
                for (final e in _entries)
                  _card([
                    Row(children: [
                      Expanded(
                        child: Text(c.boxOf(e.id)?.name ?? 'New computer',
                            style: t.textTheme.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                  _entries.remove(e);
                                  WidgetsBinding.instance.addPostFrameCallback((_) => e.dispose());
                                }),
                        child: const Text('Remove'),
                      ),
                    ]),
                    Text(_state(c.boxOf(e.id)), style: t.textTheme.bodySmall?.copyWith(color: _color(c.boxOf(e.id)))),
                    const SizedBox(height: 10),
                    TextField(
                      controller: e.code,
                      textCapitalization: TextCapitalization.characters,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(
                          labelText: 'Access code',
                          helperText: 'Shown in Local Chat on that computer, under Settings',
                          isDense: true,
                          border: OutlineInputBorder()),
                      onSubmitted: (_) => _connect(),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: e.address,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: const InputDecoration(
                          labelText: 'Address', hintText: 'http://its-tailscale-name:8484', isDense: true, border: OutlineInputBorder()),
                      onSubmitted: (_) => _connect(),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: e.name,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                          labelText: 'Name (optional)',
                          hintText: c.boxOf(e.id)?.said.isNotEmpty == true ? c.boxOf(e.id)!.said : "The computer's own name is used",
                          isDense: true,
                          border: const OutlineInputBorder()),
                      onSubmitted: (_) => _connect(),
                    ),
                    ..._models(c.boxOf(e.id)),
                  ]),
                Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FilledButton(onPressed: _busy ? null : _connect, child: const Text('Connect')),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => setState(() => _entries.add(_Entry(Machine(id: _newId())))),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add a computer'),
                  ),
                  if (_busy) const BusyMark(),
                ]),
                _head('Standing instructions'),
                if (c.many) ...[
                  DropdownButtonFormField<String>(
                    value: _rulesBox?.m.id,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'On', isDense: true, border: OutlineInputBorder()),
                    items: [for (final b in c.boxes) DropdownMenuItem(value: b.m.id, child: Text(b.name, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) {
                      _rulesOn = v ?? '';
                      _rules.clear();
                      if (!c.testing) _loadRules();
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: _rules,
                  enabled: _haveRules,
                  minLines: 2,
                  maxLines: 8,
                  decoration: InputDecoration(
                      hintText: _haveRules ? 'Sent at the start of every new chat' : 'Shown when the computer is connected',
                      border: const OutlineInputBorder()),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: !_haveRules
                        ? null
                        : () async {
                            var wrong = 'Saved';
                            try {
                              await _rulesBox!.api.call('PUT', '/instructions', json: {'text': _rules.text.trim()});
                            } on ApiError catch (e) {
                              wrong = e.text;
                            }
                            if (context.mounted) say(context, wrong);
                          },
                    child: const Text('Save instructions'),
                  ),
                ),
                _head('Look'),
                DropdownButtonFormField<String>(
                  value: Look.themeKey,
                  decoration: const InputDecoration(labelText: 'Theme', border: OutlineInputBorder()),
                  items: [for (final x in ColorTheme.shared) DropdownMenuItem(value: x.key, child: Text(x.label))],
                  onChanged: (v) => AppStore.save({'theme': v ?? AppStore.defaultTheme}).then((_) => mounted ? setState(() {}) : null),
                ),
                const SizedBox(height: 14),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'small', label: Text('Small')),
                    ButtonSegment(value: 'medium', label: Text('Medium')),
                    ButtonSegment(value: 'large', label: Text('Large')),
                  ],
                  selected: {AppStore.textSize},
                  onSelectionChanged: (v) => AppStore.save({'text_size': v.first}).then((_) => mounted ? setState(() {}) : null),
                ),
                const SizedBox(height: 22),
                UpdateSettingsTile(isEInk: Look.eink),
                const SizedBox(height: 12),
                Text('Local Chat $kAppVersion', style: t.textTheme.bodySmall),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
