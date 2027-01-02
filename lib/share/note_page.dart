import 'dart:convert';

import '../editor/markdown_parser.dart';
import '../vault/note_links.dart' show noteAt, webAddress;
import '../vault/picture_name.dart';

const _escape = HtmlEscape();

/// A note as HTML, made from the same lines and marks that the editor shows.
///
/// Nothing in [text] gets out as HTML of its own. [noteAddress] says where a link to
/// another note leads, or null if it must not be one, and [pictureAddress] the same for a
/// picture.
String noteHtml(
  String text, {
  required String? Function(String name) noteAddress,
  required String? Function(PictureName name) pictureAddress,
}) =>
    _Writer(text, noteAddress, pictureAddress).write();

class _Writer {
  _Writer(String text, this._noteAddress, this._pictureAddress) : _lines = text.split('\n') {
    String? fence;
    for (final line in _lines) {
      final parsed = parseLine(line, fence);
      fence = parsed.fenceAfter;
      _parsed.add(parsed);
    }
    findTables(_parsed,
        (i, kind, aligns, context) => parseTableLine(_lines[i], kind, aligns, context));
  }

  final String? Function(String name) _noteAddress;
  final String? Function(PictureName name) _pictureAddress;
  final List<String> _lines;
  final _parsed = <ParsedLine>[];
  final _out = StringBuffer();

  /// The lists that are open, from the outside in.
  final _lists = <({int indent, String tag})>[];

  String write() {
    for (var i = 0; i < _parsed.length;) {
      final line = _parsed[i];
      if (!_isItem(line.kind)) _closeLists();
      switch (line.kind) {
        case LineKind.bullet || LineKind.ordered || LineKind.task:
          _item(i++);
        case LineKind.heading:
          _out.write('<h${line.level}>${_inline(i)}</h${line.level}>\n');
          i++;
        case LineKind.rule:
          _out.write('<hr>\n');
          i++;
        case LineKind.picture:
          _picture(line.picture!);
          i++;
        case LineKind.quote:
          i = _quote(i);
        case LineKind.fence || LineKind.code:
          i = _code(i);
        case LineKind.tableHead:
          i = _table(i);
        case LineKind.text || LineKind.tableRule || LineKind.tableRow:
          i = _paragraph(i);
      }
    }
    _closeLists();
    return _out.toString();
  }

  static bool _isItem(LineKind kind) =>
      kind == LineKind.bullet || kind == LineKind.ordered || kind == LineKind.task;

  int _paragraph(int from) {
    var i = from;
    final lines = <String>[];
    for (; i < _parsed.length && _parsed[i].kind == LineKind.text; i++) {
      if (_lines[i].trim().isEmpty) break;
      lines.add(_inline(i));
    }
    if (lines.isEmpty) return from + 1;
    _out.write('<p>${lines.join('<br>\n')}</p>\n');
    return i;
  }

  int _quote(int from) {
    var i = from, depth = 0;
    for (; i < _parsed.length && _parsed[i].kind == LineKind.quote; i++) {
      // Nobody needs more, and a browser would choke on thousands.
      final level = _parsed[i].level.clamp(1, 12);
      if (level == depth) _out.write('<br>\n');
      for (; depth < level; depth++) {
        _out.write('<blockquote>');
      }
      for (; depth > level; depth--) {
        _out.write('</blockquote>');
      }
      _out.write(_inline(i));
    }
    _out.write('${'</blockquote>' * depth}\n');
    return i;
  }

  int _code(int from) {
    var i = from;
    if (_parsed[i].kind == LineKind.fence) i++;
    final lines = <String>[];
    for (; i < _parsed.length && _parsed[i].kind == LineKind.code; i++) {
      lines.add(_escape.convert(_lines[i]));
    }
    // The one that closes it, if there is one.
    if (i > from && i < _parsed.length && _parsed[i].kind == LineKind.fence) {
      if (_parsed[i].fenceAfter == null) i++;
    }
    _out.write('<pre><code>${lines.join('\n')}</code></pre>\n');
    return i;
  }

