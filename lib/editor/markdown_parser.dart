import 'dart:math';
import 'dart:typed_data';

import '../vault/picture_name.dart';

/// What a whole line is.
enum LineKind {
  text,
  heading,
  quote,
  bullet,
  ordered,
  task,
  rule,
  fence,
  code,
  picture,

  /// The first line of a table, the `|---|` below it, and the lines after that.
  tableHead,
  tableRule,
  tableRow,
}

/// What a stretch of text inside a line is. Combined as bit flags.
abstract final class Mark {
  /// Markdown syntax itself (`**`, `#`, `[`), shown dimmed.
  static const marker = 1;
  static const bold = 2;
  static const italic = 4;
  static const code = 8;
  static const strike = 16;
  static const link = 32;
  static const tag = 64;
}

class MarkRun {
  const MarkRun(this.start, this.end, this.flags);

  final int start;
  final int end;
  final int flags;

  bool has(int mark) => flags & mark != 0;

  @override
  bool operator ==(Object other) =>
      other is MarkRun &&
      other.start == start &&
      other.end == end &&
      other.flags == flags;

  @override
  int get hashCode => Object.hash(start, end, flags);

  @override
  String toString() => 'MarkRun($start, $end, $flags)';
}

/// Two marks that belong together, such as the `**` on both sides of a word.
class MarkPair {
  const MarkPair(this.start, this.openEnd, this.closeStart, this.end, this.flags,
      {this.isNote = false});

  final int start;
  final int openEnd;
  final int closeStart;
  final int end;
  final int flags;

  /// It is `[[name]]` or `[[name|text that shows]]`, a link to another note.
  final bool isNote;

  /// Whether a link to a note shows another text than the name it leads to.
  bool get hasOwnText => openEnd > start + 2;

  /// The name that a link to a note leads to. [text] is what the places are in.
  String nameIn(String text) => hasOwnText
      ? text.substring(start + 2, openEnd - (text.codeUnitAt(openEnd - 2) == 0x5C ? 2 : 1)).trim()
      : text.substring(openEnd, closeStart).trim();

  MarkPair shifted(int by) => MarkPair(
      start + by, openEnd + by, closeStart + by, end + by, flags, isNote: isNote);
}

/// How a column of a table is written.
enum CellAlign { none, left, center, right }

/// One cell of a table, in places of its line.
class Cell {
  const Cell(this.from, this.start, this.end, this.to);

  /// Between the two `|`.
  final int from;
  final int to;

  /// Without the spaces around the text. They are the same in an empty cell.
  final int start;
  final int end;

  /// With a space that someone typed behind the text and may go on after. The last
  /// one before the `|` is only there for looks.
  int get open => end + 1 < to && end > start ? end + 1 : end;

  @override
  String toString() => 'Cell($from, $start, $end, $to)';
}

class ParsedLine {
  const ParsedLine(
    this.kind,
    this.runs, {
    this.level = 0,
    this.checked = false,
    this.fenceAfter,
    this.prefix = 0,
    this.indent = 0,
    this.pairs = const [],
    this.picture,
    this.hasBar = false,
    this.aligns,
    this.cells = const [],
    this.context,
  });

  final LineKind kind;

  /// Covers the line from start to end with no gaps.
  final List<MarkRun> runs;

  /// How many characters at the start are syntax: `# `, `- [ ] ` or a whole rule.
  final int prefix;

  /// How deep a list item is, from 0.
  final int indent;

  /// By where they start, so outer ones come before inner ones.
  final List<MarkPair> pairs;

  /// 1 to 6 for headings, the depth of a quote, otherwise 0.
  final int level;

  /// True for a ticked task.
  final bool checked;

  /// The opening fence still in force after this line, or null outside code.
  final String? fenceAfter;

  /// The picture that is this whole line.
  final PictureName? picture;

  /// It is plain text with a `|`, so it may be a line of a table.
  final bool hasBar;

  /// One for each column: of a line that looks like the `|---|` of a table, and of
  /// every line of a table.
  final List<CellAlign>? aligns;

