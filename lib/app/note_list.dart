import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../vault/note_index.dart';
import 'dates.dart';
import 'device.dart' as device;
import 'notes_model.dart';
import 'sync_dialog.dart';
import 'update_bar.dart';

/// Search, a button for a new note, and the notes, newest first.
class NoteListPane extends StatelessWidget {
  const NoteListPane({
    super.key,
    required this.model,
    required this.search,
    required this.searchFocus,
    required this.onOpen,
    required this.onNew,
    required this.onSettings,
    this.onSync,
    this.onLock,
    this.onUpdate,
    this.onSearch,
    this.onMove,
    this.onTag,
    this.narrow = false,
  });

  /// Gets every search that was finished with Enter.
  final ValueChanged<String>? onSearch;

  /// Only in a private folder: brings notes in.
  final VoidCallback? onMove;

  /// Gets the tag that was chosen while one is typed in the search.
  final ValueChanged<String>? onTag;

  final NotesModel model;
  final TextEditingController search;
  final FocusNode searchFocus;
  final ValueChanged<String> onOpen;
  final VoidCallback onNew;
  final VoidCallback onSettings;
  final VoidCallback? onSync;

  /// Null if the notes are not encrypted.
  final VoidCallback? onLock;
  final InstallUpdate? onUpdate;

  /// On a phone the button for a new note is where the thumb is.
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ColoredBox(
      color: p.side,
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            if (onMove != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('Private', style: Type.strong.copyWith(color: p.accent)),
                    ),
                    TextButton(onPressed: onMove, child: const Text('Move notes here')),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(child: _SearchField(controller: search, focus: searchFocus, model: model, onOpen: onOpen, onSearch: onSearch)),
                  const SizedBox(width: 4),
                  if (!narrow)
                    IconButton(
                      onPressed: onNew,
                      tooltip: device.withKeys('New note', 'Ctrl+N'),
                      color: p.accent,
                      icon: const Icon(Icons.edit_note, size: 26),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ListenableBuilder(
                    listenable: model,
                    builder: (context, _) => _notes(context, p),
                  ),
                  if (narrow)
                    Positioned(
                      right: 16,
                      bottom: 16,
                      child: FloatingActionButton(
                        onPressed: onNew,
                        tooltip: 'New note',
                        elevation: 2,
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(14)),
                        ),
                        child: const Icon(Icons.edit_note, size: 28),
                      ),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: p.line),
            if ((model.sync, onUpdate) case (final sync?, final onUpdate?))
              UpdateBar(
                sync: sync,
                onUpdate: onUpdate,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: ListenableBuilder(
                      listenable: model,
                      builder: (context, _) => StreamBuilder(
                        stream: model.sync?.states,
                        initialData: model.sync?.state,
                        builder: (context, sync) => Text(
                          [
                            switch ((model.results?.length, model.notes.length)) {
                              _ when !model.ready => '',
                              (0, _) when model.query.trim() == '#' =>
                                model.tags.length == 1 ? '1 tag' : '${model.tags.length} tags',
                              (NoteIndex.mostFound, final n) =>
                                'the best ${NoteIndex.mostFound} of $n notes',
                              (final found?, 1) => '$found of 1 note',
                              (final found?, final n) => '$found of $n notes',
                              (_, 1) => '1 note',
                              (_, final n) => '$n notes',
                            },
                            if (model.ready) ?SyncButton.words(sync.data),
                          ].join(', '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Type.small.copyWith(color: p.quiet),
                        ),
                      ),
                    ),
                  ),
                  if (onSync != null) SyncButton(sync: model.sync!, onPressed: onSync!),
                  if (onLock != null)
                    IconButton(
                      onPressed: onLock,
                      tooltip: device.withKeys('Lock', 'Ctrl+L'),
                      icon: const Icon(Icons.lock_outline),
                    ),
                  IconButton(
                    onPressed: onSettings,
                    tooltip: 'Settings',
                    icon: const Icon(Icons.tune),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _notes(BuildContext context, Palette p) {
    final results = model.results;
    final shown = results ?? model.notes;
    final tags = onTag == null ? const <NoteTag>[] : model.tags;
    if (shown.isEmpty && tags.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            !model.ready
                ? ''
                : results != null
                    ? model.query.trim() == '#'
                        ? 'No note has a tag yet. Write #idea in one, for example.'
                        : model.query.contains('#')
                            ? 'No note has all of these tags and words.'
                            : 'No note has all of these words.'
                    : 'Notes you write show up here.',
            style: Type.body.copyWith(color: p.quiet),
          ),
        ),
      );
    }
    final scale = MediaQuery.textScalerOf(context);
    final height = 26 + scale.scale(14) * 1.4 + scale.scale(12.5) * 1.4;
    final now = DateTime.now();
    Widget row(NoteSummary note) => _NoteRow(
          note: note,
          now: now,
          selected: note.path == model.session?.note?.path,
          shared: model.shared.contains(note.path),
          onOpen: () => onOpen(note.path),
          onDelete: () => model.delete(note.path),
        );
    if (tags.isNotEmpty) {
      final short = max(40.0, scale.scale(14) * 2.2);
      return ListView.builder(
        key: const PageStorageKey('tags'),
        padding: EdgeInsets.only(bottom: narrow ? 88 : 8),
        itemExtentBuilder: (i, _) => i < tags.length ? short : height,
        itemCount: tags.length + shown.length,
        itemBuilder: (context, i) => i < tags.length
            ? _TagRow(tag: tags[i], onTap: () => onTag!(tags[i].name))
            : row(shown[i - tags.length]),
      );
    }
    return ListView.builder(
      key: PageStorageKey(results == null ? 'all' : 'found'),
      padding: EdgeInsets.only(bottom: narrow ? 88 : 8),
      // One fixed height, so 10,000 notes scroll as easily as ten.
      itemExtent: height,
      itemCount: shown.length,
      itemBuilder: (context, i) => row(shown[i]),
    );
  }
}

