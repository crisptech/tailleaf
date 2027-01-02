import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../sync/pairing_code.dart';
import '../sync/sync_book.dart';
import '../sync/wire.dart' show randomBytes;
import '../vault/note_file.dart' show describe;
import '../vault/note_index.dart' show NoteSummary;
import '../vault/note_links.dart' show noteCalled;
import '../vault/picture_name.dart';
import '../vault/vault.dart';
import 'note_page.dart';

/// A place where others can reach the page.
typedef Door = ({InternetAddress address, bool Function(InternetAddress from) lets});

/// Shows people in a browser the notes that the owner picked for them, and nothing else.
///
/// It can only read. The one thing it takes is a code, for which a browser gets a key of
/// its own. Whatever is not theirs looks the same as what does not exist.
class ShareServer {
  ShareServer(this.vault, this.book, {this.ports = usualPorts, this.onUsed});

  final Vault vault;
  final SyncBook book;

  /// The first of these that is free, but the one of the last time if possible: links
  /// that were sent have it in them.
  final List<int> ports;

  /// Somebody opened the page with a code.
  final void Function()? onUsed;

  /// Far from each other, as Windows sets blocks of them aside.
  static const usualPorts = [47880, 18880, 25770, 39570];

  /// More than any family has open. Others wait outside, so the app stays quick.
  static const mostConnections = 100;

  static const _keep = Duration(days: 365);
  static const _codeLength = 8;

  final _open = <InternetAddress, ({ServerSocket socket, HttpServer server})>{};
  final _wrong = <({String from, DateTime at})>[];
  String? problem;

  /// Where the page is.
  Map<InternetAddress, int> get places =>
      {for (final entry in _open.entries) entry.key: entry.value.socket.port};

  /// Opens at [doors], and closes everywhere else.
  Future<void> openAt(List<Door> doors) async {
    final wanted = {for (final door in doors) door.address: door};
    for (final address in [..._open.keys]) {
      if (wanted.containsKey(address)) continue;
      final (:socket, :server) = _open.remove(address)!;
      // The server does not close a socket that it was given.
      await socket.close();
      await server.close(force: true);
    }
    if (doors.isEmpty) problem = null;
    for (final door in wanted.values) {
      if (_open.containsKey(door.address)) continue;
      final opened = await _bind(door);
      if (opened == null) {
        problem = 'Other programs use the ports that shared notes need.';
        continue;
      }
      problem = null;
      _open[door.address] = opened;
    }
  }

  Future<({ServerSocket socket, HttpServer server})?> _bind(Door door) async {
    final last = book.gate;
    for (final port in {if (ports.contains(last)) last!, ...ports}) {
      final ServerSocket socket;
      try {
        socket = await ServerSocket.bind(door.address, port);
      } on SocketException {
        continue;
      }
      if (last != port) book.gate = port;
      late final HttpServer server;
      server = HttpServer.listenOn(_Gate(
          socket,
          (from) => door.lets(from) && server.connectionsInfo().total < mostConnections));
      server
        ..idleTimeout = const Duration(seconds: 15)
        ..autoCompress = true
        ..defaultResponseHeaders.clear()
        ..listen(_serve, onError: (_) {});
      return (socket: socket, server: server);
    }
    return null;
  }

  Future<void> close() => openAt(const []);

  // ------------------------------------------------------------------ answers

