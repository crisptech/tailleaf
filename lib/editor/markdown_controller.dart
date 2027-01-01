import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'line_look.dart';
import 'markdown_parser.dart';
import 'note_lines.dart';
import 'picture_cache.dart';

/// Colours and sizes for Markdown shown in the editor.
@immutable
class MarkdownStyles extends ThemeExtension<MarkdownStyles> {
  const MarkdownStyles({
    required this.marker,
    required this.accent,
    required this.onAccent,
    required this.quote,
    required this.line,
    required this.codeBackground,
    this.codeFamily = 'monospace',
    this.codeFallback = const ['Consolas', 'Roboto Mono'],
  });

  final Color marker;
  final Color accent;

  /// The tick in a finished task.
  final Color onAccent;
  final Color quote;

  /// Quote bars and rules.
  final Color line;
  final Color codeBackground;
  final String codeFamily;
  final List<String> codeFallback;

  static const headingScale = [1.75, 1.45, 1.25, 1.12, 1.0, 1.0];

  TextStyle lineStyle(TextStyle base, ParsedLine line) => switch (line.kind) {
        LineKind.heading => base.copyWith(
            fontSize: (base.fontSize ?? 16) * headingScale[line.level - 1],
            fontWeight: FontWeight.w700,
            height: 1.35,
          ),
        LineKind.quote => base.copyWith(color: quote),
        LineKind.fence => base.copyWith(color: marker),
        // No background: it would end where each line ends, with a ragged edge.
        LineKind.code => base.copyWith(
            fontFamily: codeFamily,
            fontFamilyFallback: codeFallback,
          ),
        LineKind.task when line.checked => base.copyWith(
            color: quote,
            decoration: TextDecoration.lineThrough,
          ),
        _ => base,
      };

  /// [boxed] is for syntax that stays visible. Otherwise the painter draws the
  /// box behind code, with round corners.
  TextStyle run(TextStyle line, MarkRun run, {required bool boxed}) {
    var style = line;
    if (run.has(Mark.code)) {
      style = style.copyWith(
        fontFamily: codeFamily,
        fontFamilyFallback: codeFallback,
        backgroundColor: boxed ? codeBackground : null,
      );
    }
    if (run.has(Mark.bold)) style = style.copyWith(fontWeight: FontWeight.w700);
    if (run.has(Mark.italic)) {
      style = style.copyWith(fontStyle: FontStyle.italic);
    }
    if (run.has(Mark.strike)) {
      style = style.copyWith(decoration: TextDecoration.lineThrough);
    }
    if (run.has(Mark.link)) {
      style = style.copyWith(
        color: accent,
        decoration: TextDecoration.underline,
        decorationColor: accent,
      );
    }
    if (run.has(Mark.marker)) {
      style = style.copyWith(color: marker, decoration: TextDecoration.none);
    }
    return style;
  }

  @override
  MarkdownStyles copyWith({
    Color? marker,
    Color? accent,
    Color? onAccent,
    Color? quote,
    Color? line,
    Color? codeBackground,
  }) =>
      MarkdownStyles(
        marker: marker ?? this.marker,
        accent: accent ?? this.accent,
        onAccent: onAccent ?? this.onAccent,
        quote: quote ?? this.quote,
        line: line ?? this.line,
        codeBackground: codeBackground ?? this.codeBackground,
        codeFamily: codeFamily,
        codeFallback: codeFallback,
      );

  @override
  MarkdownStyles lerp(MarkdownStyles? other, double t) => other == null
      ? this
      : MarkdownStyles(
          marker: Color.lerp(marker, other.marker, t)!,
          accent: Color.lerp(accent, other.accent, t)!,
          onAccent: Color.lerp(onAccent, other.onAccent, t)!,
          quote: Color.lerp(quote, other.quote, t)!,
          line: Color.lerp(line, other.line, t)!,
          codeBackground: Color.lerp(codeBackground, other.codeBackground, t)!,
          codeFamily: codeFamily,
          codeFallback: codeFallback,
        );
}

typedef _Key = (String line, String? fence);

