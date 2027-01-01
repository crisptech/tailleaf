import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'flutter/paragraph_editable_text.dart' hide kMinInteractiveDimension;
import 'markdown_controller.dart';
import 'markdown_parser.dart';
import 'suggestions.dart';
import '../vault/note_links.dart';
import '../vault/picture_name.dart';

/// The writing area: a text field that stays fast in long notes.
///
/// It behaves like a multi-line [TextField] without a border.
class NoteEditor extends StatefulWidget {
  const NoteEditor({
    super.key,
    required this.controller,
    this.focusNode,
    this.scrollController,
    this.style,
    this.padding = const EdgeInsets.all(24),
    this.autofocus = false,
    this.onChanged,
    this.onOpenLink,
    this.onHoverLink,
    this.onOpenPicture,
    this.onAddPicture,
    this.onPaste,
    this.suggest,
  });

  final MarkdownController controller;
  final FocusNode? focusNode;
  final ScrollController? scrollController;
  final TextStyle? style;
  final EdgeInsets padding;
  final bool autofocus;
  final ValueChanged<String>? onChanged;

  /// Gets a link or tag that was tapped, or clicked with Ctrl.
  final ValueChanged<Link>? onOpenLink;

  /// Gets the link or tag under the mouse, or null.
  final ValueChanged<Link?>? onHoverLink;

  /// Finds notes and tags while their names are typed.
  final Suggest? suggest;

  /// Gets a picture that was tapped or clicked.
  final ValueChanged<PictureName>? onOpenPicture;

  /// Lets the person choose pictures. Null if there is no such command in the menu.
  final VoidCallback? onAddPicture;

  /// Called before text is pasted. True if there was something else to paste, which is
  /// then taken care of.
  final Future<bool> Function()? onPaste;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor>
    implements TextSelectionGestureDetectorBuilderDelegate {
  @override
  final GlobalKey<EditableTextState> editableTextKey = GlobalKey();

  @override
  bool get forcePressEnabled => false;

  @override
  bool get selectionEnabled => true;

  late final _gestures = _Gestures(this);
  FocusNode? _ownFocus;
  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());
  ScrollController? _ownScroll;
  ScrollController get _scroll => widget.scrollController ?? (_ownScroll ??= ScrollController());
  bool _showHandles = false;
  Link? _hovered;
  bool _hand = false;