  static final _noteAt = RegExp(r'^/n/([0-9a-f]{16})$');
  static final _pictureAt = RegExp(r'^/p/([0-9a-f]{16})/([0-9a-f]{32}-\d{1,4}x\d{1,4}\.(?:jpg|png))$');
  static final _linkAt = RegExp(r'^/open/([0-9A-Za-z-]{8,12})$');

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      // No answer may be given to a question that hangs for ever.
      await _answer(request, response).timeout(const Duration(seconds: 20));
    } catch (_) {
      try {
        response.statusCode = HttpStatus.serviceUnavailable;
      } catch (_) {
        // It is on its way already.
      }
    }
    try {
      await response.close();
    } catch (_) {
      // Whoever asked has gone.
    }
  }

  Future<void> _answer(HttpRequest request, HttpResponse response) async {
    response.headers
      ..set('Content-Security-Policy',
          "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self'; "
          "connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('Cross-Origin-Resource-Policy', 'same-origin')
      ..set('Cache-Control', 'no-store');
    final path = request.uri.path;
    if (request.method == 'POST' && path == '/open') return _enter(request, response);
    if (request.method != 'GET') return _nothing(response);
    switch (path) {
      case '/page.css':
        return _file(request, response, pageStyle, 'css');
      case '/page.js':
        return _file(request, response, pageScript, 'javascript');
    }
    final person = _personOf(request);
    if (path == '/') return person == null ? _html(response, codePage()) : _list(request, person);
    if (_linkAt.firstMatch(path) case final match?) {
      final code = PairingCode.clean(match[1]!);
      // The link still works as a bookmark once its code is used up.
      if (person != null && book.ownerOfCode(code, DateTime.now()) == null) {
        return _to(response, '/');
      }
      return _html(response, codePage(code: PairingCode.group(code)));
    }
    if (person == null) return _nothing(response);
    if (_noteAt.firstMatch(path) case final match?) return _note(request, person, match[1]!);
    if (_pictureAt.firstMatch(path) case final match?) {
      return _picture(request, person, match[1]!, match[2]!);
    }
    return _nothing(response);
  }

  void _html(HttpResponse response, String page, {int status = HttpStatus.ok}) => response
    ..statusCode = status
    ..headers.contentType = ContentType.html
    ..write(page);

  void _nothing(HttpResponse response) =>
      _html(response, nothingPage, status: HttpStatus.notFound);

  void _to(HttpResponse response, String path) => response
    ..statusCode = HttpStatus.seeOther
    ..headers.set('Location', path);

  /// True if the browser has the version called [mark] already, and was told so.
  bool _hasIt(HttpRequest request, String mark) {
    final quoted = '"$mark"', response = request.response;
    response.headers
      ..set('ETag', quoted)
      ..set('Cache-Control', 'private, no-cache');
    if (request.headers.value('if-none-match')?.contains(quoted) != true) return false;
    response.statusCode = HttpStatus.notModified;
    return true;
  }

  static String _markOf(Iterable<Object?> parts) =>
      base64Url.encode(sha256.convert(utf8.encode(parts.join('\n'))).bytes.sublist(0, 15));

  static final _marks = <String, String>{};

  void _file(HttpRequest request, HttpResponse response, String text, String type) {
    if (_hasIt(request, _marks[type] ??= _markOf([text]))) return;
    response
      ..headers.contentType = ContentType('text', type, charset: 'utf-8')
      ..write(text);
  }

  // ------------------------------------------------------------------- people

  static final _cookie = RegExp(r'(?:^|;\s*)tailleaf=([\w-]{43})(?:;|$)');

  static String _hash(String key) => sha256.convert(utf8.encode(key)).toString();

  String? _personOf(HttpRequest request) {
    final key = _cookie.firstMatch(request.headers[HttpHeaders.cookieHeader]?.join('; ') ?? '');
    return key == null ? null : book.ownerOfBrowser(_hash(key[1]!), DateTime.now());
  }

  Future<void> _enter(HttpRequest request, HttpResponse response) async {
    final from = request.connectionInfo?.remoteAddress.address ?? '';
    final body = BytesBuilder(copy: false);
    await for (final part in request.timeout(const Duration(seconds: 5))) {
      body.add(part);
      if (body.length > 1000) return _nothing(response);
    }
    String code;
    try {
      code = PairingCode.clean(
          Uri.splitQueryString(latin1.decode(body.takeBytes()))['code'] ?? '');
    } on FormatException {
      code = '';
    } on ArgumentError {
      code = '';
    }
    final now = DateTime.now();
    _wrong.removeWhere((w) => now.difference(w.at) > const Duration(hours: 1));
    bool lately(({String from, DateTime at}) w) =>
        w.from == from && now.difference(w.at) < const Duration(minutes: 1);
    if (_wrong.length >= 100 || _wrong.where(lately).length >= 10) {
      return _html(response, codePage(wrong: 'Too many wrong codes. Try again later.'),
          status: HttpStatus.tooManyRequests);
    }
    final person = code.length == _codeLength ? book.ownerOfCode(code, now) : null;
    if (person == null) {
      _wrong.add((from: from, at: now));
      return _html(
          response,
          codePage(
              wrong: 'This code is not right, or it was used already. Ask for a new one.'),
          status: HttpStatus.forbidden);
    }
    final key = base64Url.encode(randomBytes(32)).replaceAll('=', '');
    book.useCode(person, _hash(key), now);
    onUsed?.call();
    response.headers.add('Set-Cookie',
        'tailleaf=$key; Path=/; Max-Age=${_keep.inSeconds}; HttpOnly; SameSite=Lax');
    final shared = _sharedWith(person);
    _to(response, shared.length == 1 ? '/n/${shared.single.id}' : '/');
  }

  // -------------------------------------------------------------------- notes

  /// What [person] may read, as it is now.
  List<({String id, String note, NoteSummary summary, String hash})> _sharedWith(String person) => [
        for (final share in book.sharesWith(person))
          if (book.note(share.note) case final version? when !version.deleted)
            if (vault.summary(version.path) case final summary?)
              (id: share.id, note: share.note, summary: summary, hash: version.hash),
      ];

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
    'October', 'November', 'December', //
  ];

  static String _date(DateTime d) =>
      '${d.day} ${_months[d.month - 1]} ${d.year}, ${d.hour}:${'${d.minute}'.padLeft(2, '0')}';

  void _list(HttpRequest request, String person) {
    final shared = _sharedWith(person)
      ..sort((a, b) => b.summary.modified.compareTo(a.summary.modified));
    final mark = _markOf([for (final s in shared) '${s.id} ${s.hash} ${s.summary.modified}']);
    if (_hasIt(request, mark)) return;
    _html(
        request.response,
        listPage([
          for (final s in shared)
            (
              address: '/n/${s.id}',
              title: s.summary.title,
              snippet: s.summary.snippet,
              changed: _date(s.summary.modified),
            ),
        ]));
  }

  void _note(HttpRequest request, String person, String id) {
    final response = request.response;
    final shared = _sharedWith(person);
    final share = shared.where((s) => s.id == id).firstOrNull;
    if (share == null) return _nothing(response);
    // Links depend on the others.
    final mark = _markOf([
      share.hash,
      share.summary.modified,
      for (final s in shared) '${s.id} ${s.summary.path} ${s.summary.title}',
    ]);
    if (_hasIt(request, mark)) return;
    final path = share.summary.path;
    final text = vault.open(path).content.text;
    final names = [for (final s in shared) (path: s.summary.path, title: s.summary.title)];
    String? linkTo(String name) {
      final meant = noteCalled(name, names, from: path)?.path;
      final other = shared.where((s) => s.summary.path == meant).firstOrNull;
      return other == null ? null : '/n/${other.id}';
    }

    final html = noteHtml(
      text,
      noteAddress: linkTo,
      pictureAddress: (name) => '/p/$id/${name.path.split('/').last}',
    );
    _html(response,
        notePage(describe(text, share.summary.title).title, html, _date(share.summary.modified)));
  }

  void _picture(HttpRequest request, String person, String id, String file) {
    final response = request.response;
    final share = _sharedWith(person).where((s) => s.id == id).firstOrNull;
    final name = PictureName.parse('${PictureName.folder}/$file');
    if (share == null || name == null || !vault.picturesOf(share.summary.path).contains(name)) {
      return _nothing(response);
    }
    // Its name is made from its content.
    if (_hasIt(request, name.hash)) return;
    final bytes = vault.pictures.read(name);
    if (bytes == null) return _nothing(response);
    response
      ..headers.contentType = ContentType('image', file.endsWith('.png') ? 'png' : 'jpeg')
      ..contentLength = bytes.length
      ..add(bytes);
  }
}

/// Turns away who may not come in before anything of theirs is read.
class _Gate extends Stream<Socket> implements ServerSocket {
  _Gate(this._socket, this._lets);

  final ServerSocket _socket;
  final bool Function(InternetAddress from) _lets;

  @override
  InternetAddress get address => _socket.address;
  @override
  int get port => _socket.port;

  @override
  Future<ServerSocket> close() async {
    await _socket.close();
    return this;
  }

  @override
  StreamSubscription<Socket> listen(void Function(Socket event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _socket.where((socket) {
        bool welcome;
        try {
          welcome = _lets(socket.remoteAddress);
        } on SocketException {
          welcome = false;
        }
        if (!welcome) socket.destroy();
        return welcome;
      }).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}
