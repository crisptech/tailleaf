import 'package:flutter/widgets.dart';

import '../vault/picture_name.dart';
import 'picture_cache.dart';

/// What is drawn around the text of a line in place of its Markdown syntax.
@immutable
class LineLook {
  const LineLook({
    this.indent = 0,
    this.fontSize = 16,
    this.bullet = 0,
    this.number,
    this.checked,
    this.bars = 0,
    this.inBlock = false,
    this.opensBlock = false,
    this.closesBlock = false,
    this.rule = false,
    this.code = const [],
    this.picture,
    this.pictures,
    this.cells,
    this.tableRule = false,
    required this.ink,
    required this.quiet,
    required this.accent,
    required this.onAccent,
    required this.box,
    required this.line,
  });

  /// How far the text is moved in, in font sizes. Wrapped lines too.
  final double indent;
  final double fontSize;

  /// 0 for none, otherwise how deep the list item is.
  final int bullet;
  final String? number;

  /// Null if there is no tick box.
  final bool? checked;

  /// Bars of a quote.
  final int bars;

  final bool inBlock;
  final bool opensBlock;
  final bool closesBlock;
  final bool rule;

  /// Stretches of code inside the line, by character.
  final List<(int, int)> code;

  /// Drawn instead of the text, with what [pictures] has of it.
  final PictureName? picture;
  final PictureCache? pictures;

  /// The cells of a line of a table, each laid out on its own. Null for other lines.
  final List<CellLook>? cells;

  /// The `|---|` of a table, which takes no room.
  final bool tableRule;

  final Color ink;
  final Color quiet;
  final Color accent;
  final Color onAccent;
  final Color box;
  final Color line;

  LineLook withCells(List<CellLook> cells) => LineLook(
        fontSize: fontSize,
        cells: cells,
        ink: ink,
        quiet: quiet,
        accent: accent,
        onAccent: onAccent,
        box: box,
        line: line,
      );
}

/// One cell of a table.
@immutable
class CellLook {
  const CellLook(this.start, this.end, this.span, this.align, this.code);

  /// The text that [span] shows, by character of the line.
  final int start;
  final int end;
  final TextSpan span;
  final TextAlign align;

  /// Stretches of code inside the cell, counted from [start].
  final List<(int, int)> code;
}

/// A line of the note with the [look] that `ParagraphPainter` draws.
class LineSpan extends TextSpan {
  const LineSpan({super.style, super.children, required this.look});

  final LineLook look;
}
