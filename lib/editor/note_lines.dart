import 'dart:math';

import 'package:flutter/widgets.dart';

import '../vault/note_links.dart';
import '../vault/picture_name.dart';
import 'markdown_parser.dart';

part 'table_edits.dart';

/// A note's text with every line parsed, and what editing it means while the
/// Markdown syntax is hidden.
///
/// Hidden characters are still in the text, so several places in it look the
/// same on screen. [settle] picks one of them: outside all marks, but after the
/// `# ` or `- ` at the start of a line. The cursor only ever stands there.
///
/// A picture is one hidden stretch that fills its line. The cursor stands before or
/// behind it, and nothing ever shares the line with it.
class NoteLines {
  NoteLines(this.text, this.starts, this.parsed, {this.draft}) : _isCell = false;

  /// The text of one cell of a table, to be edited on its own.
  NoteLines._cell(this.text)
      : starts = const [0],
        parsed = [parseCell(text)],
        draft = null,
        _isCell = true;

  /// One line of a table, seen on its own. [as] is the same line in its table.
  NoteLines._rowOf(this.text, ParsedLine as)
      : starts = const [0],
        parsed = [parseTableLine(text, as.kind, as.aligns!)],
        draft = null,
        _isCell = false;

  factory NoteLines.of(String text, {int? draft}) {
    final starts = <int>[];
    final parsed = <ParsedLine>[];
    String? fence;
    var start = 0;
    while (true) {
      final newline = text.indexOf('\n', start);
      final line = parseLine(text.substring(start, newline < 0 ? text.length : newline), fence);
      starts.add(start);
      parsed.add(line);
      fence = line.fenceAfter;
      if (newline < 0) break;
      start = newline + 1;
    }
    final lines = NoteLines(text, starts, parsed, draft: draft);
    findTables(
      parsed,
      (i, kind, aligns, context) =>
          parseTableLine(text.substring(starts[i], lines.endOf(i)), kind, aligns, context),
      draft: draft,
    );
    return lines;
  }

  final String text;
  final List<int> starts;
  final List<ParsedLine> parsed;

  /// The line that is still being written, so that it does not make a table yet.
  final int? draft;

  final bool _isCell;

  ParsedLine _parse(String line) => _isCell ? parseCell(line) : parseLine(line);

