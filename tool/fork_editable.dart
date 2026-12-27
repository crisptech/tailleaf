// Regenerates the two files in lib/editor/flutter/ from the Flutter SDK.
//
//   dart run tool/fork_editable.dart C:\src\flutter
//
// Flutter creates its text layout engine privately, so using ParagraphPainter
// takes a copy of the two classes around it. Everything else about editing
// (keyboard, selection, clipboard, accessibility) stays Flutter's own code.
// Run this again after a Flutter upgrade. Every replacement must match exactly
// as often as stated, so a change in Flutter stops the script, not the app.
import 'dart:io';

void main(List<String> args) {
  final src = '${args.single}/packages/flutter/lib/src';
  final version =
      File('${args.single}/bin/cache/flutter.version.json').existsSync()
          ? RegExp(r'"frameworkVersion":\s*"([^"]+)"')
              .firstMatch(File('${args.single}/bin/cache/flutter.version.json')
                  .readAsStringSync())!
              .group(1)!
          : 'unknown';
  const out = 'lib/editor/flutter';
  Directory(out).createSync(recursive: true);

  final render = _Source('$src/rendering/editable.dart')
    ..removeClass('TextSelectionPoint')
    ..removeClass('RenderEditablePainter')
    ..swap('class VerticalCaretMovementRun implements Iterator<TextPosition> {',
        'class ParagraphCaretRun implements VerticalCaretMovementRun {')
    ..swap('  VerticalCaretMovementRun._(\n', '  ParagraphCaretRun._(\n')
    ..swap('return VerticalCaretMovementRun._(', 'return ParagraphCaretRun._(')
    ..swap('class RenderEditable extends RenderBox',
        'class ParagraphRenderEditable extends RenderBox')
    ..swap('    implements TextLayoutMetrics {',
        '    implements TextLayoutMetrics, RenderEditable {')
    ..swap('  RenderEditable({\n', '  ParagraphRenderEditable({\n')
    ..swap('_textPainter = TextPainter(', '_textPainter = ParagraphPainter(')
    ..swap('final TextPainter _textPainter;', 'final ParagraphPainter _textPainter;')
    ..swap('  TextPainter? _textIntrinsicsCache;\n  TextPainter get',
        '  ParagraphPainter? _textIntrinsicsCache;\n  ParagraphPainter get')
    ..swap('_textIntrinsicsCache ??= TextPainter()',
        '_textIntrinsicsCache ??= ParagraphPainter()')
    ..swap(
        '    _textPainter.paint(context.canvas, effectiveOffset);',
        '    _textPainter.paintBetween(\n'
            '      context.canvas,\n'
            '      effectiveOffset,\n'
            '      -_paintOffset.dy,\n'
            '      size.height - _paintOffset.dy,\n'
            '    );')
    // Code boxes and quote bars go behind the selection, which is this child.
    ..swap(
        '    if (backgroundChild != null) {\n      context.paintChild(',
        '    _textPainter.paintBehind(\n'
            '      context.canvas,\n'
            '      effectiveOffset,\n'
            '      -_paintOffset.dy,\n'
            '      size.height - _paintOffset.dy,\n'
            '    );\n'
            '    if (backgroundChild != null) {\n      context.paintChild(')
    ..swap('final TextPainter textPainter = renderEditable._textPainter;',
        'final ParagraphPainter textPainter = renderEditable._textPainter;')
    ..swap(
        '        .getBoxesForSelection(\n'
            '          TextSelection(baseOffset: range.start, extentOffset: range.end),\n',
        '        .getBoxesBetween(\n'
            '          TextSelection(baseOffset: range.start, extentOffset: range.end),\n'
            '          -renderEditable._paintOffset.dy,\n'
            '          renderEditable.size.height - renderEditable._paintOffset.dy,\n')
    ..swapPattern(
        RegExp(r'void paint\(Canvas canvas, Size size, RenderEditable renderEditable\)'),
        'void paint(Canvas canvas, Size size, covariant ParagraphRenderEditable renderEditable)',
        atLeast: 2)
    ..swap('final RenderEditable? parent = this.parent;',
        'final ParagraphRenderEditable? parent = this.parent;')
    // Private members are only reachable on the class in this file.
    ..swapPattern(RegExp(r'final RenderEditable _editable;'),
        'final ParagraphRenderEditable _editable;')
    ..swapPattern(RegExp(r'RenderEditable\? get parent => super\.parent as RenderEditable\?'),
        'ParagraphRenderEditable? get parent => super.parent as ParagraphRenderEditable?');
  render.write('$out/paragraph_render_editable.dart', version, '''
import 'dart:math' as math;
import 'dart:ui' as ui show BoxHeightStyle, BoxWidthStyle, LineMetrics, SemanticsInputType, TextBox;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../paragraph_painter.dart';
''');

  final state = _Source('$src/widgets/editable_text.dart')
    ..removeStatement('typedef SelectionChangedCallback')
    ..removeStatement('typedef AppPrivateCommandCallback')
    ..removeStatement('typedef EditableTextContextMenuBuilder')
    ..removeStatement('const List<String> kDefaultContentInsertionMimeTypes')
    ..removeClass('TextEditingController')
    ..removeClass('ToolbarOptions')
    ..removeClass('ContentInsertionConfiguration')
    ..removeClass('EditableText')
    ..swap('    implements AutofillClient {',
        '    implements AutofillClient, EditableTextState {')
    ..swapPattern(RegExp(r'\bEditableTextState\b(?! \{)'), 'ParagraphEditableTextState',
        atLeast: 5)
    ..swap('return RenderEditable(', 'return ParagraphRenderEditable(')
    ..swapPattern(RegExp(r'widget\._userSelectionEnabled'),
        '(widget.enableInteractiveSelection && (!widget.readOnly || !widget.obscureText))');
  state.write('$out/paragraph_editable_text.dart', version, '''
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui hide TextStyle;

import 'package:characters/characters.dart' show CharacterRange, StringCharacters;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'paragraph_render_editable.dart';

const double kMinInteractiveDimension = 48.0;
''');
}

