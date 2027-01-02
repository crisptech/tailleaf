import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/sync_state.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart' show Protection;
import 'device.dart' as device;
import 'encryption.dart';
import 'fingerprint.dart';
import 'home_screen.dart' show HomeScreen;
import 'notes_model.dart';
import 'settings.dart';
import 'update_bar.dart';

/// A dialog, or the whole screen where there is no room beside it.
class SettingsDialog extends StatelessWidget {
  const SettingsDialog({
    super.key,
    required this.settings,
    required this.sync,
    required this.onUpdate,
    required this.onFolder,
    required this.onDeleted,
    this.model,
    this.fingerprint,
    this.onLock,
    this.onEncryption,
    this.onPrivate,
    this.onPeople,
  });

  /// Shows who may read notes in a browser.
  final VoidCallback? onPeople;

  /// Makes a private folder. The same is shown whether there are any or not.
  final VoidCallback? onPrivate;

  final Settings settings;
  final SyncControl? sync;
  final InstallUpdate onUpdate;
  final ValueChanged<String> onFolder;

  /// Shows the deleted notes.
  final VoidCallback onDeleted;

  /// Null while there are no open notes. Then nothing about encryption is shown.
  final NotesModel? model;
  final Fingerprint? fingerprint;
  final VoidCallback? onLock;
  final ValueChanged<EncryptionStep>? onEncryption;

  bool get _sealed => model?.isSealed ?? false;

  void _useNoFolder() {
    settings.updateFolder = null;
    sync?.setUpdateFolder(null);
  }

  void _updateItself(bool on) {
    settings.autoUpdate = on;
    sync?.setUpdateWeb(on ? device.updateWeb : null);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final title = Text('Settings', style: Type.heading.copyWith(color: p.ink));
    if (MediaQuery.sizeOf(context).width < HomeScreen.twoPanes) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: title),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: SizedBox(
                  width: double.infinity,
                  child: _all(p, const EdgeInsets.fromLTRB(24, 12, 24, 24)),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return SafeArea(
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(24, 24, 24, 8), child: title),
              Flexible(child: _all(p, const EdgeInsets.fromLTRB(24, 12, 24, 12))),
              Divider(height: 1, color: p.line),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Done'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _all(Palette p, EdgeInsets padding) => ListenableBuilder(
        listenable: settings,
        builder: (context, _) => _Scroll(
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Theme', style: Type.strong),
              const SizedBox(height: 8),
              SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  textStyle: Type.body,
                  side: BorderSide(color: p.line),
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(6)),
                  ),
                ),
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                  ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                ],
                selected: {settings.theme},
                onSelectionChanged: (choice) => settings.theme = choice.single,
              ),
              if (Platform.isWindows) ...[
                const SizedBox(height: 24),
                const Text('Notes folder', style: Type.strong),
                const SizedBox(height: 4),
                SelectableText(settings.folder, style: Type.body.copyWith(color: p.quiet)),
                const SizedBox(height: 4),
                Text(
                  _sealed
                      ? 'Each note is an encrypted file here. Choosing another folder moves nothing.'
                      : 'Each note is a Markdown file here. Choosing another folder moves nothing.',
                  style: Type.small.copyWith(color: p.quiet),
                ),
                if (!_sealed) const SizedBox(height: 8),
                // It does not matter for encrypted notes.
                if (!_sealed) FutureBuilder(
                  future: device.isEncrypted(settings.folder),
                  builder: (context, encrypted) => encrypted.data == null
                      ? const SizedBox.shrink()
                      : Text(
                          encrypted.data!
                              ? 'This drive is encrypted by Windows.'
                              : 'This drive is not encrypted. Whoever gets the disk can read the notes. '
                                  'Encrypt them below to prevent that.',
                          style: Type.small
                              .copyWith(color: encrypted.data! ? p.quiet : p.warning),
                        ),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: () => chooseFolder(settings.folder, onFolder),
                  child: const Text('Choose folder'),
                ),
              ],
              if (model case final model? when onEncryption != null) ...[
                const SizedBox(height: 24),
                EncryptionSettings(
                  model: model,
                  fingerprint: fingerprint,
                  onLock: onLock,
                  onStep: onEncryption!,
                ),
              ],
              if (onPrivate != null) ...[
                const SizedBox(height: 24),
                const Text('Private folder', style: Type.strong),
                const SizedBox(height: 4),
                Text(
                  'For notes that nobody who uses this device should find. A secret word in the '
                  'search box opens it, and no screen shows whether there is one.',
                  style: Type.small.copyWith(color: p.quiet),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: onPrivate,
                  child: const Text('Make a private folder'),
                ),
              ],
              if (onPeople != null) ...[
                const SizedBox(height: 24),
                const Text('Shared notes', style: Type.strong),
                const SizedBox(height: 4),
                Text(
                  'Let other people read notes you pick, in a browser. To share one, open '
                  'it and press the button with two people.',
                  style: Type.small.copyWith(color: p.quiet),
                ),
                const SizedBox(height: 10),
                OutlinedButton(onPressed: onPeople, child: const Text('People')),
              ],
              if (Platform.isWindows) ...[
                const SizedBox(height: 24),
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Keep running when closed', style: Type.strong),
                            const SizedBox(height: 4),
                            Text(
                              'Notes go on syncing. Tailleaf is then the leaf next to the clock, '
                              'where you can also quit it.',
                              style: Type.small.copyWith(color: p.quiet),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Switch(value: settings.tray, onChanged: (on) => settings.tray = on),
                    ],
                  ),
                ),
              ],
              if (device.isMobile) ...[
                const SizedBox(height: 24),
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Sync while closed', style: Type.strong),
                            const SizedBox(height: 4),
                            Text(
                              'About every 15 minutes, less often while the phone is not used. '
                              'Encrypted notes wait until you unlock them.',
                              style: Type.small.copyWith(color: p.quiet),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Switch(
                        value: settings.syncClosed,
                        onChanged: (on) => settings.syncClosed = on,
                      ),
                    ],
                  ),
                ),
                if (sync case final sync?) ...[
                  const SizedBox(height: 24),
                  _Stay(settings: settings, sync: sync, sealed: _sealed),
                ],
              ],
              if (sync case final sync?) ...[
                const SizedBox(height: 24),
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Update by itself', style: Type.strong),
                            const SizedBox(height: 4),
                            Text(
                              device.isMobile
                                  ? 'Asks GitHub for new versions while Tailleaf is open. '
                                      'You confirm each one.'
                                  : 'Asks GitHub for new versions every hour, and installs them '
                                      'when you close the window or quit.',
                              style: Type.small.copyWith(color: p.quiet),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Switch(value: settings.autoUpdate, onChanged: _updateItself),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                UpdateBar(
                  sync: sync,
                  onUpdate: onUpdate,
                  none: UpdateCheck(sync: sync),
                ),
                // Chosen in an earlier version.
                if (settings.updateFolder case final folder?) ...[
                  const SizedBox(height: 8),
                  Text(
                    'New versions also come from this folder, and paired devices get them from here:\n$folder',
                    style: Type.small.copyWith(color: p.quiet),
                  ),
                  TextButton(onPressed: _useNoFolder, child: const Text('Use no folder')),
                ],
              ],
              const SizedBox(height: 24),
              OutlinedButton(onPressed: onDeleted, child: const Text('Show deleted notes')),
            ],
          ),
        ),
      );
}

