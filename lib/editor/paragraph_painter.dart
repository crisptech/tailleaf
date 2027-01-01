import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../vault/picture_name.dart';
import 'line_look.dart';
import 'picture_cache.dart';

/// Lays out text one line of the note at a time, and only the lines that
/// changed.
///
/// [TextPainter] lays out everything again when one letter changes, which for a
/// 100 KB note takes far longer than a frame. This class answers the same
/// questions with the same results. It relies on [text] being a [TextSpan] with
/// one child per line, each but the last ending in a line break, and on the
/// caller reusing the span objects of unchanged lines. Text in any other shape
/// is laid out as a whole.
class ParagraphPainter implements TextPainter {
  ParagraphPainter({
    this._text,
    this._textAlign = TextAlign.start,
    this._textDirection,
    this._textScaler = TextScaler.noScaling,
    this._maxLines,
    this._ellipsis,
    this._locale,
    this._strutStyle,
    this._textWidthBasis = TextWidthBasis.parent,
    this._textHeightBehavior,
  });

  // Reuse is by object, so equal text in two notes never costs a comparison.
  var _pool = HashMap<InlineSpan, _Line>.identity();
  List<_Line> _lines = const [];

  /// Where each line starts, in characters. One extra entry holds the length.
  Int32List _starts = Int32List(1);

  /// Where each line starts, in pixels. One extra entry holds the height.
  Float64List _tops = Float64List(1);

  double _width = 0;
  double? _minWidth;
  double? _maxWidth;
  bool _dirty = true;
  bool _disposed = false;

  String? _plainText;
  List<ui.LineMetrics>? _lineMetrics;
  TextPainter? _template;

  // ---------------------------------------------------------------- settings

  InlineSpan? _text;
  @override
  InlineSpan? get text => _text;
  @override
  set text(InlineSpan? value) {
    if (identical(_text, value) || _text == value) return;
    if (_text?.style != value?.style) _forgetLines();
    _text = value;
    _plainText = null;
    _touch();
  }

  @override
  String get plainText =>
      _plainText ??= _text?.toPlainText(includeSemanticsLabels: false) ?? '';

  TextAlign _textAlign;
  @override
  TextAlign get textAlign => _textAlign;
  @override
  set textAlign(TextAlign value) {
    if (_textAlign != value) _textAlign = _changed(value);
  }

  TextDirection? _textDirection;
  @override
  TextDirection? get textDirection => _textDirection;
  @override
  set textDirection(TextDirection? value) {
    if (_textDirection != value) _textDirection = _changed(value);
  }

  TextScaler _textScaler;
  @override
  TextScaler get textScaler => _textScaler;
  @override
  set textScaler(TextScaler value) {
    if (_textScaler != value) _textScaler = _changed(value);
  }

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => _textScaler.textScaleFactor;
  @override
  set textScaleFactor(double value) => textScaler = TextScaler.linear(value);

  int? _maxLines;
  @override
  int? get maxLines => _maxLines;
  @override
  set maxLines(int? value) {
    if (_maxLines != value) _maxLines = _changed(value);
  }

  String? _ellipsis;
  @override
  String? get ellipsis => _ellipsis;
  @override
  set ellipsis(String? value) {
    if (_ellipsis != value) _ellipsis = _changed(value);
  }

  Locale? _locale;
  @override
  Locale? get locale => _locale;
  @override
  set locale(Locale? value) {
    if (_locale != value) _locale = _changed(value);
  }

  StrutStyle? _strutStyle;
  @override
  StrutStyle? get strutStyle => _strutStyle;
  @override
  set strutStyle(StrutStyle? value) {
    if (_strutStyle != value) _strutStyle = _changed(value);
  }

  TextWidthBasis _textWidthBasis;
  @override
  TextWidthBasis get textWidthBasis => _textWidthBasis;
  @override
  set textWidthBasis(TextWidthBasis value) {
    if (_textWidthBasis != value) _textWidthBasis = _changed(value);
  }