  @override
  void initState() {
    super.initState();
    SemanticsBinding.instance.addSemanticsEnabledListener(_semanticsChanged);
    widget.controller.pictures?.addListener(_picturesChanged);
    widget.controller.onReveal = _reveal;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focus.hasFocus) return;
      final controller = widget.controller;
      if (controller.selection.isValid || controller.text.isEmpty) {
        // The note before had the focus already. So nothing changes that would connect
        // this one with the keyboard.
        editableTextKey.currentState?.requestKeyboard();
      } else if (Theme.of(context).platform case TargetPlatform.android || TargetPlatform.iOS) {
        // A note that a link led to is there to be read, without the keyboard over it.
        _focus.unfocus();
      }
    });
  }

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
        final selection = widget.controller.selection;
        if (mounted && selection.isValid) {
          editableTextKey.currentState?.bringIntoView(selection.extent);
        }
      });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.controller.pictures?.pixelRatio = MediaQuery.devicePixelRatioOf(context);
  }

  @override
  void didUpdateWidget(NoteEditor old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) widget.controller.onReveal = _reveal;
    if (old.controller.pictures == widget.controller.pictures) return;
    old.controller.pictures?.removeListener(_picturesChanged);
    widget.controller.pictures
      ?..addListener(_picturesChanged)
      ..pixelRatio = MediaQuery.devicePixelRatioOf(context);
  }

  /// Their size is known from the start, so only the drawing changes.
  void _picturesChanged() => _render?.markNeedsPaint();

  void _semanticsChanged() => setState(() {});

  @override
  void dispose() {
    SemanticsBinding.instance.removeSemanticsEnabledListener(_semanticsChanged);
    widget.controller.pictures?.removeListener(_picturesChanged);
    _ownScroll?.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  void _selectionChanged(TextSelection selection, SelectionChangedCause? cause) {
    final show = _gestures.shouldShowSelectionToolbar &&
        _gestures.shouldShowSelectionHandles &&
        cause != SelectionChangedCause.keyboard &&
        (cause == SelectionChangedCause.longPress ||
            cause == SelectionChangedCause.stylusHandwriting ||
            widget.controller.text.isNotEmpty);
    if (show != _showHandles) setState(() => _showHandles = show);
    if (cause == SelectionChangedCause.longPress) {
      editableTextKey.currentState?.bringIntoView(selection.extent);
    }
    if (cause == SelectionChangedCause.drag && !_isTouch(Theme.of(context).platform)) {
      editableTextKey.currentState?.hideToolbar();
    }
  }

  // Must stay the same object on every build. A new one makes Flutter rebuild the
  // selection overlay, which drops the handles.
  void _handleTapped() => editableTextKey.currentState?.toggleToolbar();

  static bool _isTouch(TargetPlatform platform) => switch (platform) {
        TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia => true,
        _ => false,
      };

  RenderEditable? get _render => editableTextKey.currentState?.renderEditable;

  /// The link whose text is at [global].
  Link? _linkAt(Offset global) {
    final render = _render;
    if (render == null) return null;
    final link = widget.controller.lines.linkAt(render.getPositionForPoint(global).offset);
    if (link == null) return null;
    final at = render.globalToLocal(global);
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: link.start, extentOffset: link.end),
    );
    return boxes.any((box) => box.toRect().contains(at)) ? link : null;
  }

  /// The picture at [global].
  PictureName? _pictureAt(Offset global) {
    final render = _render;
    if (render == null || widget.controller.showMarks || widget.onOpenPicture == null) return null;
    final picture =
        widget.controller.lines.pictureAt(render.getPositionForPoint(global).offset);
    if (picture == null) return null;
    final at = render.globalToLocal(global);
    final boxes = render.getBoxesForSelection(
        TextSelection(baseOffset: picture.start, extentOffset: picture.end));
    return boxes.any((box) => box.toRect().contains(at)) ? picture.name : null;
  }

  /// Opens the picture under a finger or the mouse. False if there is none.
  bool look(Offset global) {
    final name = _pictureAt(global);
    if (name != null) widget.onOpenPicture!(name);
    return name != null;
  }

  static bool get _control => HardwareKeyboard.instance.isControlPressed;

  /// Opens the link under a finger, or under the mouse with Ctrl held. A finger
  /// that wants to change the address uses the Markdown view.
  bool follow(Offset global, {required bool touch}) {
    if (widget.onOpenLink == null) return false;
    if (touch ? widget.controller.showMarks : !_control) return false;
    final link = _linkAt(global);
    if (link == null) return false;
    widget.onOpenLink!(link);
    return true;
  }

  void _hover(Offset? global) {
    final link = global == null ? null : _linkAt(global);
    if (link != _hovered) widget.onHoverLink?.call(link);
    _hovered = link;
    final hand = link != null && _control || global != null && _pictureAt(global) != null;
    if (hand != _hand) setState(() => _hand = hand);
  }

  /// Ticks the box under a finger or the mouse. False if there is none.
  bool tick(Offset global, {bool touch = false}) {
    final controller = widget.controller;
    final render = _render;
    if (render == null || controller.showMarks) return false;
    final lines = controller.lines;
    final near = lines.lineAt(render.getPositionForPoint(global).offset);
    final at = render.globalToLocal(global);
    final em = _em;
    int? best;
    var distance = double.infinity;
    // A finger is wider than a line, so the lines beside it count too.
    for (var line = near - (touch ? 1 : 0); line <= near + (touch ? 1 : 0); line++) {
      if (line < 0 || line >= lines.parsed.length) continue;
      if (lines.parsed[line].kind != LineKind.task) continue;
      final text = render.getLocalRectForCaret(TextPosition(offset: lines.bodyOf(line)));
      final spare = touch ? max(0.0, (kMinInteractiveDimension - text.height) / 2) : 0.0;
      final off = max(0.0, max(text.top - at.dy, at.dy - text.bottom));
      final from = touch ? double.negativeInfinity : text.left - em * 1.8;
      final to = touch ? text.left : text.left - em * 0.2;
      if (off > spare || off >= distance || at.dx < from || at.dx > to) continue;
      best = line;
      distance = off;
    }
    if (best == null) return false;
    controller.toggleTask(best);
    return true;
  }

  double get _em => MediaQuery.textScalerOf(context).scale(widget.style?.fontSize ?? 16);

  /// What a screen reader finds on top of the text: boxes to tick, headings and
  /// links. Only those on the screen.
  List<CustomPainterSemantics> _spoken(Size size) {
    final render = _render;
    final box = context.findRenderObject() as RenderBox?;
    final controller = widget.controller;
    if (render == null || box == null || !render.hasSize || controller.showMarks) return const [];
    final lines = controller.lines;
    final shift = render.localToGlobal(Offset.zero, ancestor: box);
    int lineAt(double y) => lines.lineAt(
        render.getPositionForPoint(render.localToGlobal(Offset(0, y))).offset);
    final direction = Directionality.of(context);
    final found = <CustomPainterSemantics>[];
    void add(Rect rect, SemanticsProperties properties) {
      final shown = rect.shift(shift).intersect(Offset.zero & size);
      if (shown.width > 0 && shown.height > 0) {
        found.add(CustomPainterSemantics(rect: shown, properties: properties));
      }
    }

    Rect? around(int start, int end) => render
        .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
        .map((b) => b.toRect())
        .fold(null, (all, b) => all?.expandToInclude(b) ?? b);

    for (var line = lineAt(0); line <= lineAt(render.size.height); line++) {
      final parsed = lines.parsed[line];
      if (parsed.kind == LineKind.task) {
        final text = render.getLocalRectForCaret(TextPosition(offset: lines.bodyOf(line)));
        add(
          Rect.fromLTRB(text.left - _em * 1.8, text.top, render.size.width, text.bottom),
          SemanticsProperties(
            checked: parsed.checked,
            label: lines.visible(line),
            textDirection: direction,
            onTap: () => controller.toggleTask(line),
          ),
        );
      } else if (parsed.kind == LineKind.heading) {
        final rect = around(lines.bodyOf(line), lines.endOf(line));
        if (rect != null) {
          add(rect, SemanticsProperties(
              header: true, label: lines.visible(line), textDirection: direction));
        }
      }
      if (parsed.picture case final name?) {
        final rect = around(lines.starts[line], lines.endOf(line));
        if (rect != null) {
          add(rect, SemanticsProperties(
            image: true,
            label: 'Picture',
            textDirection: direction,
            onTap: widget.onOpenPicture == null ? null : () => widget.onOpenPicture!(name),
          ));
        }
      }
      if (widget.onOpenLink == null) continue;
      var at = lines.starts[line];
      while (at < lines.endOf(line)) {
        final link = lines.linkAt(at);
        if (link == null || link.start < at) {
          at++;
          continue;
        }
        final rect = around(link.start, link.end);
        if (rect != null) {
          add(rect, SemanticsProperties(
            link: true,
            label: controller.text.substring(link.start, link.end),
            textDirection: direction,
            onTap: () => widget.onOpenLink!(link),
          ));
        }
        at = link.end + 1;
      }
    }
    return found;
  }

  Widget _menu(BuildContext context, EditableTextState state) {
    final selection = widget.controller.selection;
    final link = _hovered ??
        (selection.isValid ? widget.controller.lines.linkAt(selection.start) : null);
    final items = state.contextMenuButtonItems;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        if (link != null && widget.onOpenLink != null)
          ContextMenuButtonItem(
            label: switch (link.kind) {
              LinkKind.web => 'Open link',
              LinkKind.note => 'Open note',
              LinkKind.tag => 'Notes with this tag',
            },
            onPressed: () {
              state.hideToolbar();
              widget.onOpenLink!(link);
            },
          ),
        ...items,
        // Flutter offers it only for text.
        if (widget.onPaste != null && !items.any((i) => i.type == ContextMenuButtonType.paste))
          ContextMenuButtonItem(
            type: ContextMenuButtonType.paste,
            onPressed: () {
              state.hideToolbar();
              unawaited(_paste(SelectionChangedCause.toolbar));
            },
          ),
        if (widget.onAddPicture case final onAdd?)
          ContextMenuButtonItem(
            label: 'Add picture',
            onPressed: () {
              state.hideToolbar();
              onAdd();
            },
          ),
        // A phone has them above its keyboard.
        if (!_isTouch(Theme.of(context).platform)) ...[
          if (widget.suggest != null)
            ContextMenuButtonItem(
              label: 'Link to a note',
              onPressed: () {
                state.hideToolbar();
                widget.controller.startLink();
              },
            ),
          for (final (:name, :run) in widget.controller.tableCommands)
            ContextMenuButtonItem(
              label: name,
              onPressed: () {
                state.hideToolbar();
                run();
              },
            ),
        ],
      ],
    );
  }

  Future<void> _paste(SelectionChangedCause cause) async {
    if (await widget.onPaste?.call() ?? false) return;
    await editableTextKey.currentState?.pasteText(cause);
  }

  /// While syntax is hidden, one press of an arrow key must move by something
  /// that can be seen.
  late final _actions = <Type, Action<Intent>>{
    ExtendSelectionByCharacterIntent: _Guarded<ExtendSelectionByCharacterIntent>(
      (intent) => widget.controller.step = intent.forward ? 1 : -1,
      () => widget.controller.step = 0,
    ),
    ExtendSelectionToNextWordBoundaryIntent: _Guarded<ExtendSelectionToNextWordBoundaryIntent>(
      (intent) => widget.controller.step = intent.forward ? 1 : -1,
      () => widget.controller.step = 0,
    ),
    // Flutter's own action is for this wider kind of intent.
    ExtendSelectionVerticallyToAdjacentLineIntent:
        _Until<DirectionalCaretMovementIntent>(() => widget.controller.selection),
    _CellIntent: _MoveCell(this),
    PasteTextIntent: _Paste((intent) => _paste(intent.cause)),
    UndoTextIntent: _Guarded<UndoTextIntent>(
      (_) => widget.controller.restoring = true,
      () => widget.controller.restoring = false,
    ),
    RedoTextIntent: _Guarded<RedoTextIntent>(
      (_) => widget.controller.restoring = true,
      () => widget.controller.restoring = false,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selection = TextSelectionTheme.of(context);
    final touch = _isTouch(theme.platform);
    final cursor = selection.cursorColor ?? theme.colorScheme.primary;
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.tab): _CellIntent(1),
        SingleActivator(LogicalKeyboardKey.tab, shift: true): _CellIntent(-1),
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
              widget.controller.toggleMark(Mark.bold),
          const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
              widget.controller.toggleMark(Mark.italic),
        },
        child: Actions(
          actions: _actions,
          child: SuggestionHost(
            controller: widget.controller,
            focusNode: _focus,
            scroll: _scroll,
            editable: () => _render,
            suggest: widget.suggest,
            child: _editor(context, theme, selection, touch, cursor),
          ),
        ),
      ),
    );
  }

  Widget _editor(
    BuildContext context,
    ThemeData theme,
    TextSelectionThemeData selection,
    bool touch,
    Color cursor,
  ) {
    return RepaintBoundary(
      child: MouseRegion(
        cursor: _hand ? SystemMouseCursors.click : SystemMouseCursors.text,
        onHover: touch ? null : (event) => _hover(event.position),
        onExit: touch ? null : (_) => _hover(null),
        child: _withSemantics(_gestures.buildGestureDetector(
          behavior: HitTestBehavior.translucent,
          child: Padding(
            padding: widget.padding,
            child: ParagraphEditableText(
            key: editableTextKey,
            controller: widget.controller,
            focusNode: _focus,
            scrollController: _scroll,
            autofocus: widget.autofocus,
            onChanged: widget.onChanged,
            inputFormatters: [const PastedLineBreaks(), MarkdownEdits(widget.controller)],
            onSelectionChanged: _selectionChanged,
            onSelectionHandleTapped: _handleTapped,
            style: DefaultTextStyle.of(context).style.merge(widget.style),
            cursorColor: cursor,
            selectionColor: selection.selectionColor ?? cursor.withValues(alpha: 0.4),
            showSelectionHandles: _showHandles,
            selectionControls: touch
                ? materialTextSelectionHandleControls
                : desktopTextSelectionHandleControls,
            contextMenuBuilder: _menu,
            magnifierConfiguration: TextMagnifier.adaptiveMagnifierConfiguration,
            dragStartBehavior: DragStartBehavior.start,
            ),
          ),
        )),
      ),
    );
  }

  Widget _withSemantics(Widget editor) => SemanticsBinding.instance.semanticsEnabled
      ? Stack(
          fit: StackFit.expand,
          children: [
            editor,
            ListenableBuilder(
              listenable: Listenable.merge([widget.controller, _scroll]),
              // Without const, so that every change asks for the places again.
              // ignore: prefer_const_constructors
              builder: (context, _) => CustomPaint(painter: _Spoken(_spoken)),
            ),
          ],
        )
      : editor;
}

