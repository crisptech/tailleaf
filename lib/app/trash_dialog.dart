import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../vault/note_index.dart';
import '../vault/vault.dart';
import 'note_list.dart';
import 'notes_model.dart';

/// The deleted notes, each with a button that puts it back.
class TrashDialog extends StatefulWidget {
  const TrashDialog({super.key, required this.model});

  final NotesModel model;

  @override
  State<TrashDialog> createState() => _TrashDialogState();
}

class _TrashDialogState extends State<TrashDialog> {
  /// Null while they are read.
  List<TrashedNote>? _notes;
  String? _error;
  String? _done;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final notes = await widget.model.deletedNotes();
      if (mounted) setState(() => _notes = notes);
    } on VaultException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _putBack(TrashedNote note) async {
    setState(() => _error = _done = null);
    try {
      await widget.model.putBack(note);
      if (!mounted) return;
      setState(() {
        _notes = [..._notes!]..remove(note);
        _done = '"${note.title}" is back in your notes.';
      });
    } on VaultException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final notes = _notes;
    final now = DateTime.now();
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
              child: Text('Deleted notes', style: Type.heading.copyWith(color: p.ink)),
            ),
            if (notes != null && notes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text('Notes you delete can be brought back here.',
                    style: Type.body.copyWith(color: p.quiet)),
              ),
            if (notes != null && notes.isNotEmpty)
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: notes.length,
                  itemBuilder: (context, i) => Padding(
                    padding: const EdgeInsets.fromLTRB(24, 6, 12, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                notes[i].title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Type.strong.copyWith(color: p.ink),
                              ),
                              Text(
                                [shortDate(context, notes[i].deleted, now), notes[i].snippet]
                                    .where((part) => part.isNotEmpty)
                                    .join('  '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Type.small.copyWith(color: p.quiet),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => _putBack(notes[i]),
                          child: Text('Restore', semanticsLabel: 'Restore ${notes[i].title}'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (notes != null && notes.length == Vault.trashShown)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: Text('Older ones are in the .trash folder of your notes.',
                    style: Type.small.copyWith(color: p.quiet)),
              ),
            for (final (text, color) in [(_error, p.warning), (_done, p.accent)])
              if (text != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                  child: Text(text, style: Type.body.copyWith(color: color)),
                ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