  /// Only for the lines of a table that hold text.
  final List<Cell> cells;

  /// What the lines around a line of a table make of it. Null outside of tables.
  final String? context;

  bool get isTable => context != null;
}

final _tag = RegExp(r'#[\p{L}\p{M}\p{N}_/-]+', unicode: true);
final _letter = RegExp(r'\p{L}', unicode: true);

/// Where the tag ends that the `#` at [at] begins, or [at] if that is none. `#1` and
/// `# ` are none.
int tagEnd(String text, int at) {
  final found = _tag.matchAsPrefix(text, at)?[0];
  if (found == null || !_letter.hasMatch(found)) return at;
  var length = found.length;
  // These belong to the sentence.
  while ('-/'.contains(found[length - 1])) {
    length--;
  }
  return at + length;
}

final _fence = RegExp(r' {0,3}(`{3,}|~{3,})');
final _heading = RegExp(r' {0,3}(#{1,6})(?:[ \t]+|$)');
final _quote = RegExp(r'(?: {0,3}>[ \t]?)+');
final _task = RegExp(r'[ \t]*[-*+][ \t]+\[([ xX])\](?=[ \t]|$)');
final _bullet = RegExp(r'[ \t]*[-*+][ \t]+');
final _ordered = RegExp(r'[ \t]*\d{1,9}[.)][ \t]+');
final _rule = RegExp(r' {0,3}([-*_])[ \t]*(?:\1[ \t]*){2,}$');

/// Parses one line without its line break. [fence] is the previous line's
/// [ParsedLine.fenceAfter].
///
/// Each line depends only on its own text and [fence], so an editor can cache
/// lines and redo only the ones that changed.
ParsedLine parseLine(String line, [String? fence]) {
  final fenceMatch = _fence.matchAsPrefix(line);
  if (fence != null) {
    final found = fenceMatch?.group(1);
    final closes = found != null &&
        found[0] == fence[0] &&
        found.length >= fence.length &&
        line.substring(fenceMatch!.end).trim().isEmpty;
    return closes
        ? ParsedLine(LineKind.fence, _whole(line, Mark.marker), prefix: line.length)
        : ParsedLine(LineKind.code, _whole(line, Mark.code), fenceAfter: fence);
  }
  if (fenceMatch != null) {
    final opening = fenceMatch.group(1)!;
    // Backticks later on the line mean inline code, not a block.
    if (opening[0] == '~' || !line.substring(fenceMatch.end).contains('`')) {
      return ParsedLine(
        LineKind.fence,
        [
          MarkRun(0, fenceMatch.end, Mark.marker),
          if (fenceMatch.end < line.length) MarkRun(fenceMatch.end, line.length, 0),
        ],
        fenceAfter: opening,
        prefix: fenceMatch.end,
      );
    }
  }
  if (_rule.matchAsPrefix(line) != null) {
    return ParsedLine(LineKind.rule, _whole(line, Mark.marker), prefix: line.length);
  }

  if (line.contains('![')) {
    final picture = PictureName.alone(line);
    if (picture != null) {
      return ParsedLine(LineKind.picture, _whole(line, Mark.marker),
          prefix: line.length, picture: picture);
    }
  }

  var kind = LineKind.text;
  var level = 0;
  var checked = false;
  var prefix = 0;
  Match? match;
  if ((match = _heading.matchAsPrefix(line)) != null) {
    kind = LineKind.heading;
    level = match!.group(1)!.length;
    prefix = match.end;
  } else if ((match = _quote.matchAsPrefix(line)) != null) {
    kind = LineKind.quote;
    prefix = match!.end;
    level = '>'.allMatches(match[0]!).length;
  } else if ((match = _task.matchAsPrefix(line)) != null) {
    kind = LineKind.task;
    checked = match!.group(1) != ' ';
    // With the space, so that a line through a finished task starts at its text.
    prefix = match.end < line.length && line[match.end] == ' ' ? match.end + 1 : match.end;
  } else if ((match = _bullet.matchAsPrefix(line)) != null) {
    kind = LineKind.bullet;
    prefix = match!.end;
  } else if ((match = _ordered.matchAsPrefix(line)) != null) {
    kind = LineKind.ordered;
    prefix = match!.end;
  }

  final hasBar = kind == LineKind.text && line.contains('|');
  final flags = Uint8List(line.length)..fillRange(0, prefix, Mark.marker);
  final inline = _Inline(line, flags)..scan(prefix, line.length, 0);
  var columns = 0;
  for (var i = 0; i < line.length && _Inline._isSpace(line.codeUnitAt(i)); i++) {
    columns += line.codeUnitAt(i) == 0x09 ? 4 : 1;
  }
  return ParsedLine(
    kind,
    _collect(flags),
    level: level,
    checked: checked,
    prefix: prefix,
    indent: columns ~/ 2,
    pairs: inline.pairs..sort((a, b) => a.start.compareTo(b.start)),
    hasBar: hasBar,
    aligns: hasBar ? _alignsOf(line) : null,
  );
}

