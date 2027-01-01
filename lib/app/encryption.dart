import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../vault/key_file.dart';
import '../vault/vault.dart';
import '../vault/vault_service.dart';
import 'device.dart' as device;
import 'settings.dart';

typedef ShowProgress = void Function(int done, int all);

/// Turns the encryption of a notes folder on and off. The notes must be closed.
class Encryption {
  const Encryption();

  /// Returns the recovery key.
  Future<String> turnOn(Settings settings, String passphrase, ShowProgress onProgress) =>
      VaultService.encrypt(settings.place, passphrase, onProgress: onProgress);

  Future<void> turnOff(Settings settings, String secret, ShowProgress onProgress) =>
      VaultService.decrypt(settings.place, secret, onProgress: onProgress);

  /// Returns the new recovery key.
  Future<String> change(Settings settings, String secret, String passphrase) =>
      VaultService.changePassphrase(settings.place, secret, passphrase);

  /// The key itself, to be kept behind a fingerprint.
  Future<KeptKey> key(Settings settings, String secret) =>
      VaultService.keyOf(settings.place, secret);
}

/// A field for a passphrase, which can be shown.
class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.controller,
    required this.label,
    this.autofocus = false,
    this.focus,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode? focus;
  final String label;
  final bool autofocus;
  final VoidCallback? onSubmitted;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TextField(
      controller: widget.controller,
      focusNode: widget.focus,
      autofocus: widget.autofocus,
      obscureText: !_shown,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      onSubmitted: (_) => widget.onSubmitted?.call(),
      style: Type.editor.copyWith(color: p.ink),
      decoration: InputDecoration(
        labelText: widget.label,
        labelStyle: Type.body.copyWith(color: p.quiet),
        filled: true,
        fillColor: p.field,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(6)),
          borderSide: BorderSide.none,
        ),
        suffixIcon: IconButton(
          onPressed: () => setState(() => _shown = !_shown),
          tooltip: _shown ? 'Hide' : 'Show',
          icon: Icon(_shown ? Icons.visibility_off_outlined : Icons.visibility_outlined),
        ),
      ),
    );
  }
}

/// Instead of the notes, until someone types the passphrase or uses a fingerprint.
class LockScreen extends StatefulWidget {
  const LockScreen({
    super.key,
    required this.onUnlock,
    this.onFingerprint,
    this.asksFirst = false,
    this.hint,
    this.onChooseFolder,
    this.title = 'Your notes are locked',
    this.label = 'Passphrase',
    this.onBack,
  });

  final String title;

  /// Of the field.
  final String label;

  /// Leaves the lock without opening it, where there is something else to see.
  final VoidCallback? onBack;

  /// Returns why it did not work.
  final Future<String?> Function(String secret) onUnlock;

  /// Null if a fingerprint cannot open them now. Returns why it did not work, or
  /// nothing if the owner took the question away.
  final Future<String?> Function()? onFingerprint;

  /// Asks for the fingerprint without being told to.
  final bool asksFirst;

  /// Why the passphrase is needed.
  final String? hint;

