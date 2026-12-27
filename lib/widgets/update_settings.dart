import 'dart:async';
import 'package:flutter/material.dart';
import '../services/update_service.dart';
import '../services/update_store.dart';

/// The updater's settings: ONE collapsed "Updates" row, last thing on the
/// settings page in every app. Opened, it holds the updater's own login
/// (server addresses, user, password, certificate name - never shared with
/// sync or delivery), the builds folder, the on/off switch and Check now.
/// Every field is saved to updater.json as you type (400 ms after the last
/// key) and again on Check now; the row shows where it saved and any error.
class UpdateSettingsTile extends StatefulWidget {
  /// Field Notes' E-Ink mode: pure black/white, no colour-only cues.
  final bool isEInk;
  /// Start opened: for an app that gives the updater a page of its own.
  final bool initiallyExpanded;
  const UpdateSettingsTile({super.key, this.isEInk = false, this.initiallyExpanded = false});
  @override
  State<UpdateSettingsTile> createState() => _UpdateSettingsTileState();
}

class _UpdateSettingsTileState extends State<UpdateSettingsTile> {
  // The fields start EMPTY and are filled from updater.json once it has
  // loaded; nothing is saved before that. Oct 28 2026: Raw File Organizer
  // builds this tile on its home screen before the file was read, so the
  // controllers held blanks and the first collapse wrote those blanks over
  // the stored password ("it's not saving the password").
  final _urls = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _cert = TextEditingController();
  final _base = TextEditingController();
  bool _checks = true;
  bool _ready = false; // store loaded and fields filled
  bool _filling = false; // programmatic fill in progress: not a user edit
  bool _dirty = false; // user edited something since the last fill
  bool _showPass = false;
  bool _checking = false;
  String _msg = '';
  String _saveMsg = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    for (final c in [_urls, _user, _pass, _cert, _base]) {
      c.addListener(_scheduleSave);
    }
    UpdateStore.version.addListener(_onStoreChanged);
    UpdateStore.load().then((_) {
      if (!mounted) return;
      _fill();
      setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    UpdateStore.version.removeListener(_onStoreChanged);
    for (final c in [_urls, _user, _pass, _cert, _base]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Copy the stored values into the fields (not a user edit: no save).
  void _fill() {
    _filling = true;
    try {
      _urls.text = UpdateService.urls;
      _user.text = UpdateService.user;
      _pass.text = UpdateService.password;
      _cert.text = UpdateService.certName;
      _base.text = UpdateService.updateBase;
      _checks = UpdateService.updateChecks;
      _dirty = false;
    } finally {
      _filling = false;
    }
  }

  /// Something else wrote updater.json (legacy migration, a remembered
  /// folder): refresh untouched fields so they show what is stored.
  void _onStoreChanged() {
    if (!mounted || !_ready || _dirty) return;
    _fill();
    setState(() {});
  }

  void _scheduleSave() {
    if (_filling || !_ready) return;
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _save);
  }

  Future<void> _save() async {
    _debounce?.cancel();
    if (!_ready) return; // never write before the stored values were read
    final err = await UpdateService.saveSettings(
        urls: _urls.text, user: _user.text, password: _pass.text, certName: _cert.text, base: _base.text, checks: _checks);
    if (!mounted) return;
    setState(() {
      _saveMsg = err.isEmpty ? 'Saved' : err;
      if (err.isEmpty) _dirty = false;
    });
  }

  Future<void> _checkNow() async {
    setState(() {
      _checking = true;
      _msg = '';
    });
    if (_dirty) await _save();
    await UpdateService.dismiss('');
    final err = await UpdateService.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _msg = err.isEmpty
          ? (UpdateService.available.value == null ? 'You have the newest build.' : 'Newer build found: see the banner at the top.')
          : err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.isEInk;
    final cs = Theme.of(context).colorScheme;
    final fg = e ? Colors.black : cs.onSurface;
    final sub = e ? Colors.black54 : cs.onSurfaceVariant;
    final errColor = e ? Colors.black : cs.error;
    final radius = BorderRadius.circular(e ? 4 : 12);
    InputDecoration dec(String label, {String? hint, String? helper, Widget? suffix}) => InputDecoration(
          labelText: label,
          hintText: hint,
          helperText: helper,
          helperMaxLines: 2,
          isDense: true,
          suffixIcon: suffix,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(e ? 4 : 10)),
        );
    final small = TextStyle(fontSize: 13, color: fg);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        color: e ? Colors.white : cs.surfaceContainerLow,
        borderRadius: radius,
        border: Border.all(color: e ? Colors.black : cs.outlineVariant, width: e ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          initiallyExpanded: widget.initiallyExpanded,
          leading: Icon(Icons.system_update_alt, size: 18, color: sub),
          iconColor: sub,
          collapsedIconColor: sub,
          title: Text('Updates', style: TextStyle(fontSize: 13, color: sub)),
          onExpansionChanged: (open) {
            if (!open && _dirty) _save();
          },
          children: [
            ValueListenableBuilder<String>(
              valueListenable: UpdateService.nasVersion,
              builder: (_, nas, __) => ValueListenableBuilder<UpdatePhase>(
                valueListenable: UpdateService.phase,
                builder: (_, ph, __) => ValueListenableBuilder<String>(
                  valueListenable: UpdateService.error,
                  builder: (context, err, __) {
                    final inst = UpdateService.installedVersion;
                    final newer = nas.isNotEmpty && UpdateService.isNewer(nas, inst);
                    final state = ph == UpdatePhase.checking
                        ? 'checking…'
                        : nas.isEmpty
                            ? (err.isEmpty ? 'not checked yet' : 'unreachable')
                            : (newer ? 'update available' : 'up to date');
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Installed $inst  ·  NAS ${nas.isEmpty ? '?' : nas}  ·  $state', style: small),
                          if (err.isNotEmpty && _msg.isEmpty)
                            Text('Last check failed: $err', maxLines: 3, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11.5, color: errColor)),
                          if (_msg.isNotEmpty)
                            Padding(padding: const EdgeInsets.only(top: 4), child: Text(_msg, style: TextStyle(fontSize: 12, color: sub))),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _checking ? null : _checkNow,
                        style: FilledButton.styleFrom(
                          backgroundColor: e ? Colors.black : null,
                          foregroundColor: e ? Colors.white : null,
                          visualDensity: VisualDensity.compact,
                        ),
                        child: Text(_checking ? 'Checking…' : 'Check now'),
                      ),
                    ]);
                  },
                ),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text('Check for updates on open', style: small),
              value: _checks,
              activeColor: e ? Colors.black : null,
              onChanged: (v) {
                setState(() {
                  _checks = v;
                  _dirty = true;
                });
                _save();
              },
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _urls,
              style: small,
              autocorrect: false,
              decoration: dec('Update server addresses', hint: UpdateService.defaultUrls, helper: 'Comma separated, LAN first; the first that answers is used'),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: _user, style: small, autocorrect: false, decoration: dec('User'))),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _pass,
                  style: small,
                  obscureText: !_showPass,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: dec('Password',
                      suffix: IconButton(
                        icon: Icon(_showPass ? Icons.visibility_off : Icons.visibility, size: 18, color: sub),
                        onPressed: () => setState(() => _showPass = !_showPass),
                      )),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            TextField(
              controller: _cert,
              style: small,
              autocorrect: false,
              decoration: dec('Certificate name (when connecting by IP)', hint: UpdateService.defaultCertName),
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<int>(
              valueListenable: UpdateStore.version,
              builder: (_, __, ___) => TextField(
                controller: _base,
                style: small,
                autocorrect: false,
                decoration: dec('Builds folder',
                    hint: 'automatic',
                    helper: UpdateService.updateBase.isEmpty
                        ? (UpdateService.resolvedBase.isEmpty
                            ? 'Blank = tries ${UpdateService.autoBases.join(', then ')}'
                            : 'Automatic · using ${UpdateService.resolvedBase}')
                        : 'Fixed folder; clear it to go back to automatic'),
              ),
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder<int>(
              valueListenable: UpdateStore.version,
              builder: (_, __, ___) => Text(
                '${!_ready ? 'Loading settings file' : _saveMsg.isEmpty ? 'Settings file' : _saveMsg}: ${UpdateStore.path}'
                '\n${UpdateStore.hasPassword ? 'Password on file' : 'No password on file'}'
                '${UpdateStore.lastError.isEmpty ? '' : ' · ${UpdateStore.lastError}'}',
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 10.5,
                    color: (_saveMsg.isNotEmpty && _saveMsg != 'Saved') || UpdateStore.lastError.isNotEmpty ? errColor : sub),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
