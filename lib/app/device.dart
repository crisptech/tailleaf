import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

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

/// Only for tests without Tailscale: the address to use, and the one others call.
const _testNetwork = String.fromEnvironment('TAILLEAF_NET');
List<String> get _test => switch (Platform.environment['TAILLEAF_NET'] ?? _testNetwork) {
      '' => const [],
      final both => both.split(','),
    };
String? get testAddress => _test.firstOrNull;
String? get testShownAddress => _test.length < 2 ? null : _test[1];

/// Replaces this app with the one in [file], which has been checked. If it works,
/// the app ends. Returns why it did not work.
Future<String?> install(String file) async {
  if (Platform.isWindows) {
    try {
      // It waits until this app is gone, puts the files where this one is, and
      // opens the new one.
      await Process.start(
        file,
        [
          '/SILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/UPDATE=1',
          '/PID=$pid',
          '/DIR=${p.dirname(Platform.resolvedExecutable)}',
        ],
        mode: ProcessStartMode.detached,
      );
    } on ProcessException catch (e) {
      return 'Windows could not start the installer: ${e.message}';
    }
    await _channel.invokeMethod<void>('close');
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

/// [address] if it leads to a web page or a mailbox, otherwise null.
Uri? webAddress(String address) {
  final uri = Uri.tryParse(address.startsWith('www.') ? 'https://$address' : address);
  return switch (uri?.scheme) {
    'http' || 'https' when uri!.host.isNotEmpty => uri,
    'mailto' when uri!.path.isNotEmpty => uri,
    _ => null,
  };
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
/// [onLock] is also called when the computer goes to sleep.
void listen({
  required void Function() onNewNote,
  required void Function() onHidden,
  required void Function() onLock,
}) =>
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'lock') onLock();
      if (call.method == 'newNote') onNewNote();
      if (call.method == 'hidden') onHidden();
    });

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