  /// Null where the notes have only one place.
  final VoidCallback? onChooseFolder;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with WidgetsBindingObserver {
  Timer? _keyboard;
  final _focus = FocusNode();
  final _secret = TextEditingController();
  bool _busy = false;
  String? _error;

  /// The question for the fingerprint comes once each time the app is opened.
  late bool _asks = widget.asksFirst && widget.onFingerprint != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_asks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _askFirst());
    } else {
      _askForKeyboard();
    }
  }

  /// Android shows the question only above an app that is in front.
  void _askFirst() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!mounted || !_asks || state != null && state != AppLifecycleState.resumed) return;
    _asks = false;
    _useFingerprint();
  }

  Future<void> _useFingerprint() async {
    final ask = widget.onFingerprint;
    if (_busy || ask == null) return;
    _keyboard?.cancel();
    _focus.unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final problem = await ask();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = problem;
    });
    _focus.requestFocus();
    // Android puts the app back in front only after this, and then asks for it.
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _askForKeyboard();
  }

  /// Android ignores the field's own wish while the window has no focus yet, as at
  /// the start of the app, and does not say so. So this asks until it is there.
  void _askForKeyboard() {
    if (!device.isMobile) return;
    _keyboard?.cancel();
    _keyboard = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      if (timer.tick >= 10 || View.of(context).viewInsets.bottom > 0) return timer.cancel();
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _asks = widget.onFingerprint != null;
    } else if (state == AppLifecycleState.resumed && !_busy) {
      _asks ? _askFirst() : _askForKeyboard();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyboard?.cancel();
    _focus.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy || _secret.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final problem = await widget.onUnlock(_secret.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = problem;
    });
    if (problem == null) return;
    // The next key replaces what was wrong.
    _focus.requestFocus();
    _secret.selection = TextSelection(baseOffset: 0, extentOffset: _secret.text.length);
    _askForKeyboard();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(widget.title, style: Type.heading.copyWith(color: p.ink)),
                  if (widget.hint case final hint?) ...[
                    const SizedBox(height: 8),
                    Text(hint, style: Type.body.copyWith(color: p.quiet)),
                  ],
                  const SizedBox(height: 16),
                  SecretField(
                    controller: _secret,
                    label: widget.label,
                    focus: _focus,
                    autofocus: !_asks,
                    onSubmitted: _unlock,
                  ),
                  if (_error case final error?) ...[
                    const SizedBox(height: 8),
                    Text(error, style: Type.body.copyWith(color: p.warning)),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _unlock,
                    child: Text(_busy ? 'Unlocking' : 'Unlock'),
                  ),
                  if (widget.onFingerprint != null) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _useFingerprint,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Use fingerprint'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text('Forgot it? Type your recovery key instead.',
                      style: Type.small.copyWith(color: p.quiet)),
                  if (widget.onChooseFolder case final choose?) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _busy ? null : choose,
                        child: const Text('Open another folder'),
                      ),
                    ),
                  ],
                  if (widget.onBack case final back?) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(onPressed: back, child: const Text('Back')),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum EncryptionStep { turnOn, turnOff, change, fingerprint }

/// Asks for the passphrase, does the work, and shows the recovery key.
class EncryptionDialog extends StatefulWidget {
  const EncryptionDialog({super.key, required this.step, required this.onRun});

  final EncryptionStep step;

  /// Returns the recovery key if there is a new one. [secret] is the passphrase
  /// so far, [passphrase] the new one.
  final Future<String?> Function(String secret, String passphrase, ShowProgress onProgress) onRun;

  @override
  State<EncryptionDialog> createState() => _EncryptionDialogState();
}

class _EncryptionDialogState extends State<EncryptionDialog> {
  final _secret = TextEditingController();
  final _first = TextEditingController();
  final _second = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _recovery;
  (int, int)? _progress;

  bool get _asksOld => widget.step != EncryptionStep.turnOn;
  bool get _asksNew =>
      widget.step == EncryptionStep.turnOn || widget.step == EncryptionStep.change;

