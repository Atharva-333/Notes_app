import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'note_model.dart';

class NotesApi {
  // Picks the right backend address per platform:
  //  - web / desktop           -> http://localhost:3000
  //  - Android emulator        -> http://10.0.2.2:3000 (host machine's localhost)
  //  - Android physical device -> set API_BASE_URL in .env to your PC's LAN IP
  static String get _baseUrl {
    if (!kIsWeb) {
      final override = dotenv.env['API_BASE_URL'];
      if (override != null && override.isNotEmpty) return override;
      if (defaultTargetPlatform == TargetPlatform.android) {
        return 'http://10.0.2.2:3000';
      }
    }
    return 'http://localhost:3000';
  }

  static String get _token => dotenv.env['APP_TOKEN'] ?? '';

  static Map<String, String> get authHeaders =>
      {'Authorization': 'Bearer $_token'};

  /// WebSocket URL for the realtime channel.
  static String get wsUrl {
    final base = _baseUrl;
    final wsBase = base.startsWith('https')
        ? 'wss://${base.substring(6)}'
        : 'ws://${base.substring(7)}';
    return '$wsBase/ws?token=$_token';
  }

  /// URL for an attachment file; [thumb] requests the generated thumbnail.
  static String fileUrl(String storagePath, {bool thumb = false}) {
    final t = thumb ? '?thumb=1' : '';
    return '$_baseUrl/api/files/$storagePath$t';
  }

  static Map<String, String> get _jsonHeaders => {
        ...authHeaders,
        'Content-Type': 'application/json',
      };

  static void _check(http.Response res, int expected, String what) {
    if (res.statusCode != expected) {
      throw Exception('$what failed (${res.statusCode}): ${res.body}');
    }
  }

  // ---------- Notes ----------
  static Future<List<Note>> listNotes({String filter = 'all', String q = ''}) async {
    final uri = Uri.parse('$_baseUrl/api/notes')
        .replace(queryParameters: {'filter': filter, 'q': q});
    final res = await http.get(uri, headers: authHeaders);
    _check(res, 200, 'listNotes');
    final body = jsonDecode(res.body) as List<dynamic>;
    return body.map((e) => Note.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<Note> getNote(String id) async {
    final res = await http.get(
      Uri.parse('$_baseUrl/api/notes/$id'),
      headers: authHeaders,
    );
    _check(res, 200, 'getNote');
    return Note.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  static Future<Note> createNote({
    String? id,
    String? clientId,
    String? title,
    String content = '',
    bool isTask = false,
    String? status,
    String priority = 'none',
    String? dueDate,
    String? dueTime,
  }) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/api/notes'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'id': id,
        'client_id': clientId ?? const Uuid().v4(),
        'title': title,
        'content': content,
        'is_task': isTask,
        'status': status,
        'priority': priority,
        'due_date': dueDate,
        'due_time': dueTime,
      }),
    );
    // 201 = created, 200 = deduplicated existing note (same client_id)
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception('createNote failed (${res.statusCode}): ${res.body}');
    }
    return Note.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  static Future<Note> updateNote(String id, Map<String, dynamic> fields) async {
    final res = await http.put(
      Uri.parse('$_baseUrl/api/notes/$id'),
      headers: _jsonHeaders,
      body: jsonEncode(fields),
    );
    _check(res, 200, 'updateNote');
    return Note.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  static Future<void> deleteNote(String id) async {
    final res = await http.delete(
      Uri.parse('$_baseUrl/api/notes/$id'),
      headers: authHeaders,
    );
    _check(res, 204, 'deleteNote');
  }

  static Future<void> restoreNote(String id) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/api/notes/$id/restore'),
      headers: authHeaders,
    );
    _check(res, 200, 'restoreNote');
  }

  static Future<void> permanentDeleteNote(String id) async {
    final res = await http.delete(
      Uri.parse('$_baseUrl/api/notes/$id/permanent'),
      headers: authHeaders,
    );
    _check(res, 204, 'permanentDeleteNote');
  }

  // ---------- Checklist items ----------
  static Future<String> addItem(
    String noteId, {
    String? id,
    required String clientId,
    required String text,
  }) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/api/notes/$noteId/items'),
      headers: _jsonHeaders,
      body: jsonEncode({'id': id, 'client_id': clientId, 'text': text}),
    );
    _check(res, 201, 'addItem');
    return (jsonDecode(res.body) as Map<String, dynamic>)['id'] as String;
  }

  static Future<void> updateItem(
    String itemId,
    Map<String, dynamic> fields,
  ) async {
    final res = await http.put(
      Uri.parse('$_baseUrl/api/items/$itemId'),
      headers: _jsonHeaders,
      body: jsonEncode(fields),
    );
    _check(res, 200, 'updateItem');
  }

  static Future<void> deleteItem(String itemId) async {
    final res = await http.delete(
      Uri.parse('$_baseUrl/api/items/$itemId'),
      headers: authHeaders,
    );
    _check(res, 204, 'deleteItem');
  }

  static Future<void> reorderItems(String noteId, List<String> ids) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/api/notes/$noteId/items/reorder'),
      headers: _jsonHeaders,
      body: jsonEncode({'ids': ids}),
    );
    _check(res, 204, 'reorderItems');
  }

  // ---------- Attachments ----------
  static Future<String> uploadAttachment(
    String noteId, {
    String? id,
    required String clientId,
    required String fileName,
    required List<int> bytes,
    String? mimeType,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$_baseUrl/api/notes/$noteId/attachments'),
    );
    request.headers.addAll(authHeaders);
    final mime = mimeType != null
        ? MediaType.parse(mimeType)
        : _mimeForExtension(p.extension(fileName));
    request.files.add(http.MultipartFile.fromBytes(
      'file',
      bytes,
      filename: fileName,
      contentType: mime,
    ));
    request.fields['client_id'] = clientId;
    if (id != null) request.fields['id'] = id;
    final streamed = await request.send();
    final res = await http.Response.fromStream(streamed);
    // 201 = uploaded, 200 = deduplicated by client_id
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception('uploadAttachment failed (${res.statusCode}): ${res.body}');
    }
    return (jsonDecode(res.body) as Map<String, dynamic>)['id'] as String;
  }

  static MediaType? _mimeForExtension(String ext) {
    switch (ext.toLowerCase()) {
      case '.jpg':
      case '.jpeg':
        return MediaType('image', 'jpeg');
      case '.png':
        return MediaType('image', 'png');
      case '.webp':
        return MediaType('image', 'webp');
      case '.gif':
        return MediaType('image', 'gif');
      default:
        return null;
    }
  }

  static Future<void> deleteAttachment(String id) async {
    final res = await http.delete(
      Uri.parse('$_baseUrl/api/attachments/$id'),
      headers: authHeaders,
    );
    _check(res, 204, 'deleteAttachment');
  }
}
