import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:xml/xml.dart';

class DavEntry {
  /// Path from the server root, decoded, no leading or trailing slash.
  final String path;
  final bool isDir;
  final int size;
  final DateTime? modified;
  final String? etag;
  DavEntry({required this.path, required this.isDir, this.size = 0, this.modified, this.etag});

  String get name => path.contains('/') ? path.substring(path.lastIndexOf('/') + 1) : path;

  @override
  String toString() => '${isDir ? 'D' : 'F'} $path $size $modified $etag';
}

/// [status] is the HTTP status the server answered with, or 0 when the
/// client itself refused the result (short body, size mismatch after an
/// upload, unreadable listing).
class DavException implements Exception {
  final int status;
  final String message;
  final Object? cause;
  DavException(this.status, this.message, {this.cause});
  @override
  String toString() => status == 0 ? 'WebDAV: $message' : 'WebDAV $status: $message';
}

/// Minimal WebDAV client on dart:io HttpClient (streams big files, lets us
/// accept a server certificate by name when reached by its Tailscale IP).
/// One copy per app (Casebook, News Desk, Field Notes, News Scout, RFO);
/// keep them identical. Servers: Synology WebDAV (Apache) and wsgidav on
/// the Linux box.
///
/// Integrity rules this client enforces so that neither side ever holds a
/// torn file:
///  * a download goes to `<dest>.part`, is checked against Content-Length
///    (and [get]'s `expectedSize` when given), fsync'd, and only then renamed
///    over [dest];
///  * an upload goes to a hidden temp name next to the target, is read back
///    (size), and MOVEd into place with Overwrite: T, so a reader never sees
///    a half file under the real name ([put]/[putString] `atomic`, on by
///    default; `verify` likewise);
///  * a listing that cannot be parsed, or that does not contain the folder
///    asked for, throws instead of coming back empty (an empty list would
///    make a mirroring sync delete everything on the other side).
class WebDavClient {
  final Uri base; // scheme://host:port/  (path ignored; paths are server-root)
  final String user;
  final String password;
  /// Certificate name(s) to accept when the hostname check fails; comma-separated.
  final String certName;
  late HttpClient _client;

  /// Longest wait for the server to answer one metadata request (PROPFIND,
  /// MKCOL, PROPPATCH, DELETE, small GET/PUT). Without it a keep-alive
  /// connection that died underneath us (Tailscale path change, phone
  /// switching networks) hung the whole sync for minutes: the box's log
  /// showed one request arrive and the next one 1-5 min later (Oct 28 2026).
  static const requestTimeout = Duration(seconds: 20);

  /// Longest gap without a byte moving while streaming a file up or down.
  static const stallTimeout = Duration(seconds: 30);

  /// Longest wait for the server's answer once a whole file has been handed
  /// to the socket (the OS send buffer still has to drain over a slow
  /// uplink, and the server flushes to disk before it answers).
  static const putResponseTimeout = Duration(seconds: 120);

  /// Suffix of the hidden temp file an atomic upload goes through
  /// (`.<name>.<tag>.davtmp` beside the target). [list] hides them.
  static const tempSuffix = '.davtmp';

  /// Called when the client silently works around a server quirk (for
  /// example falls back to an in-place upload because MOVE was rejected).
  /// Apps may point this at their own log.
  static void Function(String message)? onWarning;

  static const _chunkSize = 64 * 1024;
  static final _rnd = Random();

  WebDavClient({required String url, required this.user, required this.password, required this.certName})
      : base = Uri.parse(url.trim().endsWith('/') ? url.trim() : '${url.trim()}/') {
    _client = _newClient();
  }

  HttpClient _newClient() {
    return HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      // Shorter than the servers' own keep-alive limits (Apache 5 s by
      // default, cheroot 10 s), so we drop an idle socket before the server
      // does and rarely send a request into one it has already closed.
      ..idleTimeout = const Duration(seconds: 10)
      ..badCertificateCallback = (cert, host, port) {
        // We reach the NAS by IP, so the hostname check fails even though the
        // Let's Encrypt cert is fine. Accept it only when it is in date and
        // issued for the configured name. No name configured = strict: the
        // mismatch stays an error (HandshakeException).
        if (certName.trim().isEmpty) return false;
        final now = DateTime.now();
        if (now.isBefore(cert.startValidity) || now.isAfter(cert.endValidity)) return false;
        final subj = cert.subject.toLowerCase();
        // Comma-separated list: an app may talk to more than one server
        // (the NAS and the Linux box), each with its own certificate.
        return certName.split(',').map((n) => n.trim().toLowerCase()).where((n) => n.isNotEmpty).any(subj.contains);
      };
  }