class _Source {
  _Source(this.path)
      : text = File(path).readAsStringSync().replaceAll('\r\n', '\n') {
    // The documentation lives in Flutter; repeating it here only hides the code.
    text = text.replaceAll(RegExp(r'^[ \t]*///.*\n', multiLine: true), '');
    final header = RegExp(r'^(//.*\n)+').firstMatch(text)!;
    license = header.group(0)!;
    final directives =
        RegExp(r"^(import|export)[^;]*;\n", multiLine: true).allMatches(text);
    text = text.substring(directives.last.end);
  }

  final String path;
  String text;
  late final String license;

  Never _fail(String what) => throw StateError('$path: $what');

  void swap(String from, String to) {
    final count = from.allMatches(text).length;
    if (count != 1) _fail('expected once, found $count times: $from');
    text = text.replaceFirst(from, to);
  }

  void swapPattern(RegExp from, String to, {int atLeast = 1}) {
    final count = from.allMatches(text).length;
    if (count < atLeast) _fail('expected $atLeast or more, found $count: $from');
    text = text.replaceAll(from, to);
  }

  void removeClass(String name) =>
      _remove(RegExp('^(?:@.*\\n)*(?:abstract )?class $name\\b[^]*?^}\\n', multiLine: true), name);

  void removeStatement(String start) => _remove(
      RegExp('^(?:@.*\\n)*${RegExp.escape(start)}\\b[^;]*;\\n', multiLine: true), start);

  void _remove(RegExp pattern, String name) {
    if (pattern.allMatches(text).length != 1) _fail('cannot remove $name');
    text = text.replaceFirst(pattern, '');
  }

  void write(String to, String version, String imports) {
    File(to).writeAsStringSync('$license\n'
        '// Generated by tool/fork_editable.dart from Flutter $version. Do not edit.\n'
        '// ignore_for_file: type=lint, deprecated_member_use, unused_element, unused_import, unnecessary_import\n\n'
        '$imports\n${text.trim()}\n');
    stdout.writeln('$to: ${text.split('\n').length} lines');
  }
}