/// Shows Markdown styled while it is typed.
///
/// With [showMarks] the text looks as it is stored, with its syntax dimmed.
/// Without, the syntax is there but takes no room, and the cursor, typing and
/// deleting work as if it were not. The stored text is plain Markdown either way.
class MarkdownController extends TextEditingController {
  MarkdownController({super.text, this._showMarks = false, this.pictures});

  /// Where the pictures of the note come from.
  final PictureCache? pictures;

  var _parsed = <_Key, ParsedLine>{};
  var _spans = <_Key, TextSpan>{};
  NoteLines? _lines;
  MarkdownStyles? _styles;
  TextStyle? _base;

  /// The direction of the arrow key being handled, or 0.
  int step = 0;

  /// True while undo or redo puts back an earlier text, which is not an edit.
  bool restoring = false;

  bool _showMarks;
  bool get showMarks => _showMarks;
  set showMarks(bool value) {
    if (value == _showMarks) return;
    _showMarks = value;
    _spans = {};
    if (!value) super.value = _settled(this.value);
    notifyListeners();
  }

  NoteLines get lines => _linesOf(text);

  NoteLines _linesOf(String text) {
    final known = _lines;
    if (known != null && (identical(known.text, text) || known.text == text)) return known;
    final starts = <int>[];
    final parsed = <ParsedLine>[];
    final next = <_Key, ParsedLine>{};
    String? fence;
    var start = 0;
    while (true) {
      final newline = text.indexOf('\n', start);
      final key = (text.substring(start, newline < 0 ? text.length : newline), fence);
      final line = next[key] ??= _parsed[key] ?? parseLine(key.$1, fence);
      starts.add(start);
      parsed.add(line);
      fence = line.fenceAfter;
      if (newline < 0) break;
      start = newline + 1;
    }
    _parsed = next;
    return _lines = NoteLines(text, starts, parsed);
  }

  // ----------------------------------------------------------------- editing

  /// Marks switched on for the text that is typed next.
  int _writing = 0;

  /// What [edited] made of the last key, which is the only change that keeps
  /// [_writing] on.
  TextEditingValue? _written;

  @override
  set value(TextEditingValue newValue) {
    if (_writing != 0) {
      final same = newValue.text == text && newValue.selection == selection;
      final own = newValue.text == _written?.text && newValue.selection == _written?.selection;
      if (!same && !own) _writing = 0;
    }
    super.value = _settled(newValue);
  }

  /// Moves the cursor out of hidden syntax.
  TextEditingValue _settled(TextEditingValue next) {
    final selection = next.selection;
    if (_showMarks || !selection.isValid || selection.end > next.text.length) return next;
    final lines = _linesOf(next.text);
    if (_writing != 0 &&
        selection.isCollapsed &&
        lines.endsInside(selection.extentOffset, _writing)) {
      return next;
    }
    final old = value.selection;
    final moving = step != 0 && old.isValid && next.text == text;
    final extent = moving && old.extentOffset != selection.extentOffset
        ? lines.settleStep(old.extentOffset, selection.extentOffset, step)
        : lines.settle(selection.extentOffset);
    final base = selection.isCollapsed ? extent : lines.settle(selection.baseOffset);
    if (extent == selection.extentOffset && base == selection.baseOffset) return next;
    return next.copyWith(
      selection: selection.copyWith(baseOffset: base, extentOffset: extent),
    );
  }

  /// For the editor, which passes every change made by a person through here.
  TextEditingValue edited(TextEditingValue before, TextEditingValue after) {
    if (_showMarks || restoring || before.text == after.text) return after;
    final lines = _linesOf(before.text);
    if (_writing != 0 && before.selection.isCollapsed) {
      final at = before.selection.extentOffset;
      final next = lines.write(_writing, at, after);
      if (next != null) return _written = next;
      _writing = 0;
      // The cursor may be just inside the marks, where it is only allowed while
      // they are on. What was typed belongs behind them.
      final outside = lines.settle(at);
      final added = after.text.length - before.text.length;
      if (outside != at &&
          added > 0 &&
          after.text.startsWith(before.text.substring(0, at)) &&
          after.text.endsWith(before.text.substring(at))) {
        return lines.edit(
          TextSelection.collapsed(offset: outside),
          TextEditingValue(
            text: before.text
                .replaceRange(outside, outside, after.text.substring(at, at + added)),
            selection: TextSelection.collapsed(offset: outside + added),
          ),
        );
      }
    }
    return lines.edit(before.selection, after);
  }