  void close() => _client.close(force: true);

  bool _cancelled = false;

  /// Stop for good (Casebook's offline mode, Nov 15 2026): requests that
  /// are waiting on the network fail now, and nothing new is opened, not
  /// even the one retry on a fresh connection.
  void cancel() {
    _cancelled = true;
    try {
      _client.close(force: true);
    } catch (_) {}
  }

  /// Drop every pooled connection; the next request opens a fresh socket.
  void _reset() {
    try {
      _client.close(force: true);
    } catch (_) {}
    _client = _newClient();
  }

  // ───────────────────────── transport

  /// Send the request and wait for the response headers, bounded by
  /// [requestTimeout]. On a stall the pooled connections are thrown away so
  /// the caller's retry does not land on the same dead socket.
  Future<HttpClientResponse> _send(HttpClientRequest req, String what, {Duration? timeout}) async {
    try {
      return await req.close().timeout(timeout ?? requestTimeout);
    } on TimeoutException {
      _reset();
      throw TimeoutException('$what: no answer from the server in ${(timeout ?? requestTimeout).inSeconds} s');
    }
  }

  /// True for the errors a dead keep-alive socket produces before the
  /// request reached the server (so re-sending it once is safe).
  static bool _isStaleConnection(Object e) {
    if (e is HttpException) {
      return e.message.contains('Connection closed before full header was received');
    }
    if (e is SocketException) {
      final code = e.osError?.errorCode;
      // EPIPE, ECONNRESET, WSAECONNABORTED, WSAECONNRESET
      if (code == 32 || code == 104 || code == 10053 || code == 10054) return true;
      final m = (e.osError?.message ?? e.message).toLowerCase();
      return m.contains('broken pipe') || m.contains('reset by peer') || m.contains('connection reset');
    }
    return false;
  }

  /// Open, configure and send one request whose body (if any) is in memory.
  /// Re-sent once, on a fresh connection, when the pooled socket turns out
  /// to have been closed by the server already.
  Future<HttpClientResponse> _request(String method, String path,
      {bool? dir,
      Map<String, String> headers = const {},
      List<int>? body,
      ContentType? contentType,
      Duration? timeout}) async {
    final what = '$method $path';
    for (var attempt = 0;; attempt++) {
      try {
        final req = await _open(method, path, dir: dir);
        for (final h in headers.entries) {
          req.headers.set(h.key, h.value);
        }
        if (contentType != null) req.headers.contentType = contentType;
        // Always an explicit Content-Length, never chunked: wsgidav/cheroot
        // leaves an unread chunked request body on the connection, and the
        // NEXT request on that keep-alive connection hangs (Oct 26 2026).
        req.contentLength = body?.length ?? 0;
        if (body != null && body.isNotEmpty) req.add(body);
        return await _send(req, what, timeout: timeout);
      } catch (e) {
        if (attempt == 0 && _isStaleConnection(e)) {
          _reset();
          continue;
        }
        rethrow;
      }
    }
  }

  static bool _isRedirect(int s) => s == 301 || s == 302 || s == 307 || s == 308;

  /// A body-less request whose only interesting result is the status.
  /// Apache (mod_dir) answers 301 "add the trailing slash" when a collection
  /// is named without one, for every method, not just GET; follow that once.
  Future<int> _statusOf(String method, String path, {Map<String, String> headers = const {}}) async {
    var resp = await _request(method, path, headers: headers);
    await _drainBounded(resp);
    if (_isRedirect(resp.statusCode) && !path.endsWith('/')) {
      resp = await _request(method, path, dir: true, headers: headers);
      await _drainBounded(resp);
    }
    return resp.statusCode;
  }

