// Measures how long a picture takes from the file until it is drawn in a note, the
// way pasting a copied file does it, but without touching the clipboard.
//
//   flutter build windows --release -t bench/picture_speed.dart
//
// Needs TAILLEAF_VAULT_DIR, a scratch folder, and TAILLEAF_BENCH_FILES, a folder with
// pictures. Prints one line of JSON, writes it to TAILLEAF_BENCH_OUT, then exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/home_screen.dart';
import 'package:tailleaf/app/notes_model.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/vault/vault_service.dart';

Future<void> main() async {
  final watch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final root = env['TAILLEAF_VAULT_DIR']!;
  Directory(p.join(root, '.tailleaf')).createSync(recursive: true);
  final store =
      await VaultService.start(root: root, indexFile: p.join(root, '.tailleaf', 'index.db'));
  final model = NotesModel(store);
  await model.start();
  await model.startNote();
  model.session!.controller.text = 'Speed of pictures\n';
  runApp(MaterialApp(
    theme: themeFor(Brightness.light),
    home: HomeScreen(model: model, onSettings: () {}),
  ));
  await Future<void>.delayed(const Duration(seconds: 1));

  const channel = MethodChannel('tailleaf/device');
  final result = <String, Object>{};
  final files = Directory(env['TAILLEAF_BENCH_FILES']!).listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    model.session!.controller.selection =
        TextSelection.collapsed(offset: model.session!.controller.text.length);
    final drawn = Completer<void>();
    void look() => WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!drawn.isCompleted) drawn.complete();
        });
    final start = watch.elapsedMicroseconds;
    double since() => ((watch.elapsedMicroseconds - start) / 100).round() / 10;
    final answer = await channel.invokeMapMethod<Object?, Object?>('readPictures', [file.path]);
    final pictures = (answer!['pictures']! as List).cast<Uint8List>();
    final ready = since();
    if (pictures.isNotEmpty) {
      model.pictures.addListener(look);
      await model.addPictures(model.session!, pictures);
      await drawn.future.timeout(const Duration(seconds: 5));
      model.pictures.removeListener(look);
    }
    result[p.basename(file.path)] = {
      'ready_ms': ready,
      'visible_ms': pictures.isEmpty ? 'refused' : since(),
      'kb': pictures.isEmpty ? 0 : pictures.first.length ~/ 1024,
    };
  }
  await model.save();
  final line = jsonEncode(result);
  stdout.writeln('BENCH $line');
  if (env['TAILLEAF_BENCH_OUT'] case final out?) {
    File(out).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  }
  await store.stop();
  exit(0);
}
