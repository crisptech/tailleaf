import 'dart:math';

/// Makes the same realistic Markdown note for the same seed, so every app and
/// every run is measured on identical text.
String generateNote({required int bytes, int seed = 1}) {
  final random = Random(seed);
  String word() => _words[random.nextInt(_words.length)];
  String words(int count) => List.generate(count, (_) => word()).join(' ');

  String sentence() {
    final parts = <String>[];
    final count = 6 + random.nextInt(14);
    for (var i = 0; i < count; i++) {
      parts.add(switch (random.nextInt(40)) {
        0 => '**${words(2)}**',
        1 => '*${word()}*',
        2 => '`${word()}_${word()}`',
        3 => '[${words(2)}](https://example.com/${word()})',
        4 => '~~${word()}~~',
        _ => word(),
      });
    }
    final text = parts.join(' ');
    return '${text[0].toUpperCase()}${text.substring(1)}.';
  }

  final out = StringBuffer('# ${words(3)}\n\n');
  while (out.length < bytes) {
    switch (random.nextInt(12)) {
      case 0:
        out.write('${'#' * (2 + random.nextInt(3))} ${words(4)}\n\n');
      case 1 || 2:
        for (var i = 0; i < 3 + random.nextInt(5); i++) {
          out.write('- ${sentence()}\n');
        }
        out.write('\n');
      case 3:
        for (var i = 0; i < 3 + random.nextInt(4); i++) {
          out.write('- [${random.nextBool() ? 'x' : ' '}] ${words(5)}\n');
        }
        out.write('\n');
      case 4:
        out.write('> ${sentence()}\n\n');
      case 5:
        out.write('```\n');
        for (var i = 0; i < 3 + random.nextInt(6); i++) {
          out.write('  ${word()}(${word()}, ${random.nextInt(999)});\n');
        }
        out.write('```\n\n');
      default:
        final count = 2 + random.nextInt(5);
        out.write('${List.generate(count, (_) => sentence()).join(' ')}\n\n');
    }
  }
  // ASCII only, so length in characters equals length in bytes.
  return out.toString().substring(0, bytes);
}

const _words = [
  'river', 'stone', 'window', 'quiet', 'market', 'paper', 'signal', 'garden',
  'morning', 'letter', 'bridge', 'copper', 'summer', 'engine', 'island',
  'lantern', 'meadow', 'number', 'orange', 'pocket', 'question', 'rocket',
  'silver', 'ticket', 'under', 'valley', 'winter', 'yellow', 'and', 'the',
  'of', 'to', 'in', 'for', 'with', 'from', 'about', 'after', 'before',
  'between', 'carry', 'draw', 'every', 'follow', 'gather', 'hold', 'keep',
  'leave', 'measure', 'notice', 'open', 'plan', 'remember', 'settle', 'travel',
  'write', 'a', 'it', 'is', 'was',
];