  int lineAt(int offset) {
    var low = 0;
    var high = starts.length - 1;
    while (low < high) {
      final middle = (low + high + 1) >> 1;
      if (starts[middle] <= offset) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return low;
  }

  int endOf(int line) => line + 1 < starts.length ? starts[line + 1] - 1 : text.length;

  /// Where the text of a line begins, after its hidden prefix.
  int bodyOf(int line) => starts[line] + parsed[line].prefix;

  bool _opens(int line) => parsed[line].kind == LineKind.fence && parsed[line].fenceAfter != null;
  bool _closes(int line) => parsed[line].kind == LineKind.fence && parsed[line].fenceAfter == null;

  /// The other end of the code block that [line] opens or closes.
  int? _partner(int line) {
    final step = _opens(line) ? 1 : -1;
    for (var i = line + step; i >= 0 && i < parsed.length; i += step) {
      if (parsed[i].kind == LineKind.fence) return i;
    }
    return null;
  }

  bool _isPicture(int line) => parsed[line].kind == LineKind.picture;

  /// Whether [line] is drawn instead of written, so that no text can be on it.
  bool _isDrawn(int line) => _isPicture(line) || parsed[line].kind == LineKind.rule;

  bool _isTable(int line) => parsed[line].isTable;

  /// The cell that [offset] belongs to, or null outside of tables.
  Cell? cellAt(int offset) {
    final line = lineAt(offset);
    final cells = parsed[line].cells;
    if (cells.isEmpty) return null;
    final at = offset - starts[line];
    // On the `|` itself the cell before it counts.
    return cells.firstWhere((cell) => at <= cell.to, orElse: () => cells.last);
  }

  // ------------------------------------------------------------------ cursor

  /// The hidden characters around [offset], or an empty range.
  TextRange hiddenAt(int offset) {
    final line = lineAt(offset);
    final at = offset - starts[line];
    var from = -1;
    var to = -1;
    // Runs that touch are one stretch.
    for (final run in parsed[line].runs) {
      if (!run.has(Mark.marker)) continue;
      if (run.start != to) {
        if (from >= 0 && at <= to) break;
        if (run.start > at) return TextRange.collapsed(offset);
        from = run.start;
      }
      to = run.end;
    }
    if (cellAt(offset) case final cell?) {
      // What is between two cells belongs to neither.
      from = max(from, cell.start);
      to = min(to, cell.end);
    }
    if (from < 0 || at > to || at < from) return TextRange.collapsed(offset);
    return TextRange(start: starts[line] + from, end: starts[line] + to);
  }

  /// [typed] keeps the cursor behind a space that was just typed at the end of a cell.
  int settle(int offset, {bool typed = false}) {
    final line = lineAt(offset);
    final start = starts[line];
    if (_isTable(line)) {
      // Nothing can be written on the `|---|`.
      if (parsed[line].kind == LineKind.tableRule) return settle(start - 1);
      final cell = cellAt(offset)!;
      if (typed && offset - start == cell.open) return offset;
      offset = offset.clamp(start + cell.start, start + cell.end);
    }
    final hidden = hiddenAt(offset);
    if (hidden.isCollapsed) return offset;
    if (_isPicture(line)) return (offset - start) * 2 < endOf(line) - start ? start : endOf(line);
    final first = max(hidden.start, min(bodyOf(line), hidden.end));
    var best = first;
    var depth = 1 << 20;
    void consider(int at) {
      if (at < first || at > hidden.end) return;
      var inside = 0;
      for (final pair in parsed[line].pairs) {
        if (at > start + pair.start && at < start + pair.end) inside++;
      }
      if (inside < depth) {
        depth = inside;
        best = at;
      }
    }

    consider(first);
    for (final pair in parsed[line].pairs) {
      consider(start + pair.start);
      consider(start + pair.end);
    }
    return best;
  }

  /// Moves on in direction [step] when a move from [from] ended at [to] but
  /// would look like no move at all.
  int settleStep(int from, int to, int step) {
    final line = lineAt(from);
    if (_isPicture(line) && from == (step > 0 ? starts[line] : endOf(line))) {
      return step > 0 ? endOf(line) : starts[line];
    }
    to = _past(to, step);
    var at = settle(to);
    while (step > 0 ? at <= from : at >= from) {
      final hidden = hiddenAt(at);
      final int next;
      if (step > 0) {
        if (hidden.end >= text.length) return at;
        next = _after(hidden.end);
      } else {
        if (hidden.start <= 0) return at;
        next = _before(hidden.start);
      }
      final now = settle(next);
      if (now == at) return at;
      at = now;
      if (step > 0 ? next <= from : next >= from) return at;
    }
    return at;
  }

  /// [offset], or the nearest place in direction [step] that is not on a `|---|`.
  int _past(int offset, int step) {
    final line = lineAt(offset);
    if (parsed[line].kind != LineKind.tableRule) return offset;
    return step > 0 ? min(endOf(line) + 1, text.length) : starts[line] - 1;
  }

  int _after(int offset) {
    final line = lineAt(offset);
    if (cellAt(offset) case final cell? when offset >= starts[line] + cell.end) {
      final cells = parsed[line].cells;
      final next = cells.indexOf(cell) + 1;
      if (next < cells.length) return starts[line] + cells[next].start;
      return _past(min(endOf(line) + 1, text.length), 1);
    }
    final end = endOf(line);
    if (offset >= end) return min(offset + 1, text.length);
    return offset + text.substring(offset, end).characters.first.length;
  }

  int _before(int offset) {
    final line = lineAt(offset);
    final start = starts[line];
    if (cellAt(offset) case final cell? when offset <= start + cell.start) {
      final cells = parsed[line].cells;
      final next = cells.indexOf(cell) - 1;
      if (next >= 0) return start + cells[next].end;
      return _past(max(start - 1, 0), -1);
    }
    if (offset <= start) return max(offset - 1, 0);
    return offset - text.substring(start, offset).characters.last.length;
  }

  // ------------------------------------------------------------------- edits

  /// What the person meant with an edit that turned this text into [after].
  TextEditingValue edit(TextSelection before, TextEditingValue after) {
    final caret = after.selection.baseOffset;
    if (after.text == text || caret < 0 || !after.selection.isCollapsed) return after;
    final rest = after.text.substring(caret);
    var end = text.length - rest.length;
    if (end < 0 || !text.startsWith(rest, end)) return after;
    var start = 0;
    final limit = min(end, caret);
    while (start < limit && text.codeUnitAt(start) == after.text.codeUnitAt(start)) {
      start++;
    }
    final added = after.text.substring(start, caret);
    if (start < end) {
      // No part of a picture can go alone.
      if (_isPicture(lineAt(start))) start = _wholePicture(start, starts[lineAt(start)]);
      final last = lineAt(end);
      if (_isPicture(last)) end = _wholePicture(end, endOf(last));
    }
    final backwards = before.extentOffset >= end;
    final inTable = _editTable(start, end, added, backwards, after);
    if (inTable != null) return inTable;
    if (added.isNotEmpty && _insideNote(start, end)) {
      final (lines, from, to) = _withNames(start, end);
      if (added == '\n' && start == end) return lines._enter(from, after);
      return added.contains(_endsName)
          ? lines._rewrite(from, to, added, _Repair.plain)
          : lines._replace(from, to, added);
    }
    if (added.isEmpty) return _delete(start, end, backwards);
    if (start == end) return added == '\n' ? _enter(start, after) : _insert(start, added, after);
    // Autocorrection inside a word: nothing hidden is involved.
    if (!_touchesHidden(start, end) && !_reveals(start, end, added, after.text)) return after;
    return _replace(start, end, added);
  }

  /// What cannot be inside of `[[name]]`.
  static final _endsName = RegExp(r'[\[\]\n]');

  /// Whether an edit changes the text that a link to a note shows, but leaves some.
  bool _insideNote(int start, int end) => {lineAt(start), lineAt(end)}.any((line) =>
      parsed[line].pairs.any((pair) => pair.isNote && _cutsInto(pair, line, start, end)));

  bool _cutsInto(MarkPair pair, int line, int start, int end) {
    final from = starts[line] + pair.openEnd, to = starts[line] + pair.closeStart;
    return start < to && end > from && (start > from || end < to);
  }

  /// The same text, in which the links to notes that an edit cuts into keep their name
  /// apart from what they show. So changing that text never changes where they lead.
  /// Also says where [start] and [end] are then.
  (NoteLines, int, int) _withNames(int start, int end) {
    var changed = text;
    var from = start, to = end;
    for (final line in {lineAt(end), lineAt(start)}) {
      for (final pair in parsed[line].pairs.reversed) {
        if (!pair.isNote || pair.hasOwnText || !_cutsInto(pair, line, start, end)) continue;
        final at = starts[line] + pair.openEnd;
        final name = '${pair.shifted(starts[line]).nameIn(text)}${_isCell ? r'\' : ''}|';
        changed = changed.replaceRange(at, at, name);
        if (at <= start) from += name.length;
        to += name.length;
      }
    }
    if (identical(changed, text)) return (this, start, end);
    return (_isCell ? NoteLines._cell(changed) : NoteLines.of(changed, draft: draft), from, to);
  }

  /// [offset], or [side] if it is inside a picture.
  int _wholePicture(int offset, int side) {
    final line = lineAt(offset);
    return offset > starts[line] && offset < endOf(line) ? side : offset;
  }

  bool _touchesHidden(int start, int end) {
    if (text.substring(start, end).contains('\n')) return true;
    final line = lineAt(start);
    return parsed[line].runs.any((run) =>
        run.has(Mark.marker) &&
        run.start + starts[line] < end &&
        run.end + starts[line] > start);
  }

  TextEditingValue _insert(int at, String added, TextEditingValue after) {
    final line = lineAt(at);
    if (_isPicture(line)) return _rewrite(at, at, added, _Repair.none);
    // Text typed on a rule or a closing fence would break it, so it goes below.
    if (parsed[line].kind == LineKind.rule || _closes(line)) {
      final change = _Change(this)..add(endOf(line), '\n$added', caret: true);
      return change.apply();
    }
    // A code block ended by hand has no use for the end that was added for it.
    if (parsed[line].kind == LineKind.code && line + 1 < parsed.length && _closes(line + 1)) {
      final typed = parseLine(
        text.substring(starts[line], at) + added + text.substring(at, endOf(line)),
        parsed[line].fenceAfter,
      );
      if (typed.kind == LineKind.fence) {
        final change = _Change(this)
          ..add(at, added, caret: true)
          ..cut(endOf(line), endOf(line + 1));
        return change.apply();
      }
    }
    return _reveals(at, at, added, after.text) ? _replace(at, at, added) : after;
  }

  TextEditingValue _delete(int start, int end, bool backwards) {
    final line = lineAt(start);
    final hidden = hiddenAt(start);
    if (end <= hidden.end) {
      // Only something hidden would go. What was meant is next to it.
      final body = bodyOf(line);
      if (start < body) {
        if (parsed[line].kind == LineKind.fence) return _unwrap(line);
        return (_Change(this)
              ..caretAt(starts[line])
              ..cut(starts[line], body))
            .apply();
      }
      if (backwards && hidden.start > body) {
        return _replace(_before(hidden.start), hidden.start, '');
      }
      if (!backwards && hidden.end < endOf(line)) {
        return _replace(hidden.end, _after(hidden.end), '');
      }
      return (_Change(this)
            ..caretAt(hidden.start)
            ..cut(hidden.start, hidden.end))
          .apply();
    }
    if (end == start + 1 && text.codeUnitAt(start) == 0x0A) {
      final next = line + 1;
      final change = _Change(this)..caretAt(start);
      if (parsed[line].kind == LineKind.rule) {
        return (change..cut(starts[line], end)).apply();
      }
      if (parsed[next].kind == LineKind.rule) {
        return (change..cut(start, endOf(next))).apply();
      }
      if (parsed[line].kind == LineKind.fence ||
          parsed[next].kind == LineKind.fence ||
          _isPicture(line) ||
          _isPicture(next)) {
        if (backwards && _opens(line)) return _unwrap(line);
        // An empty line beside a code block can go. Joining text to it cannot.
        final other = parsed[line].kind == LineKind.fence || _isPicture(line) ? next : line;
        if (parsed[other].kind == LineKind.text && starts[other] == endOf(other)) {
          return (change..cut(start, end)).apply();
        }
        return TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: backwards ? start : end - 1),
        );
      }
    }
    return _replace(start, end, '');
  }

  /// Turns a code block back into text.
  TextEditingValue _unwrap(int line) {
    final change = _Change(this);
    final other = _partner(line);
    change.caretAt(starts[line]);
    for (final fence in [line, ?other]) {
      final from = starts[fence];
      if (bodyOf(fence) < endOf(fence)) {
        // Something is written there, usually the language.
        change.cut(from, bodyOf(fence));
      } else if (fence + 1 < starts.length) {
        change.cut(from, starts[fence + 1]);
      } else {
        change.cut(max(from - 1, 0), endOf(fence));
      }
    }
    return change.apply();
  }

  static final _syntax = RegExp(r'[\n*_~`\[\]()\\!<>#]');

  /// Whether syntax that was hidden would show up after an edit.
  bool _reveals(int start, int end, String added, String after) {
    if (_syntax.hasMatch(added)) return false;
    final first = lineAt(start), last = lineAt(end);
    for (final line in {first, last}) {
      final kind = parsed[line].kind;
      if (kind == LineKind.code || kind == LineKind.fence || _isDrawn(line)) return false;
    }
    final from = starts[first];
    final newline = after.indexOf('\n', from);
    final now = _parse(after.substring(from, newline < 0 ? after.length : newline));
    var shown = 0;
    for (final run in now.runs) {
      if (!run.has(Mark.marker)) shown += run.end - run.start;
    }
    return shown >
        _visible(first, from, start, true).length +
            added.length +
            _visible(last, end, endOf(last), true).length;
  }

  TextEditingValue _replace(int start, int end, String added) {
    final (named, from, to) = _withNames(start, end);
    if (named != this) return named._replace(from, to, added);
    // Text joined to the end of another line leaves its `# ` or `- ` behind.
    final first = lineAt(start), last = lineAt(end);
    if (last > first && start > starts[first] && !_isPicture(first) && !_isPicture(last)) {
      end = max(end, bodyOf(last));
    }
    for (final repair in _Repair.values) {
      final result = _rewrite(start, end, added, repair);
      if (!_reveals(start, end, added, result.text)) return result;
    }
    return _rewrite(start, end, added, _Repair.bare);
  }

  /// Replaces a stretch of text. Marks that begin or end in it but belong to text
  /// that stays are kept, so nothing hidden ever comes loose.
  TextEditingValue _rewrite(int start, int end, String added, _Repair repair) {
    final first = lineAt(start);
    final last = lineAt(end);
    // A picture that stays keeps its line for itself.
    var behind = '';
    if (_isPicture(first) && start == endOf(first)) {
      final next = '$added${end < text.length ? text[end] : ''}';
      if (added.isEmpty) {
        if (next.isNotEmpty && next != '\n') behind = '\n';
      } else if (!next.startsWith('\n')) {
        added = '\n$added';
      }
    }
    if (_isPicture(last) && end == starts[last]) {
      final before = '${start > 0 ? text[start - 1] : ''}$added$behind';
      if (before.isNotEmpty && !before.endsWith('\n')) behind = '\n';
    }
    final change = _Change(this)
      ..cut(start, end)
      ..add(start, added, caret: true)
      ..add(start, behind);

    for (var i = first; i <= last; i++) {
      final whole = starts[i] >= start && endOf(i) <= end;
      if (parsed[i].kind != LineKind.fence || !whole) continue;
      final other = _partner(i);
      if (other == null || other >= first && other <= last) continue;
      change.cut(starts[other], min(endOf(other) + 1, text.length));
    }

    var near = TextRange(start: hiddenAt(start).start, end: hiddenAt(end).end);
    final pairs = [
      for (final i in {first, last})
        for (final pair in parsed[i].pairs) (i, pair.shifted(starts[i])),
    ];
    if (repair == _Repair.bare) {
      near = TextRange(start: starts[first], end: endOf(last));
    } else if (repair == _Repair.plain) {
      // Marks without a gap between them depend on each other.
      for (final _ in pairs) {
        for (final (_, p) in pairs) {
          if (p.end < near.start || p.start > near.end) continue;
          near = TextRange(start: min(near.start, p.start), end: max(near.end, p.end));
        }
      }
    }
    final gone = <(int, int)>[];
    // Where the marks of each pair will be, in places of the old text.
    final kept = <({MarkPair pair, int open, int close})>[];
    final staying = <({MarkPair pair, bool opening, bool closing})>[];
    for (final (i, p) in pairs) {
        if (p.end < near.start || p.start > near.end) continue;
        final opening = p.start < end && p.openEnd > start;
        final closing = p.closeStart < end && p.end > start;
        if (opening && closing) continue;
        if (p.end <= start || p.start >= end) {
          kept.add((pair: p, open: p.openEnd, close: p.closeStart));
          continue;
        }
        final stays = _visible(i, p.openEnd, min(start, p.closeStart), !opening) +
            _visible(i, max(end, p.openEnd), p.closeStart, !closing) +
            (opening || closing ? '' : added);
        if (stays.trim().isEmpty) {
          gone
            ..add((p.start, p.openEnd))
            ..add((p.closeStart, p.end));
          continue;
        }
        staying.add((pair: p, opening: opening, closing: closing));
    }
    for (final (from, to) in gone) {
      change.cut(from, to);
    }
    // Markdown does not allow a space just inside a mark. These look for the
    // nearest letter, past spaces and marks that go.
    int before(int at, int limit) {
      var i = at;
      while (i > limit) {
        final mark = gone.where((g) => g.$1 < i && i <= g.$2).firstOrNull;
        if (mark == null && text[i - 1].trim().isNotEmpty) break;
        i = mark?.$1 ?? i - 1;
      }
      return i;
    }

    int following(int at, int limit) {
      var i = at;
      while (i < limit) {
        final mark = gone.where((g) => g.$1 <= i && i < g.$2).firstOrNull;
        if (mark == null && text[i].trim().isNotEmpty) break;
        i = mark?.$2 ?? i + 1;
      }
      return i;
    }

    for (final (:pair, :opening, :closing) in staying) {
      final first = opening || added.isEmpty && before(start, pair.openEnd) == pair.openEnd;
      final last = closing || added.isEmpty && following(end, pair.closeStart) == pair.closeStart;
      kept.add((
        pair: pair,
        open: first ? following(end, pair.closeStart) : pair.openEnd,
        close: last ? before(start, pair.openEnd) : pair.closeStart,
      ));
    }

    for (final (order, k) in kept.indexed) {
      final p = k.pair;
      var open = text.substring(p.start, p.openEnd);
      var close = text.substring(p.closeStart, p.end);
      switch (repair) {
        case _Repair.none:
          break;
        case _Repair.stars:
          // An address may have a `_`, and so may the name of a note.
          if (p.flags == Mark.link) break;
          // `_` does not work next to a letter, `*` does.
          open = open.replaceAll('_', '*');
          close = close.replaceAll('_', '*');
        case _Repair.merge:
          bool same(MarkPair other) => other.flags == p.flags && p.flags != Mark.link;
          if (kept.any((o) => same(o.pair) && o.open >= end && o.pair.start >= start && p.start < o.pair.start)) {
            close = '';
          }
          if (kept.any((o) => same(o.pair) && o.close <= start && o.pair.end <= end && p.start > o.pair.start)) {
            open = '';
          }
          if (close.isEmpty && open.isEmpty) break;
          // The one that opens decides how both are written.
          if (open.isEmpty) {
            final other = kept.firstWhere((o) => same(o.pair) && o.pair.start < p.start).pair;
            close = text.substring(other.closeStart, other.end);
          }
        case _Repair.plain || _Repair.bare:
          open = close = '';
      }
      if (open != text.substring(p.start, p.openEnd) || k.open != p.openEnd) {
        change
          ..cut(p.start, p.openEnd)
          ..open(k.open, open, order);
      }
      if (close != text.substring(p.closeStart, p.end) || k.close != p.closeStart) {
        change
          ..cut(p.closeStart, p.end)
          ..close(k.close, close, order);
      }
    }
    return change.apply();
  }

  String _visible(int line, int from, int to, bool wanted) {
    if (!wanted || from >= to) return '';
    final out = StringBuffer();
    for (final run in parsed[line].runs) {
      if (run.has(Mark.marker)) continue;
      final a = max(from, starts[line] + run.start), b = min(to, starts[line] + run.end);
      if (a < b) out.write(text.substring(a, b));
    }
    return out.toString();
  }

  static final _number = RegExp(r'\d+');

  TextEditingValue _enter(int offset, TextEditingValue after) {
    final at = settle(offset);
    final line = lineAt(at);
    final p = parsed[line];
    final start = starts[line], body = bodyOf(line), end = endOf(line);
    if (line == draft) {
      // That was the `|---|` of a new table, which starts with an empty row.
      return TextEditingValue(
        text: text.replaceRange(end, end, '\n${TableEdits._emptyRow(p.aligns!.length)}'),
        selection: TextSelection.collapsed(offset: end + 3),
      );
    }
    if (_opens(line)) {
      // Without an end, the rest of the note would turn into code.
      if (parsed.last.fenceAfter == null) return after;
      return (_Change(this)
            ..add(end, '\n', caret: true)
            ..add(end, '\n${p.fenceAfter}'))
          .apply();
    }
    if (p.kind == LineKind.code || p.kind == LineKind.fence || _isDrawn(line)) {
      return after;
    }
    final isList = switch (p.kind) {
      LineKind.bullet || LineKind.ordered || LineKind.task || LineKind.quote => true,
      _ => false,
    };
    if (isList && text.substring(body, end).trim().isEmpty) {
      // Enter on an empty item ends the list.
      return (_Change(this)
            ..caretAt(start)
            ..cut(start, end))
          .apply();
    }
    if (p.kind == LineKind.heading && at == body && body < end) {
      return (_Change(this)
            ..add(start, '\n')
            ..caretAt(at))
          .apply();
    }
    final open = [
      for (final pair in p.pairs)
        if (at > start + pair.start && at < start + pair.end) pair.shifted(start),
    ];
    if (!isList && open.isEmpty) return after;

    var prefix = '';
    if (isList) {
      prefix = text.substring(start, body);
      if (p.kind == LineKind.task) {
        prefix = '${prefix.trimRight().replaceFirst(RegExp(r'\[[xX]\]$'), '[ ]')} ';
      } else if (p.kind == LineKind.ordered) {
        prefix = prefix.replaceFirstMapped(_number, (m) => '${int.parse(m[0]!) + 1}');
      }
    }
    final left = text.substring(start, at), right = text.substring(at, end);
    final before = open.isEmpty ? 0 : left.length - left.trimRight().length;
    final behind = right.length - right.trimLeft().length;
    final change = _Change(this);
    for (final (order, pair) in open.indexed) {
      change
        ..close(at - before, text.substring(pair.closeStart, pair.end), order)
        ..open(at + behind, text.substring(pair.start, pair.openEnd), order);
    }
    change.add(at, '\n$prefix', caret: true);
    if (behind > 0) change.cut(at, at + behind);
    if (p.kind == LineKind.ordered) {
      // The items below count on.
      for (var i = line + 1; i < parsed.length; i++) {
        if (parsed[i].kind != LineKind.ordered || parsed[i].indent != p.indent) break;
        final number = _number.firstMatch(text.substring(starts[i], endOf(i)))!;
        change
          ..cut(starts[i] + number.start, starts[i] + number.end)
          ..add(starts[i] + number.end, '${int.parse(number[0]!) + 1}');
      }
    }
    return change.apply();
  }

  // ---------------------------------------------------------------- commands

  bool _takesNoMarks(int line) =>
      const [LineKind.code, LineKind.fence].contains(parsed[line].kind) || _isDrawn(line);

  /// Puts [pictures] on lines of their own: where the cursor is if it is at the start
  /// of a line, otherwise below. The cursor goes behind them, ready for more text.
  TextEditingValue addPictures(List<String> pictures, TextSelection selection) {
    var at = selection.isValid ? selection.end : text.length;
    var last = lineAt(at);
    // Inside a code block they would be code, so they go below it.
    while (last + 1 < parsed.length && parsed[last].fenceAfter != null) {
      last++;
    }
    final inTable = _isTable(last);
    if (inTable) last = _tableAround(last).$2;
    final p = parsed[last];
    if (at != starts[last] || inTable || p.kind == LineKind.code || p.kind == LineKind.fence) {
      at = endOf(last);
    }
    final before = at == 0 || text[at - 1] == '\n' ? '' : '\n';
    // A block that nobody closed goes on to the end of the note.
    final fence = p.fenceAfter == null ? '' : '\n${p.fenceAfter}\n';
    final hasNext = at < text.length && text[at] == '\n';
    final added = '${fence.isEmpty ? before : fence}${pictures.join('\n')}${hasNext ? '' : '\n'}';
    final caret = at + added.length + (hasNext ? 1 : 0);
    return TextEditingValue(
      text: text.replaceRange(at, at, added),
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  /// Ticks or clears the task on [line].
  TextEditingValue? toggleTask(int line, TextSelection selection) {
    if (parsed[line].kind != LineKind.task) return null;
    final box = text.indexOf('[', starts[line]) + 1;
    return TextEditingValue(
      text: text.replaceRange(box, box + 1, parsed[line].checked ? ' ' : 'x'),
      selection: selection,
    );
  }

  /// Makes the selected lines headings, list items or tasks. Lines that are
  /// already that become plain, and a heading first gets smaller, twice.
  TextEditingValue? toggleLines(LineKind kind, TextSelection selection) {
    if (!selection.isValid) return null;
    final first = lineAt(selection.start), last = lineAt(selection.end);
    final chosen = [
      for (var i = first; i <= last; i++)
        if (!_takesNoMarks(i) &&
            !_isTable(i) &&
            (first == last || text.substring(starts[i], endOf(i)).trim().isNotEmpty))
          i,
    ];
    if (chosen.isEmpty) return null;
    final String mark;
    if (kind == LineKind.heading) {
      final now = parsed[chosen.first];
      final level = now.kind == LineKind.heading ? now.level + 1 : 1;
      mark = level > 3 ? '' : '${'#' * level} ';
    } else if (chosen.every((i) => parsed[i].kind == kind)) {
      mark = '';
    } else {
      mark = kind == LineKind.task ? '- [ ] ' : '- ';
    }
    final change = _Change(this);
    for (final i in chosen) {
      final prefix = text.substring(starts[i], bodyOf(i));
      final keepsDepth = mark.startsWith('-') &&
          const [LineKind.bullet, LineKind.ordered, LineKind.task].contains(parsed[i].kind);
      final depth =
          keepsDepth ? prefix.substring(0, prefix.length - prefix.trimLeft().length) : '';
      change
        ..add(starts[i], depth + mark)
        ..cut(starts[i], bodyOf(i));
    }
    var result = change.apply(selecting: selection);
    final now = NoteLines.of(result.text);
    if (selection.isCollapsed) {
      // Typing goes on behind the mark, not in front of it.
      final body = now.bodyOf(first);
      if (result.selection.start < body) {
        result = result.copyWith(selection: TextSelection.collapsed(offset: body));
      }
    }
    // A line such as "- ```" must not turn the rest of the note into code.
    bool isCode(ParsedLine line) => line.kind == LineKind.code || line.kind == LineKind.fence;
    if (now.parsed.where(isCode).length != parsed.where(isCode).length) return null;
    return result;
  }

  /// The picture on the line of [offset], with its place in the text.
  ({int start, int end, PictureName name})? pictureAt(int offset) {
    final line = lineAt(offset);
    final name = parsed[line].picture;
    return name == null ? null : (start: starts[line], end: endOf(line), name: name);
  }

  /// The marks around [offset], as flags of [Mark].
  int marksAt(int offset) {
    final line = lineAt(offset);
    final at = offset - starts[line];
    var flags = 0;
    for (final pair in parsed[line].pairs) {
      if (at > pair.start && at < pair.end) flags |= pair.flags;
    }
    return flags;
  }

  /// What a person sees of [line].
  String visible(int line) => _visible(line, starts[line], endOf(line), true);

  /// The link or tag at [offset]: the text that shows it, and where it leads.
  Link? linkAt(int offset) {
    final line = lineAt(offset);
    final start = starts[line];
    final at = offset - start;
    for (final pair in parsed[line].pairs) {
      if (pair.flags != Mark.link || at < pair.start || at > pair.end) continue;
      if (pair.isNote) {
        return (
          start: start + pair.openEnd,
          end: start + pair.closeStart,
          address: pair.shifted(start).nameIn(text),
          kind: LinkKind.note,
        );
      }
      // Between `](` and `)`, without a title in quotes.
      final inside = text.substring(start + pair.closeStart + 2, start + pair.end - 1).trim();
      final address =
          inside.split(RegExp(r'\s')).first.replaceAll(RegExp('^<|>\$'), '');
      final note = noteAt(address);
      return (
        start: start + pair.openEnd,
        end: start + pair.closeStart,
        address: note ?? address,
        kind: note == null ? LinkKind.web : LinkKind.note,
      );
    }
    for (final run in parsed[line].runs) {
      if (!run.has(Mark.link | Mark.tag) || run.has(Mark.marker)) continue;
      if (at < run.start || at > run.end) continue;
      final isTag = run.has(Mark.tag);
      return (
        start: start + run.start,
        end: start + run.end,
        address: text.substring(start + run.start + (isTag ? 1 : 0), start + run.end),
        kind: isTag ? LinkKind.tag : LinkKind.web,
      );
    }
    return null;
  }

  /// Whether marks can be switched on for text that is about to be typed.
  bool canWriteAt(TextSelection selection) {
    if (!selection.isValid || !selection.isCollapsed) return false;
    final at = selection.start, line = lineAt(at);
    return !_takesNoMarks(line) && !_isRule(line) && at >= bodyOf(line);
  }

  /// Whether [offset] is just inside the end of text with exactly these marks.
  bool endsInside(int offset, int flags) {
    final line = lineAt(offset);
    return parsed[line]
        .pairs
        .any((pair) => pair.flags == flags && starts[line] + pair.closeStart == offset);
  }

  /// An edit at the cursor [at] while [flags] are switched on. Null if it cannot
  /// be written with them.
  ///
  /// Spaces at the end go behind the marks, because `**a **` is not bold, and
  /// come back in when more is typed.
  TextEditingValue? write(int flags, int at, TextEditingValue after) {
    final caret = after.selection.baseOffset;
    if (caret < 0 || !after.selection.isCollapsed) return null;
    if (cellAt(at) case final cell?) return _writeCell(flags, at, cell, after);
    final rest = after.text.substring(caret);
    if (text.length - rest.length != at || !text.startsWith(rest, at)) return null;
    var start = 0;
    final limit = min(at, caret);
    while (start < limit && text.codeUnitAt(start) == after.text.codeUnitAt(start)) {
      start++;
    }
    final added = after.text.substring(start, caret);
    if (added.contains('\n')) return null;
    final line = lineAt(at);
    if (at < bodyOf(line)) return null;

    var from = at;
    var written = added;
    MarkPair? pair;
    for (final p in parsed[line].pairs) {
      final own = p.shifted(starts[line]);
      if (own.flags != flags || own.openEnd > at) continue;
      if (own.closeStart == at ||
          own.end <= at && text.substring(own.end, at).trim().isEmpty) {
        pair = own;
      }
    }
    if (pair != null) {
      if (start < pair.openEnd) return null;
      from = pair.start;
      written = (start <= pair.end
              ? text.substring(pair.openEnd, min(start, pair.closeStart))
              : text.substring(pair.openEnd, pair.closeStart) + text.substring(pair.end, start)) +
          added;
    } else if (start != at) {
      return null;
    }
    final to = pair == null ? at : max(at, pair.end);

    final body = written.trim();
    final lead = written.substring(0, written.length - written.trimLeft().length);
    final tail = body.isEmpty ? '' : written.substring(written.trimRight().length);
    final marks = body.isEmpty ? '' : _marksFor(flags);
    final before = text.substring(starts[line], from) + lead;
    final now = '$before$marks$body$marks$tail${text.substring(to, endOf(line))}';
    if (body.isNotEmpty) {
      final parsedNow = _parse(now);
      final fits = parsedNow.pairs.any((p) =>
          p.flags == flags &&
          p.start == before.length &&
          p.closeStart == before.length + marks.length + body.length);
      final shown = [
        for (final run in parsedNow.runs)
          if (!run.has(Mark.marker)) now.substring(run.start, run.end),
      ].join();
      final wanted = _visible(line, starts[line], from, true) +
          written +
          _visible(line, to, endOf(line), true);
      if (!fits || shown != wanted) return null;
    }
    final result = text.replaceRange(starts[line], endOf(line), now);
    final inside = starts[line] + before.length + marks.length + body.length;
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(
          offset: tail.isEmpty ? inside : inside + marks.length + tail.length),
      // The keyboard may go on with its word if nothing else was changed.
      composing: result == after.text ? after.composing : TextRange.empty,
    );
  }

  static final _wordEnd = RegExp(r'[\s\p{Punctuation}]', unicode: true);

  static String _marksFor(int flags) =>
      (flags & Mark.bold != 0 ? '**' : '') + (flags & Mark.italic != 0 ? '*' : '');

  /// Makes the selection, or the word at the cursor, bold or italic, or plain
  /// again.
  TextEditingValue? toggleMark(int mark, TextSelection selection) {
    if (!selection.isValid) return null;
    final line = lineAt(selection.start);
    if (line != lineAt(selection.end)) return null;
    final p = parsed[line];
    if (_takesNoMarks(line) || _isRule(line)) return null;
    if (cellAt(selection.start) case final cell?) {
      if (cell != cellAt(selection.end)) return null;
      final base = starts[line] + cell.start;
      final result = NoteLines._cell(text.substring(base, starts[line] + cell.open)).toggleMark(
          mark,
          TextSelection(
              baseOffset: selection.baseOffset - base,
              extentOffset: selection.extentOffset - base));
      return result == null ? null : _putCell(line, p.cells.indexOf(cell), result);
    }
    final offset = starts[line];
    var a = max(selection.start, bodyOf(line)), b = max(selection.end, bodyOf(line));
    final pairs = [for (final pair in p.pairs) pair.shifted(offset)];

    for (final pair in pairs) {
      if (pair.flags & mark == 0 || pair.start > a || pair.end < b) continue;
      if (selection.isCollapsed && (a == pair.start || a == pair.end) && pair.start != a) continue;
      final other = _marksFor(pair.flags & ~mark);
      final change = _Change(this)
        ..cut(pair.start, pair.openEnd)
        ..cut(pair.closeStart, pair.end)
        ..add(pair.openEnd, other)
        ..add(pair.closeStart, other);
      return change.apply(selecting: selection);
    }
    if (selection.isCollapsed) {
      while (a > bodyOf(line) && !_wordEnd.hasMatch(text[a - 1])) {
        a--;
      }
      while (b < endOf(line) && !_wordEnd.hasMatch(text[b])) {
        b++;
      }
    }
    for (final pair in pairs) {
      // Marks may lie inside each other but must not cross.
      if (pair.start < b &&
          pair.end > a &&
          (pair.isNote || !(pair.openEnd <= a && pair.closeStart >= b))) {
        a = min(a, pair.start);
        b = max(b, pair.end);
      }
    }
    while (a < b && text[a].trim().isEmpty) {
      a++;
    }
    while (b > a && text[b - 1].trim().isEmpty) {
      b--;
    }
    if (a >= b) return null;
    final change = _Change(this)..add(a, _marksFor(mark));
    for (final pair in pairs) {
      if (pair.start < a || pair.end > b || pair.flags & mark == 0) continue;
      final other = _marksFor(pair.flags & ~mark);
      change
        ..cut(pair.start, pair.openEnd)
        ..add(pair.openEnd, other)
        ..cut(pair.closeStart, pair.end)
        ..add(pair.closeStart, other);
    }
    change.add(b, _marksFor(mark));
    final result = change.apply(selecting: selection);
    // Rather nothing than marks that show up as text.
    return _reveals(offset, offset, '', result.text) ? null : result;
  }
}