/// Draws nothing. It only tells a screen reader what is where.
class _Spoken extends CustomPainter {
  _Spoken(this._build);

  final SemanticsBuilderCallback _build;

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool hitTest(Offset position) => false;

  @override
  SemanticsBuilderCallback get semanticsBuilder => _build;

  @override
  bool shouldRepaint(_Spoken old) => false;

  @override
  bool shouldRebuildSemantics(_Spoken old) => true;
}

class _Gestures extends TextSelectionGestureDetectorBuilder {
  _Gestures(this._editor) : super(delegate: _editor);

  final _NoteEditorState _editor;

  @override
  void onSingleTapUp(TapDragUpDetails details) {
    final at = details.globalPosition;
    final touch = details.kind == PointerDeviceKind.touch;
    if (_editor.look(at) || _editor.tick(at, touch: touch) || _editor.follow(at, touch: touch)) {
      return;
    }
    super.onSingleTapUp(details);
  }

  /// The menu is about the place that was clicked, for example a cell of a table.
  /// Flutter leaves the cursor where it was.
  @override
  void onSecondaryTap() {
    final at = renderEditable.lastSecondaryTapDownPosition;
    final selection = _editor.widget.controller.selection;
    if (at != null && selection.isValid) {
      final offset = renderEditable.getPositionForPoint(at).offset;
      if (offset < selection.start || offset > selection.end) {
        renderEditable.selectPosition(cause: SelectionChangedCause.tap);
        // One that is open is about another place. Otherwise this would only close it.
        editableText.hideToolbar();
      }
    }
    super.onSecondaryTap();
  }