  TextHeightBehavior? _textHeightBehavior;
  @override
  TextHeightBehavior? get textHeightBehavior => _textHeightBehavior;
  @override
  set textHeightBehavior(TextHeightBehavior? value) {
    if (_textHeightBehavior != value) _textHeightBehavior = _changed(value);
  }

  Hyphens _hyphens = Hyphens.manual;
  @override
  Hyphens get hyphens => _hyphens;
  @override
  set hyphens(Hyphens value) {
    if (_hyphens != value) _hyphens = _changed(value);
  }

  @override
  bool debugPaintTextLayoutBoxes = false;

  T _changed<T>(T value) {
    _forgetLines();
    return value;
  }

  void _touch() {
    _dirty = true;
    _lineMetrics = null;
  }

  void _forgetLines() {
    for (final line in _pool.values) {
      line.dispose();
    }
    _pool = HashMap.identity();
    _lines = const [];
    _template?.dispose();
    _template = null;
    _touch();
  }

  @override
  void markNeedsLayout() => _forgetLines();

  // ------------------------------------------------------------------ layout

  TextPainter _painter(InlineSpan span, {bool strut = true}) => TextPainter(
        text: span,
        textAlign: _textAlign,
        textDirection: _textDirection,
        textScaler: _textScaler,
        maxLines: _maxLines,
        ellipsis: _ellipsis,
        locale: _locale,
        strutStyle: strut ? _strutStyle : null,
        textWidthBasis: _textWidthBasis,
        textHeightBehavior: _textHeightBehavior,
      )..hyphens = _hyphens;

  /// The note's lines, or null if [text] is not made of one span per line.
  List<InlineSpan>? get _lineSpans {
    final text = _text;
    if (text is! TextSpan || text.text != null || _maxLines != null) return null;
    final children = text.children;
    return children == null || children.isEmpty ? null : children;
  }

  _Line _makeLine(InlineSpan span, TextStyle? base) {
    final text = span.toPlainText(includeSemanticsLabels: false);
    final newline = text.indexOf('\n');
    final hasBreak = newline >= 0;
    return _Line(
      // A strut, even Flutter's disabled one, sets a least height, which the low
      // lines around code would be stretched to.
      _painter(TextSpan(style: base, children: [span]), strut: span is! LineSpan),
      text.length,
      hasBreak: hasBreak,
      wellFormed: !hasBreak || newline == text.length - 1,
      look: span is LineSpan ? span.look : null,
      em: span is LineSpan ? _textScaler.scale(span.look.fontSize) : 0,
    );
  }
  @override
  void layout({double minWidth = 0.0, double maxWidth = double.infinity}) {
    assert(!_disposed);
    if (!_dirty && minWidth == _minWidth && maxWidth == _maxWidth) return;

    final spans = _lineSpans;
    if (spans == null || !_layoutLines(spans, minWidth, maxWidth)) {
      _forgetLines();
      final whole = _text ?? const TextSpan();
      _place([_Line(_painter(whole), plainText.length)], minWidth, maxWidth);
      _pool[whole] = _lines.single;
    }
    _minWidth = minWidth;
    _maxWidth = maxWidth;
    _lineMetrics = null;
    _dirty = false;
  }

