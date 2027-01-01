// Measures how long the editor takes to draw a frame while typing and scrolling.
//
//   flutter build windows --release -t bench/editor_frames.dart
//
// Prints one line of JSON starting with BENCH, writes it to TAILLEAF_BENCH_OUT
// if that is set, then exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui show Gradient, ImageByteFormat, PictureRecorder;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/editor/picture_cache.dart';
import 'package:tailleaf/vault/picture_name.dart';

import 'note_generator.dart';

/// Note size, from TAILLEAF_BENCH_BYTES on a PC or BYTES at build time.
final _bytes = int.parse(Platform.environment['TAILLEAF_BENCH_BYTES'] ??
    const String.fromEnvironment('BYTES', defaultValue: '102400'));

/// Measures Flutter's own TextField instead, for comparison.
final _flutterField = (Platform.environment['TAILLEAF_BENCH_EDITOR'] ??
        const String.fromEnvironment('EDITOR')) ==
    'flutter';

/// How many pictures the note has, spread over all of it.
final _pictures = int.parse(Platform.environment['TAILLEAF_BENCH_PICTURES'] ??
    const String.fromEnvironment('PICTURES', defaultValue: '0'));

/// Fills the note with tables instead: one of 200 rows and 5 columns, then small ones.
final _tables = (Platform.environment['TAILLEAF_BENCH_TABLES'] ??
        const String.fromEnvironment('TABLES')) ==
    'yes';

/// Turns about every twentieth word into a link to a note or a tag.
final _links = (Platform.environment['TAILLEAF_BENCH_LINKS'] ??
        const String.fromEnvironment('LINKS')) ==
    'yes';

/// Each phase stops at this many frames or this much time, whichever is first.
const _keys = 200;
const _budget = Duration(seconds: 12);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var text = _tables ? _tableNote(_bytes) : generateNote(bytes: _bytes);
  if (_links) {
    var n = 0;
    text = text.replaceAllMapped(RegExp(r'(?<= )[a-z]{4,}(?= )'), (word) {
      n++;
      if (n % 20 == 0) return '[[${word[0]}]]';
      if (n % 20 == 7) return '[[${word[0]}|shown]]';
      return n % 20 == 13 ? '#${word[0]}' : word[0]!;
    });
  }
  final files = <String, Uint8List>{};
  for (var i = 0; i < _pictures; i++) {
    final name = PictureName.make('$i'.padLeft(32, '0'), 1600, 1200, 'png')!;
    files[name.path] = await _drawn(i);
    final near = text.length * i ~/ _pictures;
    final at = i == 0 ? 0 : text.indexOf('\n\n', near) + 2;
    text = text.replaceRange(at, at, '${name.markdown}\n');
  }
  runApp(_Bench(text, files));
}

String _tableNote(int bytes) {
  final random = Random(7);
  final words = generateNote(bytes: 4000).split(RegExp(r'[^A-Za-z]+')).where((w) => w.isNotEmpty).toList();
  String some(int most) =>
      [for (var i = 0; i <= random.nextInt(most); i++) words[random.nextInt(words.length)]].join(' ');
  final out = StringBuffer();
  void table(int rows, int columns) {
    String row(String Function() cell) => '| ${[for (var i = 0; i < columns; i++) cell()].join(' | ')} |\n';
    out
      ..write(row(() => some(2)))
      ..write(row(() => '---'));
    for (var i = 0; i < rows; i++) {
      // Every tenth row has a cell that wraps.
      out.write(row(() => some(i % 10 == 0 ? 12 : 3)));
    }
    out.write('\n${some(20)}\n\n');
  }

  table(200, 5);
  while (out.length < bytes) {
    table(3 + random.nextInt(8), 2 + random.nextInt(3));
  }
  return out.toString();
}

/// Something with as much detail as a photo.
Future<Uint8List> _drawn(int seed) async {
  final random = Random(seed);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  Color color() => Color(0xFF000000 | random.nextInt(1 << 24));
  canvas.drawPaint(Paint()
    ..shader = ui.Gradient.linear(Offset.zero, const Offset(1600, 1200), [color(), color()]));
  for (var i = 0; i < 3000; i++) {
    canvas.drawCircle(Offset(random.nextDouble() * 1600, random.nextDouble() * 1200),
        2 + random.nextDouble() * 30, Paint()..color = color().withValues(alpha: 0.4));
  }
  final image = await recorder.endRecording().toImage(1600, 1200);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

class _Bench extends StatefulWidget {
  const _Bench(this.text, this.files);

  final String text;
  final Map<String, Uint8List> files;

  @override
  State<_Bench> createState() => _BenchState();
}

class _BenchState extends State<_Bench> {
  late final _pictureCache = PictureCache((name) async => widget.files[name.path]);
  late final _controller = MarkdownController(
    text: widget.text,
    pictures: _pictureCache,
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
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _opening = _clock.elapsedMicroseconds / 1000;
      _run();
    });
  }

  /// How long it took from the start to the first frame with the note, in ms.
  double _opening = 0;
  final _clock = Stopwatch()..start();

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
      _controller.selection =
          TextSelection.collapsed(offset: (_controller.text.length * at).round());
      // In a table the cursor moves into the next cell.
      var offset = _controller.selection.extentOffset;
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
      'pictures': _pictures,
      'tables': _tables,
      'open_ms': _opening,
      'decoded_mb': _pictureCache.bytes >> 20,
      'rss_mb': ProcessInfo.currentRss >> 20,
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
                  suggest: (_, _) => const [],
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