  // Boxes ticked one right after the other come as double and triple taps.
  @override
  void onDoubleTapDown(TapDragDownDetails details) {
    if (!_tickAgain(details)) super.onDoubleTapDown(details);
  }

  @override
  void onTripleTapDown(TapDragDownDetails details) {
    if (!_tickAgain(details)) super.onTripleTapDown(details);
  }

  bool _tickAgain(TapDragDownDetails details) =>
      _editor.tick(details.globalPosition, touch: details.kind == PointerDeviceKind.touch);
}

/// Pastes, once it is known what.
class _Paste extends Action<PasteTextIntent> {
  _Paste(this._paste);

  final Future<void> Function(PasteTextIntent intent) _paste;

  @override
  void invoke(PasteTextIntent intent) => unawaited(_paste(intent));
}

/// Goes to another cell of a table.
class _CellIntent extends Intent {
  const _CellIntent(this.step);

  final int step;
}

/// Outside of tables the Tab key does what it always does.
class _MoveCell extends Action<_CellIntent> {
  _MoveCell(this._editor);

  final _NoteEditorState _editor;

  @override
  bool isEnabled(_CellIntent intent) {
    final controller = _editor.widget.controller;
    return !controller.showMarks && controller.isInTable;
  }

  @override
  void invoke(_CellIntent intent) => _editor.widget.controller.moveCell(intent.step);
}

