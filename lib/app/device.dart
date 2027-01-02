import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../sync/local_network.dart';
import '../update/updater.dart' show UpdateSetup;
import '../vault/note_links.dart' show webAddress;

export '../vault/note_links.dart' show webAddress;

const _channel = MethodChannel('tailleaf/device');

/// Tests may change it.
bool isMobile = Platform.isAndroid;

/// What other devices call this one.
Future<String> name() async {
  final given = Platform.environment['TAILLEAF_NAME'];
  if (given != null && given.isNotEmpty) return given;
  if (Platform.isWindows) return Platform.localHostname;
  try {
    return await _channel.invokeMethod<String>('name') ?? 'Phone';
  } on PlatformException {
    return 'Phone';
  } on MissingPluginException {
    return 'Phone';
  }
}

/// Only for tests without Tailscale: the address to use, and the one others call. `none`
/// if there is none.
const _testNetwork = String.fromEnvironment('TAILLEAF_NET');
List<String> get _test => switch (Platform.environment['TAILLEAF_NET'] ?? _testNetwork) {
      '' => const [],
      final both => both.split(','),
    };
String? get testAddress => _test.firstOrNull == 'none' ? '' : _test.firstOrNull;
String? get testShownAddress => _test.length < 2 ? null : _test[1];

/// Only for tests: the network without Tailscale, such as `127.0.0.1/8`, or `real`.
const _testLocal = String.fromEnvironment('TAILLEAF_LAN');

/// The networks that this device is in, apart from Tailscale. From then on [listen] says
/// when that may have changed.
Future<List<LocalNetwork>> networks() async {
  final given = Platform.environment['TAILLEAF_LAN'] ?? _testLocal;
  if (given.isNotEmpty && given != 'real') {
    final [address, prefix] = given.split('/');
    return [
      LocalNetwork(id: 'test', name: 'Test', address: address, prefix: int.parse(prefix)),
    ];
  }
  // Test runs have no business in the real one.
  if (testAddress != null && given != 'real') return const [];
  try {
    final all = await _channel.invokeListMethod<Map<Object?, Object?>>('networks');
    return [for (final map in all ?? const <Map<Object?, Object?>>[]) LocalNetwork.fromMap(map)];
  } on PlatformException {
    return const [];
  } on MissingPluginException {
    return const [];
  }
}

/// Opens the page of the Windows settings where a network becomes a private one.
void openNetworkSettings() =>
    _channel.invokeMethod<void>('networkSettings').catchError((_) {});

/// Where to ask for new versions. Test runs ask nobody unless they are told to.
const _testUpdates = String.fromEnvironment('TAILLEAF_UPDATE_URL');
String? get updateWeb {
  final given = Platform.environment['TAILLEAF_UPDATE_URL'] ?? _testUpdates;
  if (given.isNotEmpty) return given;
  return Platform.environment.containsKey('TAILLEAF_VAULT_DIR') ? null : UpdateSetup.releases;
}

/// What the new version does once it is installed. [stayClosed] is for an app that
/// is quitting anyway.
enum AfterInstall { show, hide, stayClosed }

/// Replaces this app with the one in [file], which has been checked. If it works,
/// the app ends. Returns why it did not work.
Future<String?> install(String file, AfterInstall after) async {
  if (Platform.isWindows) {
    try {
      // It waits until this app is gone, puts the files where this one is, and
      // opens the new one.
      await Process.start(
        file,
        [
          after == AfterInstall.show ? '/SILENT' : '/VERYSILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/UPDATE=1',
          '/OPEN=${after.name}',
          '/PID=$pid',
          '/DIR=${p.dirname(Platform.resolvedExecutable)}',
        ],
        mode: ProcessStartMode.detached,
      );
    } on ProcessException catch (e) {
      return 'Windows could not start the installer: ${e.message}';
    }
    if (after != AfterInstall.stayClosed) await _channel.invokeMethod<void>('close');
    return null;
  }
  try {
    return await _channel.invokeMethod<String>('install', file);
  } on PlatformException catch (e) {
    return 'Android could not install it: ${e.message}';
  } on MissingPluginException {
    return 'This device cannot update the app.';
  }
}

