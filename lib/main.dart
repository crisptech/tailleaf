import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/settings.dart';

Future<void> main() async {
  // The window appears with the note in it, not empty first. If the folder is slow,
  // it appears without.
  final binding = WidgetsFlutterBinding.ensureInitialized()..deferFirstFrame();
  var waiting = true;
  void show() {
    if (waiting) binding.allowFirstFrame();
    waiting = false;
  }

  Timer(const Duration(milliseconds: 300), show);
  runApp(TailleafApp(settings: await Settings.load(), onReady: show));
}
