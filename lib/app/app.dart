import 'dart:async';
import 'dart:ffi' show Abi;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_state.dart';
import '../update/updater.dart';
import '../update/version.dart';
import '../vault/key_file.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart';
import '../vault/vault_service.dart';
import 'auto_update.dart';
import 'device.dart' as device;
import 'encryption.dart';
import 'fingerprint.dart';
import 'home_screen.dart';
import 'notes_model.dart';
import 'private.dart';
import 'settings.dart';
import 'settings_dialog.dart';
import 'share_dialog.dart';
import 'sync_dialog.dart';
import 'trash_dialog.dart';
import 'tray.dart';

/// Throws [VaultLocked] if the notes are encrypted and there is neither a secret nor
/// their key.
typedef OpenStore = Future<NoteStore> Function(Settings settings, String? secret, KeptKey? key);

Future<NoteStore> _openFolder(Settings settings, String? secret, KeptKey? key) async =>
    VaultService.start(
      root: settings.folder,
      indexFile: settings.indexFile,
      keyCopy: settings.place.keyCopy,
      secret: secret,
      key: key,
      sync: SyncSetup(
        bookFile: settings.syncFile,
        name: await device.name(),
        mobile: device.isMobile,
        asleep: _startsHidden,
        boxes: settings.boxes,
        address: device.testAddress,
        shownAddress: device.testShownAddress,
        update: UpdateSetup(
          home: settings.updateHome,
          platform: '${Abi.current()}',
          build: appBuild,
          folder: settings.updateFolder,
          web: settings.autoUpdate ? device.updateWeb : null,
          clear: !_wasOpen,
        ),
      ),
    ).whenComplete(() => _wasOpen = true);

/// Android started the app, or opens the notes, without anybody looking.
bool get _startsHidden =>
    device.isMobile && WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused;

/// The notes were open before since the app started.
bool _wasOpen = false;

class TailleafApp extends StatefulWidget {
  const TailleafApp({
    super.key,
    required this.settings,
    this.openStore = _openFolder,
    this.encryption = const Encryption(),
    this.install = device.install,
    this.privateAccess = const PrivateAccess(),
    this.onReady,
  });

  final PrivateAccess privateAccess;

  final Settings settings;
  final OpenStore openStore;
  final Encryption encryption;

  /// Replaces the app with the one in this file, or says why not.
  final Future<String?> Function(String file, device.AfterInstall after) install;

  /// Called when there is something to see. May be called again.
  final VoidCallback? onReady;

  @override
  State<TailleafApp> createState() => _TailleafAppState();
}

class _TailleafAppState extends State<TailleafApp> {
  final _navigator = GlobalKey<NavigatorState>();
  late final AppLifecycleListener _lifecycle;
  late final _tray = Tray(_settings);
  late final _auto = AutoUpdate(_settings, onQuiet: _updateQuietly);
  final _newNotes = ValueNotifier(0);
  NotesModel? _model;
  String? _problem;
  bool _inFront = !_startsHidden;

  /// The notes are encrypted and wait for the passphrase.
  bool _locked = false;

  late final _fingerprint = Fingerprint(() => widget.settings.fingerprintFile);

  late final _private = PrivateNotes(
    widget.settings,
    widget.privateAccess,
    onClose: () => _navigator.currentState?.popUntil((route) => route.isFirst),
  );

  /// The owner locked them just now, so nothing asks for a fingerprint by itself.
  bool _lockedByHand = false;

  /// Nothing is shown while the notes are being closed.
  bool _covered = false;

  /// A dialog about the passphrase is open.
  bool _asking = false;

  /// A new note was asked for while they were locked.
  bool _wantsNote = false;

  /// The notes that were open before are closed when this completes.
  Future<void> _closed = Future.value();

  /// On a phone the notes lock this long after the app was left.
  static const _awayTime = Duration(minutes: 5);
  DateTime? _left;
  Timer? _away;

  /// The update that runs, whichever button started it.
  Future<String?>? _updating;

  /// Waits for the system to say how the installation went.
  Completer<String?>? _installing;
  Timer? _noAnswer;

  /// An installer runs already, so quitting must not start another one.
  bool _replaced = false;

