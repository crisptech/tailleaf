import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/sync_engine.dart';
import '../update/updater.dart';
import '../update/version.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart';
import '../vault/vault_service.dart';
import 'device.dart' as device;
import 'home_screen.dart';
import 'notes_model.dart';
import 'settings.dart';
import 'settings_dialog.dart';
import 'sync_dialog.dart';
import 'trash_dialog.dart';
import 'tray.dart';

typedef OpenStore = Future<NoteStore> Function(Settings settings);

Future<NoteStore> _openFolder(Settings settings) async => VaultService.start(
      root: settings.folder,
      indexFile: settings.indexFile,
      sync: SyncSetup(
        bookFile: settings.syncFile,
        name: await device.name(),
        mobile: device.isMobile,
        address: device.testAddress,
        shownAddress: device.testShownAddress,
        update: UpdateSetup(
          home: settings.updateHome,
          platform: '${Abi.current()}',
          build: appBuild,
          folder: settings.updateFolder,
        ),
      ),
    );

class TailleafApp extends StatefulWidget {
  const TailleafApp({
    super.key,
    required this.settings,
    this.openStore = _openFolder,
    this.install = device.install,
    this.onReady,
  });

  final Settings settings;
  final OpenStore openStore;

  /// Replaces the app with the one in this file, or says why not.
  final Future<String?> Function(String file) install;

  /// Called when there is something to see. May be called again.
  final VoidCallback? onReady;

  @override
  State<TailleafApp> createState() => _TailleafAppState();
}

class _TailleafAppState extends State<TailleafApp> {
  final _navigator = GlobalKey<NavigatorState>();
  late final AppLifecycleListener _lifecycle;
  late final _tray = Tray(_settings);
  final _newNotes = ValueNotifier(0);
  NotesModel? _model;
  String? _problem;
  bool _inFront = true;

  /// The update that runs, whichever button started it.
  Future<String?>? _updating;

  /// Waits for the system to say how the installation went.
  Completer<String?>? _installing;
  Timer? _noAnswer;

  Settings get _settings => widget.settings;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: _exit,
      onInactive: () {
        _noAnswer?.cancel();
        _model?.save();
      },
      onResume: _resume,
      onPause: () async {
        _inFront = false;
        await _model?.save();
        // Back already, for example on a new screen from Android.
        if (!_inFront) await _model?.sync?.sleep();
      },
    );
    device.listen(onNewNote: _newNote, onHidden: _tray.closed);
    _start();
  }

  /// From the icon next to the clock, whatever is open in the window.
  void _newNote() {
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _newNotes.value++;
  }

  void _resume() {
    _inFront = true;
    _model?.sync?.wake();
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
    _noAnswer?.cancel();
    _tray.dispose();
    _newNotes.dispose();
    _model?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final store = await widget.openStore(_settings);
      if (!mounted) {
        await store.stop();
        return;
      }
      final model = NotesModel(store, showMarks: _settings.showMarks);
      var shown = false;
      model.addListener(() {
        final path = model.session?.note?.path;
        if (path != null) {
          _settings.lastNote = path;
          shown = true;
        } else if (model.session == null && shown && device.isMobile) {
          // Went back to the list, so the next start shows the list too.
          _settings.lastNote = null;
        }
        _settings.showMarks = model.showMarks;
        if (model.ready) widget.onReady?.call();
      });
      setState(() {
        _model = model;
        _problem = null;
      });
      await model.start(lastOpen: _settings.lastNote);
      if (mounted) _tray.follow(model.sync);
    } on VaultException catch (e) {
      if (mounted) setState(() => _problem = e.message);
      widget.onReady?.call();
    }
  }

  Future<void> _useFolder(String folder) async {
    if (folder == _settings.folder && _model != null) return;
    final old = _model;
    if (old != null && !await old.closeNote()) return;
    _settings.folder = folder;
    setState(() => _model = null);
    old?.dispose();
    await _start();
  }

  Future<AppExitResponse> _exit() async {
    final model = _model;
    if (model == null || await model.closeNote()) return AppExitResponse.exit;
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
    return leave ?? false ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  /// Gets the new version and lets it replace this one.
  Future<String?> _update() =>
      _updating ??= _replaceApp().whenComplete(() => _updating = null);

  void _installed(String? problem) {
    _noAnswer?.cancel();
    _installing?.complete(problem);
    _installing = null;
  }

  Future<String?> _replaceApp() async {
    final model = _model!;
    try {
      final file = await model.sync!.fetchUpdate();
      // On a phone the note stays open, in case the owner says no.
      final saved = device.isMobile ? await model.save() : await model.closeNote();
      if (!saved) return 'Your last changes are not saved, so nothing was installed.';
      final installing = _installing = Completer<String?>();
      unawaited(widget.install(file).then((problem) {
        if (_installing == installing) _installed(problem);
      }));
      return await installing.future;
    } on VaultException catch (e) {
      return e.message;
    }
  }

  void _openSync() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => SyncDialog(sync: _model!.sync!),
      );

  void _openSettings() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => SettingsDialog(
          settings: _settings,
          sync: _model?.sync,
          onUpdate: _update,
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
            device.useDarkFrame(Theme.of(context).brightness == Brightness.dark);
            return child!;
          },
          home: switch ((_model, _problem)) {
            (final model?, _) => HomeScreen(
                key: ObjectKey(model),
                model: model,
                onSettings: _openSettings,
                onSync: model.sync == null ? null : _openSync,
                onUpdate: _update,
                newNote: _newNotes,
              ),
            (_, final problem?) => _Problem(
                message: problem,
                onRetry: _start,
                onChoose: () => chooseFolder(_settings.folder, _useFolder),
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