/// A tag to search for.
class _TagRow extends StatelessWidget {
  const _TagRow({required this.tag, required this.onTap});

  final NoteTag tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: p.hover,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text('#${tag.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.body.copyWith(color: p.accent)),
              ),
              const SizedBox(width: 8),
              Text(tag.notes == 1 ? '1 note' : '${tag.notes} notes',
                  style: Type.small.copyWith(color: p.quiet)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focus,
    required this.model,
    required this.onOpen,
    this.onSearch,
  });

  final ValueChanged<String>? onSearch;
  final TextEditingController controller;
  final FocusNode focus;
  final NotesModel model;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TextField(
      controller: controller,
      focusNode: focus,
      onChanged: model.search,
      // The keyboard of a phone would offer a secret word again later.
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      // Without a focus no shortcut would work. On a phone the keyboard has to go.
      onEditingComplete: device.isMobile ? null : () {},
      onSubmitted: (text) {
        onSearch?.call(text);
        final found = model.results;
        if (found != null && found.isNotEmpty) onOpen(found.first.path);
      },
      style: Type.body,
      decoration: InputDecoration(
        hintText: 'Search',
        hintStyle: Type.body.copyWith(color: p.quiet),
        isDense: true,
        filled: true,
        fillColor: p.field,
        hoverColor: Colors.transparent,
        prefixIcon: Icon(Icons.search, size: 18, color: p.quiet),
        prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 36),
        suffixIcon: ValueListenableBuilder(
          valueListenable: controller,
          builder: (context, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  onPressed: () {
                    controller.clear();
                    model.search('');
                  },
                  tooltip: device.withKeys('Clear', 'Esc'),
                  icon: const Icon(Icons.close, size: 16),
                ),
        ),
        suffixIconConstraints: const BoxConstraints(minHeight: 36, maxHeight: 36),
        contentPadding: const EdgeInsets.symmetric(vertical: 9),
        border: const OutlineInputBorder(
          borderSide: BorderSide.none,
          borderRadius: BorderRadius.all(Radius.circular(6)),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: p.accent, width: 1.5),
          borderRadius: const BorderRadius.all(Radius.circular(6)),
        ),
      ),
    );
  }
}

class _NoteRow extends StatefulWidget {
  const _NoteRow({
    required this.note,
    required this.now,
    required this.selected,
    required this.shared,
    required this.onOpen,
    required this.onDelete,
  });

  final NoteSummary note;
  final DateTime now;
  final bool selected;

  /// Other people can read it.
  final bool shared;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  State<_NoteRow> createState() => _NoteRowState();
}

class _NoteRowState extends State<_NoteRow> {
  bool _focused = false;

  Future<void> _menu(BuildContext context, Offset at) async {
    final screen = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final delete = await showMenu<bool>(
      context: context,
      position: RelativeRect.fromRect(at & Size.zero, Offset.zero & screen.size),
      items: const [
        PopupMenuItem(value: true, height: 40, child: Text('Delete note', style: Type.body)),
      ],
    );
    if (delete ?? false) widget.onDelete();
  }

  /// [text] with the words that a search found standing out.
  static TextSpan _marked(NoteSummary note, String text, Palette p) {
    if (note.found.isEmpty) return TextSpan(text: text);
    final style = TextStyle(color: p.accent, fontWeight: FontWeight.w700);
    var at = 0;
    return TextSpan(children: [
      for (final word in note.foundIn(text)) ...[
        TextSpan(text: text.substring(at, word.start)),
        TextSpan(text: text.substring(word.start, at = word.end), style: style),
      ],
      TextSpan(text: text.substring(at)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final _NoteRow(:note, :now, :selected, :onOpen) = widget;
    var held = Offset.zero;
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? p.selected : Colors.transparent,
        child: InkWell(
          onTap: onOpen,
          onTapDown: (details) => held = details.globalPosition,
          onLongPress: () => _menu(context, held),
          onSecondaryTapUp: (details) => _menu(context, details.globalPosition),
          // Not transparent: the ink keeps its alpha when the colour changes, so it would turn black.
          hoverColor: selected ? p.selected : p.hover,
          focusColor: Colors.transparent,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Container(
            foregroundDecoration: _focused
                ? BoxDecoration(border: Border.all(color: p.accent, width: 2))
                : null,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text.rich(
                        _marked(note, note.title, p),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.strong.copyWith(color: p.ink),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (widget.shared) ...[
                      Icon(Icons.people_outline, size: 16, color: p.quiet, semanticLabel: 'Shared'),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      shortDate(context, note.modified, now),
                      style: Type.small.copyWith(color: p.quiet),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text.rich(
                  _marked(note, note.snippet.isEmpty ? 'No other text' : note.snippet, p),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.small.copyWith(color: p.quiet),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
