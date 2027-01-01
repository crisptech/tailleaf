part of 'note_lines.dart';

/// Editing tables while the `|` and the `|---|` are hidden.
///
/// The text of a cell is edited as if it were a note of one line, and then put
/// back. Whatever is typed, pasted or deleted, a line of a table keeps its cells,
/// and only the lines that were edited change. So two devices can work on
/// different rows at once.
extension TableEdits on NoteLines {
  // ------------------------------------------------------------------ places

  bool _isRule(int line) => parsed[line].kind == LineKind.tableRule;

  /// The first and the last line of the table around [line].
  (int, int) _tableAround(int line) {
    var first = line, last = line;
    while (parsed[first].kind != LineKind.tableHead) {
      first--;
    }
    while (last + 1 < parsed.length &&
        _isTable(last + 1) &&
        parsed[last + 1].kind != LineKind.tableHead) {
      last++;
    }
    return (first, last);
  }

  int _startOf(int line, int cell) => starts[line] + parsed[line].cells[cell].start;
  int _endOfCell(int line, int cell) => starts[line] + parsed[line].cells[cell].end;
  int _lastCellEnd(int line) => _endOfCell(line, parsed[line].cells.length - 1);

  String _cellText(int line, int cell) =>
      text.substring(_startOf(line, cell), _endOfCell(line, cell));

  bool _isEmptyRow(int line) =>
      parsed[line].cells.every((cell) => cell.start == cell.end);

  /// The next line of text below [line], or above it.
  int _nextRow(int line, int step) => _isRule(line + step) ? line + 2 * step : line + step;

