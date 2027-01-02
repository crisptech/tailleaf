import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../share/sharing.dart';
import '../sync/sync_state.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart';
import 'dates.dart';
import 'device.dart';
import 'sync_dialog.dart' show LocalRow;

/// Who may read a note in a browser. Without a [path], everyone who may read anything.
class ShareDialog extends StatefulWidget {
  const ShareDialog({super.key, required this.sync, this.path, this.title = ''});

  final SyncControl sync;
  final String? path;
  final String title;

  @override
  State<ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<ShareDialog> {
  final _name = TextEditingController();
  late final StreamSubscription<SyncState> _states;
  Sharing? _sharing;
  bool _busy = false;
  String? _error;

  /// Something changed while this was asked.
  bool _again = false;

  SyncControl get _sync => widget.sync;
  bool get _forNote => widget.path != null;

  @override
  void initState() {
    super.initState();
    _states = _sync.states.listen((_) => _look());
    _look();
  }

  @override
  void dispose() {
    _states.cancel();
    _name.dispose();
    super.dispose();
  }

  /// Someone may have opened a link, or a network came.
  Future<void> _look() async {
    if (_busy) {
      _again = true;
      return;
    }
    await _do(ShareStep.look, keepError: _sharing != null);
  }

  Future<bool> _do(ShareStep step,
      {String? person, String? name, bool withNote = true, bool keepError = false}) async {
    setState(() {
      _busy = true;
      if (!keepError) _error = null;
    });
    var done = false;
    try {
      final sharing = await _sync.share(step,
          person: person, name: name, path: withNote ? widget.path : null);
      done = true;
      if (mounted) _sharing = sharing;
    } on VaultException catch (e) {
      if (step != ShareStep.look || _sharing == null) _error = e.message;
    }
    if (!mounted) return done;
    setState(() => _busy = false);
    if (_again) {
      _again = false;
      unawaited(_look());
    }
    return done;
  }

  Future<void> _add() async {
    if (await _do(ShareStep.add, name: _name.text) && mounted) {
      _name.clear();
      FocusScope.of(context).unfocus();
    }
  }

  Future<void> _remove(Person person) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${person.name}?', style: Type.heading),
        content: const Text('They cannot open any of your notes from then on. What they have '
            'read, they may have copied.', style: Type.body),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true), child: const Text('Remove')),
        ],
      ),
    );
    if (sure ?? false) await _do(ShareStep.remove, person: person.id);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final quiet = Type.body.copyWith(color: p.quiet);
    final sharing = _sharing;
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _forNote ? 'Share "${widget.title}"' : 'People',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Type.heading.copyWith(color: p.ink),
              ),
              const SizedBox(height: 8),
              Text(
                _forNote
                    ? 'The people you choose read it in a browser. They cannot change it, and '
                        'they see your changes while your computer is on.'
                    : 'They read the notes you share in a browser, and nothing else.',
                style: quiet,
              ),
              if (sharing == null && _error == null) ...[
                const SizedBox(height: 16),
                Text('One moment.', style: quiet),
              ],
              if (sharing != null) ..._people(p, sharing, quiet),
              if (_error ?? sharing?.problem case final text?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(text, style: Type.body.copyWith(color: p.warning)),
                ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  if (sharing == null && _error != null)
                    TextButton(onPressed: _busy ? null : _look, child: const Text('Try again')),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Done'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _people(Palette p, Sharing sharing, TextStyle quiet) {
    // A phone only asks: the computer shows the page, and its own network counts.
    final local = isMobile ? null : _sync.state?.local;
    final isNear = sharing.links.any((l) => l.isLocal);
    return [
      for (final person in sharing.people) ...[
        const SizedBox(height: 16),
        _PersonRow(
          key: ValueKey(person.id),
          person: person,
          note: _forNote ? sharing.note : null,
          links: sharing.links,
          all: !_forNote,
          onAllow: sharing.note == null
              ? null
              : (on) => _do(on ? ShareStep.allow : ShareStep.deny, person: person.id),
          onCode: () => _do(ShareStep.code, person: person.id),
          onRemove: () => _remove(person),
        ),
      ],
      const SizedBox(height: 20),
      Text(sharing.people.isEmpty ? 'Who is it for?' : 'Someone else', style: Type.strong),
      const SizedBox(height: 8),
      TextField(
        controller: _name,
        maxLength: 40,
        textCapitalization: TextCapitalization.words,
        onSubmitted: (_) => _busy ? null : _add(),
        style: Type.body.copyWith(color: p.ink),
        decoration: InputDecoration(
          hintText: 'Name',
          hintStyle: TextStyle(color: p.quiet),
          counterText: '',
          filled: true,
          fillColor: p.field,
          border: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(6)),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(
          onPressed: _busy ? null : _add,
          child: Text(_forNote ? 'Share with them' : 'Add'),
        ),
      ),
      if (local != null && (!isNear || local.allowed)) ...[
        const SizedBox(height: 20),
        LocalRow(
          local: local,
          title: 'Reachable in this network',
          about: '${local.name}. People in it need nothing but a browser.',
          onChanged: (on) async {
            try {
              await _sync.useNetwork(on);
            } on VaultException catch (e) {
              if (mounted) setState(() => _error = e.message);
            }
            if (mounted) await _look();
          },
        ),
      ],
      if (sharing.links.isEmpty && !(local?.allowed ?? false)) ...[
        const SizedBox(height: 12),
        Text(
          local == null
              ? 'Your computer cannot be reached now. Connect Tailscale there, or open this on '
                  'the computer and let it use its network.'
              : 'Nobody can reach this computer yet. Turn on the switch above, or connect '
                  'Tailscale.',
          style: Type.body.copyWith(color: p.warning),
        ),
      ],
    ];
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    super.key,
    required this.person,
    required this.note,
    required this.links,
    required this.all,
    required this.onAllow,
    required this.onCode,
    required this.onRemove,
  });

  final Person person;
  final String? note;
  final List<({String address, bool isLocal})> links;

  /// Shows everything they may read, and not only about one note.
  final bool all;
  final ValueChanged<bool>? onAllow;
  final VoidCallback onCode;
  final VoidCallback onRemove;

  String _status(BuildContext context) {
    final seen = person.seen;
    if (seen == null) return 'Has not opened the link yet';
    return 'Last here: ${shortDate(context, seen, DateTime.now())}';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Type.small.copyWith(color: p.quiet);
    final may = person.notes.any((n) => n.id == note);
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(person.name, style: Type.strong.copyWith(color: p.ink)),
        Text(_status(context), style: small),
      ],
    );
    final code = person.code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (all)
          Row(
            children: [
              Expanded(child: name),
              TextButton(onPressed: onRemove, child: const Text('Remove')),
            ],
          )
        else
          MergeSemantics(
            child: Row(
              children: [
                Expanded(child: name),
                Switch(value: may, onChanged: onAllow),
              ],
            ),
          ),
        if (all)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              person.notes.isEmpty
                  ? 'Reads no note now'
                  : 'Reads ${person.notes.map((n) => '"${n.title}"').join(', ')}',
              style: small,
            ),
          ),
        if (all || may)
          if (code != null)
            _Invitation(person: person, code: code, links: links)
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onCode,
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 0), minimumSize: const Size(0, 48)),
                child: const Text('New link for another device'),
              ),
            ),
      ],
    );
  }
}

