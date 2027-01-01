import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../design/theme.dart';
import '../vault/boxes.dart';
import '../vault/key_file.dart';
import '../vault/note_index.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart';
import '../vault/vault_service.dart';
import 'device.dart' as device;
import 'encryption.dart';
import 'fingerprint.dart';
import 'notes_model.dart';
import 'settings.dart';

/// The work on private folders. Tests do it without isolates.
class PrivateAccess {
  const PrivateAccess();

  Future<List<String>> find(Settings settings, String word) =>
      BoxService.find(settings.boxes, word);

  /// Returns the recovery key.
  Future<String> make(Settings settings, String word, String passphrase) =>
      BoxService.make(settings.boxes, word, passphrase);

  /// Returns the new recovery key. Without [word] it stays the same.
  Future<String> change(
          Settings settings, String box, String secret, String passphrase, String? word) =>
      BoxService.change(settings.boxes, box, secret, passphrase, word);

  Future<KeptKey> key(Settings settings, String box, String secret) =>
      BoxService.keyOf(settings.boxes, box, secret);

  Future<PrivateStore> open(Settings settings, List<String> boxes,
          {String? secret, KeptKey? key}) async =>
      BoxService.start(
        BoxSetup(
          home: settings.boxes,
          ids: boxes,
          name: await device.name(),
          mobile: device.isMobile,
        ),
        secret: secret,
        key: key,
      );
}

/// The private folder that is on the screen, if any: first its lock, then its notes.
///
/// It closes by itself, and nothing else in the app says that there is one.
class PrivateNotes extends ChangeNotifier {
  PrivateNotes(this._settings, this._access, {required this.onClose});

  final Settings _settings;
  final PrivateAccess _access;

  /// Takes away whatever is above the notes.
  final VoidCallback onClose;

  /// It closes after this long without a key or a click, and on a phone this long after
  /// the app was left.
  static const restTime = Duration(minutes: 5), awayTime = Duration(minutes: 1);

  /// The folders with the word that was typed, while their lock is on the screen.
  List<String>? _asked;

  NotesModel? model;
  PrivateStore? _store;
  PrivateStore? get store => _store;
  final _heard = <StreamSubscription<void>>[];
  SyncFeed? _sync;

  bool get isShown => _asked != null || model != null;

  String get _box => _store?.box ?? _asked!.first;

  /// Each folder has a key of its own in the phone.
  Fingerprint get fingerprint {
    final box = _box;
    return Fingerprint(() => File(p.join(_settings.boxes, box, 'fingerprint.json')),
        name: 'private-$box');
  }

  // ------------------------------------------------------------ finding it

  bool _looking = false, _disposed = false;

  /// Looks for folders called [word]. Every search comes here, so that how long it
  /// takes says nothing. [main] are the notes that were searched.
  Future<void> look(String word, NotesModel main) async {
    if (_looking || isShown || word.trim().isEmpty) return;
    _looking = true;
    try {
      final found = await _access.find(_settings, word);
      // What is open there has to be safe first.
      if (found.isEmpty || _disposed || main.query != word || !await main.save()) return;
      await main.search('');
      _asked = found;
      touched();
      notifyListeners();
    } on Object {
      // It is a search like any other.
    } finally {
      _looking = false;
    }
  }

  /// Returns why it did not work.
  Future<String?> unlock(String secret) async {
    try {
      if (await _open(secret: secret)) fingerprint.typed(Boxes(_home).key(_box)?.id);
      return null;
    } on VaultException catch (e) {
      return e.message;
    }
  }

  Directory get _home => Directory(_settings.boxes);

