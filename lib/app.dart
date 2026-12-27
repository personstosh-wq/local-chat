import 'package:flutter/material.dart';

import 'look.dart';
import 'screens/chat_screen.dart';
import 'screens/settings_screen.dart';
import 'services/chats.dart';
import 'services/store.dart';
import 'services/update_service.dart';
import 'widgets/chat_list.dart';
import 'widgets/update_banner.dart';

class LocalChatApp extends StatelessWidget {
  const LocalChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AppStore.version,
      builder: (context, _, __) {
        final theme = Look.theme;
        ThemeData tune(ThemeData t) => theme.eink ? t : t.copyWith(visualDensity: VisualDensity.compact);
        return MaterialApp(
          title: 'Local Chat',
          debugShowCheckedModeBanner: false,
          theme: tune(theme.light()),
          darkTheme: tune(theme.dark()),
          themeMode: theme.mode,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(AppStore.textScale)),
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Shell(),
        );
      },
    );
  }
}

/// The chat, with the list of chats beside it on a wide window and in a drawer on a phone.
class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Chats.I.testing) return;
    UpdateService.maybeCheck(launch: true);
    // First run on the phone: no access code yet, so open Settings.
    if (!AppStore.configured) WidgetsBinding.instance.addPostFrameCallback((_) => _settings());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || Chats.I.testing) return;
    if (AppStore.localCode.isEmpty) AppStore.readLocalCode();
    Chats.I.refresh();
    UpdateService.maybeCheck();
  }

  Future<void> _settings() async {
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
    await Chats.I.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 900;
    final chat = ChatScreen(onSettings: _settings, showMenu: !wide);
    Widget body = chat;
    if (wide) {
      body = Row(children: [
        SizedBox(width: 290, child: Material(child: SafeArea(child: ChatList(onSettings: _settings)))),
        const VerticalDivider(width: 1),
        Expanded(child: chat),
      ]);
    }
    return Scaffold(
      drawer: wide ? null : Drawer(child: SafeArea(child: ChatList(onSettings: _settings, inDrawer: true))),
      body: Column(children: [
        SafeArea(bottom: false, child: UpdateBanner(isEInk: Look.eink)),
        Expanded(child: body),
      ]),
    );
  }
}