/// Shows that there is more below, which a dialog that ends in a button hides.
class _Scroll extends StatefulWidget {
  const _Scroll({required this.padding, required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  State<_Scroll> createState() => _ScrollState();
}

class _ScrollState extends State<_Scroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
        controller: _controller,
        thumbVisibility: true,
        // Windows would add a second one, shown under the mouse only.
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            controller: _controller,
            padding: widget.padding,
            child: widget.child,
          ),
        ),
      );
}

/// What can be done about the encryption of the notes on this device.
class EncryptionSettings extends StatefulWidget {
  const EncryptionSettings({
    super.key,
    required this.model,
    required this.onLock,
    required this.onStep,
    this.fingerprint,
  });

  final NotesModel model;
  final Fingerprint? fingerprint;
  final VoidCallback? onLock;
  final ValueChanged<EncryptionStep> onStep;

  @override
  State<EncryptionSettings> createState() => _EncryptionSettingsState();
}

class _EncryptionSettingsState extends State<EncryptionSettings> {
  late Future<Protection> _protection = widget.model.protection();
  final _canUseFingerprint = device.canUseFingerprint();

  Future<void> _useFingerprint(bool on) async {
    if (on) return widget.onStep(EncryptionStep.fingerprint);
    await widget.fingerprint!.turnOff();
    if (mounted) setState(() {});
  }