  bool _layoutLines(List<InlineSpan> spans, double minWidth, double maxWidth) {
    final old = _pool;
    final next = HashMap<InlineSpan, _Line>.identity();
    final lines = <_Line>[];
    var ok = true;
    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      final line = next[span] ??= old.remove(span) ?? _makeLine(span, _text!.style);
      lines.add(line);
      ok = ok && line.wellFormed && line.hasBreak == (i < spans.length - 1);
    }
    for (final line in old.values) {
      line.dispose();
    }
    _pool = next;
    if (ok) _place(lines, minWidth, maxWidth);
    return ok;
  }

  void _place(List<_Line> lines, double minWidth, double maxWidth) {
    final starts = Int32List(lines.length + 1);
    final tops = Float64List(lines.length + 1);
    var offset = 0;
    var top = 0.0;
    var width = 0.0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i]..layout(minWidth, maxWidth);
      starts[i] = offset;
      tops[i] = top;
      offset += line.length;
      top += line.height;
      width = math.max(width, line.width);
    }
    starts[lines.length] = offset;
    tops[lines.length] = top;
    _lines = lines;
    _starts = starts;
    _tops = tops;
    _width = width;
  }

  @override
  double get width => _width;

  @override
  double get height => _tops.last;

  @override
  Size get size => Size(width, height);

  @override
  double get minIntrinsicWidth => _lines.fold(
      0, (widest, line) => math.max(widest, line.painter.minIntrinsicWidth));

  @override
  double get maxIntrinsicWidth => _lines.fold(
      0, (widest, line) => math.max(widest, line.painter.maxIntrinsicWidth));

  @override
  bool get didExceedMaxLines =>
      _lines.length == 1 && _lines.single.painter.didExceedMaxLines;

  @override
  double get preferredLineHeight =>
      (_template ??= _painter(TextSpan(text: ' ', style: _text?.style)))
          .preferredLineHeight;

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) =>
      _lines.first.painter.computeDistanceToActualBaseline(baseline);

  @override
  List<TextBox>? get inlinePlaceholderBoxes => const [];

  @override
  void setPlaceholderDimensions(List<PlaceholderDimensions>? value) {
    assert(value == null || value.isEmpty, 'Notes hold text only.');
  }

  // ------------------------------------------------------------------- paint

  @override
  void paint(Canvas canvas, Offset offset) =>
      paintBetween(canvas, offset, 0, double.infinity);

  /// Paints only the lines that touch [top] to [bottom], measured from the top
  /// of the text.
  void paintBetween(Canvas canvas, Offset offset, double top, double bottom) {
    var hasPictures = false;
    for (var i = _lineAtY(top); i < _lines.length && _tops[i] < bottom; i++) {
      final line = _lines[i];
      final at = offset.translate(line.indent, _tops[i]);
      if (line.picture case final rect?) {
        if (!hasPictures) line.look!.pictures?.beginFrame();
        hasPictures = true;
        _drawings.picture(canvas, line, rect.shift(at), _textDirection, _textScaler);
        continue;
      }
      if (line.look != null) _drawings.front(canvas, line, at, _textDirection, _textScaler);
      line.painter.paint(canvas, at);
    }
  }

  static final _drawings = _Drawings();

  /// Paints what belongs behind the text and behind the selection: code boxes,
  /// quote bars and rules.
  void paintBehind(Canvas canvas, Offset offset, double top, double bottom) {
    final width = _maxWidth!.isFinite ? _maxWidth! : _width;
    for (var i = _lineAtY(top); i < _lines.length && _tops[i] < bottom;) {
      final look = _lines[i].look;
      final first = i++;
      if (look == null) continue;
      // Lines that share a box or bar are drawn as one, or seams would show.
      while (i < _lines.length &&
          _tops[i] < bottom &&
          _lines[i].look != null &&
          (look.inBlock && _lines[i].look!.inBlock && !_lines[i].look!.opensBlock ||
              look.bars > 0 && _lines[i].look!.bars == look.bars)) {
        i++;
      }
      final area = Rect.fromLTRB(
        offset.dx,
        offset.dy + _tops[first],
        offset.dx + width,
        offset.dy + _tops[i],
      );
      _drawings.behind(canvas, area, _lines[first], _lines[i - 1], i == _lines.length);
      for (var k = first; k < i; k++) {
        _drawings.inlineCode(canvas, _lines[k], offset.translate(_lines[k].indent, _tops[k]));
      }
    }
  }

  // ----------------------------------------------------------------- queries

  /// The last line that starts at or before [value].
  static int _search(List<num> starts, num value) {
    var low = 0;
    var high = starts.length - 2;
    while (low < high) {
      final middle = (low + high + 1) >> 1;
      if (starts[middle] <= value) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return low;
  }

  int _lineAt(int offset) => _search(_starts, offset);

  int _lineAtY(double y) => _search(_tops, y);

  /// [position] as seen from inside line [i].
  TextPosition _inside(int i, TextPosition position) => TextPosition(
        offset: position.offset - _starts[i],
        affinity: position.affinity,
      );

  @override
  Offset getOffsetForCaret(TextPosition position, Rect caretPrototype) {
    final i = _lineAt(position.offset);
    if (_lines[i].caretAt(position.offset - _starts[i]) case final caret?) {
      return caret.topLeft.translate(0, _tops[i]);
    }
    return _lines[i]
        .painter
        .getOffsetForCaret(_inside(i, position), caretPrototype)
        .translate(_lines[i].indent, _tops[i]);
  }

  @override
  double getFullHeightForCaret(TextPosition position, Rect caretPrototype) {
    final i = _lineAt(position.offset);
    if (_lines[i].caretAt(position.offset - _starts[i]) case final caret?) return caret.height;
    return _lines[i]
        .painter
        .getFullHeightForCaret(_inside(i, position), caretPrototype);
  }

  @override
  List<TextBox> getBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) =>
      getBoxesBetween(
        selection,
        0,
        double.infinity,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );

  /// Like [getBoxesForSelection], for only the lines that touch [top] to
  /// [bottom].
  List<TextBox> getBoxesBetween(
    TextSelection selection,
    double top,
    double bottom, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    final boxes = <TextBox>[];
    if (selection.isCollapsed) return boxes;
    var i = math.max(_lineAt(selection.start), _lineAtY(top));
    for (; i < _lines.length; i++) {
      if (_starts[i] >= selection.end || _tops[i] >= bottom) break;
      final y = _tops[i];
      if (_lines[i].picture case final rect?) {
        if (selection.start < _starts[i] + _lines[i].textLength) {
          boxes.add(TextBox.fromLTRBD(
              rect.left, rect.top + y, rect.right, rect.bottom + y, TextDirection.ltr));
        }
        continue;
      }
      final inside = TextSelection(
        baseOffset: math.max(selection.start - _starts[i], 0),
        extentOffset: math.min(selection.end - _starts[i], _lines[i].length),
      );
      for (final box in _lines[i].painter.getBoxesForSelection(
            inside,
            boxHeightStyle: boxHeightStyle,
            boxWidthStyle: boxWidthStyle,
          )) {
        boxes.add(TextBox.fromLTRBD(
          box.left + _lines[i].indent,
          box.top + y,
          box.right + _lines[i].indent,
          box.bottom + y,
          box.direction,
        ));
      }
    }
    return boxes;
  }

  @override
  TextPosition getPositionForOffset(Offset offset) {
    final i = _lineAtY(offset.dy);
    if (_lines[i].picture case final rect?) {
      final y = offset.dy - _tops[i];
      final before = y < rect.top || y <= rect.bottom && offset.dx < rect.center.dx;
      return TextPosition(offset: _starts[i] + (before ? 0 : _lines[i].textLength));
    }
    final position =
        _lines[i].painter.getPositionForOffset(offset.translate(-_lines[i].indent, -_tops[i]));
    return TextPosition(
      offset: position.offset + _starts[i],
      affinity: position.affinity,
    );
  }

  @override
  ui.GlyphInfo? getClosestGlyphForOffset(Offset offset) {
    final i = _lineAtY(offset.dy);
    final glyph = _lines[i]
        .painter
        .getClosestGlyphForOffset(offset.translate(-_lines[i].indent, -_tops[i]));
    if (glyph == null) return null;
    final range = glyph.graphemeClusterCodeUnitRange;
    return ui.GlyphInfo(
      glyph.graphemeClusterLayoutBounds.translate(_lines[i].indent, _tops[i]),
      TextRange(start: range.start + _starts[i], end: range.end + _starts[i]),
      glyph.writingDirection,
    );
  }

  TextRange _outside(int i, TextRange range) =>
      TextRange(start: range.start + _starts[i], end: range.end + _starts[i]);

  @override
  TextRange getWordBoundary(TextPosition position) {
    final i = _lineAt(position.offset);
    var inside = _inside(i, position);
    if (_lines[i].picture != null && inside.offset < _lines[i].textLength) {
      return TextRange(start: _starts[i], end: _starts[i] + _lines[i].textLength);
    }
    if (inside.offset == 0 && inside.affinity == TextAffinity.upstream) {
      // Looking back from the start of a line finds the break before it.
      if (i > 0) {
        return TextRange(start: position.offset - 1, end: position.offset);
      }
      inside = const TextPosition(offset: 0);
    }
    return _outside(i, _lines[i].painter.getWordBoundary(inside));
  }
  @override
  WordBoundary get wordBoundaries => _WordBoundary(this);

  @override
  TextRange getLineBoundary(TextPosition position) {
    final i = _lineAt(position.offset);
    final line = _lines[i];
    if (line.length == 0) return TextRange.collapsed(_starts[i]);
    final range = line.painter.getLineBoundary(_inside(i, position));
    // The break is not part of its line, or End would jump to the next one.
    final end = line.hasBreak ? line.length - 1 : line.length;
    return _outside(
      i,
      TextRange(start: range.start, end: math.min(range.end, end)),
    );
  }
  @override
  List<ui.LineMetrics> computeLineMetrics() {
    final cached = _lineMetrics;
    if (cached != null) return cached;
    final all = <ui.LineMetrics>[];
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i];
      if (line.length == 0 && _lines.length > 1) {
        all.add(_emptyLine(i, all.length));
        continue;
      }
      if (line.picture case final rect?) {
        all.add(ui.LineMetrics(
          hardBreak: true,
          ascent: rect.bottom,
          descent: line.height - rect.bottom,
          unscaledAscent: rect.bottom,
          height: line.height,
          width: rect.width,
          left: 0,
          baseline: rect.bottom + _tops[i],
          lineNumber: all.length,
        ));
        continue;
      }
      for (final m in line.metrics) {
        all.add(ui.LineMetrics(
          hardBreak: m.hardBreak,
          ascent: m.ascent,
          descent: m.descent,
          unscaledAscent: m.unscaledAscent,
          height: m.height,
          width: m.width,
          left: m.left + line.indent,
          baseline: m.baseline + _tops[i],
          lineNumber: all.length,
        ));
      }
    }
    return _lineMetrics = all;
  }

  /// The painter of an empty last line reports no metrics, but the caret can
  /// still stand on that line.
  ui.LineMetrics _emptyLine(int i, int number) {
    final painter = _lines[i].painter;
    final ascent =
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    return ui.LineMetrics(
      hardBreak: true,
      ascent: ascent,
      descent: _lines[i].height - ascent,
      unscaledAscent: ascent,
      height: _lines[i].height,
      width: 0,
      left: _lines[i].indent +
          painter.getOffsetForCaret(const TextPosition(offset: 0), Rect.zero).dx,
      baseline: _tops[i] + ascent,
      lineNumber: number,
    );
  }

  @override
  int? getOffsetAfter(int offset) {
    final text = plainText;
    if (offset < 0 || offset >= text.length) return null;
    return TextPainter.isHighSurrogate(text.codeUnitAt(offset))
        ? offset + 2
        : offset + 1;
  }

  @override
  int? getOffsetBefore(int offset) {
    final text = plainText;
    if (offset <= 0 || offset > text.length) return null;
    return TextPainter.isLowSurrogate(text.codeUnitAt(offset - 1))
        ? offset - 2
        : offset - 1;
  }

  /// How many lines were laid out since the last call. For tests.
  @visibleForTesting
  int takeLayoutCount() {
    final count = _Line.layouts;
    _Line.layouts = 0;
    return count;
  }

  @override
  bool get debugDisposed => _disposed;

  @override
  void dispose() {
    assert(!_disposed);
    _forgetLines();
    _text = null;
    _disposed = true;
  }
}