  Future<String?> unlockWithFingerprint() async {
    KeptKey? key;
    try {
      if (fingerprint.isDue) return null;
      key = await fingerprint.open();
      if (key != null) await _open(key: key);
      return null;
    } on WrongSecret {
      // The passphrase was changed on another device.
      await fingerprint.turnOff();
      return 'The fingerprint no longer opens these notes. Type your passphrase.';
    } on VaultException catch (e) {
      return e.message;
    } finally {
      key?.bytes.fillRange(0, key.bytes.length, 0);
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> _open({String? secret, KeptKey? key}) async {
    final asked = _asked;
    if (asked == null) return false;
    final store = await _access.open(_settings, asked, secret: secret, key: key);
    // It was closed meanwhile.
    if (_disposed || _asked != asked) {
      await store.stop();
      return false;
    }
    final next = NotesModel(store, showMarks: _settings.showMarks);
    _store = store;
    _heard.add(store.written.listen((_) => _sync?.changed()));

    model = next;
    _asked = null;
    next.addListener(_followTyping);
    touched();
    notifyListeners();
    await next.start(lastOpen: await next.lastNote());
    return true;
  }

  // --------------------------------------------------------- closing itself

  Timer? _rest, _away;
  DateTime? _left;

  /// Something was typed or clicked.
  void touched() {
    _rest?.cancel();
    _rest = isShown ? Timer(restTime, close) : null;
  }

  TextEditingController? _typing;
  String _query = '';
  String? _last;

  /// The keyboard of a phone tells nobody about its keys but the text itself.
  void _followTyping() {
    final now = model?.session?.controller;
    if (now != _typing) {
      _typing?.removeListener(touched);
      _typing = now?..addListener(touched);
      touched();
    }
    if (model case final model? when model.query != _query) {
      _query = model.query;
      touched();
    }
    final path = model?.session?.note?.path;
    if (path != null && path != _last) model!.setLastNote(_last = path);
  }

  /// A phone shows another app, or its home screen.
  void left() {
    if (!isShown) return;
    _left = DateTime.now();
    _away?.cancel();
    _away = Timer(awayTime, close);
  }

  void back() {
    _away?.cancel();
    final left = _left;
    _left = null;
    // A phone may have stopped the app meanwhile, and its timer with it.
    if (left != null && DateTime.now().difference(left).abs() >= awayTime) close();
  }

  bool _busy = false, _closeLater = false;

  /// Nothing closes it until [release]: notes are on their way, or a recovery key is on
  /// the screen, which is shown only once.
  void hold() => _busy = true;

  void release() {
    _busy = false;
    if (_closeLater) unawaited(close());
  }

  Future<T> keepOpen<T>(Future<T> Function() work) async {
    hold();
    try {
      return await work();
    } finally {
      release();
    }
  }

  Future<bool>? _closing;

  /// Saves and closes it. False if the open note could not be saved, and then it stays.
  Future<bool> close() => _closing ??= _close().whenComplete(() => _closing = null);

  Future<bool> _close() async {
    _closeLater = _busy;
    if (_busy) return false;
    if (!isShown) return true;
    final old = model;
    if (old != null && !await old.closeNote()) {
      // Tried again, and until then the screen says why.
      _rest?.cancel();
      _rest = Timer(const Duration(seconds: 10), close);
      return false;
    }
    _rest?.cancel();
    _away?.cancel();
    _typing?.removeListener(touched);
    _typing = null;
    old?.removeListener(_followTyping);
    for (final one in _heard) {
      unawaited(one.cancel());
    }
    _heard.clear();
    onClose();
    _asked = null;
    model = null;
    _store = null;
    _left = null;
    _last = null;
    _query = '';
    if (!_disposed) notifyListeners();
    // The screen still uses it until the next frame.
    old?.dispose();
    await old?.stopped;
    return true;
  }

  // ------------------------------------------------------------------ sync

  /// Letters come and go with the sync of the other notes, which is [main]'s.
  void follow(NotesModel? main) {
    _sync?.stop();
    final sync = main?.sync;
    _sync = sync == null
        ? null
        : SyncFeed(
            changed: () => sync.lettersChanged().ignore(),
            heard: sync.letters.listen((box) {
              if (box == _store?.box) _store!.readLetters().ignore();
            }),
          );
  }

  // ------------------------------------------------------------ making one

  Future<String> make(String word, String passphrase) async {
    final recovery = await _access.make(_settings, word, passphrase);
    _sync?.changed();
    return recovery;
  }

  Future<String> change(String secret, String passphrase, String word) async {
    final box = _box;
    final recovery = await _access.change(
        _settings, box, secret, passphrase, word.trim().isEmpty ? null : word);
    fingerprint.typed(Boxes(_home).key(box)?.id);
    _sync?.changed();
    return recovery;
  }

  Future<void> useFingerprint(String secret) async =>
      fingerprint.turnOn(await _access.key(_settings, _box, secret));

  @override
  void dispose() {
    _disposed = true;
    _rest?.cancel();
    _away?.cancel();
    _sync?.stop();
    for (final one in _heard) {
      one.cancel();
    }
    model?.removeListener(_followTyping);
    model?.dispose();
    super.dispose();
  }
}

/// How a private folder hears of letters, and tells of its own.
class SyncFeed {
  SyncFeed({required this.changed, required this.heard});

  final VoidCallback changed;
  final StreamSubscription<String> heard;

  void stop() => heard.cancel();
}

enum PrivateStep { make, change, fingerprint }

/// Asks for the word and the passphrase, does the work, and shows the recovery key.
class PrivateDialog extends StatefulWidget {
  const PrivateDialog({super.key, required this.step, required this.onRun});

  final PrivateStep step;

  /// Returns the recovery key, or null for the fingerprint.
  final Future<String?> Function(String secret, String passphrase, String word) onRun;

  @override
  State<PrivateDialog> createState() => _PrivateDialogState();
}

class _PrivateDialogState extends State<PrivateDialog> {
  final _word = TextEditingController();
  final _secret = TextEditingController();
  final _first = TextEditingController();
  final _second = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _recovery;

  PrivateStep get _step => widget.step;

  @override
  void dispose() {
    _word.dispose();
    _secret.dispose();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  String? get _problem {
    if (_step == PrivateStep.fingerprint) return null;
    final keeps = _step == PrivateStep.change && _word.text.trim().isEmpty;
    return (keeps ? null : Boxes.problemWith(_word.text)) ??
        KeyFile.problemWith(_first.text, pin: true) ??
        (_first.text == _second.text ? null : 'The two are not the same.');
  }

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _error = _problem);
    if (_error != null) return;
    setState(() => _busy = true);
    try {
      final recovery = await widget.onRun(_secret.text, _first.text, _word.text);
      if (!mounted) return;
      if (recovery == null) return Navigator.of(context).pop();
      setState(() => _recovery = recovery);
    } on VaultException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_busy && _recovery == null,
        child: Dialog(
          insetPadding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: switch (_recovery) {
                null => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _question(Palette.of(context)),
                  ),
                final recovery => RecoveryKey(
                    recovery: recovery,
                    text: 'It opens the private folder if you forget the PIN or passphrase. Keep '
                        'it somewhere else, for example in a password manager. It is shown only '
                        'now.',
                    after: _step == PrivateStep.make
                        ? 'To open the folder, type the secret word in the search box and press '
                            'Enter. Nothing in the app shows that it exists.'
                        : null,
                  ),
              },
            ),
          ),
        ),
      );

  List<Widget> _question(Palette p) {
    final (title, text, button) = switch (_step) {
      PrivateStep.make => (
          'Make a private folder',
          'Type the secret word in the search box and press Enter to open it. Without the word '
              'and the PIN or passphrase, nobody can, and nobody can help you either.',
          'Make folder',
        ),
      PrivateStep.change => (
          'Change word or passphrase',
          'You also get a new recovery key. The old one stops working. Your other devices take '
              'over the change when they sync.',
          'Change',
        ),
      PrivateStep.fingerprint => (
          'Unlock with fingerprint',
          'Everyone whose fingerprint is set up on this phone can then open this folder, if they '
              'know the secret word. You still type the PIN or passphrase every two weeks.',
          'Turn on',
        ),
    };
    final asksNew = _step != PrivateStep.fingerprint;
    return [
      Text(title, style: Type.heading.copyWith(color: p.ink)),
      const SizedBox(height: 8),
      Text(text, style: Type.body.copyWith(color: p.quiet)),
      const SizedBox(height: 16),
      if (_step != PrivateStep.make) ...[
        SecretField(
          controller: _secret,
          label: 'PIN, passphrase or recovery key',
          autofocus: true,
          onSubmitted: asksNew ? null : _run,
        ),
        const SizedBox(height: 10),
      ],
      if (asksNew) ...[
        SecretField(
          controller: _word,
          label: _step == PrivateStep.make ? 'Secret word' : 'New secret word, or empty to keep it',
          autofocus: _step == PrivateStep.make,
        ),
        const SizedBox(height: 10),
        SecretField(
          controller: _first,
          label: _step == PrivateStep.make ? 'PIN or passphrase' : 'New PIN or passphrase',
        ),
        const SizedBox(height: 10),
        SecretField(controller: _second, label: 'Repeat it', onSubmitted: _run),
        const SizedBox(height: 6),
        Text(
          'A PIN needs at least ${KeyFile.shortestPin} digits, a passphrase ${KeyFile.shortest} '
          'characters. Somebody who copies the files of this device can try out every PIN, so a '
          'passphrase is safer.',
          style: Type.small.copyWith(color: p.quiet),
        ),
      ],
      if (_error case final error?) ...[
        const SizedBox(height: 10),
        Text(error, style: Type.body.copyWith(color: p.warning)),
      ],
      const SizedBox(height: 20),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _busy ? null : _run,
            child: Text(_busy ? 'One moment' : button),
          ),
        ],
      ),
    ];
  }
}

