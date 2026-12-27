import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Fails any test that touches a real notes folder. Tests use temporary folders.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  IOOverrides.global = _Guard();
  await testMain();
}

base class _Guard extends IOOverrides {
  static final _home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '/nowhere';
  static final _real = [
    for (final documents in ['Documents', p.join('OneDrive', 'Documents')])
      for (final name in ['Tailleaf', 'Obsidian', 'Obsidian Vault', 'Faraday'])
        p.join(_home, documents, name),
  ];

  static void _check(String path) {
    final full = p.normalize(p.absolute(path));
    for (final folder in _real) {
      if (p.equals(folder, full) || p.isWithin(folder, full)) {
        throw StateError('A test touched the real folder $full');
      }
    }
  }

  @override
  File createFile(String path) {
    _check(path);
    return super.createFile(path);
  }

  @override
  Directory createDirectory(String path) {
    _check(path);
    return super.createDirectory(path);
  }
}