  @override
  void dispose() {
    _secret.dispose();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_busy) return;
    final problem = !_asksNew
        ? null
        : _first.text.length < KeyFile.shortest
            ? 'The passphrase needs at least ${KeyFile.shortest} characters.'
            : _first.text != _second.text
                ? 'The two passphrases are not the same.'
                : null;
    setState(() => _error = problem);
    if (problem != null) return;
    setState(() => _busy = true);
    try {
      final recovery = await widget.onRun(_secret.text, _first.text, (done, all) {
        if (mounted) setState(() => _progress = (done, all));
      });
      if (!mounted) return;
      if (recovery == null) return Navigator.of(context).pop();
      setState(() => _recovery = recovery);
    } on VaultException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _progress = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope(
      canPop: !_busy && _recovery == null,
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: switch (_recovery) {
                null => _question(p),
                final recovery => [
                    RecoveryKey(
                      recovery: recovery,
                      text: 'It opens the notes on this device if you forget the passphrase. Keep '
                          'it somewhere else, for example in a password manager. It is shown only '
                          'now.',
                    ),
                  ],
              },
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _question(Palette p) {
    final (title, text, button) = switch (widget.step) {
      EncryptionStep.turnOn => (
          'Encrypt your notes',
          'You type this passphrase each time Tailleaf starts. It counts for this device only, so '
              'encrypt your other devices too.\n\n'
              'Other programs cannot open the notes any more. Older readable copies can remain in '
              'backups, and on the disk until it is written over.',
          'Encrypt notes',
        ),
      EncryptionStep.turnOff => (
          'Turn off encryption',
          'All notes become Markdown files again, which every program on this device can read.',
          'Turn off encryption',
        ),
      EncryptionStep.change => (
          'Change the passphrase',
          'You also get a new recovery key. The old one stops working.',
          'Change passphrase',
        ),
      EncryptionStep.fingerprint => (
          'Unlock with fingerprint',
          'Everyone whose fingerprint is set up on this phone can then open the notes. You still '
              'type the passphrase every two weeks, so that you do not forget it.',
          'Turn on',
        ),
    };
    final working = switch (_progress) {
      (final done, final all) when done < all => '${done + 1} of $all notes',
      _ => 'One moment',
    };
    return [
      Text(title, style: Type.heading.copyWith(color: p.ink)),
      const SizedBox(height: 8),
      Text(text, style: Type.body.copyWith(color: p.quiet)),
      const SizedBox(height: 16),
      if (_asksOld) ...[
        SecretField(
          controller: _secret,
          label: 'Passphrase or recovery key',
          autofocus: true,
          onSubmitted: _asksNew ? null : _run,
        ),
        const SizedBox(height: 10),
      ],
      if (_asksNew) ...[
        SecretField(
          controller: _first,
          label: _asksOld ? 'New passphrase' : 'Passphrase',
          autofocus: !_asksOld,
        ),
        const SizedBox(height: 10),
        SecretField(controller: _second, label: 'Repeat the passphrase', onSubmitted: _run),
        const SizedBox(height: 6),
        Text('At least ${KeyFile.shortest} characters. Four random words are easy to type and hard to guess.',
            style: Type.small.copyWith(color: p.quiet)),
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
          FilledButton(onPressed: _busy ? null : _run, child: Text(_busy ? working : button)),
        ],
      ),
    ];
  }
}

/// Shows a new recovery key, the only time that it can be seen.
class RecoveryKey extends StatefulWidget {
  const RecoveryKey({super.key, required this.recovery, required this.text, this.after});

  final String recovery;

  /// What it is for.
  final String text;

  /// What to do next.
  final String? after;

  @override
  State<RecoveryKey> createState() => _RecoveryKeyState();
}

class _RecoveryKeyState extends State<RecoveryKey> {
  bool _kept = false;
  bool _copied = false;

  void _copy() {
    final key = widget.recovery;
    Clipboard.setData(ClipboardData(text: key));
    setState(() => _copied = true);
    // Other programs can read the clipboard. What the owner copied since stays.
    Timer(const Duration(minutes: 1), () async {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == key) await Clipboard.setData(const ClipboardData(text: ''));
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Save your recovery key', style: Type.heading.copyWith(color: p.ink)),
        const SizedBox(height: 8),
        Text(widget.text, style: Type.body.copyWith(color: p.quiet)),
        const SizedBox(height: 16),
        SelectableText(
          widget.recovery,
          style: TextStyle(
            fontSize: 18,
            height: 1.6,
            fontWeight: FontWeight.w600,
            fontFamily: 'Consolas',
            fontFamilyFallback: const ['monospace'],
            color: p.ink,
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: _copy,
            child: Text(_copied ? 'Copied for one minute' : 'Copy'),
          ),
        ),
        if (widget.after case final after?) ...[
          const SizedBox(height: 16),
          Text(after, style: Type.body.copyWith(color: p.ink)),
        ],
        const SizedBox(height: 12),
        CheckboxListTile(
          value: _kept,
          onChanged: (on) => setState(() => _kept = on ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          title: const Text('I have saved it', style: Type.body),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _kept ? () => Navigator.of(context).pop() : null,
            child: const Text('Done'),
          ),
        ),
      ],
    );
  }
}
