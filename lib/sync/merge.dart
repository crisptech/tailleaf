import 'dart:math';
import 'dart:typed_data';

import '../editor/markdown_parser.dart';

/// Joins two texts that were changed apart from each other. [base] is the text
/// both came from, or null if it is not known.
///
/// Nothing that either side wrote is dropped. Where both rewrote the same words,
/// [mine] stays in place and the other version follows as a quote that says
/// where it came from: [source], such as "on Phone".
String mergeTexts(String? base, String mine, String theirs, {required String source}) {
  if (mine == theirs || theirs == base) return mine;
  if (mine == base) return theirs;
  final a = mine.split('\n'), b = theirs.split('\n');
  // Without a base, whatever both have counts as old and all the rest as new.
  final o = base?.split('\n') ?? [for (final (i, _) in commonItems(a, b)) a[i]];
  final out = <String>[];
  // A quote in the middle of a table would end it there, so it waits for the end.
  final after = <String>[];
  void add(List<String> lines) {
    for (final line in lines) {
      if (after.isNotEmpty && !line.contains('|')) {
        out.addAll(after);
        after.clear();
      }
      out.add(line);
    }
  }

  for (final part in _threeWay(o, a, b)) {
    final (:lines, :quote) = _resolve(part, source);
    add(lines);
    after.addAll(quote);
    if (after.isNotEmpty && !out.last.contains('|')) {
      out.addAll(after);
      after.clear();
    }
  }
  out.addAll(after);
  _mendTables(out, mine, theirs);
  return out.join('\n');
}

/// Two devices may each have added a column. Their cells are joined, but the
/// `|---|` looks the same on both and so has only one of them.
void _mendTables(List<String> out, String mine, String theirs) {
  if (!out.any((line) => line.contains('|'))) return;
  final rules = <String>{};
  for (final text in [mine, theirs]) {
    String? fence;
    var columns = 0;
    for (final line in text.split('\n')) {
      final parsed = parseLine(line, fence);
      fence = parsed.fenceAfter;
      if (parsed.aligns?.length == columns && columns > 0) rules.add(line);
      columns = parsed.hasBar ? tableCells(line).length : 0;
    }
  }
  for (var i = 1; i < out.length; i++) {
    if (!rules.contains(out[i]) || !out[i - 1].contains('|')) continue;
    final missing = tableCells(out[i - 1]).length - tableCells(out[i]).length;
    if (missing <= 0) continue;
    final rule = out[i].trimRight();
    out[i] = '$rule${rule.endsWith('|') ? '' : '|'}${'---|' * missing}';
  }
}

typedef _Part = ({List<String> base, List<String> mine, List<String> theirs});

/// Cuts the texts at the places where all three are the same. Every second part
/// or so is such a place: its three lists are equal.
Iterable<_Part> _threeWay(List<String> base, List<String> mine, List<String> theirs) sync* {
  final inMine = List.filled(base.length, -1), inTheirs = List.filled(base.length, -1);
  for (final (i, j) in commonItems(base, mine)) {
    inMine[i] = j;
  }
  for (final (i, j) in commonItems(base, theirs)) {
    inTheirs[i] = j;
  }
  var o = 0, a = 0, b = 0;
  while (o < base.length || a < mine.length || b < theirs.length) {
    var end = o;
    while (end < base.length && inMine[end] == a + end - o && inTheirs[end] == b + end - o) {
      end++;
    }
    if (end > o) {
      final same = base.sublist(o, end);
      yield (base: same, mine: same, theirs: same);
      a += end - o;
      b += end - o;
      o = end;
      continue;
    }
    while (end < base.length && (inMine[end] < 0 || inTheirs[end] < 0)) {
      end++;
    }
    final toA = end < base.length ? inMine[end] : mine.length;
    final toB = end < base.length ? inTheirs[end] : theirs.length;
    yield (
      base: base.sublist(o, end),
      mine: mine.sublist(a, toA),
      theirs: theirs.sublist(b, toB),
    );
    o = end;
    a = toA;
    b = toB;
  }
}

