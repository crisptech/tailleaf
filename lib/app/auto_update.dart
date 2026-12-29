import 'dart:async';

import '../sync/sync_state.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart' show VaultException;
import 'device.dart' as device;
import 'settings.dart';

/// Gets new versions by itself, and says when one can be installed without anyone
/// noticing: a while after the window was closed. The app also installs [ready]
/// when it quits.
///
/// Only on a computer. Android asks its owner at each installation, so there the
/// button does it.
class AutoUpdate {
  AutoUpdate(this._settings, {required this.onQuiet}) {
    _settings.addListener(_look);
  }

  static const _quiet = Duration(seconds: 30);
  static const _again = Duration(minutes: 10);

  final Settings _settings;
  final void Function() onQuiet;

  SyncControl? _sync;
  StreamSubscription<SyncState>? _states;
  String? _version, _file;
  bool _fetching = false;
  bool _hidden = false;
  Timer? _soon, _retry;

  /// The fetched file of a new version. Each version is tried once: if it cannot be
  /// installed, the app must not start again and again.
  String? get ready =>
      _settings.autoUpdate && _version != _settings.triedUpdate ? _file : null;

  /// [ready] is about to be installed.
  void tried() => _settings.triedUpdate = _version;

  void follow(SyncControl? sync) {
    _states?.cancel();
    _retry?.cancel();
    _sync = sync;
    _fetching = false;
    _states = sync?.states.listen((_) => _look());
    _look();
    _plan();
  }

  Future<void> _look() async {
    final sync = _sync;
    final version = sync?.state?.update?.version;
    if (device.isMobile || !_settings.autoUpdate || sync == null || version == null) return;
    if (_fetching || (_retry?.isActive ?? false)) return;
    if (version == _version || version == _settings.triedUpdate) return;
    _fetching = true;
    try {
      final file = await sync.fetchUpdate();
      if (sync != _sync) return;
      _version = version;
      _file = file;
      _plan();
    } on VaultException {
      if (sync == _sync) _retry = Timer(_again, _look);
    } finally {
      if (sync == _sync) _fetching = false;
    }
  }

  void hidden() {
    _hidden = true;
    _plan();
  }

  void shown() {
    _hidden = false;
    _plan();
  }

  void _plan() {
    _soon?.cancel();
    if (_hidden && ready != null) _soon = Timer(_quiet, onQuiet);
  }

  void dispose() {
    _settings.removeListener(_look);
    _states?.cancel();
    _soon?.cancel();
    _retry?.cancel();
  }
}
