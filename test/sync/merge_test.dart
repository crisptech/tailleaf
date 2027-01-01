import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/sync/merge.dart';

String merge(String? base, String mine, String theirs) =>
    mergeTexts(base, mine, theirs, source: 'on Phone');

void main() {
  test('changes in different places join', () {
    expect(merge('a\nb\nc', 'A\nb\nc', 'a\nb\nC'), 'A\nb\nC');
    expect(merge('a\nb', 'A\nb', 'a\nB'), 'A\nB', reason: 'lines next to each other');
    expect(merge('a\nb\nc', 'a\nc', 'a\nb\nc\nd'), 'a\nc\nd');
    expect(merge('one two three', 'ONE two three', 'one two THREE'), 'ONE two THREE');
    expect(merge('- [ ] milk\n- [ ] eggs', '- [x] milk\n- [ ] eggs', '- [ ] milk\n- [x] eggs'),
        '- [x] milk\n- [x] eggs');
  });

  test('both add to the end of a list', () {
    expect(merge('- milk', '- milk\n- eggs', '- milk\n- bread'), '- milk\n- eggs\n- bread');
    expect(merge('- milk', '- milk\n- eggs', '- milk\n- eggs\n- tea'), '- milk\n- eggs\n- tea');
    expect(merge('Sun.', 'Sun. Warm.', 'Sun. Windy.'), 'Sun. Warm. Windy.');
  });

  test('the same words changed twice are both kept', () {
    expect(merge('at noon', 'at one', 'at two'), 'at one\n> *Also changed on Phone:*\n> at two');
  });

  group('tables', () {
    const t = '| a | b |\n|---|---|\n| one | two |\n| three | four |\n\nend';

    test('different rows, and different cells of one row', () {
      expect(
          mergeTexts(t, t.replaceFirst('one', '1'), t.replaceFirst('four', '4'), source: 'x'),
          t.replaceFirst('one', '1').replaceFirst('four', '4'));
      expect(
          mergeTexts(t, t.replaceFirst('one', '1'), t.replaceFirst('two', '2'), source: 'x'),
          t.replaceFirst('one', '1').replaceFirst('two', '2'));
    });

    test('the same words of a cell: the other version stands below the table', () {
      expect(
          mergeTexts(t, t.replaceFirst('one', 'mine'), t.replaceFirst('one', 'theirs'),
              source: 'on Phone'),
          '| a | b |\n|---|---|\n| mine | two |\n| three | four |\n'
          '> *Also changed on Phone:*\n> | theirs | two |\n\nend');
      const only = '| a |\n|---|\n| one |';
      expect(
          mergeTexts(only, only.replaceFirst('one', 'x'), only.replaceFirst('one', 'y'),
              source: 'on Phone'),
          '| a |\n|---|\n| x |\n> *Also changed on Phone:*\n> | y |');
    });

    test('a row here, a column there', () {
      final row = t.replaceFirst('| four |\n', '| four |\n| five | six |\n');
      const column = '| a | b | c |\n| --- | --- | --- |\n| one | two | x |\n'
          '| three | four | y |\n\nend';
      for (final merged in [
        mergeTexts(t, row, column, source: 'x'),
        mergeTexts(t, column, row, source: 'x'),
      ]) {
        final rows = merged.split('\n');
        expect(rows[0], '| a | b | c |');
        expect(tableCells(rows[1]), hasLength(3));
        for (final word in ['one', 'two', 'three', 'four', 'five', 'six', 'x', 'y']) {
          expect(merged, contains(word));
        }
        expect(merged, isNot(contains('Also')));
      }
    });

    test('a column on each side is still one table', () {
      final merged = mergeTexts(
        t,
        '| a | b | c |\n|---|---|---|\n| one | two | x |\n| three | four | |\n\nend',
        '| a | b | d |\n|---|---|---|\n| one | two | y |\n| three | four | |\n\nend',
        source: 'x',
      );
      final rows = merged.split('\n');
      expect(tableCells(rows[0]), hasLength(4));
      expect(tableCells(rows[1]), hasLength(4));
      expect(merged, allOf(contains('x'), contains('y'), contains('c'), contains('d')));
    });
  });

  test('work on a removed line stays', () {
    expect(merge('a\nb\nc', 'a\nc', 'a\nb more\nc'), 'a\nb more\nc');
    expect(merge('a\nb\nc', 'a\nb more\nc', 'a\nc'), 'a\nb more\nc');
  });

  test('without a base nothing is taken for deleted', () {
    expect(merge(null, 'a\nb', 'a\nc'), 'a\nb\nc');
    expect(merge(null, '', 'a'), contains('a'));
  });

  test('matches are the longest possible (5,000 random pairs)', () {
    final random = Random(1);
    for (var round = 0; round < 5000; round++) {
      List<String> items() => [for (var n = random.nextInt(9); n > 0; n--) 'abc'[random.nextInt(3)]];
      final a = items(), b = items();
      final found = commonItems(a, b);
      var lastA = -1, lastB = -1;
      for (final (i, j) in found) {
        expect(i > lastA && j > lastB && a[i] == b[j], isTrue, reason: '$a $b $found');
        lastA = i;
        lastB = j;
      }
      final best = [for (var i = 0; i <= a.length; i++) List.filled(b.length + 1, 0)];
      for (var i = 1; i <= a.length; i++) {
        for (var j = 1; j <= b.length; j++) {
          best[i][j] = a[i - 1] == b[j - 1]
              ? best[i - 1][j - 1] + 1
              : max(best[i - 1][j], best[i][j - 1]);
        }
      }
      expect(found.length, best.last.last, reason: '$a $b');
    }
  });

  test('no word is ever lost (100,000 random merges)', () {
    final random = Random(const int.fromEnvironment('SEED') + 2);
    var next = 0;
    String word() => 'w${next++}';
    final words = RegExp(r'w\d+');
    Set<String> of(String text) => {for (final m in words.allMatches(text)) m[0]!};
    String edit(String text) {
      final lines = [for (final line in text.split('\n')) line.split(' ')];
      for (var n = random.nextInt(5); n > 0; n--) {
        final i = lines.isEmpty ? 0 : random.nextInt(lines.length);
        final what = lines.isEmpty ? 0 : random.nextInt(6);
        switch (what) {
          case 0:
            lines.insert(i, [word(), word()]);
          case 1:
            lines.removeAt(i);
          case 2:
            lines[i].insert(random.nextInt(lines[i].length + 1), word());
          case 3 when lines[i].isNotEmpty:
            lines[i][random.nextInt(lines[i].length)] = word();
          case 4 when lines[i].isNotEmpty:
            lines[i].removeAt(random.nextInt(lines[i].length));
          case 5:
            lines.add([word()]);
        }
      }
      return lines.map((l) => l.join(' ')).join('\n');
    }

    var marked = 0;
    for (var round = 0; round < 100000; round++) {
      final base = [
        for (var n = random.nextInt(6); n > 0; n--)
          [for (var k = random.nextInt(6); k > 0; k--) word()].join(' '),
      ].join('\n');
      final mine = edit(base), theirs = edit(base);
      final known = round % 10 != 0;
      final result = merge(known ? base : null, mine, theirs);
      final o = of(base), a = of(mine), b = of(theirs), r = of(result);
      final must = known ? a.difference(o).union(b.difference(o)).union(a.intersection(b)) : a.union(b);
      expect(r.containsAll(must), isTrue,
          reason: 'lost ${must.difference(r)}\n--base\n$base\n--mine\n$mine\n--theirs\n$theirs\n--got\n$result');
      expect(a.union(b).containsAll(r), isTrue, reason: 'a word came back that both removed');
      if (result.contains('Also changed')) marked++;
      if (round % 50 == 0) {
        final at = random.nextInt(mine.length + 1);
        expect(moveOffset(mine, result, at), inInclusiveRange(0, result.length));
      }
    }
    // ignore: avoid_print
    print('needed a mark: ${(marked / 1000).toStringAsFixed(1)} %');
  });

  test('the cursor stays at its words', () {
    expect(moveOffset('a\nbcd', 'new\na\nbcd', 4), 8);
    expect(moveOffset('abc def', 'abc NEW def', 7), 11);
    expect(moveOffset('abc def', 'abc def more', 3), 3);
    expect(moveOffset('a', '', 1), 0);
  });

  test('long and very different notes take less than two seconds', () {
    final random = Random(3);
    String lines(int n) => [for (var i = 0; i < n; i++) '${random.nextInt(1 << 30)} text'].join('\n');
    final watch = Stopwatch()..start();
    merge(lines(20000), lines(20000), lines(20000));
    final long = 'word ' * 40000;
    merge(long, 'new $long', '$long end');
    expect(watch.elapsedMilliseconds, lessThan(2000));
  });
}
