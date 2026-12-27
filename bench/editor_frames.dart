// Measures how long the editor takes to draw a frame while typing and scrolling.
//
//   flutter build windows --release -t bench/editor_frames.dart
//
// Prints one line of JSON starting with BENCH, writes it to TAILLEAF_BENCH_OUT
// if that is set, then exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/note_editor.dart';

import 'note_generator.dart';

/// Note size, from TAILLEAF_BENCH_BYTES on a PC or BYTES at build time.
final _bytes = int.parse(Platform.environment['TAILLEAF_BENCH_BYTES'] ??
    const String.fromEnvironment('BYTES', defaultValue: '102400'));

/// Measures Flutter's own TextField instead, for comparison.
final _flutterField = (Platform.environment['TAILLEAF_BENCH_EDITOR'] ??
        const String.fromEnvironment('EDITOR')) ==
    'flutter';

/// Each phase stops at this many frames or this much time, whichever is first.
const _keys = 200;
const _budget = Duration(seconds: 12);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _Bench());
}

class _Bench extends StatefulWidget {
  const _Bench();

  @override
  State<_Bench> createState() => _BenchState();
}

class _BenchState extends State<_Bench> {
  final _controller = MarkdownController(
    text: generateNote(bytes: _bytes),
    showMarks: Platform.environment['TAILLEAF_BENCH_MARKS'] == 'shown',
  );
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _timings = <int, FrameTiming>{};

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback((batch) {
      for (final t in batch) {
        _timings[t.frameNumber] = t;
      }
    });
    SchedulerBinding.instance.addPostFrameCallback((_) => _run());
  }

  /// Runs [change], waits for the frame that shows it and returns its number.
  Future<int> _frameAfter(VoidCallback change) {
    final done = Completer<int>();
    change();
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => done.complete(PlatformDispatcher.instance.frameData.frameNumber),
    );
    SchedulerBinding.instance.scheduleFrame();
    return done.future;
  }

  Future<void> _run() async {
    await Future<void>.delayed(const Duration(seconds: 2));
    _focus.requestFocus();

    final results = <String, Object>{};
    for (final (name, at) in [('start', 0.0), ('middle', 0.5), ('end', 1.0)]) {
      var offset = (_controller.text.length * at).round();
      _controller.selection = TextSelection.collapsed(offset: offset);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final frames = <int>[];
      final clock = Stopwatch()..start();
      for (var i = 0; i < _keys && clock.elapsed < _budget; i++) {
        final char = i % 6 == 5 ? ' ' : 'abcde'[i % 6];
        frames.add(await _frameAfter(() {
          final text = _controller.text;
          _controller.value = TextEditingValue(
            text: text.replaceRange(offset, offset, char),
            selection: TextSelection.collapsed(offset: ++offset),
          );
        }));
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      results['type_$name'] = await _summary(frames);
    }

    final frames = <int>[];
    final clock = Stopwatch()..start();
    _scroll.jumpTo(0);
    for (var i = 0; i < 300 && clock.elapsed < _budget; i++) {
      frames.add(await _frameAfter(() => _scroll.jumpTo(
            (i * 40.0).clamp(0, _scroll.position.maxScrollExtent),
          )));
    }
    results['scroll'] = await _summary(frames);

    final line = jsonEncode({
      'platform': Platform.operatingSystem,
      'editor': _flutterField ? 'flutter TextField' : 'tailleaf NoteEditor',
      'bytes': _bytes,
      'refresh_hz':
          PlatformDispatcher.instance.views.first.display.refreshRate.round(),
      ...results,
    });
    final out = Platform.environment['TAILLEAF_BENCH_OUT'];
    if (out != null) File(out).writeAsStringSync('$line\n', mode: FileMode.append);
    // ignore: avoid_print
    print('BENCH $line');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    exit(0);
  }

  /// Only the frames that showed a change count. Cursor blinks would make the
  /// numbers look better than they are.
  Future<Map<String, Object>> _summary(List<int> frames) async {
    // The engine reports timings in batches, up to a second late.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final found = [for (final f in frames) ?_timings[f]];
    double ms(Duration d) => d.inMicroseconds / 1000;
    Map<String, double> spread(double Function(FrameTiming) pick) {
      final v = found.map(pick).toList()..sort();
      double at(double p) => v[((v.length - 1) * p).round()];
      return {'p50': at(0.5), 'p95': at(0.95), 'max': v.last};
    }

    if (found.isEmpty) return {'frames': 0};
    return {
      'frames': found.length,
      'missing': frames.length - found.length,
      'build_ms': spread((t) => ms(t.buildDuration)),
      'raster_ms': spread((t) => ms(t.rasterDuration)),
      'work_ms': spread((t) => ms(t.buildDuration + t.rasterDuration)),
      'span_ms': spread((t) => (t.timestampInMicroseconds(FramePhase.rasterFinish) -
              t.timestampInMicroseconds(FramePhase.buildStart)) /
          1000),
    };
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          extensions: const [
            MarkdownStyles(
              marker: Color(0xFF8A8F98),
              accent: Color(0xFF1F6F5C),
              onAccent: Color(0xFFFFFFFF),
              line: Color(0xFFCCCCCC),
              quote: Color(0xFF5A6068),
              codeBackground: Color(0xFFF0F1F3),
            ),
          ],
        ),
        home: Scaffold(
          body: !_flutterField
              ? NoteEditor(
                  controller: _controller,
                  scrollController: _scroll,
                  focusNode: _focus,
                  style: const TextStyle(fontSize: 16, height: 1.55),
                )
              : TextField(
            controller: _controller,
            scrollController: _scroll,
            focusNode: _focus,
            maxLines: null,
            expands: true,
            style: const TextStyle(fontSize: 16, height: 1.55),
            strutStyle: StrutStyle.disabled,
            decoration: const InputDecoration(
              border: InputBorder.none,
              contentPadding: EdgeInsets.all(24),
            ),
          ),
        ),
      );
}
