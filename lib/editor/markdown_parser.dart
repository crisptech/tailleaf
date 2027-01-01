import 'dart:typed_data';

import '../vault/picture_name.dart';

/// What a whole line is.
enum LineKind { text, heading, quote, bullet, ordered, task, rule, fence, code, picture }

/// What a stretch of text inside a line is. Combined as bit flags.
abstract final class Mark {
  /// Markdown syntax itself (`**`, `#`, `[`), shown dimmed.
  static const marker = 1;
  static const bold = 2;
  static const italic = 4;
  static const code = 8;
  static const strike = 16;
  static const link = 32;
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
  const MarkPair(this.start, this.openEnd, this.closeStart, this.end, this.flags);

  final int start;
  final int openEnd;
  final int closeStart;
  final int end;
  final int flags;

  MarkPair shifted(int by) =>
      MarkPair(start + by, openEnd + by, closeStart + by, end + by, flags);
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
  );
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
