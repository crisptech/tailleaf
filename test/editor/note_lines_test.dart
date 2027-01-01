import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_lines.dart';

/// A note with `|` where the cursor is, or two of them around a selection.
TextEditingValue at(String marked) {
  final a = marked.indexOf('|');
  final rest = marked.replaceFirst('|', '');
  final b = rest.indexOf('|');
  return b < 0
      ? TextEditingValue(text: rest, selection: TextSelection.collapsed(offset: a))
      : TextEditingValue(
          text: rest.replaceFirst('|', ''),
          selection: TextSelection(baseOffset: a, extentOffset: b),
        );
}

String show(TextEditingValue value) {
  final s = value.selection;
  final text = value.text.replaceRange(s.end, s.end, '|');
  return s.isCollapsed ? text : text.replaceRange(s.start, s.start, '|');
}

/// Does what Flutter does for a key, then what the app makes of it.
class Hands {
  Hands(TextEditingValue start) : editor = MarkdownController() {
    editor.value = start;
  }

  final MarkdownController editor;

  void replace(int start, int end, String added) {
    final before = editor.value;
    editor.value = editor.edited(
      before,
      TextEditingValue(
        text: before.text.replaceRange(start, end, added),
        selection: TextSelection.collapsed(offset: start + added.length),
      ),
    );
  }

  void type(String added) => replace(editor.selection.start, editor.selection.end, added);

  void typeEach(String keys) => keys.characters.forEach(type);

  void backspace() {
    final s = editor.selection;
    if (!s.isCollapsed) return type('');
    if (s.start == 0) return;
    final length = editor.text.substring(0, s.start).characters.last.length;
    replace(s.start - length, s.start, '');
  }

  void delete() {
    final s = editor.selection;
    if (!s.isCollapsed) return type('');
    if (s.start == editor.text.length) return;
    final length = editor.text.substring(s.start).characters.first.length;
    replace(s.start, s.start + length, '');
  }

  void arrow(int step) {
    final offset = editor.selection.extentOffset;
    final text = editor.text;
    if (step < 0 ? offset == 0 : offset == text.length) return;
    final to = step < 0
        ? offset - text.substring(0, offset).characters.last.length
        : offset + text.substring(offset).characters.first.length;
    editor.step = step;
    editor.selection = TextSelection.collapsed(offset: to);
    editor.step = 0;
  }
}

/// What can be seen of a note. Lines that are only syntax count as empty.
String seen(String text, [int? until]) {
  final lines = NoteLines.of(text);
  final out = StringBuffer();
  for (var i = 0; i < lines.starts.length; i++) {
    if (i > 0 && (until == null || lines.starts[i] <= until)) out.write('\n');
    for (final run in lines.parsed[i].runs) {
      if (run.has(Mark.marker)) continue;
      final from = lines.starts[i] + run.start;
      final to = min(lines.starts[i] + run.end, until ?? text.length);
      if (from < to) out.write(text.substring(from, to));
    }
  }
  return out.toString();
}

