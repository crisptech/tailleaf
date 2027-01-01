import 'dart:async';
import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../vault/note_links.dart';
import 'markdown_controller.dart';
import 'markdown_parser.dart';
import 'note_lines.dart';

/// Something to choose while a link or a tag is typed.
class Suggestion {
  const Suggestion(this.label, this.markdown, {this.detail = '', this.isNew = false});

  final String label;
  final String detail;

  /// What it puts into the note.
  final String Function({required bool inTable}) markdown;

  /// It leads to something that does not exist yet.
  final bool isNew;
}

/// Finds what fits to [query], the best first.
typedef Suggest = FutureOr<List<Suggestion>> Function(LinkKind kind, String query);

/// A link or tag that is being typed: its place in the text, and what was typed so far.
typedef Asked = ({LinkKind kind, int start, int end, String query});

/// What is being typed at [offset], if it is the name of a note or a tag.
Asked? askedAt(NoteLines lines, int offset) {
  final line = lines.lineAt(offset);
  final parsed = lines.parsed[line];
  switch (parsed.kind) {
    case LineKind.code ||
          LineKind.fence ||
          LineKind.picture ||
          LineKind.rule ||
          LineKind.tableRule:
      return null;
    default:
  }
  final text = lines.text, start = lines.starts[line], at = offset - start;
  if (parsed.runs.any((run) => run.has(Mark.code) && run.start < at && run.end >= at)) return null;
  final first = max(start, offset - _longest);

  for (var i = offset - 1; i >= first; i--) {
    final c = text.codeUnitAt(i);
    if (c == 0x5D || c == 0x7C) break;
    if (c != 0x5B) continue;
    if (i == start || text.codeUnitAt(i - 1) != 0x5B) break;
    if (i >= start + 2 && text.codeUnitAt(i - 2) == 0x5C) break;
    final pair =
        parsed.pairs.where((p) => p.isNote && p.start == i - 1 - start).firstOrNull;
    final end = pair != null
        ? start + pair.end
        : text.startsWith(']]', offset)
            ? offset + 2
            : offset;
    return (kind: LinkKind.note, start: i - 1, end: end, query: text.substring(i + 1, offset));
  }

  var i = offset - 1;
  while (i >= first && text.codeUnitAt(i) != 0x23 && !' \t('.contains(text[i])) {
    i--;
  }
  if (i < first || text.codeUnitAt(i) != 0x23 || tagEnd(text, i) != offset) return null;
  if (!parsed.runs.any((run) => run.has(Mark.tag) && run.start == i - start)) return null;
  return (kind: LinkKind.tag, start: i, end: offset, query: text.substring(i + 1, offset));
}

const _longest = 100;

/// Shows what [suggest] finds in a list at the cursor while a link or tag is typed.
///
/// The list takes the arrow keys, Enter, Tab and Escape while it is open, and nothing
/// else. In a list of tags nothing is chosen at first, so Enter still ends the line.
class SuggestionHost extends StatefulWidget {
  const SuggestionHost({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.scroll,
    required this.editable,
    required this.suggest,
    required this.child,
  });

  final MarkdownController controller;
  final FocusNode focusNode;
  final ScrollController scroll;
  final RenderEditable? Function() editable;
  final Suggest? suggest;
  final Widget child;

  @override
  State<SuggestionHost> createState() => _SuggestionHostState();
}

class _SuggestionHostState extends State<SuggestionHost> {
  late String _text = widget.controller.text;
  Asked? _asked;

  /// Where the person did not want a list.
  int? _closedAt;
  List<Suggestion> _found = const [];

  /// The row among the [_shown] ones. -1 is none.
  int _chosen = 0;
  int _turn = 0;

  /// The cursor, in places of this widget.
  Rect? _caret;