class _Line {
  _Line(
    this.painter,
    this.length, {
    this.hasBreak = false,
    this.wellFormed = true,
    this.look,
    this.em = 0,
  });

  static int layouts = 0;

  final TextPainter painter;

  /// In characters, with the line break.
  final int length;
  final bool hasBreak;

  /// False if there is a line break anywhere but at the end.
  final bool wellFormed;

  final LineLook? look;

  /// The font size of the line in pixels.
  final double em;

  /// Every wrapped line begins here, not only the first.
  double get indent => look == null ? 0 : look!.indent * em;

  double? _baseline;
  double get baseline => _baseline ??= painter.computeLineMetrics().first.baseline;

  /// Without the line break.
  int get textLength => hasBreak ? length - 1 : length;

  /// Where the picture is, if this line is one, measured from the top of the line.
  Rect? picture;

  /// How tall a picture may get. A photo taken upright would fill the window.
  static const _tallest = 560.0;

  static Size _pictureSize(PictureName name, double width) {
    var scale = math.min(1.0, _tallest / name.height);
    if (name.width * scale > width) scale = width / name.width;
    return Size(
      math.max(1, name.width * scale).roundToDouble(),
      math.max(1, name.height * scale).roundToDouble(),
    );
  }

  /// Beside a picture the cursor is as tall as text: at the top before it, at the
  /// bottom behind it. Null for other lines.
  Rect? caretAt(int offset) {
    final rect = picture;
    if (rect == null) return null;
    final tall = math.min(rect.height, em * 1.5);
    return offset < textLength
        ? Rect.fromLTWH(0, rect.top, 0, tall)
        : Rect.fromLTWH(rect.right + 1, rect.bottom - tall, 0, tall);
  }

