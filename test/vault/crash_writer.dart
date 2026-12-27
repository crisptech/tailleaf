// Started by vault_test.dart and killed while it saves.
import 'dart:io';

import 'package:tailleaf/vault/note_file.dart';

void main(List<String> args) {
  final file = File(args.single);
  stdout.writeln('ready');
  for (var i = 0;; i++) {
    // Every version is one letter repeated, so a mix is easy to see.
    writeAtomically(file, List.filled(200000, 97 + i % 26));
  }
}