  /// Read a whole response body. Bounded per chunk (a big listing on a slow
  /// link must not trip a total limit) and checked against Content-Length.
  Future<Uint8List> _readBytes(HttpClientResponse r, String what, {Duration stall = requestTimeout}) async {
    final out = BytesBuilder(copy: false);
    final declared = r.compressionState == HttpClientResponseCompressionState.decompressed ? -1 : r.contentLength;
    try {
      await for (final chunk in r.timeout(stall)) {
        out.add(chunk);
      }
    } on TimeoutException {
      _reset();
      throw TimeoutException('$what: response stalled after ${out.length} bytes');
    } catch (_) {
      _reset();
      rethrow;
    }
    if (declared >= 0 && out.length != declared) {
      _reset();
      throw DavException(0, '$what: short response (${out.length} of $declared bytes)');
    }
    return out.takeBytes();
  }

  Future<String> _readText(HttpClientResponse r, String what, {Duration stall = requestTimeout}) async {
    final bytes = await _readBytes(r, what, stall: stall);
    try {
      return utf8.decode(bytes);
    } on FormatException catch (e) {
      throw DavException(0, '$what: response is not UTF-8 text', cause: e);
    }
  }

  /// Throw away a body we do not need so the connection can be reused; if
  /// that does not go smoothly the connection is dropped instead.
  Future<void> _drainBounded(HttpClientResponse r) async {
    try {
      await r.drain<void>().timeout(requestTimeout);
    } catch (_) {
      _reset();
    }
  }

  String get _auth => 'Basic ${base64Encode(utf8.encode('$user:$password'))}';