// ------------------------------------------------------------------- tables

final _tableRule = RegExp(r' {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$');

List<CellAlign>? _alignsOf(String line) {
  if (_tableRule.matchAsPrefix(line) == null) return null;
  return [
    for (final cell in tableCells(line))
      switch ((line[cell.start] == ':', line[cell.end - 1] == ':')) {
        (true, true) => CellAlign.center,
        (true, false) => CellAlign.left,
        (false, true) => CellAlign.right,
        _ => CellAlign.none,
      },
  ];
}

/// The cells of a line with at least one `|`.
List<Cell> tableCells(String line) {
  var start = 0, stop = line.length;
  while (start < stop && _Inline._isSpace(line.codeUnitAt(start))) {
    start++;
  }
  while (stop > start && _Inline._isSpace(line.codeUnitAt(stop - 1))) {
    stop--;
  }
  final cells = <Cell>[];
  var from = start < stop && line.codeUnitAt(start) == 0x7C ? start + 1 : 0;
  void add(int to) {
    var a = from, b = to;
    while (a < b && _Inline._isSpace(line.codeUnitAt(a))) {
      a++;
    }
    while (b > a && _Inline._isSpace(line.codeUnitAt(b - 1))) {
      b--;
    }
    if (a == b) a = b = from < to ? from + 1 : from;
    cells.add(Cell(from, a, b, to));
  }

  for (var i = from; i < stop; i++) {
    final c = line.codeUnitAt(i);
    if (c == 0x5C) {
      i++;
    } else if (c == 0x7C) {
      add(i);
      from = i + 1;
    }
  }
  // Nothing but spaces behind the last one is not another cell.
  if (from < stop || cells.isEmpty) add(line.length);
  return cells;
}

const _letters = {
  CellAlign.none: 'n',
  CellAlign.left: 'l',
  CellAlign.center: 'c',
  CellAlign.right: 'r',
};

/// What [ParsedLine.context] is for a [kind] of line in a table with these columns.
String _contextOf(LineKind kind, List<CellAlign> aligns) =>
    '|${kind.name} ${aligns.map((a) => _letters[a]).join()}';

/// A line of text as [kind] of line in a table with these columns.
ParsedLine parseTableLine(String line, LineKind kind, List<CellAlign> aligns,
    [String? context]) {
  context ??= _contextOf(kind, aligns);
  if (kind == LineKind.tableRule) {
    return ParsedLine(kind, _whole(line, Mark.marker),
        hasBar: true, aligns: aligns, context: context);
  }
  final cells = tableCells(line);
  final flags = Uint8List(line.length)..fillRange(0, line.length, Mark.marker);
  final inline = _Inline(line, flags);
  for (final cell in cells) {
    inline.scan(cell.start, cell.end, 0);
  }
  return ParsedLine(
    kind,
    _collect(flags),
    pairs: inline.pairs..sort((a, b) => a.start.compareTo(b.start)),
    hasBar: true,
    aligns: aligns,
    cells: cells,
    context: context,
  );
}

