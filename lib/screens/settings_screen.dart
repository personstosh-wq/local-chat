import 'package:flutter/material.dart';

import '../build_info.dart';
import '../color_themes.dart';
import '../look.dart';
import '../services/api.dart';
import '../services/chats.dart';
import '../services/store.dart';
import '../widgets/message.dart';
import '../widgets/update_settings.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _address = TextEditingController(text: AppStore.address);
  final _code = TextEditingController(text: AppStore.onLaptop ? '' : AppStore.code);
  final _rules = TextEditingController();
  bool _busy = false, _haveRules = false;
  String _result = '';

  @override
  void initState() {
    super.initState();
    if (AppStore.configured && !Chats.I.testing) _loadRules();
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    _rules.dispose();
    super.dispose();
  }

  Future<void> _loadRules() async {
    try {
      final d = await Api.call('GET', '/instructions');
      if (!mounted) return;
      _rules.text = '${d['text'] ?? ''}';
      setState(() => _haveRules = true);
    } on ApiError {
      // the banner on the chat page says why
    }
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _result = '';
    });
    await AppStore.save({'address': _address.text.trim(), 'code': _code.text.trim()});
    await Chats.I.refresh();
    if (Chats.I.online == true) await _loadRules();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = Chats.I.online == true ? 'Connected. ${Chats.I.models.length} models on the laptop.' : Chats.I.offlineWhy;
    });
  }

  Widget _head(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 22, 0, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), toolbarHeight: 48),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
              if (AppStore.onLaptop) ...[
                _head('Connect your phone'),
                const Text('Type this access code into Local Chat on the phone, under Settings.'),
                const SizedBox(height: 8),
                SelectableText(AppStore.localCode, style: t.textTheme.headlineSmall?.copyWith(fontFamily: 'monospace', letterSpacing: 1.5)),
              ] else ...[
                _head('The laptop'),
                TextField(
                  controller: _code,
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                      labelText: 'Access code', helperText: 'Shown in Local Chat on the laptop, under Settings', border: OutlineInputBorder()),
                  onSubmitted: (_) => _connect(),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _address,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Address', border: OutlineInputBorder()),
                  onSubmitted: (_) => _connect(),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  FilledButton(onPressed: _busy ? null : _connect, child: const Text('Connect')),
                  const SizedBox(width: 12),
                  if (_busy) const BusyMark() else Expanded(child: Text(_result)),
                ]),
              ],
              _head('Standing instructions'),
              TextField(
                controller: _rules,
                enabled: _haveRules,
                minLines: 2,
                maxLines: 8,
                decoration: InputDecoration(
                    hintText: _haveRules ? 'Sent at the start of every new chat' : 'Shown when the laptop is connected',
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
                            await Api.call('PUT', '/instructions', json: {'text': _rules.text.trim()});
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
                items: [for (final c in ColorTheme.shared) DropdownMenuItem(value: c.key, child: Text(c.label))],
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
    );
  }
}