  /// Server-root URL for [path]. Segments are percent-encoded one by one
  /// (spaces, `#`, `?`, non-ASCII all survive), backslashes count as
  /// separators, empty and `.` segments vanish, `..` is refused. The
  /// trailing slash follows [dir], or the path's own when [dir] is null.
  Uri _uri(String path, {bool? dir}) {
    final p = path.replaceAll('\\', '/');
    final segs = <String>[];
    for (final s in p.split('/')) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') throw ArgumentError.value(path, 'path', 'must not contain ".."');
      segs.add(Uri.encodeComponent(s));
    }
    final joined = segs.join('/');
    final slash = (dir ?? p.endsWith('/')) && joined.isNotEmpty;
    return base.replace(path: '/$joined${slash ? '/' : ''}');
  }

  Future<HttpClientRequest> _open(String method, String path, {bool? dir}) async {
    if (_cancelled) throw const SocketException('stopped');
    final req = await _client.openUrl(method, _uri(path, dir: dir));
    req.headers.set(HttpHeaders.authorizationHeader, _auth);
    req.headers.set(HttpHeaders.userAgentHeader, 'Casebook');
    // Raw bytes only: with gzip in play the byte count no longer matches
    // Content-Length and a file download could not be checked for length.
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    return req;
  }

  static const _reasons = <int, String>{
    400: 'the server rejected the request as malformed',
    401: 'login refused (check the user name and password)',
    403: 'no permission',
    404: 'not found',
    405: 'not allowed there (a file where a folder was expected, or the reverse)',
    409: 'the parent folder does not exist',
    412: 'precondition failed (the destination exists and overwrite is off)',
    423: 'locked by another client (a stale WebDAV lock; wait for it to expire)',
    500: 'server error',
    502: 'bad gateway (the server does not treat the MOVE destination as its own)',
    503: 'the server is busy or restarting',
    507: 'the server is out of space',
  };

  static String _describe(int status, String what) {
    final why = _reasons[status] ?? (_isRedirect(status) ? 'unexpected redirect' : 'unexpected status');
    return '$what: $why';
  }

  // ───────────────────────── listing

  static const _propfindBody = '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getetag/>'
      '</d:prop></d:propfind>';

  /// List [path] (a collection). depth 1 = its direct children. The entry for
  /// the collection itself is excluded, as are the temp files of atomic
  /// uploads in progress (unless [includeTemps]). Throws on 404, on an
  /// unreadable answer, and when the answer is not about [path].
  Future<List<DavEntry>> list(String path, {int depth = 1, bool includeTemps = false}) async {
    final all = await _propfind(path, depth, dir: true);
    if (includeTemps) return all;
    return all.where((e) => e.isDir || !isTempName(e.name)).toList();
  }

  Future<List<DavEntry>> _propfind(String path, int depth, {required bool dir, bool includeSelf = false}) async {
    final what = 'PROPFIND $path';
    final body = utf8.encode(_propfindBody);
    final xml = ContentType('application', 'xml', charset: 'utf-8');
    final headers = {'Depth': '$depth'};
    var resp = await _request('PROPFIND', path, dir: dir, headers: headers, body: body, contentType: xml);
    if (!dir && _isRedirect(resp.statusCode)) {
      // Collection asked without its trailing slash (Apache mod_dir).
      await _drainBounded(resp);
      resp = await _request('PROPFIND', path, dir: true, headers: headers, body: body, contentType: xml);
    }
    if (resp.statusCode == 404) {
      await _drainBounded(resp);
      throw DavException(404, '$what: not found');
    }
    if (resp.statusCode != 207) {
      await _drainBounded(resp);
      throw DavException(resp.statusCode, _describe(resp.statusCode, what));
    }
    final text = await _readText(resp, what);
    final self = _norm(path);
    final out = <DavEntry>[];
    var responses = 0;
    var sawSelf = false;
    try {
      final doc = XmlDocument.parse(text);
      for (final r in doc.findAllElements('response', namespace: '*')) {
        responses++;
        final href = r.findElements('href', namespace: '*').firstOrNull?.innerText.trim();
        if (href == null || href.isEmpty) continue;
        final hp = _hrefPath(href);
        if (hp == self) {
          sawSelf = true;
          if (!includeSelf) continue;
        }
        // Prefer the 200 propstat.
        XmlElement? prop;
        for (final ps in r.findElements('propstat', namespace: '*')) {
          final st = ps.findElements('status', namespace: '*').firstOrNull?.innerText ?? '';
          if (st.contains('200')) {
            prop = ps.findElements('prop', namespace: '*').firstOrNull;
            break;
          }
        }
        prop ??= r.findAllElements('prop', namespace: '*').firstOrNull;
        final isDir = prop?.findAllElements('collection', namespace: '*').isNotEmpty ?? href.endsWith('/');
        final len = int.tryParse(prop?.findElements('getcontentlength', namespace: '*').firstOrNull?.innerText.trim() ?? '') ?? 0;
        final lm = prop?.findElements('getlastmodified', namespace: '*').firstOrNull?.innerText.trim();
        DateTime? mod;
        if (lm != null && lm.isNotEmpty) {
          try {
            mod = HttpDate.parse(lm);
          } catch (_) {
            mod = DateTime.tryParse(lm);
          }
        }
        final et = normEtag(prop?.findElements('getetag', namespace: '*').firstOrNull?.innerText);
        out.add(DavEntry(path: hp, isDir: isDir, size: len, modified: mod, etag: et));
      }
    } catch (e) {
      // Malformed XML, an HTML error page with status 207, a href that is
      // not a URI: never let this come back as "no files".
      throw DavException(0, '$what: unreadable multistatus ($e)', cause: e);
    }
    if (responses == 0) throw DavException(0, '$what: empty multistatus');
    if (!sawSelf && !includeSelf) {
      // Both our servers list the collection itself first. If it is missing
      // the hrefs are not what we asked for (server mounted under a prefix?)
      // and every path we would hand back would be wrong.
      throw DavException(0, '$what: the answer does not include the folder itself');
    }
    return out;
  }

  /// Decoded, normalized server-root path of a multistatus href (absolute
  /// URL or absolute path, percent-encoded either way).
  static String _hrefPath(String href) {
    final u = Uri.parse(href.trim());
    return u.pathSegments.where((s) => s.isNotEmpty && s != '.').join('/');
  }

  /// Apache marks an ETag weak (W/"...") for the first second after a file
  /// is written and strong afterwards. Same content, different string, so
  /// strip the prefix and the quotes before comparing.
  static String? normEtag(String? e) {
    if (e == null) return null;
    var s = e.trim();
    if (s.startsWith('W/') || s.startsWith('w/')) s = s.substring(2);
    s = s.replaceAll('"', '');
    return s.isEmpty ? null : s;
  }

  /// The entry for one file or folder (PROPFIND depth 0 on it), or null when
  /// the server has no such path. Other failures throw.
  Future<DavEntry?> stat(String path) async {
    List<DavEntry> all;
    try {
      all = await _propfind(path, 0, dir: path.trim().endsWith('/'), includeSelf: true);
    } on DavException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
    final n = _norm(path);
    return all.where((e) => e.path == n).firstOrNull ?? all.firstOrNull;
  }

  /// Normalized form of a path: forward slashes, no leading/trailing or
  /// doubled slashes, no `.` segments.
  static String _norm(String s) =>
      s.replaceAll('\\', '/').split('/').where((x) => x.isNotEmpty && x != '.').join('/');

  Future<bool> exists(String path) async => (await stat(path)) != null;

  // ───────────────────────── collections

  Future<void> mkcol(String path) async {
    final resp = await _request('MKCOL', path, dir: true);
    await _drainBounded(resp);
    final s = resp.statusCode;
    if (s == 201 || s == 405) return; // 405 = exists
    throw DavException(s, _describe(s, 'MKCOL $path'));
  }

  final Set<String> _knownDirs = {};

  /// Create every missing collection on the way to [path].
  Future<void> ensureDir(String path) async {
    final n = _norm(path);
    if (n.isEmpty || _knownDirs.contains(n)) return;
    final parts = n.split('/');
    var cur = '';
    for (final part in parts) {
      cur = cur.isEmpty ? part : '$cur/$part';
      if (_knownDirs.contains(cur)) continue;
      try {
        await mkcol(cur);
      } on DavException catch (e) {
        // 409 = parent missing (should not happen, we go top down); 403 on a
        // share root we may not create. If it already exists, fine.
        if (e.status != 409 && e.status != 403) rethrow;
        if (!await exists('$cur/')) rethrow;
      }
      _knownDirs.add(cur);
    }
  }

  // ───────────────────────── files

  /// Name of the hidden temp file an atomic upload of [path] goes through:
  /// same folder (so the final MOVE is a rename), dot-prefixed, [tempSuffix].
  static String tempNameFor(String path) {
    final n = _norm(path);
    final i = n.lastIndexOf('/');
    final dir = i < 0 ? '' : n.substring(0, i + 1);
    final name = i < 0 ? n : n.substring(i + 1);
    final tag = '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}${_rnd.nextInt(1 << 20).toRadixString(36)}';
    return '$dir.$name.$tag$tempSuffix';
  }

  static bool isTempName(String name) => name.endsWith(tempSuffix);

  /// Upload [file] to [path].
  ///
  /// Throws (a FileSystemException) when the local file is missing, so a
  /// 0-byte PUT is never sent by accident. An empty file is uploaded as
  /// such: whether that is wanted is the caller's call.
  ///
  /// [atomic]: PUT to a hidden temp name beside [path] and MOVE it into
  /// place (Overwrite: T) once it is complete and read back, so nobody ever
  /// lists or downloads a half file under the real name. If the server
  /// refuses the MOVE outright the upload falls back to an in-place PUT and
  /// [onWarning] is told.
  /// [verify]: read the size back (PROPFIND) and fail if it differs.
  /// Either way the local file is checked for having changed while it was
  /// being sent; a torn upload is reported, and in atomic mode never lands.
  Future<void> put(String path, File file,
      {void Function(int sent, int total)? onProgress, bool atomic = true, bool verify = true}) async {
    if (!file.existsSync()) {
      throw FileSystemException('PUT $path: local file is missing', file.path);
    }
    final before = file.statSync();
    final total = before.size;
    await _putAtomically(
      path,
      total,
      (to) => _putFile(to, file, total, onProgress: onProgress),
      atomic: atomic,
      verify: verify,
      changed: () {
        final after = file.statSync();
        return after.size != total || after.modified != before.modified;
      },
    );
  }

  Future<void> putBytes(String path, List<int> bytes, {ContentType? contentType, bool atomic = true, bool verify = true}) {
    final type = contentType ?? ContentType('application', 'octet-stream');
    return _putAtomically(
      path,
      bytes.length,
      (to) async {
        final what = 'PUT $to';
        final resp = await _request('PUT', to, dir: false, body: bytes, contentType: type, timeout: putResponseTimeout);
        await _drainBounded(resp);
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          throw DavException(resp.statusCode, _describe(resp.statusCode, what));
        }
      },
      atomic: atomic,
      verify: verify,
      changed: () => false,
    );
  }

  Future<void> putString(String path, String text, {bool atomic = true, bool verify = true}) => putBytes(
      path, utf8.encode(text),
      contentType: ContentType('text', 'plain', charset: 'utf-8'), atomic: atomic, verify: verify);

  /// Shared upload choreography for [put] and [putBytes]: [send] does one
  /// PUT to the name it is given.
  Future<void> _putAtomically(String path, int total, Future<void> Function(String to) send,
      {required bool atomic, required bool verify, required bool Function() changed}) async {
    final what = 'PUT $path';
    if (atomic) {
      final temp = tempNameFor(path);
      int moveStatus;
      try {
        await send(temp);
        if (changed()) throw DavException(0, '$what: the local file changed during the upload');
        if (verify) await _verifySize(temp, total, what);
        moveStatus = await _move(temp, path, overwrite: true);
      } on DavException catch (e) {
        await _tryDelete(temp);
        if (e.status == 403) {
          // Apache denies some names outright (its `^\.ht` rule would catch
          // the temp of a file called "htaccess-notes.txt"); a real
          // permission problem will fail the in-place PUT below just the same.
          onWarning?.call('$what: temp name refused (403); uploading in place');
        } else {
          rethrow;
        }
        moveStatus = -1;
      } catch (_) {
        await _tryDelete(temp);
        rethrow;
      }
      if (moveStatus >= 200 && moveStatus < 300) return;
      if (moveStatus >= 0) {
        await _tryDelete(temp);
        // 400/405/501/502: this server will not rename for us; anything else
        // (423 locked, 507 full, 5xx) is a real failure the caller must see.
        const unsupported = {400, 403, 405, 501, 502};
        if (!unsupported.contains(moveStatus)) {
          throw DavException(moveStatus, _describe(moveStatus, 'MOVE $temp -> $path'));
        }
        onWarning?.call('$what: MOVE into place rejected ($moveStatus); uploading in place');
      }
    }
    await send(path);
    if (changed()) throw DavException(0, '$what: the local file changed during the upload');
    if (verify) await _verifySize(path, total, what);
  }

  Future<void> _verifySize(String remote, int total, String what) async {
    final st = await stat(remote);
    if (st == null) throw DavException(0, '$what: the server did not keep the file');
    if (st.isDir) throw DavException(0, '$what: the remote path is a folder');
    if (st.size != total) throw DavException(0, '$what: the server kept ${st.size} of $total bytes');
  }

  Future<void> _tryDelete(String path) async {
    try {
      await delete(path);
    } catch (_) {}
  }

  /// Stream [file] (already measured at [total] bytes) to [path] with a
  /// progress watchdog: if no byte is accepted by the socket for
  /// [stallTimeout] the request is aborted. (A `Stream.timeout` on the file
  /// stream cannot do this: back-pressure from the socket pauses that
  /// stream, and the pause stops its timer.) Re-sent once on a stale
  /// keep-alive socket.
  Future<void> _putFile(String path, File file, int total, {void Function(int sent, int total)? onProgress}) async {
    final what = 'PUT $path';
    for (var attempt = 0;; attempt++) {
      final raf = await file.open(mode: FileMode.read);
      Future<Uint8List>? pendingRead;
      var sent = 0;
      var seen = 0;
      final stalled = Completer<void>();
      Timer? watchdog;
      try {
        final req = await _open('PUT', path, dir: false);
        req.headers.contentType = ContentType('application', 'octet-stream');
        req.contentLength = total;
        watchdog = Timer.periodic(stallTimeout, (_) {
          if (sent != seen) {
            seen = sent;
            return;
          }
          if (stalled.isCompleted) return;
          final ex = TimeoutException('$what: upload stalled after $sent of $total bytes');
          stalled.completeError(ex);
          req.abort(ex);
        });
        Stream<List<int>> chunks() async* {
          var left = total;
          while (left > 0) {
            final f = raf.read(left < _chunkSize ? left : _chunkSize);
            pendingRead = f;
            final b = await f;
            pendingRead = null;
            if (b.isEmpty) return; // file shrank: close() reports the short body
            left -= b.length;
            yield b;
          }
        }
        final body = chunks().map((c) {
          sent += c.length;
          onProgress?.call(sent, total);
          return c;
        });
        await Future.any<void>([req.addStream(body), stalled.future]);
        watchdog.cancel();
        final resp = await _send(req, what, timeout: putResponseTimeout);
        await _drainBounded(resp);
        if (resp.statusCode >= 200 && resp.statusCode < 300) return;
        throw DavException(resp.statusCode, _describe(resp.statusCode, what));
      } on TimeoutException {
        _reset();
        rethrow;
      } catch (e) {
        if (attempt == 0 && _isStaleConnection(e)) {
          _reset();
          continue;
        }
        rethrow;
      } finally {
        watchdog?.cancel();
        // A read still in flight would make close() refuse; let it land.
        final inFlight = pendingRead;
        if (inFlight != null) {
          try {
            await inFlight;
          } catch (_) {}
        }
        try {
          await raf.close();
        } catch (_) {}
      }
    }
  }

  /// Download to [dest] via a `.part` file so a dropped connection never
  /// leaves a truncated file in place. The byte count is checked against
  /// Content-Length and, when given, [expectedSize] (the size from the
  /// listing that decided to download); a mismatch throws and nothing is
  /// written under [dest].
  Future<void> get(String path, File dest, {void Function(int received, int total)? onProgress, int expectedSize = -1}) async {
    final what = 'GET $path';
    final resp = await _request('GET', path, dir: false);
    if (resp.statusCode != 200) {
      // 206/203/2xx-other are not the whole file either.
      await _drainBounded(resp);
      throw DavException(resp.statusCode, _describe(resp.statusCode, what));
    }
    final total = resp.compressionState == HttpClientResponseCompressionState.decompressed ? -1 : resp.contentLength;
    if (expectedSize >= 0 && total >= 0 && total != expectedSize) {
      _reset(); // do not bother draining a body we will not keep
      throw DavException(0, '$what: the server offers $total bytes, expected $expectedSize');
    }
    await dest.parent.create(recursive: true);
    final part = File('${dest.path}.part');
    var received = 0;
    try {
      final raf = await part.open(mode: FileMode.write);
      try {
        await for (final chunk in resp.timeout(stallTimeout)) {
          await raf.writeFrom(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await raf.flush(); // fsync before the rename makes it visible
      } finally {
        await raf.close();
      }
      if (total >= 0 && received != total) {
        throw DavException(0, '$what: short download ($received of $total bytes)');
      }
      if (expectedSize >= 0 && received != expectedSize) {
        throw DavException(0, '$what: got $received bytes, expected $expectedSize');
      }
    } on TimeoutException {
      _reset();
      await _discard(part);
      throw TimeoutException('$what: download stalled after $received bytes');
    } catch (_) {
      _reset();
      await _discard(part);
      rethrow;
    }
    await _replace(part, dest);
  }

  static Future<void> _discard(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Rename [part] over [dest]. rename(2) and MoveFileEx both replace an
  /// existing file atomically. Only Windows can refuse that (destination
  /// held open or read-only); there, and only there, the destination is
  /// removed first and the rename tried once more. The old [dest] is never
  /// touched unless the new data is in place to replace it, and the new
  /// data is only discarded while the old file is still there.
  static Future<void> _replace(File part, File dest) async {
    try {
      await part.rename(dest.path);
      return;
    } on FileSystemException {
      if (!Platform.isWindows) {
        await _discard(part);
        rethrow;
      }
    }
    try {
      if (await dest.exists()) await dest.delete();
      await part.rename(dest.path);
    } catch (_) {
      if (await dest.exists()) await _discard(part);
      rethrow;
    }
  }

  /// Set the server-side modification time (PROPPATCH getlastmodified).
  /// Apache ignores it (returns 403/409 on that prop); wsgidav honours it
  /// when configured with mutable_live_props. Returns true if accepted.
  Future<bool> setModified(String path, DateTime when) async {
    final what = 'PROPPATCH $path';
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<d:propertyupdate xmlns:d="DAV:"><d:set><d:prop>'
        '<d:getlastmodified>${HttpDate.format(when.toUtc())}</d:getlastmodified>'
        '</d:prop></d:set></d:propertyupdate>');
    final xml = ContentType('application', 'xml', charset: 'utf-8');
    var resp = await _request('PROPPATCH', path, body: body, contentType: xml);
    if (_isRedirect(resp.statusCode) && !path.endsWith('/')) {
      await _drainBounded(resp);
      resp = await _request('PROPPATCH', path, dir: true, body: body, contentType: xml);
    }
    if (resp.statusCode != 207) {
      await _drainBounded(resp);
      return false;
    }
    final text = await _readText(resp, what);
    try {
      final doc = XmlDocument.parse(text);
      for (final ps in doc.findAllElements('propstat', namespace: '*')) {
        final mine = ps.findAllElements('getlastmodified', namespace: '*').isNotEmpty;
        final st = ps.findElements('status', namespace: '*').firstOrNull?.innerText ?? '';
        if (mine && st.contains(' 200')) return true;
      }
    } catch (_) {
      // Unreadable answer = not accepted.
    }
    return false;
  }

  /// Download a small text file into memory (checked against Content-Length).
  Future<String> getString(String path) async {
    final what = 'GET $path';
    final resp = await _request('GET', path, dir: false);
    if (resp.statusCode != 200) {
      await _drainBounded(resp);
      throw DavException(resp.statusCode, _describe(resp.statusCode, what));
    }
    return _readText(resp, what, stall: stallTimeout);
  }

  /// Delete a file or a collection (pass the path with a trailing slash for
  /// a collection to spare the server a redirect). Already gone = success.
  Future<void> delete(String path) async {
    final status = await _statusOf('DELETE', path);
    if (status == 404) return;
    if (status < 200 || status >= 300) {
      throw DavException(status, _describe(status, 'DELETE $path'));
    }
  }

  Future<void> move(String from, String to, {bool overwrite = true}) async {
    final status = await _move(from, to, overwrite: overwrite);
    if (status >= 200 && status < 300) return;
    if (status == 404) {
      // A retry of a MOVE whose first attempt did go through (its answer was
      // lost): the source is gone and the destination is there.
      if (await stat(to) != null) return;
    }
    throw DavException(status, _describe(status, 'MOVE $from -> $to'));
  }

  Future<int> _move(String from, String to, {required bool overwrite}) => _statusOf('MOVE', from, headers: {
        'Destination': _uri(to).toString(),
        'Overwrite': overwrite ? 'T' : 'F',
      });

  /// Delete leftovers of atomic uploads that never finished (an app killed
  /// mid-upload) directly under [dir]. Returns how many were removed.
  Future<int> removeStaleTemps(String dir, {Duration olderThan = const Duration(hours: 6)}) async {
    final cutoff = DateTime.now().toUtc().subtract(olderThan);
    var n = 0;
    for (final e in await list(dir, includeTemps: true)) {
      if (e.isDir || !isTempName(e.name)) continue;
      final m = e.modified;
      if (m == null || m.toUtc().isAfter(cutoff)) continue;
      try {
        await delete(e.path);
        n++;
      } catch (_) {}
    }
    return n;
  }

  /// Connection test: list the root (shows the shares) and the base folder.
  /// wsgidav with several shares and nothing mounted at "/" answers 404 for
  /// the root; that is not a failure, the base folder check still runs.
  Future<String> probe(String remoteBase) async {
    String names;
    try {
      final shares = await list('', depth: 1);
      names = 'Shares: ${shares.map((e) => e.name).take(12).join(', ')}.';
    } on DavException catch (e) {
      if (e.status != 404) rethrow;
      names = 'Root not listable on this server.';
    }
    final baseOk = await exists(remoteBase);
    return 'Connected. $names '
        '${baseOk ? 'Folder "$remoteBase" found.' : 'Folder "$remoteBase" not found yet (created on first sync).'}';
  }
}
