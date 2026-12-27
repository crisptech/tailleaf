// Writes seeded notes: dart run bench/make_notes.dart <folder> <count>
// The first one is "First note.md", which every app opens at start.
import 'dart:io';
import 'dart:math';

import 'note_generator.dart';

void main(List<String> args) {
  final folder = Directory(args[0])..createSync(recursive: true);
  final count = int.parse(args[1]);
  final random = Random(42);
  for (var i = 0; i < count; i++) {
    final text = generateNote(bytes: i == 0 ? 3000 : 300 + random.nextInt(3400), seed: i + 1);
    final name = i == 0 ? 'First note' : 'Note ${'$i'.padLeft(5, '0')}';
    File('${folder.path}/$name.md').writeAsStringSync(text);
  }
}