/// The text of one cell, which is never anything but text with inline marks.
ParsedLine parseCell(String text) {
  final inline = _Inline(text, Uint8List(text.length))..scan(0, text.length, 0);
  return ParsedLine(
    LineKind.text,
    _collect(inline.flags),
    pairs: inline.pairs..sort((a, b) => a.start.compareTo(b.start)),
  );
}

/// Turns the lines of [parsed] that are tables into such lines. Each was parsed on
/// its own before, because only the lines around it make it part of a table.
///
/// [parse] does what [parseTableLine] does with the line at an index. The line at
/// [draft] is still being written and is not the `|---|` of a table yet.
void findTables(
  List<ParsedLine> parsed,
  ParsedLine Function(int line, LineKind kind, List<CellAlign> aligns, String context) parse, {
  int? draft,
}) {
  for (var i = 1; i < parsed.length; i++) {
    final aligns = parsed[i].aligns;
    if (aligns == null || i == draft || !parsed[i - 1].hasBar) continue;
    final head = parse(
        i - 1, LineKind.tableHead, aligns, _contextOf(LineKind.tableHead, aligns));
    if (head.cells.length != aligns.length) continue;
    parsed[i - 1] = head;
    parsed[i] = parse(
        i, LineKind.tableRule, aligns, _contextOf(LineKind.tableRule, aligns));
    final context = _contextOf(LineKind.tableRow, aligns);
    for (i++; i < parsed.length && parsed[i].hasBar; i++) {
      parsed[i] = parse(i, LineKind.tableRow, aligns, context);
    }
  }
}

List<MarkRun> _whole(String line, int flags) =>
    line.isEmpty ? const [] : [MarkRun(0, line.length, flags)];

List<MarkRun> _collect(Uint8List flags) {
  final runs = <MarkRun>[];
  var start = 0;
  for (var i = 1; i <= flags.length; i++) {
    if (i == flags.length || flags[i] != flags[start]) {
      runs.add(MarkRun(start, i, flags[start]));
      start = i;
    }
  }
  return runs;
}

class _Inline {
  _Inline(this.text, this.flags);

  final String text;
  final Uint8List flags;
  final pairs = <MarkPair>[];

  static const _backslash = 0x5C;
  static const _backtick = 0x60;
  static const _star = 0x2A;
  static const _underscore = 0x5F;
  static const _tilde = 0x7E;
  static const _openBracket = 0x5B;
  static const _closeBracket = 0x5D;
  static const _bar = 0x7C;
  static const _hash = 0x23;
  static const _h = 0x68;

  void _fill(int from, int to, int value) => flags.fillRange(from, to, value);