  /// The number of a list item, laid out once.
  TextPainter? number;

  /// Why a picture cannot be seen.
  TextPainter? note;

  void dispose() {
    painter.dispose();
    number?.dispose();
    note?.dispose();
  }

  double width = 0;

  /// Without the empty line that a trailing line break adds.
  double height = 0;
  double? _minWidth;
  double? _maxWidth;

  Iterable<ui.LineMetrics> get metrics {
    final all = painter.computeLineMetrics();
    return hasBreak ? all.take(all.length - 1) : all;
  }

  void layout(double minWidth, double maxWidth) {
    if (minWidth == _minWidth && maxWidth == _maxWidth) return;
    layouts++;
    painter.layout(
      minWidth: math.max(0, minWidth - indent),
      maxWidth: math.max(0, maxWidth - indent),
    );
    width = painter.width + indent;
    height = painter.height;
    if (hasBreak) height -= painter.computeLineMetrics().last.height;
    if (look?.picture case final name?) {
      final space = em * 0.4;
      final size = _pictureSize(name, maxWidth.isFinite ? math.max(1, maxWidth) : _tallest);
      picture = Offset(0, space) & size;
      width = size.width;
      height = size.height + space * 2;
    }
    _minWidth = minWidth;
    _maxWidth = maxWidth;
  }
}

