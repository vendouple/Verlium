import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../state/compat.dart';
import '../state/updates.dart' show appVersion;

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => message;
}

/// One SSE event from POST /notebooks/{id}/chat.
class ChatEvent {
  final String type; // start | delta | done | error
  final Map<String, dynamic> data;
  ChatEvent(this.type, this.data);
}

/// Thin client for the Verlium server. Provider API keys never live on the device;
/// the device only holds the server URL and the single-user Verlium token.
class Api {
  Api._();
  static final Api I = Api._();

  static const _storage = FlutterSecureStorage();
  final _http = http.Client();
  String baseUrl = '';
  String _token = '';

  bool get configured => baseUrl.isNotEmpty && _token.isNotEmpty;

  bool get canSendSchoolCredentials {
    final url = Uri.tryParse(baseUrl);
    if (url == null || url.host.isEmpty) return false;
    return url.scheme == 'https' ||
        (url.scheme == 'http' && const ['localhost', '127.0.0.1', '::1'].contains(url.host));
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('server_url') ?? '';
    _token = await _storage.read(key: 'api_token') ?? '';
  }

  Future<void> save(String url, String token) async {
    baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    _token = token.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', baseUrl);
    await _storage.write(key: 'api_token', value: _token);
  }

  /// Points the app at another server, keeping the current token unless a new one is given.
  /// Returns null on success, or the error; on error the previous server and token are kept.
  Future<String?> switchServer(String url, {String? token}) async {
    final oldUrl = baseUrl, oldToken = _token;
    baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    _token = (token ?? _token).trim();
    try {
      await health();
      await get('/notebooks'); // verifies the token
    } catch (e) {
      baseUrl = oldUrl;
      _token = oldToken;
      return e.toString();
    }
    await save(baseUrl, _token);
    return null;
  }

  Future<void> signOut() async {
    _token = '';
    await _storage.delete(key: 'api_token');
  }

  Map<String, String> get _headers =>
      {'Authorization': 'Bearer $_token', 'Content-Type': 'application/json', 'X-Verlium-App': appVersion};

  /// Refuses requests the server and this app don't support together (see state/compat.dart).
  void _guard(String method, String path) {
    final why = Compat.I.blocked(method, path);
    if (why != null) throw ApiException(426, why);
    if (method == 'POST' &&
        const {'/study/lexue', '/study/school', '/planner/feeds'}.contains(path) &&
        !canSendSchoolCredentials) {
      throw ApiException(400, 'Use HTTPS for school connections.');
    }
  }

  Uri _u(String path, [Map<String, String>? q]) => Uri.parse('$baseUrl/api$path').replace(queryParameters: q);

  /// URL with the token in the query string, for media players and image widgets.
  String mediaUrl(String path) =>
      '$baseUrl/api$path?token=${Uri.encodeQueryComponent(_token)}&app=${Uri.encodeQueryComponent(appVersion)}';