  TextEditingValue _caret(int offset) =>
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: offset));

  static String _written(Iterable<String> cells) => '| ${cells.join(' | ')} |';

  static String _emptyRow(int columns) => _written(List.filled(columns, ''));

  // ------------------------------------------------------------------- edits

  /// What replacing [start] to [end] with [added] means if a table is involved,
  /// otherwise null.
  TextEditingValue? _editTable(
      int start, int end, String added, bool backwards, TextEditingValue after) {
    final first = lineAt(start), last = lineAt(end);
    var involved = false;
    for (var i = first; i <= last && !involved; i++) {
      involved = _isTable(i);
    }
    if (!involved) return null;

    if (first == last && _isTable(first) && !_isRule(first)) {
      final cell = parsed[first].cells.indexOf(cellAt(start)!);
      final Cell(start: from, :open) = parsed[first].cells[cell];
      if (start >= starts[first] + from && end <= starts[first] + open) {
        if (start == end && added == '\n') return _enterCell(first, cell, start);
        return _editCell(first, cell, start, end, added, backwards, after);
      }
    }
    if (added.isEmpty && !_hasText(start, end)) return _deleteNothing(start, end, backwards);
    return _editRows(start, end, added);
  }

  /// Whether a person sees any of the text from [start] to [end].
  bool _hasText(int start, int end) {
    final first = lineAt(start), last = lineAt(end);
    if (last > first + 1) return true;
    for (var i = first; i <= last; i++) {
      if (_isRule(i)) continue;
      if (_isPicture(i) || parsed[i].kind == LineKind.fence || parsed[i].kind == LineKind.rule) {
        if (max(start, starts[i]) < min(end, endOf(i))) return true;
      }
      if (_visible(i, max(start, starts[i]), min(end, endOf(i)), true).isNotEmpty) return true;
    }
    return false;
  }

  /// One press of Backspace or Delete where there is only something hidden.
  TextEditingValue _deleteNothing(int start, int end, bool backwards) {
    final line = lineAt(backwards ? end : start);
    if (_isTable(line) && backwards) {
      final cell = parsed[line].cells.indexOf(cellAt(end)!);
      if (parsed[line].kind == LineKind.tableRow && _isEmptyRow(line)) return _removeLine(line);
      if (cell > 0) return _caret(_endOfCell(line, cell - 1));
      if (line == 0) return _caret(_startOf(line, 0));
      final above = _nextRow(line, -1);
      if (_isEmptyText(above)) return _withoutLine(above, settle(end));
      return _caret(settle(endOf(above)));
    }
    if (_isTable(line)) {
      final below = line + 1;
      if (cellAt(start) == parsed[line].cells.last &&
          below < parsed.length &&
          _isEmptyText(below)) {
        return _withoutLine(below, start);
      }
      return _caret(start);
    }
    // An empty line beside a table can go. Joining text to it cannot.
    if (_isEmptyText(line)) {
      return _withoutLine(line, backwards ? settle(starts[line] - 1) : starts[line]);
    }
    return _caret(backwards ? settle(starts[line] - 1) : start);
  }

  bool _isEmptyText(int line) =>
      parsed[line].kind == LineKind.text && starts[line] == endOf(line);

  /// The text without [line]. [caret] is a place in the text as it is.
  TextEditingValue _withoutLine(int line, int caret) {
    final isLast = line + 1 == starts.length;
    final from = isLast ? max(0, starts[line] - 1) : starts[line];
    final to = isLast ? text.length : starts[line + 1];
    return TextEditingValue(
      text: text.replaceRange(from, to, ''),
      selection: TextSelection.collapsed(offset: caret >= to ? caret - to + from : min(caret, from)),
    );
  }

  /// Removes a row. The cursor goes to the end of the one above it.
  TextEditingValue _removeLine(int line) =>
      _withoutLine(line, _lastCellEnd(_nextRow(line, -1)));

  /// [added] as it can stand in a cell behind [before].
  static String _forCell(String added, String before) {
    final out = StringBuffer();
    var slashes = before.length - before.replaceFirst(RegExp(r'\\+$'), '').length;
    for (final unit in added.replaceAll(RegExp(r'[ \t]*\n[ \t\n]*'), ' ').codeUnits) {
      if (unit == 0x7C && slashes.isEven) out.write(r'\');
      slashes = unit == 0x5C ? slashes + 1 : 0;
      out.writeCharCode(unit);
    }
    return out.toString();
  }

  TextEditingValue _editCell(int line, int cell, int start, int end, String added, bool backwards,
      TextEditingValue after) {
    final Cell(start: from, :open) = parsed[line].cells[cell];
    final base = starts[line] + from;
    final content = text.substring(base, starts[line] + open);
    var a = start - base;
    final b = end - base;
    // The `\` in front of a `|` goes with it.
    if (a > 0 && a < b && content[a - 1] == r'\' && _touchesHidden(start - 1, start)) a--;
    final now = _forCell(added, content.substring(0, a));
    final mini = NoteLines._cell(content);
    final result = mini.edit(
      TextSelection.collapsed(offset: backwards ? b : a),
      TextEditingValue(
        text: content.replaceRange(a, b, now),
        selection: TextSelection.collapsed(offset: a + now.length),
      ),
    );
    final done = _putCell(line, cell, result);
    // The keyboard may go on with its word if nothing else was changed.
    return done.text == after.text && done.selection == after.selection ? after : done;
  }

  /// [write] for the cell that the cursor [at] is in.
  TextEditingValue? _writeCell(int flags, int at, Cell cell, TextEditingValue after) {
    final line = lineAt(at);
    final from = starts[line] + cell.start, to = starts[line] + cell.open;
    final rest = text.length - to;
    final caret = after.selection.baseOffset;
    if (after.text.length < from + rest ||
        caret < from ||
        caret > after.text.length - rest ||
        !after.text.startsWith(text.substring(0, from)) ||
        !after.text.endsWith(text.substring(to))) {
      return null;
    }
    final content = after.text.substring(from, after.text.length - rest);
    if (content.contains('|') && !text.substring(from, to).contains('|')) return null;
    final result = NoteLines._cell(text.substring(from, to)).write(
      flags,
      at - from,
      TextEditingValue(
        text: content,
        selection: TextSelection.collapsed(offset: caret - from),
      ),
    );
    if (result == null) return null;
    final done = _putCell(line, parsed[line].cells.indexOf(cell), result);
    return done.text == after.text && done.selection == after.selection ? after : done;
  }

  /// The text with [value] in a cell, and its selection.
  TextEditingValue _putCell(int line, int cell, TextEditingValue value) {
    final p = parsed[line];
    final Cell(:from, :start, :open, :to) = p.cells[cell];
    final old = text.substring(starts[line], endOf(line));
    final lead = value.text.length - value.text.trimLeft().length;
    var content = value.text.trim();
    // One space at the end stays, because more may follow.
    if (content.isNotEmpty && value.text.trimRight().length < value.text.length) content += ' ';

    String? fitting(String line) {
      if (!parseLine(line).hasBar) return null;
      final cells = tableCells(line);
      if (cells.length != p.cells.length) return null;
      final now = cells[cell];
      // With the space at its end, if there is one.
      return line.substring(now.start, now.open).startsWith(content) &&
              line.substring(now.start, now.end) == content.trim()
          ? line
          : null;
    }

    final next = fitting(old.replaceRange(start, open, content)) ??
        fitting(old.replaceRange(from, to, ' $content ')) ??
        fitting(_written([
          for (var i = 0; i < p.cells.length; i++) i == cell ? content : _cellText(line, i),
        ]));
    // Nothing that was typed comes this far.
    if (next == null) return _caret(starts[line] + start);
    final now = tableCells(next)[cell];
    int place(int offset) =>
        starts[line] + min(now.start + max(0, offset - lead), now.open);
    return TextEditingValue(
      text: text.replaceRange(starts[line], endOf(line), next),
      selection: TextSelection(
        baseOffset: place(value.selection.baseOffset),
        extentOffset: place(value.selection.extentOffset),
      ),
    );
  }

  TextEditingValue _enterCell(int line, int cell, int at) {
    final (first, last) = _tableAround(line);
    if (line == 0 && cell == 0 && at == _startOf(0, 0) && !_isEmptyRow(0)) {
      // The only way to write something above a table that begins the note.
      return TextEditingValue(text: '\n$text', selection: const TextSelection.collapsed(offset: 0));
    }
    final isLast = line == last || line == first && last == first + 1;
    if (!isLast) {
      final below = _nextRow(line, 1);
      return _caret(_endOfCell(below, min(cell, parsed[below].cells.length - 1)));
    }
    if (line == first || !_isEmptyRow(line)) return _addRow(line);
    // Enter in an empty row at the end leaves the table. The empty line between
    // keeps other programs from taking what follows for another row.
    final from = starts[line], to = endOf(line);
    final hasGap = line + 1 < parsed.length && _isEmptyText(line + 1);
    return TextEditingValue(
      text: text.replaceRange(from, to, hasGap ? '' : '\n'),
      selection: TextSelection.collapsed(offset: from + 1),
    );
  }

  /// A new row below [line], with the cursor in it.
  TextEditingValue _addRow(int line) {
    // Nothing comes between the head and its `|---|`.
    final after = parsed[line].kind == LineKind.tableHead ? line + 1 : line;
    final columns = max(parsed[line].aligns!.length, 1);
    final at = endOf(after);
    return TextEditingValue(
      text: text.replaceRange(at, at, '\n${_emptyRow(columns)}'),
      selection: TextSelection.collapsed(offset: at + 3),
    );
  }

  /// An edit of more than one cell, or of a table and the text beside it.
  TextEditingValue _editRows(int start, int end, String added) {
    final first = lineAt(start), last = lineAt(end);
    bool isWhole(int line) =>
        (line > first || start <= (_isRule(line) ? starts[line] : _startOf(line, 0))) &&
        (line < last || end >= (_isRule(line) ? endOf(line) : _lastCellEnd(line)));
    // Tables that go as a whole.
    final gone = <int>{};
    for (var i = first; i <= last; i++) {
      if (!_isTable(i)) continue;
      final (head, tail) = _tableAround(i);
      if (head >= first && tail <= last && isWhole(head) && isWhole(tail)) {
        gone.addAll([for (var k = head; k <= tail; k++) k]);
      }
      i = tail;
    }
    if ([for (var i = first; i <= last; i++) i].every((i) => !_isTable(i) || gone.contains(i))) {
      // What is left is text, and is joined like text.
      final from = _isTable(first) ? starts[first] : start;
      return _replace(from, _isTable(last) ? endOf(last) : end, added);
    }

    final out = <String>[];
    var caret = 0;
    var placed = false;
    // Where the next line of [out] begins.
    var length = starts[first];
    void put(String line) {
      out.add(line);
      length += line.length + 1;
    }

    for (var i = first; i <= last; i++) {
      final line = text.substring(starts[i], endOf(i));
      final a = max(0, start - starts[i]), b = min(line.length, end - starts[i]);
      if (gone.contains(i)) {
        if (i == first) {
          caret = length + added.length;
          placed = true;
          put(added);
        }
        continue;
      }
      if (!_isTable(i)) {
        // A fence that belongs to another one outside has to stay.
        if (parsed[i].kind == LineKind.fence) {
          final other = _partner(i);
          if (other != null && (other < first || other > last)) {
            if (i == first) (caret, placed) = (length + line.length, true);
            put(line);
            continue;
          }
        }
        if (i != first && i != last) continue;
        final rest = a >= b ? line : NoteLines.of(line)._replace(a, b, '').text;
        if (i == first) {
          final at = min(a, rest.length);
          caret = length + at + added.length;
          placed = true;
          put(rest.replaceRange(at, at, added));
        } else {
          put(rest);
        }
        continue;
      }
      if (_isRule(i)) {
        put(line);
        continue;
      }
      if (parsed[i].kind == LineKind.tableRow &&
          first != last &&
          isWhole(i) &&
          (i != first || added.isEmpty)) {
        if (i == first) {
          final above = _nextRow(i, -1);
          (caret, placed) = (_lastCellEnd(above), true);
        }
        continue;
      }
      // What was selected in each cell goes, and what was typed is in the first one.
      var now = NoteLines._rowOf(line, parsed[i]);
      final cells = parsed[i].cells;
      for (var k = cells.length - 1; k >= 0; k--) {
        final Cell(start: from, end: to) = cells[k];
        final isFirst = i == first && k == max(0, cells.lastIndexWhere((c) => c.start <= a));
        final x = a.clamp(from, to), y = b.clamp(from, to);
        if (x >= y && !isFirst) continue;
        final mini = NoteLines._cell(line.substring(from, to));
        var value = x < y
            ? mini._replace(x - from, y - from, '')
            : mini._caret(x - from);
        if (isFirst && added.isNotEmpty) {
          final at = value.selection.start;
          final typed = _forCell(added, value.text.substring(0, at));
          value = NoteLines._cell(value.text)._replace(at, at, typed);
        }
        final result = now._putCell(0, k, value);
        now = NoteLines._rowOf(result.text, parsed[i]);
        if (isFirst) (caret, placed) = (length + result.selection.start, true);
      }
      put(now.text);
    }
    if (!placed) caret = starts[first];
    // Rows that leave nothing behind leave no empty line either.
    final result = text.replaceRange(
        out.isEmpty ? starts[first] - 1 : starts[first], endOf(last), out.join('\n'));
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: caret.clamp(0, result.length)),
    );
  }

  // ---------------------------------------------------------------- commands

  /// Whether the cursor is in a table.
  bool isInTable(TextSelection selection) =>
      selection.isValid && _isTable(lineAt(selection.extentOffset));

  /// An empty table of two columns where the cursor is, on lines of its own.
  TextEditingValue addTable(TextSelection selection) {
    final place = addPictures(const [''], selection);
    // [addPictures] has found a free line for it.
    final at = place.selection.start - 1;
    final now = NoteLines.of(place.text);
    final line = now.lineAt(at);
    bool isText(int i) => i >= 0 && i < now.parsed.length && !now._isEmptyText(i);
    // Other programs take a line of text right above or below for part of it.
    final above = isText(line - 1) ? '\n' : '';
    final below = isText(line + 1) ? '\n' : '';
    final table = '${_emptyRow(2)}\n|---|---|\n${_emptyRow(2)}';
    return TextEditingValue(
      text: place.text.replaceRange(at, at, '$above$table$below'),
      selection: TextSelection.collapsed(offset: at + above.length + 2),
    );
  }

  /// The place to go to from the cell at [offset], [step] cells on. Goes to the end
  /// of what is written there, and adds a row behind the last cell.
  TextEditingValue? moveCell(int offset, int step) {
    final line = lineAt(offset);
    final cell = cellAt(offset);
    if (cell == null) return null;
    final p = parsed[line];
    final next = p.cells.indexOf(cell) + step;
    if (next >= 0 && next < p.cells.length) return _caret(_endOfCell(line, next));
    final (first, last) = _tableAround(line);
    if (step < 0) {
      if (line == first) return _caret(settle(offset));
      return _caret(_lastCellEnd(_nextRow(line, -1)));
    }
    if (next < p.aligns!.length) {
      // This row was written with fewer cells than the table has.
      final row = _written([for (var i = 0; i < next; i++) _cellText(line, i), '']);
      return TextEditingValue(
        text: text.replaceRange(starts[line], endOf(line), row),
        selection: TextSelection.collapsed(offset: starts[line] + tableCells(row)[next].start),
      );
    }
    if (line == last || line == first && last == first + 1) return _addRow(line);
    return _caret(_endOfCell(_nextRow(line, 1), 0));
  }

  TextEditingValue? addRow(TextSelection selection) {
    final line = lineAt(selection.extentOffset);
    return _isTable(line) ? _addRow(_isRule(line) ? line - 1 : line) : null;
  }

  /// The row with the cursor, or null for the first one, which a table needs.
  TextEditingValue? removeRow(TextSelection selection) {
    final line = lineAt(selection.extentOffset);
    return parsed[line].kind == LineKind.tableRow ? _removeLine(line) : null;
  }

  TextEditingValue? removeTable(TextSelection selection) {
    final line = lineAt(selection.extentOffset);
    if (!_isTable(line)) return null;
    final (first, last) = _tableAround(line);
    return TextEditingValue(
      text: text.replaceRange(starts[first], endOf(last), ''),
      selection: TextSelection.collapsed(offset: starts[first]),
    );
  }

  /// An empty column to the right of the cursor.
  TextEditingValue? addColumn(TextSelection selection) =>
      _eachRow(selection, (cells, column, isRule) {
        while (cells.length <= column) {
          cells.add(isRule ? '---' : '');
        }
        cells.insert(column + 1, isRule ? '---' : '');
      }, 1);

  /// Removes the column with the cursor. Null if it is the only one.
  TextEditingValue? removeColumn(TextSelection selection) {
    final line = lineAt(selection.extentOffset);
    if (!_isTable(line) || parsed[line].aligns!.length < 2) return null;
    return _eachRow(selection, (cells, column, _) {
      if (column < cells.length) cells.removeAt(column);
      if (cells.isEmpty) cells.add('');
    }, 0);
  }

  /// Writes all lines of the table again. The cursor goes [step] columns on.
  TextEditingValue? _eachRow(TextSelection selection,
      void Function(List<String> cells, int column, bool isRule) change, int step) {
    final at = selection.extentOffset;
    final cell = cellAt(at);
    if (cell == null) return null;
    final line = lineAt(at);
    final column = parsed[line].cells.indexOf(cell);
    final (first, last) = _tableAround(line);
    final rows = <String>[];
    var caret = starts[first];
    for (var i = first; i <= last; i++) {
      final old = text.substring(starts[i], endOf(i));
      final cells = [for (final c in tableCells(old)) old.substring(c.start, c.end)];
      change(cells, column, _isRule(i));
      final row = _written(cells);
      if (i == line) {
        final now = tableCells(row);
        caret += now[min(column + step, now.length - 1)].end;
      } else if (i < line) {
        caret += row.length + 1;
      }
      rows.add(row);
    }
    return TextEditingValue(
      text: text.replaceRange(starts[first], endOf(last), rows.join('\n')),
      selection: TextSelection.collapsed(offset: caret),
    );
  }
}
