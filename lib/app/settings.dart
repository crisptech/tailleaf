import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../vault/key_file.dart' show VaultPlace;
import '../vault/note_file.dart';

/// Where things are on this device, and the few choices the owner can make.
class Settings extends ChangeNotifier {
  Settings({required this.data, required this._defaultFolder}) {
    try {
      final values = jsonDecode(_file.readAsStringSync()) as Map<String, Object?>;
      _folder = values['folder'] as String?;
      _lastNote = values['lastNote'] as String?;
      _updateFolder = values['updateFolder'] as String?;
      _autoUpdate = values['autoUpdate'] != false;
      _triedUpdate = values['triedUpdate'] as String?;
      _showMarks = values['showMarks'] == true;
      _syncClosed = values['syncClosed'] != false;
      _stayConnected = values['stayConnected'] == true;
      _tray = values['tray'] != false;
      _trayTold = values['trayTold'] == true;
      _theme = ThemeMode.values.asNameMap()[values['theme']] ?? ThemeMode.system;
    } catch (_) {
      // First start, or a damaged file: the defaults are fine.
    }
  }

  static Future<Settings> load() async {
    // For development and tests, so that they never use the real notes.
    final override = Platform.environment['TAILLEAF_VAULT_DIR'];
    if (override != null && override.isNotEmpty) {
      return Settings(data: Directory(p.join(override, '.tailleaf')), defaultFolder: override);
    }
    final (data, documents) =
        await (getApplicationSupportDirectory(), getApplicationDocumentsDirectory()).wait;
    return Settings(data: data, defaultFolder: p.join(documents.path, 'Tailleaf'));
  }

  final Directory data;
  final String _defaultFolder;
  String? _folder;
  String? _lastNote;
  String? _updateFolder;
  bool _autoUpdate = true;
  String? _triedUpdate;
  ThemeMode _theme = ThemeMode.system;
  bool _showMarks = false;
  bool _syncClosed = true;
  bool _stayConnected = false;
  bool _tray = true;
  bool _trayTold = false;

  File get _file => File(p.join(data.path, 'settings.json'));

  String get folder => _folder ?? _defaultFolder;
  set folder(String value) {
    if (value == folder) return;
    _folder = value;
    _lastNote = null;
    _save();
  }

  /// Where new versions of the app appear on this computer.
  String? get updateFolder => _updateFolder;
  set updateFolder(String? value) {
    if (value == _updateFolder) return;
    _updateFolder = value;
    _save();
  }

  /// Ask where new versions are published, and install them.
  bool get autoUpdate => _autoUpdate;
  set autoUpdate(bool value) {
    if (value == _autoUpdate) return;
    _autoUpdate = value;
    _save();
  }

  /// The version that was last installed without asking, whether it worked or not.
  String? get triedUpdate => _triedUpdate;
  set triedUpdate(String? value) {
    if (value == _triedUpdate) return;
    _triedUpdate = value;
    _write();
  }

  /// Let a phone sync now and then while the app is closed.
  bool get syncClosed => _syncClosed;
  set syncClosed(bool value) {
    if (value == _syncClosed) return;
    _syncClosed = value;
    _save();
  }

  /// Let a phone keep its connection to computers while the app is closed.
  bool get stayConnected => _stayConnected;
  set stayConnected(bool value) {
    if (value == _stayConnected) return;
    _stayConnected = value;
    _save();
  }

  /// Keep running next to the clock when the window is closed.
  bool get tray => _tray;
  set tray(bool value) {
    if (value == _tray) return;
    _tray = value;
    _save();
  }

  /// The owner knows that closing the window does not end the app.
  bool get trayTold => _trayTold;
  set trayTold(bool value) {
    if (value == _trayTold) return;
    _trayTold = value;
    _write();
  }

  /// Fetched updates. Nothing else goes there.
  String get updateHome => p.join(data.path, 'update');

  bool get showMarks => _showMarks;
  set showMarks(bool value) {
    if (value == _showMarks) return;
    _showMarks = value;
    _write();
  }

  String? get lastNote => _lastNote;
  set lastNote(String? value) {
    if (value == _lastNote) return;
    _lastNote = value;
    _write();
  }

  ThemeMode get theme => _theme;
  set theme(ThemeMode value) {
    if (value == _theme) return;
    _theme = value;
    _save();
  }

  /// Each notes folder has its own index and its own paired devices.
  String get indexFile => p.join(data.path, 'index-$_folderId.db');
  String get syncFile => p.join(data.path, 'sync-$_folderId.db');

  /// Where the notes and everything about them are.
  VaultPlace get place => VaultPlace(
        root: folder,
        index: indexFile,
        book: syncFile,
        keyCopy: p.join(data.path, 'key-$_folderId.json'),
      );

  /// The key of encrypted notes, which only a fingerprint opens.
  File get fingerprintFile => File(p.join(data.path, 'fingerprint-$_folderId.json'));

  /// Where private folders are, whether there are any or not. They belong to the device,
  /// not to one notes folder.
  String get boxes => p.join(data.path, 'boxes');

  String get _folderId =>
      sha256.convert(utf8.encode(p.canonicalize(folder))).toString().substring(0, 12);

  void _save() {
    _write();
    notifyListeners();
  }

  void _write() {
    try {
      data.createSync(recursive: true);
      writeAtomically(
        _file,
        utf8.encode(jsonEncode({
          'folder': _folder,
          'lastNote': _lastNote,
          'updateFolder': ?_updateFolder,
          'autoUpdate': _autoUpdate,
          'triedUpdate': ?_triedUpdate,
          'theme': _theme.name,
          'showMarks': _showMarks,
          'syncClosed': _syncClosed,
          'stayConnected': _stayConnected,
          'tray': _tray,
          'trayTold': _trayTold,
        })),
      );
    } on FileSystemException {
      // The choice still holds until the app closes.
    }
  }
}