  /// Makes the selection or the word at the cursor bold or italic. With neither,
  /// it switches the mark on or off for what is typed next.
  void toggleMark(int mark) {
    final next = _writing == 0 ? lines.toggleMark(mark, selection) : null;
    if (next != null) {
      value = next;
    } else if (lines.canWriteAt(selection)) {
      if (_showMarks) {
        final marks = mark == Mark.bold ? '**' : '*';
        final at = selection.start;
        value = TextEditingValue(
          text: text.replaceRange(at, at, marks + marks),
          selection: TextSelection.collapsed(offset: at + marks.length),
        );
        return;
      }
      _writing ^= mark;
      super.value = _settled(value);
      notifyListeners();
    }
  }

  /// Makes the selected lines headings, list items or tasks, or plain again.
  void toggleLines(LineKind kind) {
    final next = lines.toggleLines(kind, selection);
    if (next != null) value = next;
  }

  /// Whether what is typed next gets [mark].
  bool marks(int mark) =>
      (_writing != 0
          ? _writing
          : selection.isValid
              ? lines.marksAt(selection.extentOffset)
              : 0) &
          mark !=
      0;

  /// What the line with the cursor is.
  LineKind get lineKind =>
      selection.isValid ? lines.parsed[lines.lineAt(selection.extentOffset)].kind : LineKind.text;

  /// Puts pictures at the cursor, each on its own line. [markdown] shows one each.
  void addPictures(List<String> markdown) {
    if (markdown.isEmpty) return;
    value = lines.addPictures(markdown, selection);
    onReveal?.call();
  }

  /// Set by the editor: brings the cursor into view after a change that nobody typed.
  VoidCallback? onReveal;

  void toggleTask(int line) {
    final next = lines.toggleTask(line, selection);
    if (next != null) value = next;
  }

  // ----------------------------------------------------------------- showing

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = style ?? const TextStyle();
    final styles = Theme.of(context).extension<MarkdownStyles>()!;
    if (styles != _styles || base != _base) {
      _spans = {};
      _styles = styles;
      _base = base;
    }