bool _same(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The side that changed, or null if both did.
List<String>? _oneSided(_Part part) {
  if (_same(part.mine, part.theirs) || _same(part.theirs, part.base)) return part.mine;
  if (_same(part.mine, part.base)) return part.theirs;
  return null;
}

/// What becomes of [part], and the other version if it has to be kept beside it.
({List<String> lines, List<String> quote}) _resolve(_Part part, String source) {
  final simple = _oneSided(part);
  if (simple != null) return (lines: simple, quote: const []);
  final (:base, :mine, :theirs) = part;
  // One side removed what the other worked on: the work stays.
  if (mine.isEmpty) return (lines: theirs, quote: const []);
  if (theirs.isEmpty) return (lines: mine, quote: const []);
  // Both added lines in the same place, for example at the end of a list.
  if (base.isEmpty) return (lines: _both(mine, theirs), quote: const []);
  final words = _mergeWords(base.join('\n'), mine.join('\n'), theirs.join('\n'));
  if (words != null) return (lines: words.split('\n'), quote: const []);
  return (
    lines: mine,
    quote: [
      '> *Also changed $source:*',
      for (final line in theirs) line.isEmpty ? '>' : '> $line',
    ],
  );
}

/// Everything from both, with what they share only once.
List<String> _both(List<String> mine, List<String> theirs) {
  final out = <String>[];
  var a = 0, b = 0;
  for (final (i, j) in [...commonItems(mine, theirs), (mine.length, theirs.length)]) {
    out
      ..addAll(mine.getRange(a, i))
      ..addAll(theirs.getRange(b, j));
    if (i < mine.length) out.add(mine[i]);
    a = i + 1;
    b = j + 1;
  }
  return out;
}

final _tokens = RegExp(r'[\p{L}\p{N}\p{M}_]+|\s|[^\p{L}\p{N}\p{M}_\s]', unicode: true);

/// Joins changes to different words of one paragraph. Null if both changed the
/// same words.
String? _mergeWords(String base, String mine, String theirs) {
  List<String> cut(String text) => [for (final m in _tokens.allMatches(text)) m[0]!];
  final out = StringBuffer();
  for (final part in _threeWay(cut(base), cut(mine), cut(theirs))) {
    final simple = _oneSided(part);
    if (simple != null) {
      simple.forEach(out.write);
      continue;
    }
    // Both went on writing at the same place.
    if (part.base.isNotEmpty) return null;
    final first = part.mine.join(), second = part.theirs.join();
    out.write(first);
    if (first.trimRight() == first && second.trimLeft() == second) out.write(' ');
    out.write(second);
  }
  return out.toString();
}

/// Pairs of equal items, in order: the longest such list, unless the two are so
/// different that finding it would take long.
List<(int, int)> commonItems(List<String> a, List<String> b) {
  final numbers = <String, int>{};
  Int32List number(List<String> items) =>
      Int32List.fromList([for (final s in items) numbers[s] ??= numbers.length]);
  final x = number(a), y = number(b);
  var start = 0;
  while (start < x.length && start < y.length && x[start] == y[start]) {
    start++;
  }
  var tail = 0;
  while (tail < x.length - start &&
      tail < y.length - start &&
      x[x.length - 1 - tail] == y[y.length - 1 - tail]) {
    tail++;
  }
  return [
    for (var i = 0; i < start; i++) (i, i),
    ..._middle(x, y, start, x.length - tail, y.length - tail),
    for (var i = tail; i > 0; i--) (x.length - i, y.length - i),
  ];
}

const _mostEdits = 2000;

/// The algorithm of Myers (1986).
List<(int, int)> _middle(Int32List a, Int32List b, int start, int endA, int endB) {
  final n = endA - start, m = endB - start;
  if (n == 0 || m == 0) return const [];
  final limit = min(n + m, _mostEdits);
  final furthest = Int32List(2 * limit + 2);
  final history = <Int32List>[];
  var found = false;
  search:
  for (var d = 0; d <= limit; d++) {
    history.add(Int32List.sublistView(furthest, limit - d, limit + d + 1).sublist(0));
    for (var k = -d; k <= d; k += 2) {
      final down = k == -d || k != d && furthest[limit + k - 1] < furthest[limit + k + 1];
      var x = d == 0 ? 0 : (down ? furthest[limit + k + 1] : furthest[limit + k - 1] + 1);
      while (x < n && x - k < m && a[start + x] == b[start + x - k]) {
        x++;
      }
      furthest[limit + k] = x;
      if (x >= n && x - k >= m) {
        found = true;
        break search;
      }
    }
  }
  if (!found) return const [];
  final pairs = <(int, int)>[];
  var x = n, y = m;
  for (var d = history.length - 1; d >= 0; d--) {
    // What was reached with one edit less, for lines -d to d.
    final before = history[d];
    int at(int k) => k.abs() <= d ? before[k + d] : 0;
    final k = x - y;
    var fromX = 0, fromY = 0;
    if (d > 0) {
      final down = k == -d || k != d && at(k - 1) < at(k + 1);
      final from = down ? k + 1 : k - 1;
      fromX = at(from);
      fromY = fromX - from;
    }
    // Where the equal items after that edit begin.
    final edge = d == 0 ? 0 : (k < fromX - fromY ? fromX : fromX + 1);
    while (x > edge) {
      x--;
      y--;
      pairs.add((start + x, start + y));
    }
    x = fromX;
    y = fromY;
  }
  return pairs.reversed.toList();
}

/// Where a cursor at [offset] in [before] belongs in [after].
int moveOffset(String before, String after, int offset) {
  if (offset < 0 || before == after) return offset;
  final a = before.split('\n'), b = after.split('\n');
  var line = 0, start = 0;
  while (start + a[line].length < offset) {
    start += a[line].length + 1;
    line++;
  }
  final column = offset - start;
  var to = 0, sameLine = false;
  for (final (i, j) in commonItems(a, b)) {
    if (i > line) break;
    to = j + 1;
    sameLine = i == line;
  }
  // A changed line stands where it did after the last unchanged one.
  final target = min(sameLine ? to - 1 : to, b.length - 1);
  var result = 0;
  for (var i = 0; i < target; i++) {
    result += b[i].length + 1;
  }
  if (sameLine) return result + column;
  final old = a[line], now = b[target];
  var head = 0;
  while (head < column && head < now.length && old.codeUnitAt(head) == now.codeUnitAt(head)) {
    head++;
  }
  if (head == column) return result + column;
  // Changed before the cursor: keep the distance to the end of the line.
  return result + max(head, now.length - (old.length - column));
}