  void _item(int i) {
    final line = _parsed[i];
    final tag = line.kind == LineKind.ordered ? 'ol' : 'ul';
    while (_lists.isNotEmpty &&
        (line.indent < _lists.last.indent ||
            line.indent == _lists.last.indent && _lists.last.tag != tag)) {
      _out.write('</li></${_lists.removeLast().tag}>\n');
    }
    if (_lists.isNotEmpty && (line.indent == _lists.last.indent || _lists.length >= 12)) {
      _out.write('</li>\n');
    } else {
      final start = tag == 'ol' ? RegExp(r'\d+').firstMatch(_lines[i])![0]! : '1';
      _out.write(start == '1' ? '<$tag>\n' : '<$tag start="$start">\n');
      _lists.add((indent: line.indent, tag: tag));
    }
    if (line.kind == LineKind.task) {
      final done = line.checked;
      _out.write('<li class="task${done ? ' done' : ''}">'
          '<input type="checkbox" disabled${done ? ' checked' : ''} '
          'aria-label="${done ? 'Done' : 'Not done'}"><span>${_inline(i)}</span>');
    } else {
      _out.write('<li>${_inline(i)}');
    }
  }

  void _closeLists() {
    while (_lists.isNotEmpty) {
      _out.write('</li></${_lists.removeLast().tag}>\n');
    }
  }

  void _picture(PictureName name) {
    final address = _pictureAddress(name);
    if (address == null) return;
    _out.write('<p><img src="${_escape.convert(address)}" width="${name.width}" '
        'height="${name.height}" alt="Picture" loading="lazy"></p>\n');
  }

  int _table(int from) {
    final aligns = _parsed[from].aligns!;
    void row(int i, String tag) {
      final cells = _parsed[i].cells;
      _out.write('<tr>');
      for (var column = 0; column < aligns.length; column++) {
        final align = switch (aligns[column]) {
          CellAlign.center => ' class="center"',
          CellAlign.right => ' class="right"',
          _ => '',
        };
        final cell = column < cells.length ? cells[column] : null;
        _out.write('<$tag$align>${cell == null ? '' : _inline(i, cell.start, cell.end)}</$tag>');
      }
      _out.write('</tr>\n');
    }

    _out.write('<div class="table"><table><thead>');
    row(from, 'th');
    _out.write('</thead><tbody>');
    var i = from + 2;
    for (; i < _parsed.length && _parsed[i].kind == LineKind.tableRow; i++) {
      row(i, 'td');
    }
    _out.write('</tbody></table></div>\n');
    return i;
  }

  /// The text of a line without its syntax, from [from] to [to].
  String _inline(int index, [int? from, int? to]) {
    final text = _lines[index], line = _parsed[index];
    final start = from ?? line.prefix, end = to ?? text.length;
    final links = [for (final pair in line.pairs) if (pair.flags == Mark.link) pair];
    final out = StringBuffer();
    var link = 0;
    String? open;
    void close() {
      if (open != null) out.write('</a>');
      open = null;
    }

    for (final run in line.runs) {
      var at = run.start < start ? start : run.start;
      final stop = run.end > end ? end : run.end;
      if (at >= stop) continue;
      while (link < links.length && links[link].end <= at) {
        link++;
        close();
      }
      if (run.has(Mark.marker)) continue;
      final pair = link < links.length && links[link].openEnd <= at ? links[link] : null;
      if (run.has(Mark.link) && open == null) {
        // Without a pair the text is the address.
        open = _address(pair, text, at, stop);
        if (open != null) out.write('<a href="${_escape.convert(open!)}"$_outside>');
      } else if (!run.has(Mark.link)) {
        close();
      }
      final tags = [
        if (run.has(Mark.bold)) 'strong',
        if (run.has(Mark.italic)) 'em',
        if (run.has(Mark.strike)) 'del',
        if (run.has(Mark.code)) 'code',
      ];
      for (final tag in tags) {
        out.write('<$tag>');
      }
      if (run.has(Mark.tag)) out.write('<span class="tag">');
      out.write(_escape.convert(text.substring(at, stop)));
      if (run.has(Mark.tag)) out.write('</span>');
      for (final tag in tags.reversed) {
        out.write('</$tag>');
      }
      if (pair == null) close();
    }
    close();
    return out.toString();
  }

  static const _outside = ' rel="noopener noreferrer"';

  String? _address(MarkPair? pair, String text, int at, int stop) {
    if (pair == null) return webAddress(text.substring(at, stop))?.toString();
    if (pair.isNote) return _noteAddress(pair.nameIn(text));
    final address = text.substring(pair.closeStart + 2, pair.end - 1).trim();
    final note = noteAt(address);
    return note == null ? webAddress(address)?.toString() : _noteAddress(note);
  }
}

