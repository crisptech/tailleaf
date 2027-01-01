import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_lines.dart';
import 'package:tailleaf/editor/suggestions.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/note_links.dart';

import 'note_lines_test.dart' show Hands;
import 'table_test.dart' show at, show;

/// What a person sees of a line, with the links and tags in it.
String seen(String line) {
  final out = StringBuffer();
  for (final run in parseLine(line).runs) {
    if (run.has(Mark.marker)) continue;
    final text = line.substring(run.start, run.end);
    out.write(run.has(Mark.link) ? '<$text>' : run.has(Mark.tag) ? '{$text}' : text);
  }
  return '$out';
}

(LinkKind, String)? leads(String text, String at) {
  final link = NoteLines.of(text).linkAt(text.indexOf(at));
  return link == null ? null : (link.kind, link.address);
}

void main() {
  test('links to notes', () {
    const all = {
      'see [[A note]] there': 'see <A note> there',
      '[[a_b *c* `d`]]': '<a_b *c* `d`>',
      '[[file|The title]]': '<The title>',
      r'[[file\|The title]]': '<The title>',
      r'[[file|a\|b]]': '<a><|b>',
      '**[[a]]** [[b]]': '<a> <b>',
      '[[[a]]]': '[<a>]',
      '[[]] [[ ]] [[|a]] [[a|]]': '[[]] [[ ]] [[|a]] [[a|]]',
      '[[a]b]]': '[[a]b]]',
      '[[a': '[[a',
      r'\[[a]]': '[[a]]',
      '`[[a]]`': '[[a]]',
      '[x](y.md)': '<x>',
      '[[a]] [b](c)': '<a> <b>',
    };
    for (final MapEntry(key: line, value: shown) in all.entries) {
      expect(seen(line), shown, reason: line);
    }
    expect(leads('a [[ My file |x]]', 'x'), (LinkKind.note, 'My file'));
    expect(leads(r'a [[My file\|x]]', 'x'), (LinkKind.note, 'My file'));
    expect(leads('a [[My file]]', 'file'), (LinkKind.note, 'My file'));
    expect(leads('[x](My%20file.md)', 'x'), (LinkKind.note, 'My file'));
    expect(leads('[x](https://a.example/b.md)', 'x'), (LinkKind.web, 'https://a.example/b.md'));
  });

  test('tags', () {
    const all = {
      '#a': '{#a}',
      'b #a-b/c_d, e': 'b {#a-b/c_d}, e',
      '#Käse #日本 (#x)': '{#Käse} {#日本} ({#x})',
      '#1 #12 #1a': '#1 #12 {#1a}',
      '# a #b': 'a {#b}',
      'a#b ##c #- #': 'a#b ##c #- #',
      '#a- #b/.': '{#a}- {#b}/.',
      '**#a** *b #c*': '{#a} b {#c}',
      '`#a` https://x.y/#a': '#a <https://x.y/#a>',
      r'\#a': '#a',
      '[#a](b)': '<#a>',
      '“#a”': '“#a”',
    };
    for (final MapEntry(key: line, value: shown) in all.entries) {
      expect(seen(line), shown, reason: line);
    }
    expect(leads('a #b_c d', 'b_'), (LinkKind.tag, 'b_c'));
  });

  test('a line of 100 KB with brackets and hashes that lead nowhere is quick', () {
    for (final piece in ['[', '[[', '[[a ', '[[a|', '#', '#1 ', ' #', '[[a]', '[[a|b] ']) {
      final line = piece * (100000 ~/ piece.length);
      final watch = Stopwatch()..start();
      parseLine(line);
      mentionsIn(line);
      expect(watch.elapsedMilliseconds, lessThan(400), reason: '"$piece"');
    }
  });

  test('what a note links to, and its tags', () {
    final found = mentionsIn('# Head #One\n[[B]] and [[c d|x]], #one #two\n'
        '```\n[[no]] #no\n```\n~~~\n[[no]]\n~~~\n`#no`\n'
        '| a |\n|---|\n| [[t\\|u]] #three |\n[x](dir/E%20f.md) [y](http://z/q.md)');
    expect(found.links, {'b', 'c d', 't', 'dir/e f'});
    expect(found.tags, {'one': 'One', 'two': 'two', 'three': 'three'});
  });

  group('which note is meant', () {
    Named note(String path, [String? title]) =>
        (path: path, title: title ?? path.split('/').last.replaceAll('.md', ''));

    test('by file, then by title', () {
      final notes = [
        note('b/Plan.md'), note('a/Plan.md'), note('Trip.md', 'Plan'), //
        note('Ärger.md', 'Was: neu?'), note('C# notes.md'), note('deep/x/One.md', 'First'),
      ];
      String? find(String name) => noteCalled(name, notes)?.path;
      expect(find('plan'), 'a/Plan.md');
      expect(find('B/plan'), 'b/Plan.md');
      expect(find('Plan.md'), 'a/Plan.md');
      expect(find('first'), 'deep/x/One.md');
      expect(find('x/one'), 'deep/x/One.md');
      expect(find('äRGER'), 'Ärger.md');
      expect(find('was: NEU?'), 'Ärger.md');
      expect(find('c# notes'), 'C# notes.md');
      expect(find('Trip#Day 2'), 'Trip.md');
      expect(find('nothing'), isNull);
      expect(find(''), isNull);
      expect(find('#a'), isNull);
    });

    test('a title that a file cannot have', () {
      expect(noteCalled('a: b?', [note('a b.md', 'New title')])?.path, 'a b.md');
    });

    test('the link that is written leads back to the note', () {
      final notes = [
        note('b/Plan.md'), note('Plan.md'), note('Old.md', 'New | [x] title'), //
        note('draft [1] (a).md'), note('100% #1.md'), note('a/b [c].md'), note('Plan 2.md', 'Plan'),
      ];
      for (final one in notes) {
        for (final inTable in [false, true]) {
          final markdown = linkTo(one, notes, inTable: inTable);
          final link = NoteLines.of(markdown).linkAt(3)!;
          expect(link.kind, LinkKind.note, reason: markdown);
          expect(noteCalled(link.address, notes)?.path, one.path, reason: markdown);
          expect(mentionsIn(markdown).links, {keyOf(link.address)}, reason: markdown);
        }
      }
      expect(linkTo(notes[0], notes), '[[b/Plan|Plan]]');
      expect(linkTo(notes[1], notes), '[[Plan]]');
      expect(linkTo(notes[2], notes), '[[Old|New x title]]');
      expect(linkToNew(' a]b '), '[[a b]]');
      expect(linkToNew('|'), isNull);
    });
  });

  test('the note list shows links without their brackets', () {
    expect(plainLine('- see [[a_b|The title]] and [[c d]]'), 'see The title and c d');
    expect(plainLine(r'| [[a\|b c]] | #d |'), 'b c · #d');
    expect(plainLine('[[]] [[a'), '[[]] [[a');
  });

  group('editing what a link shows keeps where it leads', () {
    void check(String name, Map<String, String> cases, void Function(Hands hands) does) =>
        test(name, () {
          for (final MapEntry(key: before, value: after) in cases.entries) {
            final hands = Hands(at(before));
            does(hands);
            expect(show(hands.editor.value), after, reason: before);
          }
        });

    check('typing', {
      '[[a^b]]': '[[ab|aX^b]]',
      '[[f|a^b]]': '[[f|aX^b]]',
      '[[ab]]^': '[[ab]]X^',
      '^[[ab]]': 'X^[[ab]]',
      '[[a^b^c]]': '[[abc|aX^c]]',
      '|h|\n|-|\n|[[a^b]]|': '|h|\n|-|\n|[[ab\\|aX^b]]|',
    }, (hands) => hands.type('X'));

    check('backspace', {
      'x [[abc]]^': 'x [[abc|ab^]]'.replaceAll('^]]', ']]^'),
      '[[a]]^ b': '^ b',
      'u^v [[abc]] [[d^ef]]': 'u^[[def|ef]]',
      '^[[abc]]^': '^',
    }, (hands) => hands.backspace());

    check('a line break', {
      '[[a^b]]': '[[ab|a]]\n[[ab|^b]]'.replaceAll('[[ab|^b', '^[[ab|b'),
    }, (hands) => hands.type('\n'));

    check('brackets end the link', {
      '[[a^b]]': 'a]^b',
      '[[f|a^b]]': 'a]^b',
    }, (hands) => hands.type(']'));

    check('bold takes the whole link', {
      'x [[a^b]]': 'x **[[a^b]]**',
      '^x [[a^b]]': '^**x [[a^b]]**',
    }, (hands) => hands.editor.toggleMark(Mark.bold));
  });

  test('marks next to an address leave its letters alone', () {
    final hands = Hands(at('^a ^_[b](c_d)_'));
    hands.type('e');
    expect(hands.editor.text, contains('(c_d)'));
  });

  group('what is being typed', () {
    Asked? asked(String marked) {
      final value = at(marked);
      return askedAt(NoteLines.of(value.text), value.selection.extentOffset);
    }

    test('links', () {
      expect(asked('a [[^'), (kind: LinkKind.note, start: 2, end: 4, query: ''));
      expect(asked('a [[b c^ d'), (kind: LinkKind.note, start: 2, end: 7, query: 'b c'));
      expect(asked('[[b^]] c'), (kind: LinkKind.note, start: 0, end: 5, query: 'b'));
      expect(asked('[[b^c]] d'), (kind: LinkKind.note, start: 0, end: 6, query: 'b'));
      for (final no in [
        'a [^', '[[a]]^', '[[a|b^', r'\[[a^', '`[[a^`', '```\n[[a^', '[[a\nb^', '[a [b^', //
      ]) {
        expect(asked(no), isNull, reason: no);
      }
    });

    test('tags', () {
      expect(asked('a #bc^'), (kind: LinkKind.tag, start: 2, end: 5, query: 'bc'));
      expect(asked('| #b^ |'), (kind: LinkKind.tag, start: 2, end: 4, query: 'b'));
      for (final no in ['#^', '#1^', '#a^b', 'a#b^', '`#a^`', '# a^', '#a ^', '```\n#a^']) {
        expect(asked(no), isNull, reason: no);
      }
    });
  });

  test('the button begins a link, also around a chosen word', () {
    MarkdownController start(String marked) => MarkdownController()
      ..value = at(marked)
      ..startLink();
    expect(show(start('a ^').value), 'a [[^');
    expect(show(start('a ^b^ c').value), 'a [[b^ c');
    expect(show(start('a ^**b**^ c').value), 'a **b**[[^ c');
    expect(show(start('```\na^\n```').value), '```\na^\n```');
    final editor = start('a ^b^ c');
    expect(editor.wasTyped, isTrue);
    final asked = askedAt(editor.lines, editor.selection.extentOffset)!;
    editor.complete(asked.start, asked.end, '[[B|b]]');
    expect(editor.value.text, 'a [[B|b]] c');
    expect(editor.selection, const TextSelection.collapsed(offset: 9));
  });
}