    final composing = withComposing && value.isComposingRangeValid
        ? value.composing
        : TextRange.empty;
    final text = this.text;
    final lines = _linesOf(text);
    final next = <_Key, TextSpan>{};
    final children = <InlineSpan>[];
    String? fence;
    for (var i = 0; i < lines.starts.length; i++) {
      final start = lines.starts[i];
      final end = lines.endOf(i);
      final last = i == lines.starts.length - 1;
      final parsed = lines.parsed[i];
      // With its break, so the last line never shares a span with another.
      final key = (text.substring(start, last ? end : end + 1), fence);
      final span = next[key] ??= _spans[key] ?? _build(key.$1, parsed, styles, base);
      final isComposing = composing.isValid &&
          !composing.isCollapsed &&
          composing.start < end &&
          composing.end > start;
      children.add(isComposing
          ? _underline(span, composing.start - start, composing.end - start)
          : span);
      fence = parsed.fenceAfter;
    }
    _spans = next;
    return TextSpan(style: base, children: children);
  }

  TextSpan _build(String line, ParsedLine parsed, MarkdownStyles styles, TextStyle base) {
    final hasBreak = line.endsWith('\n');
    final body = hasBreak ? line.substring(0, line.length - 1) : line;
    final style = styles.lineStyle(base, parsed);
    if (!_showMarks) return _finished(body, hasBreak, parsed, styles, base, style);
    return TextSpan(
      style: style,
      children: [
        for (final run in parsed.runs)
          TextSpan(
            text: body.substring(run.start, run.end),
            style: parsed.kind == LineKind.code ? style : styles.run(style, run, boxed: true),
          ),
        if (hasBreak) const TextSpan(text: '\n'),
      ],
    );
  }

  static final _digits = RegExp(r'\d+[.)]');

  /// The line as it is meant to look.
  TextSpan _finished(
    String body,
    bool hasBreak,
    ParsedLine parsed,
    MarkdownStyles styles,
    TextStyle base,
    TextStyle style,
  ) {
    final kind = parsed.kind;
    final size = base.fontSize ?? 16;
    // Hidden characters are tiny, and only this way of sharing out the height of
    // a line gives the same baseline for every font size.
    style = style.copyWith(leadingDistribution: TextLeadingDistribution.proportional);
    if (kind == LineKind.fence) {
      // The lines around code are its padding. What is written on the first
      // one, usually a language, stays readable.
      final label = body.substring(parsed.prefix).trim().isNotEmpty;
      style = style.copyWith(fontSize: size * (label ? 0.8 : 0.5));
    }
    final deep = parsed.indent.clamp(0, 8);
    return LineSpan(
      style: style,
      look: LineLook(
        fontSize: size,
        indent: switch (kind) {
          LineKind.bullet || LineKind.ordered || LineKind.task => 1.7 * (deep + 1),
          LineKind.quote => 1.1 * parsed.level,
          LineKind.code || LineKind.fence => 0.9,
          _ => 0,
        },
        bullet: kind == LineKind.bullet ? deep + 1 : 0,
        number: kind == LineKind.ordered ? _digits.firstMatch(body)![0] : null,
        checked: kind == LineKind.task ? parsed.checked : null,
        bars: kind == LineKind.quote ? parsed.level : 0,
        inBlock: kind == LineKind.code || kind == LineKind.fence,
        opensBlock: kind == LineKind.fence && parsed.fenceAfter != null,
        closesBlock: kind == LineKind.fence && parsed.fenceAfter == null,
        rule: kind == LineKind.rule,
        picture: parsed.picture,
        pictures: pictures,
        code: [
          for (final pair in parsed.pairs)
            if (pair.flags == Mark.code) (pair.start, pair.end),
        ],
        ink: style.color ?? styles.quote,
        quiet: styles.marker,
        accent: styles.accent,
        onAccent: styles.onAccent,
        box: styles.codeBackground,
        line: styles.line,
      ),
      children: [
        for (final run in parsed.runs)
          TextSpan(
            text: body.substring(run.start, run.end),
            style: run.has(Mark.marker)
                // The backticks around code become the padding of its box.
                ? _hidden(style, room: run.has(Mark.code) ? 0.28 / (run.end - run.start) : 0)
                : kind == LineKind.code
                    ? style
                    : styles.run(style, run, boxed: false),
          ),
        if (hasBreak) const TextSpan(text: '\n'),
      ],
    );
  }

  /// Too small to see or to take room, but with the height of its line, so that
  /// a heading without text yet is as tall as one with text.
  static TextStyle _hidden(TextStyle line, {double room = 0}) {
    const size = 0.01;
    final full = line.fontSize ?? 16;
    return line.copyWith(
      fontSize: size,
      height: full * (line.height ?? 1.2) / size,
      color: const Color(0x00000000),
      letterSpacing: room * full,
      decoration: TextDecoration.none,
    );
  }

  /// Underlines the word the keyboard is still composing.
  static TextSpan _underline(TextSpan line, int from, int to) {
    final children = <InlineSpan>[];
    var offset = 0;
    for (final child in line.children!.cast<TextSpan>()) {
      final text = child.text!;
      final a = (from - offset).clamp(0, text.length);
      final b = (to - offset).clamp(0, text.length);
      if (a >= b) {
        children.add(child);
      } else {
        if (a > 0) {
          children.add(TextSpan(text: text.substring(0, a), style: child.style));
        }
        children.add(TextSpan(
          text: text.substring(a, b),
          style: (child.style ?? const TextStyle())
              .copyWith(decoration: TextDecoration.underline),
        ));
        if (b < text.length) {
          children.add(TextSpan(text: text.substring(b), style: child.style));
        }
      }
      offset += text.length;
    }
    return line is LineSpan
        ? LineSpan(style: line.style, children: children, look: line.look)
        : TextSpan(style: line.style, children: children);
  }
}

/// Passes what a person types, pastes or deletes through [MarkdownController].
class MarkdownEdits extends TextInputFormatter {
  const MarkdownEdits(this._controller);

  final MarkdownController _controller;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue before, TextEditingValue after) =>
      _controller.edited(before, after);
}
