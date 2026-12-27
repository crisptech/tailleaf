import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/sync_engine.dart';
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
      ),
    );

class TailleafApp extends StatefulWidget {
  const TailleafApp({super.key, required this.settings, this.openStore = _openFolder, this.onReady});

  final Settings settings;
  final OpenStore openStore;

  /// Called when there is something to see. May be called again.
  final VoidCallback? onReady;

  @override
  State<TailleafApp> createState() => _TailleafAppState();
}

class _TailleafAppState extends State<TailleafApp> {
  final _navigator = GlobalKey<NavigatorState>();
  late final AppLifecycleListener _lifecycle;
  NotesModel? _model;
  String? _problem;

  Settings get _settings => widget.settings;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: _exit,
      onInactive: () => _model?.save(),
      onResume: () => _model?.sync?.wake(),
      onPause: () async {
        await _model?.save();
        await _model?.sync?.sleep();
      },
    );
    _start();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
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

  void _openSync() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => SyncDialog(sync: _model!.sync!),
      );

  void _openSettings() => showDialog<void>(
        context: _navigator.currentContext!,
        builder: (context) => SettingsDialog(
          settings: _settings,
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
