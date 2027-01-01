import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A note as it is stored: the text to edit, plus the details of the file that
/// editing must not change.
class NoteText {
  const NoteText(this.text, {this.crlf = false, this.bom = false});

  /// Throws [FormatException] if [bytes] are not UTF-8. Such a file is shown as
  /// unreadable and never written.
  factory NoteText.decode(List<int> bytes) {
    final bom = bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF;
    // The decoder drops one byte order mark by itself. Skipping it here as well
    // would lose the second one of a file that has two.
    final raw = const Utf8Decoder().convert(bytes);
    // Windows line breaks are hidden from the editor only if every break is one.
    // A mix is left as it is, so saving never changes lines nobody touched.
    final breaks = '\n'.allMatches(raw).length;
    final crlf = breaks > 0 &&
        '\r\n'.allMatches(raw).length == breaks &&
        '\r'.allMatches(raw).length == breaks;
    return NoteText(crlf ? raw.replaceAll('\r\n', '\n') : raw, crlf: crlf, bom: bom);
  }

  final String text;
  final bool crlf;
  final bool bom;

  NoteText withText(String text) => NoteText(text, crlf: crlf, bom: bom);

  Uint8List encode() => Uint8List.fromList([
        if (bom) ...const [0xEF, 0xBB, 0xBF],
        ...utf8.encode(crlf ? text.replaceAll('\n', '\r\n') : text),
      ]);
}

String hashBytes(List<int> bytes) => sha256.convert(bytes).toString();

/// What the note list shows.
({String title, String snippet}) describe(String text, String fallback) {
  String? title;
  var snippet = '';
  var start = 0;
  while (start <= text.length && snippet.length < 160) {
    var end = text.indexOf('\n', start);
    if (end < 0) end = text.length;
    final line = plainLine(text.substring(start, min(end, start + 400)));
    if (line.isNotEmpty) {
      if (title == null) {
        title = line;
      } else {
        snippet = joinLines(snippet, line);
      }
    }
    start = end + 1;
  }
  return (title: title ?? fallback, snippet: snippet);
}

/// Puts [next] behind [text], so that one can see that it was another line.
String joinLines(String text, String next) {
  if (text.isEmpty || next.isEmpty) return '$text$next';
  return '$text${_ended.hasMatch(text) ? ' ' : ' \u00B7 '}$next';
}

final _ended = RegExp(r'[.!?:;,\u2026]$');

final _prefix = RegExp(r'^\s*(?:#{1,6}\s+|>\s?|[-*+]\s+(?:\[[ xX]\]\s*)?|\d{1,9}[.)]\s+)+');
final _link = RegExp(r'!?\[([^\]]*)\]\([^)]*\)');
/// A `|` inside of a table is `\u2223` by then, see [plainLine].
final _noteLink = RegExp(r'\[\[(?:[^\[\]|\u2223]*[^\[\]|\u2223\s][^\[\]|\u2223]*[|\u2223])?([^\[\]]*[^\[\]\s][^\[\]]*)\]\]');
final _marks = RegExp(r'\*\*|__|~~|`|(?<!\w)[*_]|[*_](?!\w)');
final _bar = RegExp(r'(?<!\\)\|');
final _noWords = RegExp(r'^[\s\-*_=`~#>|:]*$');

/// One line of Markdown without its syntax.
String plainLine(String line) {
  if (_noWords.hasMatch(line)) return '';
  final bare = line.trim();
  if (bare.startsWith('|') || bare.endsWith('|')) {
    // A row of a table.
    return bare
        .split(_bar)
        .map((cell) => plainLine(cell.replaceAll(r'\|', '\u2223')))
        .where((cell) => cell.isNotEmpty)
        .join(' \u00B7 ')
        .replaceAll('\u2223', '|');
  }
  return line
      .replaceFirst(_prefix, '')
      .replaceAllMapped(_noteLink, (m) => m[1]!)
      .replaceAllMapped(_link, (m) => m[1]!)
      .replaceAll(_marks, '')
      .trim();
}

final _forbidden = RegExp(r'[<>:"/\\|?*\x00-\x1F\x7F]');
final _reserved = RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$', caseSensitive: false);

/// A file name for [title] that works on Windows and Android.
String fileNameFor(String title) {
  var name = title.replaceAll(_forbidden, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.length > 80) {
    name = name.substring(0, 80);
    // Never end in half an emoji.
    final last = name.codeUnitAt(79);
    if (last & 0xFC00 == 0xD800) name = name.substring(0, 79);
  }
  // Windows drops dots at the end, and a dot at the start hides the note.
  name = name.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (name.isEmpty) return 'Untitled';
  return _reserved.hasMatch(name) ? '$name note' : name;
}

/// Called before every step that changes files. Tests stop the app here.
void Function() diskStep = () {};

final _random = Random.secure();

/// Replaces [file] so that a crash at any moment leaves the old content or the
/// new, never a mix.
///
/// The bytes go to a temporary file beside it, are flushed to the disk, and are
/// then moved into place.
void writeAtomically(File file, List<int> bytes) {
  final id = _random.nextInt(1 << 32).toRadixString(16);
  final temporary = File(p.join(file.parent.path, '.$id$temporarySuffix'));
  try {
    diskStep();
    final handle = temporary.openSync(mode: FileMode.writeOnly);
    try {
      handle
        ..writeFromSync(bytes)
        ..flushSync();
    } finally {
      handle.closeSync();
    }
    insist(() => temporary.renameSync(file.path));
  } finally {
    if (temporary.existsSync()) {
      try {
        temporary.deleteSync();
      } on FileSystemException {
        // Left behind, hidden and ignored. The note itself is safe.
      }
    }
  }
}

const temporarySuffix = '.tailleaf-tmp';

/// Virus scanners and the search indexer hold files open for a moment.
void insist(void Function() work) {
  diskStep();
  for (var attempt = 1;; attempt++) {
    try {
      return work();
    } on FileSystemException {
      if (attempt == 6) rethrow;
      sleep(Duration(milliseconds: 40 * attempt));
    }
  }
}
