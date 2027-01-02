import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/share/note_page.dart';

/// The page that others see.
void main() {
  String html(String text) => noteHtml(text,
      noteAddress: (name) => name == 'Plan' ? '/n/abc' : null,
      pictureAddress: (name) => '/p/${name.path}');

  void same(String text, String expected) =>
      expect(html(text).replaceAll('\n', ''), expected, reason: text);

  test('shows what the editor shows', () {
    same('# Title\ntext **bold** and *it*', '<h1>Title</h1><p>text <strong>bold</strong> and <em>it</em></p>');
    same('one\ntwo\n\nthree', '<p>one<br>two</p><p>three</p>');
    same('~~old~~ `a*b*`', '<p><del>old</del> <code>a*b*</code></p>');
    same('***both***', '<p><strong><em>both</em></strong></p>');
    same('- a\n- b', '<ul><li>a</li><li>b</li></ul>');
    same('- a\n  - b\n- c', '<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>');
    same('3. a\n4. b', '<ol start="3"><li>a</li><li>b</li></ol>');
    same('---', '<hr>');
    same('```dart\n**x** <b>\n```\nafter', '<pre><code>**x** &lt;b&gt;</code></pre><p>after</p>');
    same('```\nopen', '<pre><code>open</code></pre>');
    same('> a\n> b\n>> c', '<blockquote>a<br>b<blockquote>c</blockquote></blockquote>');
    same('#tag here', '<p><span class="tag">#tag</span> here</p>');
    expect(html('- [x] done\n- [ ] open'), allOf(contains('checked'), contains('Not done')));
  });

  test('draws tables with their columns', () {
    final page = html('| a | b |\n|:-:|--:|\n| 1 | **2** |\n| 3 |');
    expect(page, contains('<th class="center">a</th><th class="right">b</th>'));
    expect(page, contains('<td class="right"><strong>2</strong></td>'));
    expect('<td'.allMatches(page), hasLength(4));
  });

  test('links lead only to web pages and to notes that are shared too', () {
    same('[x](https://a.b/c)', '<p><a href="https:&#47;&#47;a.b&#47;c" rel="noopener noreferrer">x</a></p>');
    for (final bad in ['javascript:alert', 'data:text/html,x', 'file:///c:/x', 'JaVaScript:x']) {
      same('[x]($bad)', '<p>x</p>');
    }
    same('[[Plan|my plan]]', '<p><a href="&#47;n&#47;abc" rel="noopener noreferrer">my plan</a></p>');
    same('[[Secret]] x', '<p>Secret x</p>');
    same('[y](Plan.md)', '<p><a href="&#47;n&#47;abc" rel="noopener noreferrer">y</a></p>');
    expect(html('see https://a.b. Yes'), contains('</a>. Yes'));
    expect(html('[a **b** c](https://a.b) d'),
        contains('>a <strong>b</strong> c</a> d'));
    expect('<a '.allMatches(html('[a](https://a.b)[c](https://d.e)')), hasLength(2));
  });

  test('pictures have their size', () {
    final name = 'Pictures/${'0123456789abcdef' * 2}-40x30.png';
    expect(html('![Picture]($name)'), contains('width="40" height="30"'));
    expect(html('![x](https://evil.example/a.png)'), isNot(contains('<img')));
  });

  test('nothing in a note gets out as HTML', () {
    final parts = [
      '<script>alert(1)</script>', '"><img src=x onerror=alert(1)>', "' onclick='x", '&lt;b&gt;',
      '**', '*', '_', '~~', '`', '```', '\n', '\n', '- ', '> ', '# ', '| ', '|---|---|\n', '[', '](', ')',
      '[[', ']]', '|', ' ', 'https://a.b/"<x>', 'javascript:alert(1)', '#tag"<', r'\', '- [x] ', '  ', '1. ',
      'Plan', 'word',
    ];
    final allowed = RegExp(r'^(?:/?(?:p|h[1-6]|ul|ol|li|strong|em|del|code|pre|blockquote|a|span|'
        r'table|thead|tbody|tr|th|td|div)|br|hr|'
        r'ol start="\d+"|li class="task(?: done)?"|span class="tag"|div class="table"|'
        r't[hd] class="(?:center|right)"|'
        r'input type="checkbox" disabled(?: checked)? aria-label="(?:Done|Not done)"|'
        r'a href="(?:https?:|mailto:|&#47;n&#47;abc)[^"<>]*" rel="noopener noreferrer")$');
    final random = Random(4);
    final single = {'br', 'hr', 'input', 'img'};
    for (var round = 0; round < 20000; round++) {
      final text =
          [for (var i = random.nextInt(14); i >= 0; i--) parts[random.nextInt(parts.length)]].join();
      final page = html(text);
      final open = <String>[];
      for (final tag in RegExp('<([^>]*)>').allMatches(page)) {
        expect(allowed.hasMatch(tag[1]!), isTrue, reason: '${tag[0]} from $text');
        final name = tag[1]!.split(' ').first;
        if (name.startsWith('/')) {
          expect(open.isEmpty ? null : open.removeLast(), name.substring(1), reason: '$text\n$page');
        } else if (!single.contains(name)) {
          open.add(name);
        }
      }
      expect(open, isEmpty, reason: '$text\n$page');
    }
  });

  test('a large note takes little time', () {
    final text = '## Part\n\nSome **bold** words, a [link](https://a.b) and `code`.\n- one\n- two\n\n' * 1250;
    html(text);
    final watch = Stopwatch()..start();
    html(text);
    // ignore: avoid_print
    print('${text.length ~/ 1000} KB in ${watch.elapsedMilliseconds} ms');
    expect(watch.elapsedMilliseconds, lessThan(300));
  });

  test('the code page repeats nothing unescaped', () {
    final page = codePage(code: '"><script>', wrong: '<b>');
    expect(page, isNot(contains('"><script>')));
    expect(page, isNot(contains('<b>')));
  });
}