  void scan(int from, int to, int active) {
    _fill(from, to, active);
    // Delimiters already known to have no closer further on. Without this a
    // long line of unclosed markers would take quadratic time.
    final unclosed = <int>{};
    var i = from;
    while (i < to) {
      final c = text.codeUnitAt(i);
      switch (c) {
        case _backslash:
          if (i + 1 < to && _isPunctuation(text.codeUnitAt(i + 1))) {
            _fill(i, i + 1, active | Mark.marker);
            i += 2;
            continue;
          }
        case _backtick:
          final n = _runLength(i, to, c);
          final key = c << 16 | (n > 0xFFFF ? 0xFFFF : n);
          if (!unclosed.contains(key)) {
            final close = _closingBackticks(i + n, to, n);
            if (close >= 0) {
              _fill(i, i + n, active | Mark.marker | Mark.code);
              _fill(i + n, close, active | Mark.code);
              _fill(close, close + n, active | Mark.marker | Mark.code);
              pairs.add(MarkPair(i, i + n, close, close + n, Mark.code));
              i = close + n;
              continue;
            }
            unclosed.add(key);
          }
          i += n;
          continue;
        case _star || _underscore || _tilde:
          final n = _runLength(i, to, c);
          final next = _delimited(i, to, c, n, active, unclosed);
          i = next > i ? next : i + n;
          continue;
        case _openBracket:
          if (active & Mark.link == 0) {
            final next = _note(i, to, active);
            if (next > i) {
              i = next;
              continue;
            }
          }
          if (active & Mark.link == 0 && !unclosed.contains(c)) {
            final middle = text.indexOf('](', i + 1);
            if (middle < 0 || middle >= to) {
              unclosed.add(c);
            } else {
              final end = text.indexOf(')', middle + 2);
              final nested = text.lastIndexOf('[', middle);
              if (end >= 0 && end < to && nested == i) {
                // The `!` of a picture goes with the bracket.
                final picture = i > from &&
                    text.codeUnitAt(i - 1) == 0x21 &&
                    flags[i - 1] & Mark.marker == 0 &&
                    (i < from + 2 || flags[i - 2] & Mark.marker == 0);
                final start = picture ? i - 1 : i;
                pairs.add(MarkPair(start, i + 1, middle, end + 1, Mark.link));
                _fill(start, i + 1, active | Mark.marker);
                scan(i + 1, middle, active | Mark.link);
                _fill(middle, end + 1, active | Mark.marker);
                i = end + 1;
                continue;
              }
            }
          }
        case _hash:
          if (active & Mark.link == 0 &&
              (i == from || _isSpace(text.codeUnitAt(i - 1)) || text.codeUnitAt(i - 1) == 0x28)) {
            final end = min(tagEnd(text, i), to);
            if (end > i) {
              _fill(i, end, active | Mark.tag);
              i = end;
              continue;
            }
          }
        case _h:
          if (active & Mark.link == 0 &&
              (text.startsWith('https://', i) || text.startsWith('http://', i))) {
            var end = i;
            while (end < to && !_isSpace(text.codeUnitAt(end))) {
              end++;
            }
            // The full stop belongs to the sentence, not the address.
            while ('.,;:!?'.contains(text[end - 1])) {
              end--;
            }
            _fill(i, end, active | Mark.link);
            i = end;
            continue;
          }
      }
      i++;
    }
  }

  /// Handles `[[name]]` and `[[name|text]]`. Returns where to go on, or [i] if it is
  /// neither. Nothing inside is Markdown, because names are full of `_`.
  int _note(int i, int to, int active) {
    if (i + 1 >= to || text.codeUnitAt(i + 1) != _openBracket) return i;
    var bar = -1;
    var end = i + 2;
    // Ends at the next bracket, so a line of them is not looked at again and again.
    for (; end < to; end++) {
      final c = text.codeUnitAt(end);
      if (c == _openBracket || c == _closeBracket) break;
      if (c == _bar && bar < 0) bar = end;
    }
    if (end + 1 >= to || !text.startsWith(']]', end)) return i;
    final escaped = bar > 0 && text.codeUnitAt(bar - 1) == _backslash;
    if (text.substring(i + 2, bar < 0 ? end : bar - (escaped ? 1 : 0)).trim().isEmpty) return i;
    if (bar >= 0 && text.substring(bar + 1, end).trim().isEmpty) return i;
    final open = bar < 0 ? i + 2 : bar + 1;
    _fill(i, open, active | Mark.marker);
    _fill(open, end, active | Mark.link);
    // In a table every `|` has one.
    for (var at = open; at + 1 < end; at++) {
      if (text.codeUnitAt(at) == _backslash && text.codeUnitAt(at + 1) == _bar) {
        _fill(at, at + 1, active | Mark.marker);
      }
    }
    _fill(end, end + 2, active | Mark.marker);
    pairs.add(MarkPair(i, open, end, end + 2, Mark.link, isNote: true));
    return end + 2;
  }

