import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';

/// The line's visible text with each mark, for example `[('bold', 2)]`.
/// Syntax characters are left out.
List<(String, int)> visible(String line) => [
      for (final run in parseLine(line).runs)
        if (!run.has(Mark.marker)) (line.substring(run.start, run.end), run.flags),
    ];

const styles = MarkdownStyles(
  marker: Color(0xFF888888),
  accent: Color(0xFF006644),
  onAccent: Color(0xFFFFFFFF),
  line: Color(0xFFCCCCCC),
  quote: Color(0xFF555555),
  codeBackground: Color(0xFFEEEEEE),
);

void main() {
  group('lines', () {
    test('kinds', () {
      final cases = {
        'plain': LineKind.text,
        '': LineKind.text,
        '# Title': LineKind.heading,
        '#hashtag': LineKind.text,
        '####### seven': LineKind.text,
        '> quote': LineKind.quote,
        '- item': LineKind.bullet,
        '-not an item': LineKind.text,
        '12. item': LineKind.ordered,
        '- [ ] todo': LineKind.task,
        '- [x] done': LineKind.task,
        '---': LineKind.rule,
        '* * *': LineKind.rule,
        '```dart': LineKind.fence,
        '```inline```': LineKind.text,
      };
      for (final MapEntry(key: line, value: kind) in cases.entries) {
        expect(parseLine(line).kind, kind, reason: '"$line"');
      }
      expect(parseLine('### Three').level, 3);
      expect(parseLine('- [x] done').checked, isTrue);
      expect(parseLine('- [ ] todo').checked, isFalse);
    });

    test('code blocks end only at a matching fence', () {
      String? fence;
      final kinds = <LineKind>[];
      for (final line in ['````', '**raw**', '```', '~~~~', '````', '**b**']) {
        final parsed = parseLine(line, fence);
        kinds.add(parsed.kind);
        fence = parsed.fenceAfter;
      }
      expect(kinds, [
        LineKind.fence,
        LineKind.code,
        LineKind.code,
        LineKind.code,
        LineKind.fence,
        LineKind.text,
      ]);
    });
  });

  group('inside a line', () {
    test('marks', () {
      const bold = Mark.bold, italic = Mark.italic;
      expect(visible('a **b** c'), [('a ', 0), ('b', bold), (' c', 0)]);
      expect(visible('*i* and _j_'), [('i', italic), (' and ', 0), ('j', italic)]);
      expect(visible('***x***'), [('x', bold | italic)]);
      expect(visible('*a **b***'), [('a ', italic), ('b', bold | italic)]);
      expect(visible('**a***b*'), [('a', bold), ('b', italic)]);
      expect(visible('***a** b*'), [('a', bold | italic), (' b', italic)]);
      expect(visible('***x* y** ***z***'),
          [('x', bold | italic), (' y', bold), (' ', 0), ('z', bold | italic)]);
      expect(visible('~~gone~~'), [('gone', Mark.strike)]);
      expect(visible('`a **b**`'), [('a **b**', Mark.code)]);
      expect(visible('[t](http://x)'), [('t', Mark.link)]);
      expect(visible('https://x.y.'), [('https://x.y', Mark.link), ('.', 0)]);
      expect(visible('see https://x.y ok'),
          [('see ', 0), ('https://x.y', Mark.link), (' ok', 0)]);
    });

    test('text that only looks like Markdown stays plain', () {
      for (final line in [
        'snake_case_name',
        '2 * 3 * 4',
        '**open',
        '[a] (b)',
        '~~~x',
        'a ` b',
      ]) {
        if (parseLine(line).kind == LineKind.fence) continue;
        expect(visible(line), [(line, 0)], reason: '"$line"');
      }
      expect(visible(r'\*not\*').map((r) => r.$2), everyElement(0));
    });
  });

  test('runs cover every line with no gap or overlap (20,000 random lines)', () {
    final random = Random(7);
    const alphabet = r'ab *_~`[]()\#>-1. xh:/é😀';
    final units = alphabet.runes.toList();
    for (var i = 0; i < 20000; i++) {
      final line = String.fromCharCodes([
        for (var n = random.nextInt(24); n > 0; n--)
          units[random.nextInt(units.length)],
      ]);
      var at = 0;
      for (final run in parseLine(line, i.isEven ? null : '```').runs) {
        expect(run.start, at, reason: '"$line"');
        expect(run.end, greaterThan(run.start), reason: '"$line"');
        at = run.end;
      }
      expect(at, line.length, reason: '"$line"');
    }
  });

  test('a huge line of unclosed markers does not hang', () {
    for (final piece in ['*a ', '**a ', '_a ', '***a* ', '***a** ', '`` a', '[a ', '~~a ', '![[](']) {
      parseLine(piece * (100000 ~/ piece.length));
    }
  }, timeout: const Timeout(Duration(seconds: 10)));

  testWidgets('the editor shows exactly the text it holds', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [styles]),
      home: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }),
    ));

    final random = Random(3);
    const pieces = ['# a', '\n', '**b**', '`c`', '```\n', '- [x] d', ' ', '> e', '😀'];
    final controller = MarkdownController();
    addTearDown(controller.dispose);
    for (var i = 0; i < 2000; i++) {
      controller.showMarks = i % 4 < 2;
      final text = [
        for (var n = random.nextInt(10); n > 0; n--)
          pieces[random.nextInt(pieces.length)],
      ].join();
      final a = random.nextInt(text.length + 1);
      final b = random.nextInt(text.length + 1);
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: TextRange(start: min(a, b), end: max(a, b)),
      );
      final span = controller.buildTextSpan(
        context: context,
        style: const TextStyle(fontSize: 16),
        withComposing: i.isEven,
      );
      expect(span.toPlainText(), text);
    }
  });
}
