/// Which changes of which device a version contains: a count for each device.
///
/// Comparing two of them tells whether one version came after the other or
/// whether both were changed apart from each other.
class Clock {
  const Clock(this.counts);

  factory Clock.parse(String text) => Clock({
        if (text.isNotEmpty)
          for (final part in text.split(','))
            part.substring(0, part.indexOf('=')): int.parse(part.substring(part.indexOf('=') + 1)),
      });

  final Map<String, int> counts;

  /// True if everything in [other] is in this one too.
  bool covers(Clock other) =>
      other.counts.entries.every((entry) => (counts[entry.key] ?? 0) >= entry.value);

  Clock join(Clock other) => Clock({
        ...counts,
        for (final MapEntry(:key, :value) in other.counts.entries)
          if (value > (counts[key] ?? 0)) key: value,
      });

  Clock next(String device) => Clock({...counts, device: (counts[device] ?? 0) + 1});

  @override
  bool operator ==(Object other) => other is Clock && covers(other) && other.covers(this);

  @override
  int get hashCode => toString().hashCode;

  @override
  String toString() =>
      (counts.entries.map((e) => '${e.key}=${e.value}').toList()..sort()).join(',');
}

/// Everything about one version of a note except its text.
class NoteVersion {
  const NoteVersion({
    required this.id,
    required this.path,
    required this.hash,
    required this.clock,
    required this.modified,
  });

  factory NoteVersion.fromJson(List<Object?> json) => NoteVersion(
        id: json[0]! as String,
        path: json[1]! as String,
        hash: json[2]! as String,
        clock: Clock.parse(json[3]! as String),
        modified: json[4]! as int,
      );

  /// Stays the same when the note is renamed.
  final String id;
  final String path;

  /// Of the file. Empty if the note was deleted.
  final String hash;
  final Clock clock;

  /// Milliseconds since 1970, for the order in the list.
  final int modified;

  bool get deleted => hash.isEmpty;

  /// Where the note is now, if it was moved into a private folder. It then left no
  /// copy behind, so a device that gets this keeps none in its trash either, and
  /// waits with it until it has the letter.
  ///
  /// Kept in the place of the name, which a deleted note does not need and must not
  /// have any more. Versions before 0.9.0 do not look at it.
  String? get letter => deleted && path.startsWith('>') ? path.substring(1) : null;

  /// True if nothing but the count differs.
  bool sameAs(NoteVersion other) =>
      hash == other.hash && (deleted || path == other.path);

  List<Object?> toJson() => [id, path, hash, clock.toString(), modified];

  NoteVersion change({String? path, String? hash, Clock? clock, int? modified}) => NoteVersion(
        id: id,
        path: path ?? this.path,
        hash: hash ?? this.hash,
        clock: clock ?? this.clock,
        modified: modified ?? this.modified,
      );

  @override
  String toString() => '$id "$path" ${deleted ? 'deleted' : hash.substring(0, 6)} [$clock]';
}