  Settings get _settings => widget.settings;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        _noAnswer?.cancel();
        _model?.save();
        _private.model?.save();
      },
      onResume: _resume,
      onPause: () async {
        _inFront = false;
        if (device.isMobile) _private.left();
        if (device.isMobile && (_model?.isSealed ?? false)) {
          _left = DateTime.now();
          _away = Timer(_awayTime, _lockAway);
        }
        await _model?.save();
        // Back already, for example on a new screen from Android.
        if (!_inFront) await (_stays ? _model?.sync?.rest() : _model?.sync?.sleep());
      },
    );
    device.listen(
      onQuit: _quit,
      onNewNote: _newNote,
      onHidden: () {
        _private.close();
        _tray.closed();
        _auto.hidden();
      },
      onShown: _auto.shown,
      onReplaced: () => _replaced = true,
      onLock: () async {
        await _private.close();
        await _lock();
      },
      onScreenOff: _private.close,
      onSync: _syncHidden,
      onStopSync: () => _model?.sync?.stopOnce(),
      onNetwork: () async {
        try {
          await _tellNetworks();
          await _model?.sync?.networkChanged();
        } on VaultException {
          // The notes were closed meanwhile.
        }
      },
      onStayOff: () => _settings.stayConnected = false,
    );
    _settings.addListener(_planSync);
    _private.addListener(_privateChanged);
    _opening = _start();
  }

  void _privateChanged() {
    setState(() {});
    _tellLockable();
  }

  void _tellLockable() =>
      device.setLockable(_private.isShown || !_locked && (_model?.isSealed ?? false));

  /// Completes when the notes are open or locked.
  late Future<void> _opening;
  StreamSubscription<SyncState>? _syncStates;

  /// Android starts this now and then while nobody uses the app.
  Future<void> _syncHidden() async {
    await _opening;
    if (_isAway) await _lockAway();
    _stayAgain();
    // Without a passphrase nothing can be read, and so nothing be synced.
    if (_inFront || _isAway && !_veiled || !_settings.syncClosed) return;
    try {
      await _tellNetworks();
      await _model?.sync?.syncOnce();
    } on VaultException {
      // Sync could not start, for example because the folder is gone.
    }
  }

  /// Tells sync which networks there are, if it wants to know.
  Future<void> _tellNetworks() async {
    final sync = _model?.sync;
    if (sync == null || !(sync.state?.looksAround ?? false)) return;
    final networks = await device.networks();
    if (_model?.sync != sync) return;
    await sync.setNetworks(networks);
  }

  /// For which notes it was told already.
  NotesModel? _looking;

  void _lookAround(SyncState state) {
    if (!state.looksAround) {
      _looking = null;
    } else if (_looking != _model) {
      _looking = _model;
      _tellNetworks().ignore();
    }
  }

  bool? _planned;

  /// Tells Android whether there is anything to do while the app is closed. With
  /// locked notes there is not, so the phone is left alone until they are opened.
  void _planSync() {
    if (!device.isMobile) return;
    final state = _model?.sync?.state;
    if (!_locked && state == null) return;
    final on = !_locked && _settings.syncClosed && state!.devices.isNotEmpty;
    if (on != _planned) device.syncWhileClosed(_planned = on);
    final stay =
        on && _settings.stayConnected && state.devices.any((d) => !d.mobile && !d.outdated);
    if (stay != _wantsStay) _stay(stay);
    if (_stays && state != null) _tellStay(state);
  }

  /// Whether the app should stay connected while it is closed, and whether Android
  /// lets it. Null until the first is known.
  bool? _wantsStay;
  bool _stays = false;

  Future<void> _stay(bool on) async {
    _wantsStay = on;
    final stays = await device.stay(on);
    if (!mounted || _wantsStay != on) return;
    final sync = _model?.sync;
    sync?.stay(stays).ignore();
    if (stays == _stays) return;
    _stays = stays;
    _toldConnected = _toldBusy = null;
    if (sync?.state case final state? when stays) _tellStay(state);
    // Without the connection there is no reason to keep the key.
    if (!stays && _veiled) return _lock();
    if (!_inFront) (stays ? sync?.rest() : sync?.sleep())?.ignore();
  }

  /// Android may allow now what it did not before.
  void _stayAgain() {
    if (_wantsStay != true || _stays) return;
    _wantsStay = null;
    _planSync();
  }

  bool? _toldConnected, _toldBusy;

  void _tellStay(SyncState state) {
    if (state.busy != _toldBusy) device.stayAwake(_toldBusy = state.busy);
    final connected = state.computerConnected;
    // It is often back at once. Only when it gave up, the owner should know.
    if (!connected && (_inFront || state.busy)) return;
    if (connected != _toldConnected) device.stayShows(connected: _toldConnected = connected);
  }

  /// From the icon next to the clock, whatever is open in the window.
  void _newNote() {
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _wantsNote = _locked;
    _newNotes.value++;
  }

  /// The app was left so long ago that encrypted notes have to be locked.
  bool get _isAway => _left != null && DateTime.now().difference(_left!).abs() >= _awayTime;

  void _resume() {
    _inFront = true;
    _away?.cancel();
    // A phone may have stopped the app meanwhile, and its timer with it.
    if (_isAway) _lockAway();
    _left = null;
    _private.back();
    _model?.sync?.wake();
    _tellNetworks().ignore();
    _stayAgain();
    _noAnswer?.cancel();
    if (_installing != null) {
      // Android's question can end up behind this app. It then never answers.
      _noAnswer = Timer(
        const Duration(seconds: 20),
        () => _installed('The update is not installed yet.'),
      );
    }
    // Android may have made a new screen, which does not know yet whether the
    // clock and icons above the app have to be dark. MaterialApp tells when it is
    // built, if Flutter has forgotten what it told the last screen.
    SystemChrome.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    setState(() {});
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _settings.removeListener(_planSync);
    _syncStates?.cancel();
    _noAnswer?.cancel();
    _away?.cancel();
    _tray.dispose();
    _auto.dispose();
    _newNotes.dispose();
    _private.dispose();
    _model?.dispose();
    super.dispose();
  }

  /// Opens the notes. Throws [WrongSecret].
  Future<void> _start([String? secret, KeptKey? key]) async {
    try {
      await _closed;
      final hidden = !_inFront;
      final store = await widget.openStore(_settings, secret, key);
      if (!mounted) {
        await store.stop();
        return;
      }
      final model = NotesModel(store, showMarks: _settings.showMarks);
      var shown = false;
      var last = model.isSealed ? await model.lastNote() : _settings.lastNote;
      model.addListener(() {
        final path = model.session?.note?.path;
        // The name of an encrypted note must not stand in the settings.
        void remember(String? path) {
          if (path == last) return;
          last = path;
          model.isSealed ? model.setLastNote(path) : _settings.lastNote = path;
        }

        if (path != null) {
          remember(path);
          shown = true;
        } else if (model.session == null && shown && device.isMobile && !_covered) {
          // Went back to the list, so the next start shows the list too.
          remember(null);
        }
        _settings.showMarks = model.showMarks;
        if (model.ready) widget.onReady?.call();
      });
      setState(() {
        _model = model;
        _problem = null;
        _locked = false;
        _lockedByHand = false;
      });
      _tellLockable();
      _private.follow(model);
      unawaited(_syncStates?.cancel());
      _syncStates = model.sync?.states.listen((state) {
        _planSync();
        _lookAround(state);
      });
      await model.start(lastOpen: last);
      // Known already if the notes were locked in between.
      if (_wantsStay != null) model.sync?.stay(_stays).ignore();
      // The app was opened or left while the notes were being opened.
      if (device.isMobile && _inFront == hidden) {
        // Without a folder there is no sync, and the notes say that already.
        (_inFront
                ? model.sync?.wake()
                : _stays
                    ? model.sync?.rest()
                    : model.sync?.sleep())
            ?.ignore();
      }
      if (_wantsNote) await model.startNote();
      _wantsNote = false;
      if (!mounted) return;
      _planSync();
      if (model.sync?.state case final state?) _lookAround(state);
      _tray.follow(model.sync);
      _auto.follow(model.sync);
    } on VaultLocked {
      if (mounted) _showLock();
    } on WrongSecret {
      rethrow;
    } on VaultException catch (e) {
      if (mounted) setState(() => _problem = e.message);
      widget.onReady?.call();
    }
  }

  void _showLock() {
    setState(() {
      _locked = true;
      _veiled = false;
      _problem = null;
    });
    _tellLockable();
    _planSync();
    _tray.follow(null, locked: true);
    _auto.follow(null);
    widget.onReady?.call();
  }

  /// Returns why it did not work.
  Future<String?> _unlock(String secret) async {
    try {
      _veiled ? await _unveil(secret) : await _start(secret);
      if (_model?.isSealed ?? false) _fingerprint.typed(_settings.place.readKey()?.id);
      return null;
    } on WrongSecret catch (e) {
      return e.message;
    }
  }

  /// Returns why it did not work, if there is something to say.
  Future<String?> _unlockWithFingerprint() async {
    KeptKey? key;
    try {
      // The two weeks can end while the lock screen is there, which then says so.
      if (_fingerprint.isDue) return null;
      key = await _fingerprint.open();
      if (key != null) await (_veiled ? _unveil(null, key) : _start(null, key));
      return null;
    } on WrongSecret {
      // Kept for another key file, for example one from a backup.
      await _fingerprint.turnOff();
      return 'The fingerprint no longer opens these notes. Type your passphrase.';
    } on VaultException catch (e) {
      return e.message;
    } finally {
      key?.bytes.fillRange(0, key.bytes.length, 0);
      // It may be switched off now.
      if (mounted) setState(() {});
    }
  }

  /// Saves and closes everything. False if a note could not be saved, which then
  /// stays open.
  Future<bool> _closeNotes() async {
    final old = _model;
    if (old == null) return true;
    if (!await _private.close() || !await old.closeNote()) return false;
    if (!mounted || _model != old) return false;
    _private.follow(null);
    setState(() => _model = null);
    // The screen still uses it until the next frame.
    old.dispose();
    _closed = old.stopped;
    return true;
  }

  /// Locks encrypted notes. Their key is gone from the memory after this.
  Future<void> _lock({bool byHand = false}) async {
    // A recovery key on the screen is shown only once, so it must not go away.
    if (_covered || _asking || !(_model?.isSealed ?? false)) return;
    _navigator.currentState?.popUntil((route) => route.isFirst);
    setState(() => _covered = true);
    try {
      if (await _closeNotes()) {
        _lockedByHand = byHand;
        _showLock();
      }
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  /// The notes stay open for sync, but nobody sees them without the passphrase or the
  /// fingerprint. Only while the phone stays connected.
  bool _veiled = false;

  /// The phone was left long ago.
  Future<void> _lockAway() => _stays ? _veil() : _lock();

  Future<void> _veil() async {
    if (_veiled || _covered || _asking || !(_model?.isSealed ?? false)) return;
    _navigator.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _veiled = true;
      _lockedByHand = false;
    });
    await _model?.save();
    await _private.close();
  }

  /// Throws [WrongSecret].
  Future<void> _unveil(String? secret, [KeptKey? key]) async {
    if (secret != null) {
      final right = await widget.encryption.key(_settings, secret);
      right.bytes.fillRange(0, right.bytes.length, 0);
    } else if (key!.file != _settings.place.readKey()?.id) {
      throw const WrongSecret();
    }
    if (!mounted) return;
    // It may have been locked for good meanwhile.
    if (!_veiled) return _start(secret, key);
    setState(() => _veiled = false);
  }

  Future<void> _openEncryption(EncryptionStep step) async {
    _asking = true;
    await showDialog<void>(
        context: _navigator.currentContext!,
        barrierDismissible: false,
        builder: (context) => EncryptionDialog(
          step: step,
          onRun: (secret, passphrase, onProgress) async {
            final run = widget.encryption;
            if (step == EncryptionStep.change) {
              final recovery = await run.change(_settings, secret, passphrase);
              _fingerprint.typed(_settings.place.readKey()?.id);
              return recovery;
            }
            if (step == EncryptionStep.fingerprint) {
              await _fingerprint.turnOn(await run.key(_settings, secret));
              return null;
            }
            if (!await _closeNotes()) {
              throw const VaultException('The open note could not be saved, so nothing was changed.');
            }
            await _closed;
            String? recovery;
            try {
              if (step == EncryptionStep.turnOn) {
                recovery = await run.turnOn(_settings, passphrase, onProgress);
                _settings.lastNote = null;
              } else {
                await run.turnOff(_settings, secret, onProgress);
                await _fingerprint.turnOff();
              }
            } finally {
              // If it did not work, the notes are as they were.
              await _unlock(step == EncryptionStep.turnOn ? passphrase : secret);
              if (_model == null && _problem == null && mounted) _showLock();
            }
            return recovery;
          },
        ),
      );
    _asking = false;
  }

  Future<void> _useFolder(String folder) async {
    if (folder == _settings.folder && _model != null) return;
    if (!await _closeNotes()) return;
    _settings.folder = folder;
    setState(() => _locked = false);
    await _start();
  }

  /// Whether the app may end now.
  Future<bool> _quit() async {
    final model = await _private.close() ? _model : _private.model;
    if (model == null || await model.closeNote()) {
      await _updateAtExit();
      return true;
    }
    // The question is of no use in a hidden window.
    await device.showWindow();
    final leave = await showDialog<bool>(
      context: _navigator.currentContext!,
      builder: (context) => AlertDialog(
        title: const Text('This note is not saved', style: Type.heading),
        content: Text('${model.saveError ?? ''}\n\nClosing now loses your last changes.',
            style: Type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Close anyway'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep open'),
          ),
        ],
      ),
    );
    return leave ?? false;
  }

  /// Gets the new version and lets it replace this one.
  Future<String?> _update() =>
      _updating ??= _replaceApp().whenComplete(() => _updating = null);

  /// Nobody uses the app now, so the new version can take its place.
  Future<void> _updateQuietly() async {
    final file = _auto.ready;
    // Notes that are unlocked would be locked afterwards, and then not sync.
    if (file == null || _updating != null || _covered || _asking) return;
    if (_model?.isSealed ?? false) return;
    _auto.tried();
    await (_updating ??= _install(file, device.AfterInstall.hide)
        .whenComplete(() => _updating = null));
  }

  Future<void> _updateAtExit() async {
    final file = _auto.ready;
    if (file == null || _updating != null || _replaced) return;
    _replaced = true;
    _auto.tried();
    await widget.install(file, device.AfterInstall.stayClosed);
  }

  void _installed(String? problem) {
    _noAnswer?.cancel();
    _installing?.complete(problem);
    _installing = null;
  }

  Future<String?> _replaceApp() async {
    try {
      return await _install(await _model!.sync!.fetchUpdate(), device.AfterInstall.show);
    } on VaultException catch (e) {
      return e.message;
    }
  }

  Future<String?> _install(String file, device.AfterInstall after) async {
    final model = _model;
    if (!device.isMobile && !await _private.close()) {
      return 'Your last changes are not saved, so nothing was installed.';
    }
    // On a phone the note stays open, in case the owner says no.
    final saved =
        model == null || await (device.isMobile ? model.save() : model.closeNote());
    if (!saved) return 'Your last changes are not saved, so nothing was installed.';
    final installing = _installing = Completer<String?>();
    unawaited(widget.install(file, after).then((problem) {
      if (_installing == installing) _installed(problem);
    }));
    return installing.future;
  }

  void _openSync() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => SyncDialog(sync: _model!.sync!),
      );

  void _openShare([String? path]) {
    final model = _model!;
    showDialog<void>(
      context: _navigator.currentContext!,
      builder: (context) => ShareDialog(
        sync: model.sync!,
        path: path,
        title: model.notes.where((n) => n.path == path).firstOrNull?.title ?? path ?? '',
      ),
    );
  }

  void _openSettings() => showDialog<void>(
        context: _navigator.currentContext!,
        // On a narrow screen the settings fill all of it.
        useSafeArea: false,
        builder: (context) => SettingsDialog(
          settings: _settings,
          sync: _model?.sync,
          onUpdate: _update,
          model: _model,
          fingerprint: _fingerprint,
          onLock: () {
            Navigator.of(context).pop();
            _lock(byHand: true);
          },
          onEncryption: (step) {
            Navigator.of(context).pop();
            _openEncryption(step);
          },
          onPrivate: () {
            Navigator.of(context).pop();
            _openPrivate(PrivateStep.make);
          },
          onPeople: _model?.sync == null
              ? null
              : () {
                  Navigator.of(context).pop();
                  _openShare();
                },
          onFolder: (folder) {
            Navigator.of(context).pop();
            _useFolder(folder);
          },
          onDeleted: () {
            Navigator.of(context).pop();
            showDialog<void>(
              context: _navigator.currentContext!,
              builder: (context) => TrashDialog(model: _model!),
            );
          },
        ),
      );

  Future<void> _openPrivate(PrivateStep step) async {
    _asking = true;
    await showDialog<void>(
      context: _navigator.currentContext!,
      barrierDismissible: false,
      builder: (context) => PrivateDialog(
        step: step,
        onRun: (secret, passphrase, word) async {
          _private.hold();
          try {
            switch (step) {
              case PrivateStep.make:
                return await _private.make(word, passphrase);
              case PrivateStep.change:
                return await _private.change(secret, passphrase, word);
              case PrivateStep.fingerprint:
                await _private.useFingerprint(secret);
                return null;
            }
          } catch (_) {
            _private.release();
            rethrow;
          }
        },
      ),
    );
    _asking = false;
    _private.release();
  }

  void _openPrivateSettings() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => PrivateSettings(
          notes: _private,
          onStep: (step) {
            Navigator.of(context).pop();
            _openPrivate(step);
          },
          onDeleted: () {
            Navigator.of(context).pop();
            showDialog<void>(
              context: _navigator.currentContext!,
              builder: (context) => TrashDialog(model: _private.model!),
            );
          },
        ),
      );

  Future<void> _openMove() => showDialog<void>(
        context: _navigator.currentContext!,
        barrierDismissible: false,
        builder: (context) => MoveDialog(
          notes: _model!.notes,
          linkingTo: _model!.linkingTo,
          onMove: (paths, onProgress) => _private.keepOpen(() async {
            final problem = await _model!.moveTo(
              _private.store!,
              paths,
              // Its name says something about it.
              onMoved: (path) {
                if (_settings.lastNote == path) _settings.lastNote = null;
              },
              onProgress: onProgress,
            );
            await _private.model!.reload();
            return problem;
          }),
        ),
      );

  Widget _privateScreen() {
    final model = _private.model;
    if (model == null) {
      final fingerprint = _private.fingerprint;
      return LockScreen(
        key: const ValueKey('private'),
        title: 'Private notes',
        label: 'PIN or passphrase',
        onUnlock: _private.unlock,
        onFingerprint:
            fingerprint.isOn && !fingerprint.isDue ? _private.unlockWithFingerprint : null,
        asksFirst: true,
        hint: fingerprint.hint,
        onBack: _private.close,
      );
    }
    return HomeScreen(
      key: ObjectKey(model),
      model: model,
      onSettings: _openPrivateSettings,
      onLock: _private.close,
      onMove: _openMove,
      newNote: _newNotes,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _settings,
        builder: (context, _) => MaterialApp(
          title: 'Tailleaf',
          navigatorKey: _navigator,
          debugShowCheckedModeBanner: false,
          theme: themeFor(Brightness.light),
          darkTheme: themeFor(Brightness.dark),
          themeMode: _settings.theme,
          themeAnimationDuration: Duration.zero,
          builder: (context, child) {
            final dark = Theme.of(context).brightness == Brightness.dark;
            device.useDarkFrame(dark);
            // A picture shown large needs light icons above it, in both themes.
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
              child: WatchUse(onUse: _private.touched, child: child!),
            );
          },
          home: switch ((_covered || _veiled ? null : _model, _problem)) {
            (_?, _) when _private.isShown => _privateScreen(),
            (final model?, _) => HomeScreen(
                key: ObjectKey(model),
                model: model,
                onSettings: _openSettings,
                onSync: model.sync == null ? null : _openSync,
                onShare: model.sync == null ? null : _openShare,
                onLock: model.isSealed ? () => _lock(byHand: true) : null,
                onUpdate: _update,
                newNote: _newNotes,
                onSearch: (text) => _private.look(text, model),
              ),
            (_, final problem?) => _Problem(
                message: problem,
                onRetry: _start,
                onChoose: () => chooseFolder(_settings.folder, _useFolder),
              ),
            _ when _locked || _veiled => LockScreen(
                onUnlock: _unlock,
                onFingerprint:
                    _fingerprint.isOn && !_fingerprint.isDue ? _unlockWithFingerprint : null,
                asksFirst: !_lockedByHand,
                hint: _fingerprint.hint,
                onChooseFolder: device.isMobile
                    ? null
                    : () => chooseFolder(_settings.folder, _useFolder),
              ),
            _ => const Scaffold(),
          },
        ),
      );
}

class _Problem extends StatelessWidget {
  const _Problem({required this.message, required this.onRetry, required this.onChoose});

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 488),
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Your notes folder is not available', style: Type.heading),
                const SizedBox(height: 8),
                Text(message, style: Type.body),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(onPressed: onRetry, child: const Text('Try again')),
                    // A phone keeps its notes inside the app.
                    if (!device.isMobile)
                      OutlinedButton(onPressed: onChoose, child: const Text('Choose folder')),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
}