  dynamic _decode(http.Response r) {
    final body = r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode == 426) unawaited(Compat.I.check()); // the server changed what it serves: show why
    if (r.statusCode >= 400) {
      final detail = body is Map ? body['detail'] : null;
      if (r.statusCode == 404 && detail == 'Not Found' && (r.request?.url.path.startsWith('/api/study/') ?? false)) {
        throw ApiException(404, 'Update your Verlium server to 3.0.0 to use Study.');
      }
      final msg = detail is Map ? detail['message'] : detail;
      throw ApiException(r.statusCode, msg?.toString() ?? 'Request failed (${r.statusCode})');
    }
    return body;
  }

  Future<dynamic> get(String path, [Map<String, String>? q]) async {
    _guard('GET', path);
    return _decode(await _http.get(_u(path, q), headers: _headers));
  }

  Future<(Uint8List,int)> pdf(String source,{int? page}) async{
    final path='/study/pdf/$source';
    _guard('GET',path);
    final r=await _http.get(_u(path,{'page':?page?.toString()}),headers:_headers);
    if(r.statusCode>=400)_decode(r);
    return (r.bodyBytes,int.tryParse(r.headers['x-page-count']??'')??1);
  }

  Future<dynamic> post(String path, [Object? body]) async {
    _guard('POST', path);
    return _decode(await _http.post(_u(path), headers: _headers, body: jsonEncode(body ?? {})));
  }

  Future<dynamic> put(String path, Object body) async {
    _guard('PUT', path);
    return _decode(await _http.put(_u(path), headers: _headers, body: jsonEncode(body)));
  }

  Future<dynamic> patch(String path, Object body) async {
    _guard('PATCH', path);
    return _decode(await _http.patch(_u(path), headers: _headers, body: jsonEncode(body)));
  }

  Future<dynamic> delete(String path) async {
    _guard('DELETE', path);
    return _decode(await _http.delete(_u(path), headers: _headers));
  }

  Future<Map<String, dynamic>> health() async {
    final r = await _http
        .get(Uri.parse('$baseUrl/health'), headers: {'X-Verlium-App': appVersion})
        .timeout(const Duration(seconds: 10));
    final h = _decode(r) as Map<String, dynamic>;
    Compat.I.apply(h);
    return h;
  }

  Future<dynamic> upload(String path, String filename, Uint8List bytes,
      {Map<String, String>? fields, String method = 'POST'}) async {
    _guard(method, path);
    final req = http.MultipartRequest(method, _u(path))
      ..headers['Authorization'] = 'Bearer $_token'
      ..headers['X-Verlium-App'] = appVersion
      ..fields.addAll(fields ?? {})
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    final streamed = await _http.send(req);
    return _decode(await http.Response.fromStream(streamed));
  }

  /// Multipart POST where the file is optional (e.g. the planner's capture inbox: text, a file, or both).
  Future<dynamic> postForm(String path, Map<String, String> fields, {String? filename, Uint8List? bytes}) async {
    _guard('POST', path);
    final req = http.MultipartRequest('POST', _u(path))
      ..headers['Authorization'] = 'Bearer $_token'
      ..headers['X-Verlium-App'] = appVersion
      ..fields.addAll(fields);
    if (bytes != null) req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename ?? 'upload'));
    final streamed = await _http.send(req);
    return _decode(await http.Response.fromStream(streamed));
  }

  /// Streams chat events. Cancel the subscription to stop generation client-side.
  Stream<ChatEvent> ask(
    String notebookId,
    String question, {
    String? messageId,
    String? model,
    String? threadId,
    bool incognito = false,
    List<Map<String, String>> history = const [],
    String? reasoningEffort,
    List<String> attachmentIds = const [],
    String? replaceFrom,
    bool aside = false,
    String? now,
  }) async* {
    _guard('POST', '/notebooks/$notebookId/chat');
    final req = http.Request('POST', _u('/notebooks/$notebookId/chat'))
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'text/event-stream'
      ..body = jsonEncode({
        'question': question,
        'model': ?model,
        'id': ?messageId,
        'thread_id': ?threadId,
        'incognito': incognito,
        if (incognito) 'history': history,
        'reasoning_effort': ?reasoningEffort,
        if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
        'replace_from': ?replaceFrom,
        if (aside) 'aside': true,
        'now': ?now,
      });
    yield* _events(req);
  }

  Stream<ChatEvent> tutor(Map<String, dynamic> body, Future<void> abort) {
    const path = '/study/tutor';
    _guard('POST', path);
    final req = http.AbortableRequest('POST', _u(path), abortTrigger: abort)
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'text/event-stream'
      ..body = jsonEncode({...body, 'stream': true});
    return _events(req);
  }

  Stream<ChatEvent> _events(http.BaseRequest req) async* {
    final resp = await _http.send(req);
    if (resp.statusCode >= 400) {
      _decode(await http.Response.fromStream(resp));
    }
    String event = 'message';
    final data = StringBuffer();
    await for (final line in resp.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (data.isNotEmpty) {
          yield ChatEvent(event, jsonDecode(data.toString()) as Map<String, dynamic>);
        }
        event = 'message';
        data.clear();
      } else if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        data.write(line.substring(5).trim());
      }
    }
  }
}
