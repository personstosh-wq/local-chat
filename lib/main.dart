import 'package:flutter/material.dart';

import 'app.dart';
import 'app_binding.dart';
import 'build_info.dart';
import 'look.dart';
import 'services/chats.dart';
import 'services/store.dart';
import 'services/update_service.dart';

Future<void> main() async {
  // Lets go of a stuck on-screen Shift before each touch (see app_binding.dart).
  ChatBinding.ensureInitialized();
  // The updater's store must be loaded before any screen is built, or its
  // settings tile can write blanks over the saved password.
  try {
    await UpdateService.init(installedVersion: kAppVersion);
  } catch (_) {}
  await AppStore.load();
  await Look.load();
  runApp(const LocalChatApp());
  await Chats.I.start();
}
