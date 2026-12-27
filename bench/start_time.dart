// The real app, which also writes when each of its first frames was finished.
// Build with: flutter build windows --release -t bench/start_time.dart
// TAILLEAF_BENCH_T0: start of the program, in milliseconds since 1970.
// TAILLEAF_BENCH_OUT: file that gets one line of JSON per start.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/main.dart' as app;

Future<void> main() async {
  final start = int.parse(Platform.environment['TAILLEAF_BENCH_T0']!);
  final out = File(Platform.environment['TAILLEAF_BENCH_OUT']!);
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final frames = <double>[];
  int? noteInFrame;

  bool showsNote() {
    var found = false;
    void visit(Element element) {
      if (element.widget is NoteEditor) found = true;
      if (!found) element.visitChildren(visit);
    }

    binding.rootElement?.visitChildren(visit);
    return found;
  }

  var built = 0;
  binding
    ..addPersistentFrameCallback((_) {
      if (!binding.sendFramesToEngine) return;
      built++;
      if (noteInFrame == null && showsNote()) noteInFrame = built;
    })
    ..addTimingsCallback((timings) {
      for (final t in timings) {
        frames.add(t.timestampInMicroseconds(FramePhase.rasterFinishWallTime) / 1000 - start);
      }
    });
  Timer(const Duration(milliseconds: 2000), () {
    final note = noteInFrame;
    out.writeAsStringSync(
      '${jsonEncode({
        'first_frame_ms': frames.first.round(),
        'note_ms': note == null ? null : frames[note - 1].round(),
        'note_in_frame': note,
      })}\n',
      mode: FileMode.append,
    );
  });
  await app.main();
}
