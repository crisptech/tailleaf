import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../editor/format_bar.dart';
import '../editor/note_editor.dart';
import '../vault/note_links.dart';
import 'device.dart' as device;
import 'note_list.dart';
import 'notes_model.dart';
import 'picture_view.dart';
import 'update_bar.dart';

/// The list beside the editor, or one at a time on a narrow screen.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.model,
    required this.onSettings,
    this.onSync,
    this.onLock,
    this.onUpdate,
    this.newNote,
    this.onSearch,
    this.onMove,
    this.onShare,
  });

  /// Lets the owner choose who may read the note at a path.
  final ValueChanged<String>? onShare;

  /// Gets every search that was finished with Enter.
  final ValueChanged<String>? onSearch;

  /// Only in a private folder: brings notes in.
  final VoidCallback? onMove;

  bool get isPrivate => onMove != null;

  final NotesModel model;
  final VoidCallback onSettings;

  /// Null if there is nothing to sync with.
  final VoidCallback? onSync;

  /// Null if the notes are not encrypted.
  final VoidCallback? onLock;
  final InstallUpdate? onUpdate;

  /// Tells when the owner wants a new note from outside the window.
  final Listenable? newNote;

  static const twoPanes = 720.0;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _editorFocus = FocusNode();
  late final StreamSubscription<Message> _messages;

  NotesModel get _model => widget.model;

  @override
  void initState() {
    super.initState();
    _messages = _model.messages.stream.listen(_show);
    widget.newNote?.addListener(_new);
  }

  @override
  void dispose() {
    widget.newNote?.removeListener(_new);
    _messages.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _editorFocus.dispose();
    super.dispose();
  }

  void _show(Message message) {
    if (!mounted) return;
    final narrow = MediaQuery.sizeOf(context).width < HomeScreen.twoPanes;
    // On a phone it stays clear of the buttons at the bottom.
    final below = _model.session == null ? 148.0 : 64.0;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message.text),
        width: narrow ? null : 420,
        margin: narrow ? EdgeInsets.fromLTRB(16, 0, 16, below) : null,
        persist: false,
        action: message.undo == null
            ? null
            : SnackBarAction(label: 'Undo', onPressed: message.undo!),
      ));
  }

  Future<void> _new() async {
    await _model.startNote();
    _editorFocus.requestFocus();
  }

  Future<void> _open(String path) => _model.open(path);

  Future<void> _findNote() async {
    if (MediaQuery.sizeOf(context).width < HomeScreen.twoPanes && _model.session != null) {
      if (!await _model.closeNote()) return;
      await WidgetsBinding.instance.endOfFrame;
    }
    _searchFocus.requestFocus();
    _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
  }

  void _clearSearch() {
    _search.clear();
    _model.search('');
  }

  Future<void> _openLink(Link link) async {
    final address = link.address;
    switch (link.kind) {
      case LinkKind.note:
        await _model.follow(address);
        // One that was only begun is there to be written.
        if (mounted && _model.session?.note == null) _editorFocus.requestFocus();
        return;
      case LinkKind.tag:
        return _showTag(address);
      case LinkKind.web:
    }
    if (await device.openLink(address)) return;
    _show(Message(device.webAddress(address) == null
        ? 'Only web and mail addresses can be opened, and this is neither: $address'
        : 'No program on this device opened $address'));
  }

  /// Shows the notes with [tag] in the list.
  Future<void> _showTag(String tag) async {
    if (MediaQuery.sizeOf(context).width < HomeScreen.twoPanes) {
      if (!await _model.closeNote() || !mounted) return;
    }
    _searchFor('#$tag ');
  }

  void _searchFor(String text) {
    _search.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _model.search(text);
  }

  void _escape() {
    if (_search.text.isNotEmpty) {
      _clearSearch();
    } else if (_searchFocus.hasFocus) {
      _editorFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _new,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _findNote,
        const SingleActivator(LogicalKeyboardKey.comma, control: true): widget.onSettings,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): ?widget.onLock,
        const SingleActivator(LogicalKeyboardKey.slash, control: true): () =>
            _model.showMarks = !_model.showMarks,
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _model.goBack,
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: Scaffold(
          body: LayoutBuilder(
            builder: (context, size) {
              final wide = size.maxWidth >= HomeScreen.twoPanes;
              final list = NoteListPane(
                model: _model,
                search: _search,
                searchFocus: _searchFocus,
                onOpen: _open,
                onNew: _new,
                onSettings: widget.onSettings,
                onSync: widget.onSync,
                onLock: widget.onLock,
                onUpdate: widget.onUpdate,
                onSearch: widget.onSearch,
                onTag: (tag) => _searchFor(TagQuery.complete(_search.text, tag)),
                onMove: widget.onMove,
                narrow: !wide,
              );
              return ListenableBuilder(
                listenable: _model,
                builder: (context, _) {
                  final session = _model.session;
                  // Back goes where a link was, leaves the note, then the search, then the app.
                  final inNote = !wide && session != null;
                  return PopScope(
                    canPop: !inNote && _model.query.isEmpty && !widget.isPrivate,
                    onPopInvokedWithResult: (popped, _) {
                      if (popped) return;
                      if (inNote) {
                        _model.canGoBack ? _model.goBack() : _model.closeNote();
                      } else if (_model.query.isNotEmpty) {
                        _clearSearch();
                      } else {
                        widget.onLock!();
                      }
                    },
                    child: !wide
                        ? (session == null ? list : _editor(session, back: true))
                        : Row(
                            children: [
                              SizedBox(width: min(320, size.maxWidth * 0.34), child: list),
                              VerticalDivider(width: 1, color: p.line),
                              Expanded(
                                child: session == null
                                    ? _nothingOpen(p)
                                    : _editor(session, back: false),
                              ),
                            ],
                          ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _nothingOpen(Palette p) => Center(
        child: !_model.ready
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _model.notes.isEmpty ? 'Write your first note' : 'No note open',
                    style: Type.heading.copyWith(color: p.ink),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _new, child: const Text('New note')),
                ],
              ),
      );

  Widget _editor(EditSession session, {required bool back}) => EditorPane(
        key: ObjectKey(session),
        session: session,
        model: _model,
        focus: _editorFocus,
        back: back,
        isPrivate: widget.isPrivate,
        onOpenLink: _openLink,
        onShare: widget.onShare,
      );
}

/// The open note, with the few things that can be done to it above.
class EditorPane extends StatefulWidget {
  const EditorPane({
    super.key,
    required this.session,
    required this.model,
    required this.focus,
    required this.back,
    required this.onOpenLink,
    this.isPrivate = false,
    this.onShare,
  });

  final ValueChanged<String>? onShare;

  final bool isPrivate;

  final EditSession session;
  final NotesModel model;
  final FocusNode focus;
  final bool back;
  final ValueChanged<Link> onOpenLink;

  @override
  State<EditorPane> createState() => _EditorPaneState();
}

class _EditorPaneState extends State<EditorPane> {
  /// About 75 letters, which is comfortable to read.
  static const _column = 680.0;

  /// The link or tag under the mouse.
  Link? _link;

  String _about(Link link) => switch (link.kind) {
        LinkKind.web => 'Ctrl+click opens ${link.address}',
        LinkKind.note when widget.model.knows(link.address) =>
          'Ctrl+click opens the note "${link.address}"',
        LinkKind.note => 'Ctrl+click starts the note "${link.address}"',
        LinkKind.tag => 'Ctrl+click shows the notes with #${link.address}',
      };

  Future<void> _pick() async {
    // The notes can lock while the owner chooses, and this screen is gone then.
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    final device.Picked picked;
    try {
      picked = await device.pickPictures();
    } on PlatformException {
      return say('The pictures could not be opened.');
    }
    if (!mounted) {
      if (picked.pictures.isNotEmpty) say('The note was closed, so no picture was added.');
      return;
    }
    await _add(picked);
  }

  Future<bool> _paste() async {
    final pasted = await device.pastedPictures();
    if (pasted == null) return false;
    if (mounted) await _add(pasted);
    return true;
  }

  Future<void> _add(device.Picked picked) async {
    await widget.model.addPictures(widget.session, picked.pictures);
    if (!mounted) return;
    widget.focus.requestFocus();
    if (picked.failed > 0) {
      widget.model.messages.add(Message(picked.failed == 1
          ? 'One file is not a picture that Tailleaf can read.'
          : '${picked.failed} files are not pictures that Tailleaf can read.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final EditorPane(:session, :model, :focus, :back, :isPrivate, :onOpenLink) = widget;
    final error = model.saveError;
    final path = session.note?.path;
    return SafeArea(
      left: back,
      child: Column(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  if (back || model.canGoBack)
                    IconButton(
                      onPressed: model.canGoBack ? model.goBack : model.closeNote,
                      tooltip: back ? 'Back' : device.withKeys('Back', 'Alt+Left'),
                      icon: const Icon(Icons.arrow_back),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      error != null
                          ? 'Not saved. Trying again. $error'
                          : _link != null
                              ? _about(_link!)
                              : [if (isPrivate) 'Private', ?path].join('  '),
                      maxLines: error == null ? 1 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: Type.small.copyWith(color: error == null ? p.quiet : p.warning),
                    ),
                  ),
                  if (model.linkedFrom.isNotEmpty) _LinkedFrom(model: model),
                  IconButton(
                    onPressed: () => model.showMarks = !model.showMarks,
                    isSelected: model.showMarks,
                    color: model.showMarks ? p.accent : null,
                    tooltip: device.withKeys(
                        model.showMarks ? 'Hide Markdown' : 'Show Markdown', 'Ctrl+/'),
                    icon: const Icon(Icons.code),
                  ),
                  if ((path, widget.onShare) case (final path?, final onShare?))
                    IconButton(
                      onPressed: () => onShare(path),
                      color: model.shared.contains(path) ? p.accent : null,
                      tooltip: model.shared.contains(path) ? 'Shared with others' : 'Share note',
                      icon: const Icon(Icons.people_outline),
                    ),
                  if (path != null)
                    IconButton(
                      onPressed: () => model.delete(path),
                      tooltip: 'Delete note',
                      icon: const Icon(Icons.delete_outline),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, size) => NoteEditor(
                controller: session.controller,
                focusNode: focus,
                autofocus: !back || session.note == null,
                onOpenLink: onOpenLink,
                onHoverLink: (link) => setState(() => _link = link),
                onOpenPicture: (name) => PictureView.show(context, name, model.picture),
                onAddPicture: device.isMobile ? null : _pick,
                onPaste: device.isMobile ? null : _paste,
                suggest: model.suggest,
                style: Type.editor.copyWith(color: p.ink),
                padding: EdgeInsets.symmetric(
                  horizontal: max(back ? 20 : 32, (size.maxWidth - _column) / 2),
                ),
              ),
            ),
          ),
          if (Theme.of(context).platform == TargetPlatform.android)
            ListenableBuilder(
              listenable: focus,
              builder: (context, _) => focus.hasFocus
                  ? FormatBar(controller: session.controller, onPicture: _pick, canLink: true)
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }
}

/// How many notes link to the open one. Pressed, it lists them.
class _LinkedFrom extends StatelessWidget {
  const _LinkedFrom({required this.model});

  final NotesModel model;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final notes = model.linkedFrom;
    final label = notes.length == 1 ? 'Linked from 1 note' : 'Linked from ${notes.length} notes';
    return PopupMenuButton<String>(
      tooltip: label,
      onSelected: model.visit,
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 320, maxHeight: 420),
      itemBuilder: (_) => [
        PopupMenuItem(
          enabled: false,
          height: 36,
          child: Text(label, style: Type.small.copyWith(color: p.quiet)),
        ),
        for (final note in notes)
          PopupMenuItem(
            value: note.path,
            child: Text(note.title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.body),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.link, size: 20, color: p.quiet),
            const SizedBox(width: 4),
            Text('${notes.length}', style: Type.small.copyWith(color: p.quiet)),
          ],
        ),
      ),
    );
  }
}