/// Chooses notes for the private folder.
class MoveDialog extends StatefulWidget {
  const MoveDialog(
      {super.key, required this.notes, required this.linkingTo, required this.onMove});

  final List<NoteSummary> notes;

  /// The titles of the other notes that link to the chosen ones.
  final Future<List<String>> Function(List<String> paths) linkingTo;

  /// Returns why some could not be moved, if that is so.
  final Future<String?> Function(List<String> paths, ShowProgress onProgress) onMove;

  @override
  State<MoveDialog> createState() => _MoveDialogState();
}

class _MoveDialogState extends State<MoveDialog> {
  final _chosen = <String>{};
  (int, int)? _progress;
  String? _error;

  /// The other notes that will still have a name of the chosen ones in them.
  List<String>? _linking;

  void _choose(String path, {required bool on}) => setState(() {
        on ? _chosen.add(path) : _chosen.remove(path);
        _linking = null;
      });

  static String _tell(List<String> linking) => linking.length == 1
      ? '"${linking.single}" links to what you chose. The name stays in it, for everyone '
          'to read.'
      : '${linking.length} notes link to what you chose: '
          '${linking.take(5).map((title) => '"$title"').join(', ')}'
          '${linking.length > 5 ? ' and more' : ''}. The names stay in them, for everyone to '
          'read.';