  bool get _open => _found.isNotEmpty && _caret != null;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    widget.controller
      ..addListener(_changed)
      ..onLineBreak = _lineBreak;
    widget.focusNode.addListener(_changed);
    widget.scroll.addListener(_moved);
  }

  void _unlisten(SuggestionHost old) {
    old.controller.removeListener(_changed);
    if (old.controller.onLineBreak == _lineBreak) old.controller.onLineBreak = null;
    old.focusNode.removeListener(_changed);
    old.scroll.removeListener(_moved);
  }

  @override
  void didUpdateWidget(SuggestionHost old) {
    super.didUpdateWidget(old);
    if (old.controller == widget.controller &&
        old.focusNode == widget.focusNode &&
        old.scroll == widget.scroll) {
      return;
    }
    _unlisten(old);
    _listen();
    _text = widget.controller.text;
    _asked = null;
    _found = const [];
  }

  @override
  void dispose() {
    _unlisten(widget);
    super.dispose();
  }

  void _close() {
    _turn++;
    _asked = null;
    if (_found.isNotEmpty) setState(() => _found = const []);
  }

  Future<void> _changed() async {
    final controller = widget.controller;
    final typed = !identical(controller.text, _text) && controller.text != _text;
    _text = controller.text;
    // Moving the cursor through a note never opens a list.
    if (_asked == null && !(typed && controller.wasTyped)) return;
    final selection = controller.selection;
    final suggest = widget.suggest;
    final asked = suggest != null &&
            selection.isValid &&
            selection.isCollapsed &&
            widget.focusNode.hasFocus
        ? askedAt(controller.lines, selection.extentOffset)
        : null;
    if (asked?.start != _closedAt) _closedAt = null;
    if (asked == null || asked.start == _closedAt) return _close();
    if (asked == _asked) return _moved();
    _asked = asked;
    final turn = ++_turn;
    final answer = suggest!(asked.kind, asked.query);
    final found = answer is List<Suggestion> ? answer : await answer;
    if (!mounted || turn != _turn) return;
    setState(() {
      _found = found;
      _chosen = asked.kind == LinkKind.tag ? -1 : 0;
    });
    _moved();
  }

  void _moved() {
    if (_found.isEmpty) return;
    // Only then the text has its new place.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final render = widget.editable();
        final box = mounted ? context.findRenderObject() as RenderBox? : null;
        final selection = widget.controller.selection;
        if (render == null || box == null || !selection.isValid) return;
        final caret = render
            .getLocalRectForCaret(selection.extent)
            .shift(render.localToGlobal(Offset.zero, ancestor: box));
        if (caret != _caret) setState(() => _caret = caret);
      })
      ..ensureVisualUpdate();
  }

  void _pick(int index) {
    final asked = _asked;
    if (asked == null || index >= _found.length) return;
    final markdown = _found[index].markdown(inTable: widget.controller.isInTable);
    _close();
    _closedAt = asked.start;
    widget.controller.complete(asked.start, asked.end, markdown);
  }

  /// Enter on the keyboard of a phone, which comes as text. True if it chose something.
  bool _lineBreak() {
    if (!_open || _chosen < 0) return false;
    // The text must not change while it is being changed.
    scheduleMicrotask(() {
      if (mounted && _open && _chosen >= 0) _pickShown(_chosen);
    });
    return true;
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (!_open || event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isShiftPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final shown = _shown.length;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        setState(() => _chosen = (_chosen + 1) % shown);
      case LogicalKeyboardKey.arrowUp:
        setState(() => _chosen = _chosen <= 0 ? shown - 1 : _chosen - 1);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _chosen >= 0:
        _pickShown(_chosen);
      case LogicalKeyboardKey.tab:
        _pickShown(max(0, _chosen));
      case LogicalKeyboardKey.escape:
        _closedAt = _asked?.start;
        _close();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _pickShown(int index) {
    final shown = _shown;
    _pick(_found.indexOf(shown[min(index, shown.length - 1)]));
  }

  double get _rowHeight => max(
      switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.iOS => 46,
        _ => 34,
      },
      MediaQuery.textScalerOf(context).scale(14) * 1.9);

  /// Those that have room, above or below the cursor.
  List<Suggestion> get _shown {
    final height = (context.findRenderObject()! as RenderBox).size.height;
    final caret = _caret!;
    final room = max(height - caret.bottom, caret.top) - 24;
    final most = max(1, room ~/ _rowHeight);
    if (_found.length <= most) return _found;
    // The one for a new note stays.
    return [..._found.take(most - 1), if (_found.last.isNew) _found.last else _found[most - 1]];
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _key,
        child: Stack(
          fit: StackFit.expand,
          children: [widget.child, if (_open) _list(context)],
        ),
      );

  Widget _list(BuildContext context) {
    final p = Palette.of(context);
    final size = (context.findRenderObject()! as RenderBox).size;
    final caret = _caret!;
    final shown = _shown;
    final height = shown.length * _rowHeight + 10;
    final width = min(340.0, size.width - 16);
    final below = caret.bottom + height + 8 <= size.height || size.height - caret.bottom > caret.top;
    return Positioned(
      left: (caret.left - 12).clamp(8.0, max(8.0, size.width - width - 8)),
      top: below ? caret.bottom + 4 : null,
      bottom: below ? null : size.height - caret.top + 4,
      width: width,
      // Counts as part of the text, so a tap keeps the keyboard open.
      child: TextFieldTapRegion(
        child: Material(
          color: p.page,
          elevation: 6,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: p.line),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, one) in shown.indexed)
                  _Row(
                    one,
                    height: _rowHeight,
                    chosen: i == _chosen,
                    onTap: () => _pickShown(i),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.one, {required this.height, required this.chosen, required this.onTap});

  final Suggestion one;
  final double height;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      selected: chosen,
      child: InkWell(
        onTap: onTap,
        canRequestFocus: false,
        hoverColor: chosen ? p.selected : p.hover,
        child: Container(
          height: height,
          color: chosen ? p.selected : null,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  one.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.body.copyWith(color: one.isNew ? p.accent : p.ink),
                ),
              ),
              if (one.detail.isNotEmpty) ...[
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 120),
                  child: Text(
                    one.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.small.copyWith(color: p.quiet),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