/// Uses few kinds of shapes: the graphics driver prepares each kind when it is
/// first drawn, which paths and mixed corners made visible in the start time.
class _Drawings {
  void behind(Canvas canvas, Rect area, _Line first, _Line last, bool atEnd) {
    final look = first.look!;
    if (look.inBlock) {
      // The ends of a block that goes on outside the view are out of sight.
      const radius = 6.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            area.left,
            look.opensBlock ? area.top : area.top - radius,
            area.right,
            last.look!.closesBlock || atEnd ? area.bottom : area.bottom + radius,
          ),
          const Radius.circular(radius),
        ),
        Paint()..color = look.box,
      );
    }
    for (var i = 0; i < look.bars; i++) {
      canvas.drawRect(
        Rect.fromLTWH(area.left + i * 1.1 * first.em, area.top, 3, area.height),
        Paint()..color = look.line,
      );
    }
    if (look.rule) {
      canvas.drawRect(
        Rect.fromLTWH(area.left, area.center.dy.roundToDouble() - 1, area.width, 2),
        Paint()..color = look.line,
      );
    }
  }

  void inlineCode(Canvas canvas, _Line line, Offset at) {
    for (final (start, end) in line.look!.code) {
      final half = line.em * 0.7;
      // One box per row, though the marks around the code have boxes of their own.
      final rows = <Rect>[];
      for (final box in line.painter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      )) {
        final rect = box.toRect();
        if (rows.isNotEmpty && (rect.center.dy - rows.last.center.dy).abs() < half) {
          final wide = rect.width > rows.last.width ? rect : rows.last;
          rows.last = Rect.fromLTRB(
            math.min(rect.left, rows.last.left),
            wide.top,
            math.max(rect.right, rows.last.right),
            wide.bottom,
          );
        } else {
          rows.add(rect);
        }
      }
      for (final box in rows) {
        final middle = box.center.dy;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(box.left, middle - half, box.right, middle + half).shift(at),
            const Radius.circular(4),
          ),
          Paint()..color = line.look!.box,
        );
      }
    }
  }

  static final _smooth = Paint()..filterQuality = FilterQuality.medium;

  void picture(Canvas canvas, _Line line, Rect area, TextDirection? direction, TextScaler scaler) {
    final look = line.look!;
    final (state, image) =
        look.pictures?.get(look.picture!, area.size) ?? (PictureState.missing, null);
    if (image != null) {
      final whole = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
      canvas.drawImageRect(image, whole, area, _smooth);
      return;
    }
    canvas.drawRect(area, Paint()..color = look.box);
    final text = switch (state) {
      PictureState.missing => 'This picture is not on this device yet',
      PictureState.damaged => 'This picture is damaged',
      // It takes a moment. Words that flash up would only disturb.
      _ => null,
    };
    if (text == null) return;
    if (line.note?.text?.toPlainText() != text) {
      line.note?.dispose();
      line.note = TextPainter(
        text: TextSpan(text: text, style: line.painter.text!.style?.copyWith(color: look.quiet)),
        textAlign: TextAlign.center,
        textDirection: direction,
        textScaler: scaler,
        maxLines: 3,
        ellipsis: '\u2026',
      );
    }
    final note = line.note!..layout(maxWidth: math.max(0, area.width - 2 * line.em));
    if (note.height > area.height) return;
    note.paint(canvas, area.center - Offset(note.width / 2, note.height / 2));
  }

  /// Bullets, numbers and tick boxes, to the left of the text.
  void front(Canvas canvas, _Line line, Offset at, TextDirection? direction, TextScaler scaler) {
    final look = line.look!;
    // An empty line has no baseline.
    if (look.bullet == 0 && look.number == null && look.checked == null) return;
    final em = line.em;
    final base = at.dy + line.baseline;
    if (look.bullet > 0) {
      final center = Offset(at.dx - em * 0.85, base - em * 0.32);
      final paint = Paint()..color = look.ink;
      if (look.bullet == 2) {
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = em * 0.075;
        canvas.drawCircle(center, em * 0.14, paint);
      } else if (look.bullet > 2) {
        canvas.drawRect(Rect.fromCircle(center: center, radius: em * 0.14), paint);
      } else {
        final dot = Rect.fromCircle(center: center, radius: em * 0.17);
        canvas.drawRRect(RRect.fromRectAndRadius(dot, Radius.circular(em * 0.165)), paint);
      }
    }
    if (look.number case final text?) {
      final number = line.number ??= TextPainter(
        text: TextSpan(text: text, style: line.painter.text!.style?.copyWith(color: look.quiet)),
        textDirection: direction,
        textScaler: scaler,
      )..layout();
      number.paint(
        canvas,
        Offset(
          at.dx - em * 0.45 - number.width,
          base - number.computeDistanceToActualBaseline(TextBaseline.alphabetic),
        ),
      );
    }
    if (look.checked case final checked?) {
      final box = RRect.fromRectAndRadius(
        tickBox(Offset(at.dx, base), em),
        Radius.circular(em * 0.2),
      );
      if (!checked) {
        canvas.drawRRect(
          box.deflate(0.75),
          Paint()
            ..color = look.quiet
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
        return;
      }
      canvas.drawRRect(box, Paint()..color = look.accent);
      final r = box.outerRect;
      final paint = Paint()
        ..color = look.onAccent
        ..strokeCap = StrokeCap.square
        ..strokeWidth = em * 0.12;
      final corner = Offset(r.left + r.width * 0.42, r.top + r.height * 0.7);
      canvas
        ..drawLine(Offset(r.left + r.width * 0.27, r.top + r.height * 0.55), corner, paint)
        ..drawLine(corner, Offset(r.left + r.width * 0.74, r.top + r.height * 0.34), paint);
    }
  }

  /// From where the text of the line starts on its baseline.
  static Rect tickBox(Offset text, double em) =>
      Rect.fromLTWH(text.dx - em * 1.45, text.dy - em * 0.83, em * 0.98, em * 0.98);
}