/// Whether this phone can keep a key behind a fingerprint, and knows one.
Future<bool> canUseFingerprint() async {
  if (!isMobile) return false;
  try {
    return await _channel.invokeMethod<bool>('fingerprint') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Asks for a finger and returns [secret] encrypted with a new key that only opens
/// for a fingerprint. Throws a [PlatformException], its code says why.
/// [name] is the one of the key.
Future<Uint8List> keepBehindFingerprint(String name, Uint8List secret) async =>
    (await _channel.invokeMethod<Uint8List>('fingerprintKeep', [name, secret]))!;

/// Asks for a finger and returns what was given to [keepBehindFingerprint], in a list
/// that can be cleared.
Future<Uint8List> openWithFingerprint(String name, Uint8List kept) async => Uint8List.fromList(
    (await _channel.invokeMethod<Uint8List>('fingerprintOpen', [name, kept]))!);

/// Throws that key away.
Future<void> forgetFingerprintKey(String name) async {
  if (isMobile) await _channel.invokeMethod<void>('fingerprintForget', name).catchError((_) {});
}

/// Whether the drive that holds [folder] is encrypted. Null if Windows does not say.
Future<bool?> isEncrypted(String folder) async {
  if (!Platform.isWindows) return null;
  try {
    final state = await _channel.invokeMethod<int>('protection', p.rootPrefix(folder));
    return switch (state) { 1 || 3 => true, 2 || 4 || 5 => false, _ => null };
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// [name] with its keys, if this device has them.
String withKeys(String name, String keys) =>
    defaultTargetPlatform == TargetPlatform.android ? name : '$name ($keys)';

/// Pictures that the owner chose, ready for a note: upright, not too large, and without
/// the place where they were taken. [failed] counts those that could not be read.
typedef Picked = ({List<Uint8List> pictures, int failed});

const _nothing = (pictures: <Uint8List>[], failed: 0);

Picked _picked(Map<Object?, Object?>? answer) => answer == null
    ? _nothing
    : (
        pictures: (answer['pictures']! as List).cast<Uint8List>(),
        failed: answer['failed']! as int,
      );

/// Lets the owner choose pictures. On a phone the app sees only those.
Future<Picked> pickPictures() async {
  if (isMobile) return _picked(await _channel.invokeMapMethod('pickPictures'));
  const kinds = ['jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'heic', 'heif', 'tif', 'tiff'];
  final files =
      await openFiles(acceptedTypeGroups: const [XTypeGroup(label: 'Pictures', extensions: kinds)]);
  if (files.isEmpty) return _nothing;
  return _picked(
      await _channel.invokeMapMethod('readPictures', [for (final file in files) file.path]));
}

/// What the owner copied, if it is a picture or a picture file. Null if it is not, for
/// example because it is text.
Future<Picked?> pastedPictures() async {
  if (!Platform.isWindows) return null;
  try {
    final answer = await _channel.invokeMapMethod<Object?, Object?>('pastePictures');
    return answer == null ? null : _picked(answer);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Opens a web or mail address outside the app. False if that did not work.
///
/// Nothing else is ever opened: a note may come from anywhere, and an address
/// such as `file:` could start a program.
Future<bool> openLink(String address) async {
  final uri = webAddress(address);
  if (uri == null) return false;
  try {
    return await _channel.invokeMethod<bool>('open', uri.toString()) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Puts the icon of the app next to the clock, with [text] on it, or takes it away.
/// While it is there, closing the window only hides it. False if there is none.
Future<bool> tray(String? text) async {
  if (!Platform.isWindows) return false;
  try {
    return await _channel.invokeMethod<bool>('tray', text) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Says something once, next to the icon.
void tell(String title, String text) =>
    _channel.invokeMethod<void>('tell', '$title\n$text').catchError((_) {});

/// Brings a hidden window back.
Future<void> showWindow() async {
  if (Platform.isWindows) await _channel.invokeMethod<void>('show').catchError((_) {});
}

/// What the owner does with the window and its icon.
/// [onLock] is also called when the computer goes to sleep, and [onReplaced] when an
/// installer that someone else started closes the app. [onQuit] saves, and says
/// whether the app may end.
void listen({
  required Future<bool> Function() onQuit,
  required void Function() onNewNote,
  required void Function() onHidden,
  required void Function() onShown,
  required void Function() onReplaced,
  required void Function() onLock,
  required void Function() onScreenOff,
  required Future<void> Function() onSync,
  required void Function() onStopSync,
  required void Function() onNetwork,
  required void Function() onStayOff,
}) {
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'quit') return onQuit();
    if (call.method == 'sync') await onSync();
    if (call.method == 'stopSync') onStopSync();
    if (call.method == 'network') onNetwork();
    if (call.method == 'stayOff') onStayOff();
    if (call.method == 'lock') onLock();
    if (call.method == 'screenOff') onScreenOff();
    if (call.method == 'newNote') onNewNote();
    if (call.method == 'hidden') onHidden();
    if (call.method == 'shown') onShown();
    if (call.method == 'replaced') onReplaced();
  });
  // Android may have started the app only to sync.
  if (isMobile) _channel.invokeMethod<void>('listening').catchError((_) {});
}

/// Whether Android starts this app now and then to sync while it is closed.
void syncWhileClosed(bool on) {
  if (isMobile) _channel.invokeMethod<void>('syncWhileClosed', on).catchError((_) {});
}

/// Keeps the app running while it is closed, with a notification. False if Android does
/// not allow that now.
Future<bool> stay(bool on) async {
  try {
    return await _channel.invokeMethod<bool>('stay', on) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// What the notification says.
void stayShows({required bool connected}) =>
    _channel.invokeMethod<void>('stayShows', connected).catchError((_) {});

/// Keeps the phone from falling asleep for a moment, while notes are on their way.
void stayAwake(bool on) => _channel.invokeMethod<void>('stayAwake', on).catchError((_) {});

/// Android asks the owner about the notification and about running in the background.
void askToStay() => _channel.invokeMethod<void>('stayAsk').catchError((_) {});

/// Whether Android lets the app run in the background without limits.
Future<bool> mayAlwaysRun() async {
  try {
    return await _channel.invokeMethod<bool>('stayIsFree') ?? true;
  } on PlatformException {
    return true;
  } on MissingPluginException {
    return true;
  }
}

/// Whether there is something to lock: the menu of the icon then offers it, and a
/// phone shows no picture of the notes in its list of open apps.
void setLockable(bool lockable) =>
    _channel.invokeMethod<void>('lockable', lockable).catchError((_) {});

bool? _dark;

/// Gives the frame of the window the same theme as the app.
void useDarkFrame(bool dark) {
  if (!Platform.isWindows || dark == _dark) return;
  _dark = dark;
  _channel.invokeMethod<void>('dark', dark).catchError((_) {});
}