// ---------------------------------------------------------------------- pages

/// A whole page. [body] is HTML already, [title] is not.
String _page(String title, String body, {bool follows = false}) => '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>${_escape.convert(title)}</title>
<link rel="stylesheet" href="/page.css">
${follows ? '<script src="/page.js" defer></script>\n' : ''}</head>
<body>
$body
</body>
</html>
''';

/// Where a code is typed in. [wrong] says what was not right with the last one.
String codePage({String code = '', String? wrong}) => _page('Shared notes', '''
<main class="door">
<h1>Shared notes</h1>
<p>${code.isEmpty ? 'Type the code that you were sent.' : 'Press Open to read what was shared with you.'}</p>
<form method="post" action="/open">
<label for="code">Code</label>
<input id="code" name="code" value="${_escape.convert(code)}" maxlength="20" autocomplete="off" autocapitalize="characters" autocorrect="off" spellcheck="false" placeholder="XXXX-XXXX" required${wrong == null ? '' : ' aria-describedby="wrong"'}>
${wrong == null ? '' : '<p id="wrong" class="wrong" role="alert">${_escape.convert(wrong)}</p>\n'}<button>Open</button>
</form>
<p class="quiet">This browser remembers it, so you need the code only once.</p>
</main>''');

typedef Listed = ({String address, String title, String snippet, String changed});

String listPage(List<Listed> notes) => _page('Shared notes', '''
<main id="page">
<h1>Shared notes</h1>
${notes.isEmpty ? '<p class="quiet">Nothing is shared with you right now.</p>' : '''
<ul class="notes">
${[
      for (final n in notes)
        '<li><a href="${_escape.convert(n.address)}"><strong>${_escape.convert(n.title)}</strong>'
            '${n.snippet.isEmpty ? '' : '<span>${_escape.convert(n.snippet)}</span>'}'
            '<time>${_escape.convert(n.changed)}</time></a></li>',
    ].join('\n')}
</ul>'''}
</main>''', follows: true);

/// [html] comes from [noteHtml].
String notePage(String title, String html, String changed) => _page(title, '''
<nav><a href="/">All shared notes</a><span class="quiet">Read only. Changed ${_escape.convert(changed)}</span></nav>
<main id="page" class="note">
$html</main>''', follows: true);

final nothingPage = _page('Nothing here', '''
<main class="door">
<h1>Nothing here</h1>
<p>This note is not shared any more, or this browser needs a new code.</p>
<p><a href="/">Go to the start</a></p>
</main>''');

/// Looks for a new version every three seconds while someone looks at the page.
const pageScript = '''
(() => {
  const page = document.getElementById('page');
  let mark = null, busy = false;
  const look = async () => {
    if (busy || document.hidden) return;
    busy = true;
    try {
      const answer = await fetch(location.pathname, {
        headers: mark ? {'If-None-Match': mark} : {}, cache: 'no-store',
        // One that hangs must not stop the others.
        signal: AbortSignal.timeout(10000),
      });
      if (answer.status === 404) return location.reload();
      if (answer.status === 200) {
        const first = mark === null;
        mark = answer.headers.get('ETag');
        const next = new DOMParser().parseFromString(await answer.text(), 'text/html');
        const there = next.getElementById('page');
        if (!there) return location.reload();
        if (!first || there.innerHTML !== page.innerHTML) {
          page.innerHTML = there.innerHTML;
          document.title = next.title;
          const nav = document.querySelector('nav'), other = next.querySelector('nav');
          if (nav && other) nav.innerHTML = other.innerHTML;
        }
      }
    } catch (_) {
      // The computer is off. What is there stays.
    } finally {
      busy = false;
    }
  };
  setInterval(look, 3000);
  document.addEventListener('visibilitychange', look);
})();
''';

/// The colours are those of the app.
const pageStyle = '''
:root {
  --page: #ffffff; --side: #f1f4f1; --field: #e4e9e4; --line: #dce2dc; --ink: #17201b;
  --quiet: #515e56; --accent: #17694f; --on: #ffffff; --warning: #a33a1e; --selected: #bfe0d0;
}
@media (prefers-color-scheme: dark) {
  :root {
    --page: #141816; --side: #1b211e; --field: #28302c; --line: #2c3530; --ink: #e4eae6;
    --quiet: #a3b1a8; --accent: #74cdab; --on: #08251a; --warning: #f09a7c; --selected: #2f5c4a;
  }
}
* { box-sizing: border-box; }
html { background: var(--page); color: var(--ink); -webkit-text-size-adjust: 100%; }
body {
  margin: 0 auto; max-width: 46rem; overflow-wrap: break-word;
  padding: 1.25rem max(1.25rem, env(safe-area-inset-left)) 4rem;
  font: 1rem/1.6 system-ui, "Segoe UI", Roboto, sans-serif;
}
::selection { background: var(--selected); }
a { color: var(--accent); text-underline-offset: 0.15em; }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; border-radius: 4px; }
h1, h2, h3, h4, h5, h6 { line-height: 1.3; margin: 1.6em 0 0.5em; }
main > :first-child { margin-top: 0; }
h1 { font-size: 1.75rem; } h2 { font-size: 1.4rem; } h3 { font-size: 1.2rem; }
h4, h5, h6 { font-size: 1rem; }
p, ul, ol, pre, blockquote, .table { margin: 0 0 1rem; }
ul, ol { padding-left: 1.6rem; }
li > ul, li > ol { margin: 0; }
li.task { list-style: none; display: grid; grid-template-columns: 1.6rem 1fr; margin-left: -1.6rem; }
li.task > ul, li.task > ol { grid-column: 2; }
li.task input {
  appearance: none; -webkit-appearance: none; width: 1.05rem; height: 1.05rem; margin: 0.28rem 0 0;
  border: 1.5px solid var(--quiet); border-radius: 4px; opacity: 1;
}
li.task input:checked { background: var(--accent); border-color: var(--accent); }
li.task input:checked::after {
  content: ""; display: block; width: 0.3rem; height: 0.6rem; margin: 0.02rem auto 0;
  border: solid var(--on); border-width: 0 2px 2px 0; transform: rotate(45deg);
}
li.done > span { color: var(--quiet); text-decoration: line-through; }
blockquote { margin-left: 0; padding-left: 1rem; border-left: 3px solid var(--line); color: var(--quiet); }
blockquote blockquote { margin: 0; }
code { font: 0.9em/1.5 Consolas, "SF Mono", Menlo, monospace; background: var(--side); border-radius: 4px; padding: 0.1em 0.3em; }
pre { background: var(--side); border-radius: 6px; padding: 0.8rem 1rem; overflow-x: auto; }
pre code { background: none; padding: 0; }
hr { border: 0; border-top: 1px solid var(--line); margin: 1.5rem 0; }
img { display: block; max-width: 100%; height: auto; border-radius: 6px; background: var(--side); }
.table { overflow-x: auto; }
table { border-collapse: collapse; }
th, td { border: 1px solid var(--line); padding: 0.35rem 0.7rem; text-align: left; vertical-align: top; }
th { background: var(--side); }
.center { text-align: center; } .right { text-align: right; }
.tag { color: var(--accent); }
.quiet { color: var(--quiet); font-size: 0.9rem; }
nav { display: flex; flex-wrap: wrap; gap: 0.25rem 1rem; justify-content: space-between; align-items: center; margin-bottom: 1.5rem; }
nav a, .door p a { display: inline-block; padding: 0.6rem 0; }
.notes { list-style: none; padding: 0; }
.notes li { border-top: 1px solid var(--line); }
.notes li:last-child { border-bottom: 1px solid var(--line); }
.notes a { display: block; padding: 0.8rem 0; color: inherit; text-decoration: none; }
.notes a:hover strong { text-decoration: underline; }
.notes span, .notes time { display: block; color: var(--quiet); font-size: 0.9rem; }
.notes span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.door { max-width: 24rem; margin: 12vh auto 0; }
.door label { display: block; font-weight: 600; margin-bottom: 0.3rem; }
.door input {
  width: 100%; font: inherit; font-size: 1.25rem; letter-spacing: 0.06em; text-transform: uppercase;
  color: var(--ink); background: var(--field); border: 0; border-radius: 6px; padding: 0.7rem 0.8rem;
}
.door input::placeholder { color: var(--quiet); }
.door button {
  width: 100%; margin-top: 0.9rem; min-height: 3rem; font: inherit; font-weight: 600; border: 0;
  border-radius: 6px; background: var(--accent); color: var(--on); cursor: pointer;
}
form + .quiet { margin-top: 1rem; }
.wrong { color: var(--warning); margin: 0.6rem 0 0; }
''';