void main() {
  void check(String name, Map<String, String> cases, void Function(Hands hands) act) {
    test(name, () {
      for (final MapEntry(key: before, value: after) in cases.entries) {
        final hands = Hands(at(before));
        act(hands);
        expect(show(hands.editor.value), after, reason: 'from ${before.replaceAll('\n', r'\n')}');
      }
    });
  }

  check('the cursor stands outside hidden syntax', {
    '|# Title': '# |Title',
    '- [ |] task': '- [ ] |task',
    'a *|*bold** b': 'a |**bold** b',
    'a **|bold** b': 'a |**bold** b',
    'a **bold|** b': 'a **bold**| b',
    '[text|](http://x) b': '[text](http://x)| b',
    '``|`dart\ncode\n```': '```|dart\ncode\n```',
  }, (_) {});

  check('Enter', {
    '- one|': '- one\n- |',
    '- [x] one|': '- [x] one\n- [ ] |',
    '  - o|ne': '  - o\n  - |ne',
    '9. one|\n10. two\n\n1. three': '9. one\n10. |\n11. two\n\n1. three',
    '> said|': '> said\n> |',
    '- one\n- |': '- one\n|',
    '# Ti|tle': '# Ti\n|tle',
    '# |Title': '\n# |Title',
    'a **bo|ld** b': 'a **bo**\n|**ld** b',
    'a **bold |word** b': 'a **bold** \n|**word** b',
    'plain|': 'plain\n|',
    '```\na|\n```': '```\na\n|\n```',
    '```|': '```\n|\n```',
  }, (hands) => hands.type('\n'));

  check('Backspace', {
    '# |Title': '|Title',
    '- [ ] |task': '|task',
    'a **bold**| b': 'a **bol**| b',
    'a **b**| c': 'a | c',
    'a **b c**| d': 'a **b** | d',
    'one\n|two': 'one|two',
    '[text](http://x)|': '[tex](http://x)|',
    'a **|bold wo|rd** b': 'a |**rd** b',
    'x |a **bo|ld** b': 'x |**ld** b',
    'a\n---\n|b': 'a\n|b',
    '```\n|code\n```\nx': '|code\nx',
  }, (hands) => hands.backspace());

  check('Delete', {
    'a |**bold** b': 'a |**old** b',
    'a **bold**| b': 'a **bold**|b',
    'one|\n- two': 'one|two',
    '# Title|\n# Next': '# Title|Next',
  }, (hands) => hands.delete());

  check('typing Markdown turns into its effect', {
    '|': 'a **b** c\n\n- [ ] d\n- [ ] e|',
  }, (hands) => hands.typeEach('a **b** c\n\n- [ ] d\ne'));

  check('Ctrl+B', {
    'a |word| b': 'a |**word**| b',
    'a |**word**| b': 'a |word| b',
    'a wo|rd b': 'a **wo|rd** b',
    'a **wo|rd** b': 'a wo|rd b',
    'a |*word*| b': 'a |***word***| b',
    '```\nco|de\n```': '```\nco|de\n```',
  }, (hands) => hands.editor.toggleMark(Mark.bold));

  test('a box is ticked and cleared', () {
    final hands = Hands(at('- [ ] a\n- [X] b|'));
    hands.editor.toggleTask(0);
    hands.editor.toggleTask(1);
    expect(show(hands.editor.value), '- [x] a\n- [ ] b|');
  });

  // More rounds: `flutter test --dart-define=SEED=1000`.
  const seed = int.fromEnvironment('SEED');
  const prefixes = ['', '', '', '# ', '### ', '- ', '  - ', '- [ ] ', '- [x] ', '1. ', '> '];
  const pieces = [
    'ab', 'c', 'de fg', '😀', '**hi**', '*j k*', '_lm_', '`no`', '~~pq~~', '[rs](http://t.u)', //
    '***v***', '**w *x* y**', '*z **a***', '[[b_c d]]', '[[e_f|g h_i]]', '**[[j k]]**', '#lm', //
    '[n](o_p.md)',
  ];

  String note(Random random, {required bool blocks}) => [
        for (var n = 1 + random.nextInt(5); n > 0; n--)
          if (blocks && random.nextInt(4) == 0)
            const ['---', '```\nco de\n\nf\n```', '```dart\ng\n```'][random.nextInt(3)]
          else
            prefixes[random.nextInt(prefixes.length)] +
                [
                  for (var n = random.nextInt(5); n > 0; n--) pieces[random.nextInt(pieces.length)],
                ].join(' '),
      ].join('\n');

  /// Never inside an emoji, where no cursor can be.
  int place(Random random, String text) {
    final at = random.nextInt(text.length + 1);
    return at < text.length && text.codeUnitAt(at) >> 10 == 0x37 ? at - 1 : at;
  }

  test('every arrow key moves by exactly one visible character (300 notes)', () {
    final random = Random(seed + 1);
    for (var i = 0; i < 300; i++) {
      final text = note(random, blocks: false);
      final hands = Hands(TextEditingValue(
        text: text,
        selection: const TextSelection.collapsed(offset: 0),
      ));
      final total = seen(text).characters.length;
      for (final step in [1, -1]) {
        for (var n = 1; n <= total; n++) {
          hands.arrow(step);
          expect(
            seen(text, hands.editor.selection.extentOffset).characters.length,
            step > 0 ? n : total - n,
            reason: 'step $n of $step: ${show(hands.editor.value).replaceAll('\n', r'\n')}',
          );
        }
      }
    }
  });

  test('random edits change what is seen exactly as in plain text (20,000)', () {
    final random = Random(seed + 2);
    var kept = 0;
    for (var i = 0; i < 2000; i++) {
      final hands = Hands(TextEditingValue(
        text: note(random, blocks: false),
        selection: const TextSelection.collapsed(offset: 0),
      ));
      for (var k = 0; k < 10; k++) {
        final text = hands.editor.text;
        final a = place(random, text), b = place(random, text);
        hands.editor.selection = random.nextInt(3) == 0
            ? TextSelection(baseOffset: a, extentOffset: b)
            : TextSelection.collapsed(offset: a);
        final before = hands.editor.value;
        final s = before.selection;
        final from = seen(text, s.start).length, to = seen(text, s.end).length;
        final plain = seen(text);
        final what = random.nextInt(4);
        final added = what < 2 ? '' : ['x', ' ', 'yz '][random.nextInt(3)];
        String expected;
        if (what == 0) {
          hands.backspace();
          final cut = s.isCollapsed
              ? from - (from == 0 ? 0 : plain.substring(0, from).characters.last.length)
              : from;
          expected = plain.replaceRange(cut, to, '');
          // At the start of a line with a prefix, the prefix goes instead.
          final lines = NoteLines.of(text);
          final line = lines.lineAt(s.start);
          if (s.isCollapsed && lines.parsed[line].prefix > 0 && s.start == lines.bodyOf(line)) {
            expected = plain;
          }
        } else if (what == 1) {
          hands.delete();
          final cut = s.isCollapsed && to < plain.length
              ? to + plain.substring(to).characters.first.length
              : to;
          expected = plain.replaceRange(from, cut, '');
        } else {
          hands.type(added);
          expected = plain.replaceRange(from, to, added);
        }
        // Spaces may end up as part of a prefix, which is hidden. So may the `#` of a tag.
        String tight(String text) => text.replaceAll(RegExp('[ #]'), '');
        final after = hands.editor.value;
        expect(tight(seen(after.text)), tight(expected),
            reason: '$what "$added" in "${show(before)}" gave "${show(after)}"');
        if (after.text.contains(RegExp(r'[*_`~\[]'))) kept++;
      }
    }
    expect(kept, greaterThan(5000), reason: 'formatting should mostly survive');
  });

  test('no letter is lost around code blocks and rules (20,000)', () {
    final random = Random(seed + 3);
    String letters(String text) => (text.replaceAll(RegExp('[^a-zA-Z😀]'), '').split('')..sort()).join();
    for (var i = 0; i < 4000; i++) {
      final hands = Hands(TextEditingValue(
        text: note(random, blocks: true),
        selection: const TextSelection.collapsed(offset: 0),
      ));
      for (var k = 0; k < 5; k++) {
        final text = hands.editor.text;
        hands.editor.selection = TextSelection.collapsed(offset: place(random, text));
        final before = hands.editor.value;
        final what = random.nextInt(4);
        switch (what) {
          case 0:
            hands.backspace();
          case 1:
            hands.delete();
          case 2:
            hands.type('\n');
          default:
            hands.type('Q');
        }
        final after = hands.editor.value;
        final reason = '$what in "${show(before)}" gave "${show(after)}"';
        final was = letters(seen(text)).length, now = letters(seen(after.text)).length;
        expect(now, inInclusiveRange(was - (what < 2 ? 2 : 0), was + (what == 3 ? 1 : 0)),
            reason: reason);
        final fences = NoteLines.of(after.text).parsed.last.fenceAfter;
        expect(fences, isNull, reason: 'open code block: $reason');
      }
    }
  });
}