  Future<void> _move() async {
    if (_linking == null) {
      final chosen = {..._chosen};
      final linking = await widget.linkingTo([...chosen]);
      if (!mounted || !setEquals(chosen, _chosen)) return;
      if (linking.isNotEmpty) return setState(() => _linking = linking);
    }
    setState(() {
      _progress = (0, _chosen.length);
      _error = null;
    });
    final problem = await widget.onMove([..._chosen], (done, all) {
      if (mounted) setState(() => _progress = (done, all));
    });
    if (!mounted) return;
    if (problem == null) return Navigator.of(context).pop();
    setState(() {
      _progress = null;
      _error = problem;
      _chosen.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final busy = _progress != null;
    return PopScope(
      canPop: !busy,
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Move notes here', style: Type.heading.copyWith(color: p.ink)),
                    const SizedBox(height: 8),
                    Text(
                      widget.notes.isEmpty
                          ? 'There are no other notes.'
                          : 'They leave your normal notes on all your devices. Update Tailleaf on '
                              'all of them first: versions before 0.9.0 keep a readable copy among '
                              'the deleted notes.',
                      style: Type.body.copyWith(color: p.quiet),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.notes.length,
                  itemBuilder: (context, i) {
                    final note = widget.notes[i];
                    return CheckboxListTile(
                      value: _chosen.contains(note.path),
                      onChanged: busy
                          ? null
                          : (on) => _choose(note.path, on: on!),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                      title: Text(note.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.body),
                    );
                  },
                ),
              ),
              if (_error ?? (busy || _linking == null ? null : _tell(_linking!)) case final text?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                  child: Text(text, style: Type.body.copyWith(color: p.warning)),
                ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: busy ? null : () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: busy || _chosen.isEmpty ? null : _move,
                      child: Text(switch ((_progress, _chosen.length)) {
                        ((final done, final all), _) when done < all => '${done + 1} of $all',
                        (_?, _) => 'One moment',
                        (_, 0) => 'Move',
                        _ when _linking != null => 'Move anyway',
                        (_, 1) => 'Move 1 note',
                        (_, final n) => 'Move $n notes',
                      }),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What can be done about the open private folder.
class PrivateSettings extends StatefulWidget {
  const PrivateSettings({
    super.key,
    required this.notes,
    required this.onStep,
    required this.onDeleted,
  });

  final PrivateNotes notes;
  final ValueChanged<PrivateStep> onStep;
  final VoidCallback onDeleted;

  @override
  State<PrivateSettings> createState() => _PrivateSettingsState();
}

class _PrivateSettingsState extends State<PrivateSettings> {
  late final _fingerprint = widget.notes.fingerprint;
  final _canUseFingerprint = device.canUseFingerprint();

  Future<void> _use(bool on) async {
    if (on) return widget.onStep(PrivateStep.fingerprint);
    await _fingerprint.turnOff();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Type.small.copyWith(color: p.quiet);
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Private folder', style: Type.heading.copyWith(color: p.ink)),
              const SizedBox(height: 8),
              Text(
                'These notes are encrypted and sync to your other devices, even while they are '
                'locked there. They close after ${PrivateNotes.restTime.inMinutes} minutes without '
                'a key or a click'
                '${device.isMobile ? ', one minute after you leave the app, and when the screen goes off' : ', and with the window'}.',
                style: small,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => widget.onStep(PrivateStep.change),
                    child: const Text('Change word or passphrase'),
                  ),
                  OutlinedButton(
                    onPressed: widget.onDeleted,
                    child: const Text('Show deleted notes'),
                  ),
                ],
              ),
              FutureBuilder(
                future: _canUseFingerprint,
                builder: (context, can) => !(can.data ?? false) && !_fingerprint.isOn
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: MergeSemantics(
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Unlock with fingerprint', style: Type.strong),
                                    const SizedBox(height: 4),
                                    Text(
                                      'After the secret word. The PIN or passphrase is still '
                                      'needed every two weeks.',
                                      style: small,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 16),
                              Switch(value: _fingerprint.isOn, onChanged: _use),
                            ],
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tells [onUse] about every key and click inside [child].
class WatchUse extends StatefulWidget {
  const WatchUse({super.key, required this.onUse, required this.child});

  final VoidCallback onUse;
  final Widget child;

  @override
  State<WatchUse> createState() => _WatchUseState();
}

class _WatchUseState extends State<WatchUse> {
  bool _key(KeyEvent event) {
    widget.onUse();
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => widget.onUse(),
        onPointerSignal: (_) => widget.onUse(),
        child: widget.child,
      );
}