/// What to try when an edit would make hidden syntax show up, in this order.
enum _Repair { none, stars, merge, plain, bare }

/// Several cuts and additions to one text, all in places of the old text.
class _Change {
  _Change(this._lines);

  final NoteLines _lines;
  final _cuts = <(int, int)>[];
  final _adds = <({int at, int rank, int order, String text, bool caret})>[];

  void cut(int from, int to) {
    if (from < to) _cuts.add((from, to));
  }

  void _put(int at, int rank, int order, String text, {bool caret = false}) =>
      _adds.add((at: at, rank: rank, order: order, text: text, caret: caret));

  void add(int at, String text, {bool caret = false}) =>
      _put(at, 1, _adds.length, text, caret: caret);

  void caretAt(int at) => add(at, '', caret: true);

  /// Closing marks go before new text in the same place, the inner ones first.
  void close(int at, String mark, int order) => _put(at, 0, -order, mark);

  /// Opening marks go after it, the outer ones first.
  void open(int at, String mark, int order) => _put(at, 2, order, mark);

  TextEditingValue apply({TextSelection? selecting}) {
    _adds.sort((a, b) {
      final place = a.at.compareTo(b.at);
      if (place != 0) return place;
      final rank = a.rank.compareTo(b.rank);
      return rank != 0 ? rank : a.order.compareTo(b.order);
    });
    _cuts.sort((a, b) => a.$1.compareTo(b.$1));
    final text = _lines.text;
    final out = StringBuffer();
    var caret = 0;
    var next = 0;
    var from = 0;
    var to = 0;

    void copy(int until) {
      var at = from;
      while (at < until) {
        while (next < _cuts.length && _cuts[next].$2 <= at) {
          next++;
        }
        if (next < _cuts.length && _cuts[next].$1 <= at) {
          at = min(until, _cuts[next].$2);
          continue;
        }
        final stop = next < _cuts.length ? min(until, _cuts[next].$1) : until;
        out.write(text.substring(at, stop));
        at = stop;
      }
      from = until;
    }

    for (final add in _adds) {
      copy(add.at);
      out.write(add.text);
      if (add.caret) caret = out.length;
    }
    copy(text.length);
    final result = out.toString();
    if (selecting == null) {
      return TextEditingValue(text: result, selection: TextSelection.collapsed(offset: caret));
    }

    int moved(int offset, {required bool after}) {
      var at = offset;
      var last = 0;
      for (final (a, b) in _cuts) {
        final begin = max(a, last);
        if (begin < offset && b > begin) at -= min(b, offset) - begin;
        last = max(last, b);
      }
      for (final add in _adds) {
        if (add.at < offset || add.at == offset && after) at += add.text.length;
      }
      return at;
    }

    to = moved(selecting.end, after: !selecting.isCollapsed);
    final start = moved(selecting.start, after: false);
    return TextEditingValue(
      text: result,
      selection: selecting.isCollapsed
          ? TextSelection.collapsed(offset: start)
          : TextSelection(baseOffset: start, extentOffset: to),
    );
  }
}
