import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/sync_state.dart';
import '../update/update_state.dart';
import '../update/version.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart' show VaultException;
import 'device.dart' as device;

/// Fetches and installs the new version. Returns why that did not work. If it
/// works, the app ends.
typedef InstallUpdate = Future<String?> Function();

/// One line that says that there is a new version, with the button to get it.
/// Nothing at all if there is none.
class UpdateBar extends StatefulWidget {
  const UpdateBar({
    super.key,
    required this.sync,
    required this.onUpdate,
    this.padding = EdgeInsets.zero,
    this.none,
  });

  final SyncControl sync;
  final InstallUpdate onUpdate;
  final EdgeInsets padding;

  /// Shown if there is no new version.
  final Widget? none;

  @override
  State<UpdateBar> createState() => _UpdateBarState();
}

class _UpdateBarState extends State<UpdateBar> {
  bool _busy = false;
  String? _problem;

  Future<void> _update() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final problem = await widget.onUpdate();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
    });
  }

  String _words(UpdateState update, bool busy) {
    if (update.done case final done?) {
      return 'Getting version ${update.version}, ${(done * 100).floor()}%';
    }
    if (busy) return 'Installing version ${update.version}';
    return _problem ?? update.problem ?? 'Version ${update.version} is ready';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return StreamBuilder<SyncState>(
      stream: widget.sync.states,
      initialData: widget.sync.state,
      builder: (context, state) {
        final update = state.data?.update;
        if (update == null) return widget.none ?? const SizedBox.shrink();
        final busy = _busy || update.done != null;
        final failed = !busy && (_problem ?? update.problem) != null;
        return Padding(
          padding: widget.padding,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: failed,
                  child: Text(
                    _words(update, busy),
                    style: Type.small.copyWith(color: failed ? p.warning : p.ink),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: busy ? null : _update,
                child: Text(failed ? 'Try again' : 'Update'),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Which version this is, with the button to look for a new one now. If there is
/// one, [UpdateBar] takes its place.
class UpdateCheck extends StatefulWidget {
  const UpdateCheck({super.key, required this.sync});

  final SyncControl sync;

  @override
  State<UpdateCheck> createState() => _UpdateCheckState();
}

class _UpdateCheckState extends State<UpdateCheck> {
  bool _busy = false;
  bool _checked = false;
  String? _problem;

  Future<void> _check(String web) async {
    setState(() {
      _busy = true;
      _checked = false;
      _problem = null;
    });
    String? problem;
    try {
      await widget.sync.checkForUpdate(web);
    } on VaultException catch (e) {
      problem = e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _checked = problem == null;
      _problem = problem;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final web = device.updateWeb;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            liveRegion: _checked || _problem != null,
            child: Text(
              _problem ??
                  (_checked
                      ? 'Version $appVersion is the newest one.'
                      : 'You have version $appVersion.'),
              style: Type.small.copyWith(color: _problem == null ? p.quiet : p.warning),
            ),
          ),
        ),
        if (web != null) ...[
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _check(web),
            child: Text(_busy ? 'Checking' : 'Check now'),
          ),
        ],
      ],
    );
  }
}
