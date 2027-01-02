/// What the screens know about the notes that other people may read. Simple values, as
/// it also travels from the computer to a phone.
class Sharing {
  const Sharing({this.people = const [], this.links = const [], this.note, this.problem});

  factory Sharing.fromJson(Map<String, Object?> json) => Sharing(
        people: [for (final p in json['people']! as List) Person.fromJson((p as Map).cast())],
        links: [
          for (final l in json['links']! as List)
            (address: (l as Map)['at']! as String, isLocal: l['local'] == true),
        ],
        note: json['note'] as String?,
        problem: json['problem'] as String?,
      );

  final List<Person> people;

  /// Where the page is: through Tailscale, and in the network at home.
  final List<({String address, bool isLocal})> links;

  /// The note that was asked about, as it is called in [Person.notes].
  final String? note;

  /// Why nobody can reach the page.
  final String? problem;

  Map<String, Object?> toJson() => {
        'people': [for (final p in people) p.toJson()],
        'links': [for (final l in links) {'at': l.address, 'local': l.isLocal}],
        'note': note,
        'problem': problem,
      };
}

/// Someone who may read some notes in a browser. Never one of the owner's devices.
class Person {
  const Person({
    required this.id,
    required this.name,
    this.notes = const [],
    this.code,
    this.codeEnds,
    this.browsers = 0,
    this.seen,
  });

  factory Person.fromJson(Map<String, Object?> json) => Person(
        id: json['id']! as String,
        name: json['name']! as String,
        notes: [
          for (final n in json['notes']! as List)
            (id: (n as Map)['id']! as String, title: n['title']! as String),
        ],
        code: json['code'] as String?,
        codeEnds: _time(json['ends']),
        browsers: json['browsers']! as int,
        seen: _time(json['seen']),
      );

  final String id;
  final String name;
  final List<({String id, String title})> notes;

  /// What they type once, as long as nobody did.
  final String? code;
  final DateTime? codeEnds;

  /// How many browsers they opened it in.
  final int browsers;
  final DateTime? seen;

  static DateTime? _time(Object? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'notes': [for (final n in notes) {'id': n.id, 'title': n.title}],
        'code': code,
        'ends': codeEnds?.millisecondsSinceEpoch,
        'browsers': browsers,
        'seen': seen?.millisecondsSinceEpoch,
      };
}

/// What the owner does with people and notes.
enum ShareStep {
  /// Changes nothing.
  look,

  /// Adds a person, and lets them read the note if there is one.
  add,
  allow,
  deny,
  remove,

  /// Makes a new code, for another browser.
  code,
}