/// Runs Flutter's own action until the cursor has moved. The rows of a table have a
/// place for each line of their tallest cell, and the other cells end before that.
class _Until<T extends Intent> extends _Guarded<T> {
  _Until(this._place) : super((_) {}, () {});

  final TextSelection Function() _place;

  @override
  Object? invoke(T intent) {
    final from = _place();
    Object? result;
    for (var i = 0; i < 200; i++) {
      result = super.invoke(intent);
      if (_place() != from) break;
    }
    return result;
  }
}

/// Runs Flutter's own action with something set before and reset after it.
class _Guarded<T extends Intent> extends Action<T> {
  _Guarded(this._before, this._after);

  final void Function(T intent) _before;
  final VoidCallback _after;

  @override
  bool get isActionEnabled => callingAction?.isActionEnabled ?? false;

  @override
  bool isEnabled(T intent) => callingAction?.isEnabled(intent) ?? false;

  @override
  bool consumesKey(T intent) => callingAction?.consumesKey(intent) ?? true;

  @override
  Object? invoke(T intent) {
    _before(intent);
    try {
      return callingAction?.invoke(intent);
    } finally {
      _after();
    }
  }
}

/// Turns the Windows line breaks of pasted text into plain ones. Text that was
/// already in the note is left alone.
class PastedLineBreaks extends TextInputFormatter {
  const PastedLineBreaks();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue before, TextEditingValue after) {
    final a = before.text, b = after.text;
    if (!b.contains('\r')) return after;
    var start = 0;
    while (start < a.length && start < b.length && a.codeUnitAt(start) == b.codeUnitAt(start)) {
      start++;
    }
    var end = 0;
    while (end < a.length - start &&
        end < b.length - start &&
        a.codeUnitAt(a.length - 1 - end) == b.codeUnitAt(b.length - 1 - end)) {
      end++;
    }
    final added = b.substring(start, b.length - end);
    final clean = added.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (clean == added) return after;
    final cursor = after.selection.baseOffset;
    final moved = cursor <= start
        ? cursor
        : cursor >= start + added.length
            ? cursor - added.length + clean.length
            : start + clean.length;
    return TextEditingValue(
      text: b.replaceRange(start, start + added.length, clean),
      selection: TextSelection.collapsed(offset: moved),
    );
  }
}

