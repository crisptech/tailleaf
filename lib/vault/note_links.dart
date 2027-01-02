import 'package:path/path.dart' as p;

import '../editor/markdown_parser.dart';
import 'note_file.dart';

enum LinkKind { web, note, tag }

/// What was tapped: where it leads, and the text that shows it. [address] is a web
/// address, the name of a note or a tag without its `#`.
typedef Link = ({int start, int end, String address, LinkKind kind});

/// A note as far as links know it.
typedef Named = ({String path, String title});

final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');
final _file = RegExp(r'\.md(?:#.*)?$', caseSensitive: false);

/// The name of the note that the address of a link such as `[text](note.md)` leads to,
/// or null if it leads somewhere else.
String? noteAt(String address) {
  final name = address.replaceFirst(_file, '');
  if (name.isEmpty || name == address || _scheme.hasMatch(address)) return null;
  try {
    return Uri.decodeComponent(name);
  } on ArgumentError {
    return name;
  }
}

/// [name] in the form that two ways of writing the same one share.
String keyOf(String name) {
  var key = name.trim().replaceAll(r'\', '/').toLowerCase();
  while (key.startsWith('/') || key.startsWith('./')) {
    key = key.substring(key.indexOf('/') + 1);
  }
  return key.endsWith('.md') ? key.substring(0, key.length - 3) : key;
}

/// The note that a link to [name] means. The name of the file counts first, because it
/// stays when the title changes, and then the title. Capitals never matter.
///
/// [from] is the path of the note with the link. Its title does not count: if the link is
/// its first line, both have the same one.
Named? noteCalled(String name, Iterable<Named> notes, {String? from}) {
  final found = _find(keyOf(name), notes, from);
  // `[[note#heading]]` in other programs. A `#` can also be part of a name.
  final heading = name.indexOf('#');
  if (found != null || heading < 1) return found;
  return _find(keyOf(name.substring(0, heading)), notes, from);
}

/// What a note can be called in a link. Only a note that shares one of these with
/// [keysFor] the name can be the one that [noteCalled] finds.
Set<String> keysOf(Named note) {
  final file = p.posix.basename(note.path).toLowerCase();
  return {if (file.endsWith('.md')) file.substring(0, file.length - 3), note.title.toLowerCase()};
}

/// Where to look for the note called [name], see [keysOf].
Set<String> keysFor(String name) {
  final heading = name.indexOf('#');
  return {
    for (final key in [keyOf(name), if (heading > 0) keyOf(name.substring(0, heading))])
      if (key.isNotEmpty) ...[key, p.posix.basename(key), fileNameFor(key).toLowerCase()],
  };
}

Named? _find(String key, Iterable<Named> notes, String? from) {
  if (key.isEmpty) return null;
  final ending = '/$key.md', asFile = '${fileNameFor(key).toLowerCase()}.md';
  Named? best;
  var rank = 5;
  for (final note in notes) {
    final path = note.path.toLowerCase();
    final int now;
    if (path.length == key.length + 3 && path.startsWith(key)) {
      now = 0;
    } else if (path.endsWith(ending)) {
      now = 1;
    } else if (note.path == from) {
      continue;
    } else if (rank >= 2 &&
        path.endsWith(asFile) &&
        (path.length == asFile.length || path[path.length - asFile.length - 1] == '/')) {
      // The title had something that a file name cannot have.
      now = 2;
    } else if (rank >= 3 && note.title.toLowerCase() == key) {
      now = 3;
    } else {
      continue;
    }
    // All devices have to choose the same one.
    if (now < rank || now == rank && _before(note.path, best!.path)) {
      best = note;
      rank = now;
    }
  }
  return best;
}

bool _before(String a, String b) =>
    a.length != b.length ? a.length < b.length : a.compareTo(b) < 0;

final _brackets = RegExp(r'[\[\]]');
final _unwanted = RegExp(r'[\[\]|\\\s]+');

/// Markdown for a link to [note], which is one of [notes]. It shows the title.
String linkTo(Named note, Iterable<Named> notes, {bool inTable = false}) {
  final path = note.path.substring(0, note.path.length - 3);
  var name = p.posix.basename(path);
  if (name != path && noteCalled(name, notes)?.path != note.path) name = path;
  var title = note.title.replaceAll(_unwanted, ' ').trim();
  if (title.isEmpty) title = name;
  if (name.contains(_brackets)) {
    // `[[` cannot hold them.
    final address = path.split('/').map(Uri.encodeComponent).join('/');
    return '[$title](${address.replaceAll('(', '%28').replaceAll(')', '%29')}.md)';
  }
  return title == name ? '[[$name]]' : '[[$name${inTable ? r'\|' : '|'}$title]]';
}

/// Markdown for a link to a note that is still to be written, or null if nothing is left
/// of [name].
String? linkToNew(String name) {
  final clean = name.replaceAll(_unwanted, ' ').trim();
  return clean.isEmpty ? null : '[[$clean]]';
}

/// The notes that [text] links to, as [keyOf] writes them, and its tags: as they are
/// written, by their small letters.
({Set<String> links, Map<String, String> tags}) mentionsIn(String text) {
  final links = <String>{}, tags = <String, String>{};
  final result = (links: links, tags: tags);
  bool mayHave(String s) => s.contains('#') || s.contains('[[') || s.contains('.md');
  if (!mayHave(text)) return result;
  String? fence;
  for (final line in text.split('\n')) {
    if (fence == null && !mayHave(line) && !_fenceLike.hasMatch(line)) continue;
    final parsed = parseLine(line, fence);
    fence = parsed.fenceAfter;
    for (final pair in parsed.pairs) {
      if (pair.flags != Mark.link) continue;
      final name = pair.isNote
          ? pair.nameIn(line)
          : noteAt(line.substring(pair.closeStart + 2, pair.end - 1).trim());
      if (name != null) links.add(keyOf(name));
    }
    for (final run in parsed.runs) {
      if (!run.has(Mark.tag)) continue;
      final tag = line.substring(run.start + 1, run.end);
      tags.putIfAbsent(tag.toLowerCase(), () => tag);
    }
  }
  return result;
}

final _fenceLike = RegExp(r'^ {0,3}(?:```|~~~)');

/// The tags and words of a search.
abstract final class TagQuery {
  static final _part = RegExp(r'(?<!\S)#([\p{L}\p{M}\p{N}_/-]*)', unicode: true);

  /// [isOpen] is a tag at the very end, which may still be typed.
  static ({List<({String name, bool isOpen})> tags, String words}) of(String query) {
    final tags = <({String name, bool isOpen})>[];
    final words = query.replaceAllMapped(_part, (match) {
      if (match[1]!.isNotEmpty) {
        tags.add((name: match[1]!.toLowerCase(), isOpen: match.end == query.length));
      }
      return ' ';
    });
    return (tags: tags, words: words);
  }

  /// The tag that is being typed at the end of [query], without its `#`.
  static String? openIn(String query) {
    final match = _part.allMatches(query).lastOrNull;
    return match != null && match.end == query.length ? match[1]!.toLowerCase() : null;
  }

  /// [query] with [tag] in the place of the one that is being typed.
  static String complete(String query, String tag) =>
      '${query.substring(0, query.lastIndexOf('#'))}#$tag ';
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