  /// Handles `*`, `_` and `~` runs. Returns where to go on, or [i] if the run
  /// opens nothing.
  int _delimited(
    int i,
    int to,
    int c,
    int n,
    int active,
    Set<int> unclosed,
  ) {
    final after = i + n;
    if (after >= to || _isSpace(text.codeUnitAt(after))) return i;
    // snake_case is not emphasis.
    if (c == _underscore && i > 0 && _isWord(text.codeUnitAt(i - 1))) return i;

    final int width;
    final int mark;
    if (c == _tilde) {
      if (n != 2) return i;
      width = 2;
      mark = Mark.strike;
    } else {
      if (n > 3) return i;
      width = n;
      mark = switch (n) {
        1 => Mark.italic,
        2 => Mark.bold,
        _ => Mark.bold | Mark.italic,
      };
    }
    if (active & mark == mark) return i;
    if (n == 3 && c != _tilde && active & mark == 0) {
      final end = _nested(i, to, c, active, unclosed);
      if (end > i) return end;
    }
    final key = c << 16 | width;
    if (unclosed.contains(key)) return i;

    final close = _closer(after, to, c, width);
    if (close < 0) {
      unclosed.add(key);
      return i;
    }
    return _pair(i, after, close, mark, active);
  }

  /// `***both** one*`: two marks that begin together but end apart. The next run
  /// tells, if it closes one of them.
  int _nested(int i, int to, int c, int active, Set<int> unclosed) {
    var next = i + 3;
    while (next < to && text.codeUnitAt(next) != c) {
      next += text.codeUnitAt(next) == _backslash ? 2 : 1;
    }
    if (next >= to || _isSpace(text.codeUnitAt(next - 1))) return i;
    final inner = _runLength(next, to, c);
    if (inner > 2) return i;
    final outer = 3 - inner;
    final key = c << 16 | 0x8000 | outer;
    if (unclosed.contains(key)) return i;
    final close = _closer(next + inner, to, c, outer);
    if (close < 0) {
      unclosed.add(key);
      return i;
    }
    return _pair(i, i + outer, close, outer == 1 ? Mark.italic : Mark.bold, active);
  }

  int _pair(int i, int after, int close, int mark, int active) {
    final width = after - i;
    _fill(i, after, active | mark | Mark.marker);
    scan(after, close, active | mark);
    _fill(close, close + width, active | mark | Mark.marker);
    pairs.add(MarkPair(i, after, close, close + width, mark));
    return close + width;
  }

  int _closer(int from, int to, int c, int width) {
    var i = from;
    var inner = false;
    while (i < to) {
      final unit = text.codeUnitAt(i);
      if (unit == _backslash) {
        i += 2;
        continue;
      }
      if (unit != c) {
        i++;
        continue;
      }
      final n = _runLength(i, to, c);
      final spaced = _isSpace(text.codeUnitAt(i - 1));
      final insideWord = c == _underscore &&
          i + n < text.length &&
          _isWord(text.codeUnitAt(i + n));
      if (n == width && !spaced && !insideWord) return i;
      if (n == 3 && width < 3 && !spaced && !insideWord) {
        // `*italic **bold***` ends at the end of the run, after the inner mark.
        // `**bold***italic*` ends at its start, and the rest opens the next.
        return inner ? i + 3 - width : i;
      }
      if (n == 3 - width) inner = !inner;
      i += n;
    }
    return -1;
  }

  int _closingBackticks(int from, int to, int width) {
    var i = from;
    while (i < to) {
      if (text.codeUnitAt(i) != _backtick) {
        i++;
        continue;
      }
      final n = _runLength(i, to, _backtick);
      if (n == width) return i;
      i += n;
    }
    return -1;
  }

  int _runLength(int from, int to, int c) {
    var i = from;
    while (i < to && text.codeUnitAt(i) == c) {
      i++;
    }
    return i - from;
  }

  static bool _isSpace(int c) => c == 0x20 || c == 0x09 || c == 0xA0;

  static bool _isWord(int c) =>
      c >= 0x30 && c <= 0x39 ||
      c >= 0x41 && c <= 0x5A ||
      c >= 0x61 && c <= 0x7A ||
      c >= 0x80;

  static bool _isPunctuation(int c) =>
      c >= 0x21 && c <= 0x2F ||
      c >= 0x3A && c <= 0x40 ||
      c >= 0x5B && c <= 0x60 ||
      c >= 0x7B && c <= 0x7E;
}