  Future<void> _sealStrays() async {
    await widget.model.sealStrays();
    if (mounted) setState(() => _protection = widget.model.protection());
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Type.small.copyWith(color: p.quiet);
    if (!widget.model.isSealed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Encryption', style: Type.strong),
          const SizedBox(height: 4),
          Text('With a passphrase, nobody else can read the notes on this device. They are not encrypted now.', style: small),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: () => widget.onStep(EncryptionStep.turnOn),
            child: const Text('Encrypt notes'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Encryption', style: Type.strong),
        const SizedBox(height: 4),
        Text('The notes on this device are encrypted. While they are locked, they do not sync.',
            style: small),
        FutureBuilder(
          future: _protection,
          builder: (context, found) {
            final (damaged, strays) = (found.data?.damaged ?? 0, found.data?.strays ?? 0);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (damaged > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    damaged == 1
                        ? 'One encrypted file is damaged and cannot be opened.'
                        : '$damaged encrypted files are damaged and cannot be opened.',
                    style: Type.small.copyWith(color: p.warning),
                  ),
                ],
                if (strays > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    strays == 1
                        ? 'One readable file was put into the folder. It is not shown here.'
                        : '$strays readable files were put into the folder. They are not shown here.',
                    style: Type.small.copyWith(color: p.warning),
                  ),
                  TextButton(
                    onPressed: _sealStrays,
                    child: Text(strays == 1 ? 'Encrypt it' : 'Encrypt them'),
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(onPressed: widget.onLock, child: const Text('Lock now')),
            OutlinedButton(
              onPressed: () => widget.onStep(EncryptionStep.change),
              child: const Text('Change passphrase'),
            ),
            TextButton(
              onPressed: () => widget.onStep(EncryptionStep.turnOff),
              child: const Text('Turn off'),
            ),
          ],
        ),
        if (widget.fingerprint case final fingerprint?)
          FutureBuilder(
            future: _canUseFingerprint,
            builder: (context, can) => !(can.data ?? false) && !fingerprint.isOn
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
                                Text('The passphrase is still needed every two weeks.',
                                    style: small),
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                          Switch(value: fingerprint.isOn, onChanged: _useFingerprint),
                        ],
                      ),
                    ),
                  ),
          ),
      ],
    );
  }
}

Future<void> chooseFolder(String current, ValueChanged<String> onFolder) async {
  final folder = await getDirectoryPath(
    initialDirectory: Directory(current).existsSync() ? current : null,
    confirmButtonText: 'Use this folder',
  );
  if (folder != null) onFolder(folder);
}

/// Keeps a phone connected while the app is closed.
class _Stay extends StatefulWidget {
  const _Stay({required this.settings, required this.sync, required this.sealed});

  final Settings settings;
  final SyncControl sync;
  final bool sealed;

  @override
  State<_Stay> createState() => _StayState();
}

class _StayState extends State<_Stay> with WidgetsBindingObserver {
  /// Whether Android lets the app run in the background without limits.
  bool _free = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _look();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _look() async {
    final free = await device.mayAlwaysRun();
    if (mounted) setState(() => _free = free);
  }

  // Back from Android's question.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _look();
  }

  void _turn(bool on) {
    widget.settings.stayConnected = on;
    if (on) device.askToStay();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: widget.sync.states,
        builder: (context, _) {
          final p = Palette.of(context);
          final possible = widget.settings.syncClosed;
          final on = possible && widget.settings.stayConnected;
          final computers = [
            for (final d in widget.sync.state?.devices ?? const <DeviceState>[])
              if (!d.mobile) d,
          ];
          final quiet = Type.small.copyWith(color: p.quiet);
          final warning = Type.small.copyWith(color: p.warning);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MergeSemantics(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Stay connected', style: Type.strong),
                          const SizedBox(height: 4),
                          Text(
                            'Notes come and go at once while Tailleaf is closed. Android shows '
                            'a notification for it, and it uses some battery.',
                            style: quiet,
                          ),
                          if (widget.sealed) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Encrypted notes: after 5 minutes only the screen is locked. The key '
                              'stays in the memory of the phone until you lock them yourself.',
                              style: quiet,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Switch(value: on, onChanged: possible ? _turn : null),
                  ],
                ),
              ),
              if (on && computers.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Pair this phone with a computer first.', style: warning),
                )
              else if (on && computers.every((d) => d.outdated))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${computers.first.name} needs the new version of Tailleaf first. Until then, '
                    'notes sync about every 15 minutes.',
                    style: warning,
                  ),
                )
              else if (on && !_free) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'If Android ends Tailleaf, it only comes back when you open it.',
                    style: quiet,
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: device.askToStay,
                  child: const Text('Allow it in the background'),
                ),
              ],
            ],
          );
        },
      );
}