/// Moves by word the way Flutter's own [WordBoundary] does, which cannot be
/// created from outside Flutter.
class _WordBoundary extends TextBoundary implements WordBoundary {
  _WordBoundary(this._painter);

  final ParagraphPainter _painter;

  static final _spaceOrPunctuation = RegExp(
    r'[\p{Space_Separator}\p{Punctuation}]',
    unicode: true,
  );

  @override
  TextRange getTextBoundaryAt(int position) =>
      _painter.getWordBoundary(TextPosition(offset: math.max(position, 0)));

  int? _codeUnitAt(int index) {
    final text = _painter.plainText;
    return index < 0 || index >= text.length ? null : text.codeUnitAt(index);
  }

  int? _codePointAt(int index) {
    final unit = _codeUnitAt(index);
    if (unit == null) return null;
    final (high, low) = switch (unit & 0xFC00) {
      0xD800 => (unit, _codeUnitAt(index + 1)),
      0xDC00 => (_codeUnitAt(index - 1), unit),
      _ => (null, null),
    };
    if (high == null || low == null) return unit;
    return 0x10000 + ((high & 0x3FF) << 10) + (low & 0x3FF);
  }

  static bool _isNewline(int c) => switch (c) {
        0x0A || 0x85 || 0x0B || 0x0C || 0x2028 || 0x2029 => true,
        _ => false,
      };

  bool _stopsAt(int offset, bool forward) {
    final inner = _codePointAt(forward ? offset - 1 : offset);
    final outer = _codeUnitAt(forward ? offset : offset - 1);
    return inner == null ||
        outer == null ||
        _isNewline(inner) ||
        _isNewline(outer) ||
        !_spaceOrPunctuation.hasMatch(String.fromCharCode(inner));
  }

  @override
  late final TextBoundary moveByWordBoundary = _Until(this, _stopsAt);
}

class _Until extends TextBoundary {
  const _Until(this._boundary, this._stopsAt);

  final TextBoundary _boundary;
  final bool Function(int offset, bool forward) _stopsAt;

  @override
  int? getLeadingTextBoundaryAt(int position) {
    for (var at = position; at >= 0;) {
      final offset = _boundary.getLeadingTextBoundaryAt(at);
      if (offset == null || _stopsAt(offset, false)) return offset;
      at = offset - 1;
    }
    return null;
  }

  @override
  int? getTrailingTextBoundaryAt(int position) {
    var at = math.max(position, 0);
    while (true) {
      final offset = _boundary.getTrailingTextBoundaryAt(at);
      if (offset == null || _stopsAt(offset, true)) return offset;
      at = offset;
    }
  }
}