/// What to send to someone who was not there yet.
class _Invitation extends StatelessWidget {
  const _Invitation({required this.person, required this.code, required this.links});

  final Person person;
  final String code;
  final List<({String address, bool isLocal})> links;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Type.small.copyWith(color: p.quiet);
    final ends = person.codeEnds;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? p.field : p.side,
        borderRadius: const BorderRadius.all(Radius.circular(6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Send ${person.name} ${links.length > 1 ? 'one of these links' : 'this link'}',
              style: Type.strong.copyWith(color: p.ink)),
          for (final link in links) ...[
            const SizedBox(height: 10),
            Text(
              link.isLocal
                  ? 'For the same Wi-Fi. Not encrypted: others in that network could read along.'
                  : 'From anywhere, if you shared this computer with them in Tailscale.',
              style: small,
            ),
            const SizedBox(height: 4),
            _Link('${link.address}/open/$code'),
          ],
          if (links.isEmpty) ...[
            const SizedBox(height: 4),
            Text('It shows up here once your computer can be reached.', style: small),
          ],
          const SizedBox(height: 10),
          Text(
            'Works once, in one browser'
            '${ends == null ? '' : ', until ${dayAndMonth(context, ends, DateTime.now())}'}. '
            'The code in it is $code.',
            style: small,
          ),
        ],
      ),
    );
  }
}

class _Link extends StatefulWidget {
  const _Link(this.address);

  final String address;

  @override
  State<_Link> createState() => _LinkState();
}

class _LinkState extends State<_Link> {
  String? _copied;

  Future<void> _copy() async {
    final address = widget.address;
    await Clipboard.setData(ClipboardData(text: address));
    if (mounted) setState(() => _copied = address);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // The button goes below where there is no room beside the link.
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SelectableText(widget.address, style: Type.small.copyWith(color: p.ink)),
        OutlinedButton(
          onPressed: _copy,
          style: ButtonStyle(
            side: WidgetStateProperty.resolveWith((states) =>
                states.contains(WidgetState.focused)
                    ? BorderSide(color: p.accent, width: 2)
                    : BorderSide(color: p.edge)),
          ),
          child: Text(_copied == widget.address ? 'Copied' : 'Copy'),
        ),
      ],
    );
  }
}