/// Flutter's own text editing, laid out one line of the note at a time.
class ParagraphEditableText extends EditableText {
  ParagraphEditableText({
    super.key,
    required MarkdownController super.controller,
    required super.focusNode,
    required super.style,
    required super.cursorColor,
    super.scrollController,
    super.autofocus,
    super.onChanged,
    super.inputFormatters,
    super.onSelectionChanged,
    super.onSelectionHandleTapped,
    super.selectionColor,
    super.showSelectionHandles,
    super.selectionControls,
    super.contextMenuBuilder,
    super.magnifierConfiguration,
    super.dragStartBehavior,
  }) : super(
          backgroundCursorColor: const Color(0xFF808080),
          rendererIgnoresPointer: true,
          maxLines: null,
          // Flutter would force body text height on every line, headings too.
          strutStyle: StrutStyle.disabled,
          // Highlights whole lines. Flutter's default depends on the lines around
          // each line, which would leave gaps here.
          selectionHeightStyle: ui.BoxHeightStyle.max,
          expands: true,
          keyboardType: TextInputType.multiline,
          textCapitalization: TextCapitalization.sentences,
          // Straight quotes and dashes must survive in Markdown and code.
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          // Notes are private: ask the keyboard not to learn from them.
          enableIMEPersonalizedLearning: false,
          scrollPadding: const EdgeInsets.all(32),
          cursorOpacityAnimates: false,
          paintCursorAboveText: false,
        );

  @override
  EditableTextState createState() => ParagraphEditableTextState();
}
