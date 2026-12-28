import 'dart:async';

import '../sync/sync_state.dart';
import '../vault/note_store.dart';
import 'device.dart' as device;
import 'settings.dart';
import 'sync_dialog.dart';

/// Keeps the icon next to the clock as the settings want it, with the state of
/// sync on it.
class Tray {
  Tray(this._settings) {
    _settings.addListener(_update);
  }

  final Settings _settings;
  SyncControl? _sync;
  StreamSubscription<SyncState>? _states;

  /// What the icon says now. Null if it is not there.
  String? _said;

  bool _locked = false;

  /// Nothing is shown before the first call: the icon must not cost start time.
  bool _started = false;

  void follow(SyncControl? sync, {bool locked = false}) {
    _started = true;
    _locked = locked;
    _states?.cancel();
    _sync = sync;
    _states = sync?.states.listen((_) => _update());
    _update();
  }

  void _update() {
    if (!_started) return;
    final words = _locked ? 'locked' : SyncButton.words(_sync?.state);
    final text = !_settings.tray
        ? null
        : words == null
            ? 'Tailleaf'
            : 'Tailleaf: $words';
    if (text == _said) return;
    _said = text;
    device.tray(text);
  }

  /// The window was closed, and the app goes on. Says so the first time.
  void closed() {
    if (_settings.trayTold) return;
    _settings.trayTold = true;
    device.tell(
      'Tailleaf is still running',
      'Your notes go on syncing. To quit, right-click this icon.',
    );
  }

  void dispose() {
    _settings.removeListener(_update);
    _states?.cancel();
  }
}
