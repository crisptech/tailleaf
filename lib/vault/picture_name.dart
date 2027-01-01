import 'dart:math';

/// The name of a stored picture, which says all that is needed before it is there.
///
/// A picture never changes: its name is made from its content, so another picture
/// has another name. The size keeps the text from jumping while it loads.
class PictureName {
  const PictureName._(this.path, this.hash, this.width, this.height);

  /// Relative to the notes folder, as it stands in a note.
  final String path;

  /// The first half of the SHA-256 of the file, in hexadecimal digits.
  final String hash;

  /// In pixels.
  final int width;
  final int height;

  static const folder = 'Pictures';

  /// Of the longer side.
  static const largestSide = 8192;

  static final _name =
      RegExp('$folder/([0-9a-f]{32})-([1-9][0-9]{0,3})x([1-9][0-9]{0,3})\\.(?:jpg|png)');

  /// Null if [path] is anything else, such as a picture that another program put
  /// into a note, or a name that leads out of the folder.
  static PictureName? parse(String path) {
    final match = _name.matchAsPrefix(path);
    if (match == null || match.end != path.length) return null;
    return _of(match);
  }

  static PictureName? _of(Match match) {
    final width = int.parse(match[2]!), height = int.parse(match[3]!);
    if (max(width, height) > largestSide) return null;
    return PictureName._(match[0]!, match[1]!, width, height);
  }

  /// [type] is `jpg` or `png`.
  static PictureName? make(String sha256, int width, int height, String type) =>
      parse('$folder/${sha256.substring(0, 32)}-${width}x$height.$type');

  /// Every picture that [text] mentions, wherever it stands.
  static Set<String> all(String text) => {
        if (text.contains('$folder/'))
          for (final match in _name.allMatches(text)) ?_of(match)?.path,
      };

  static final _alone = RegExp(' {0,3}!\\[[^\\]]*\\]\\((${_name.pattern})\\)[ \\t]*\$');

  /// The picture that fills a whole [line] of a note.
  static PictureName? alone(String line) {
    final match = _alone.matchAsPrefix(line);
    return match == null ? null : parse(match[1]!);
  }

  /// The line of a note that shows this picture. Programs that cannot show it say
  /// at least that there is one.
  String get markdown => '![Picture]($path)';

  @override
  bool operator ==(Object other) => other is PictureName && other.path == path;

  @override
  int get hashCode => path.hashCode;

  @override
  String toString() => path;
}
