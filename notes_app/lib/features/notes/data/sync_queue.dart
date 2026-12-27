import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as pp;
import 'package:uuid/uuid.dart';

import 'file_store.dart';
import 'notes_api.dart';

/// A pending mutation to be replayed against the backend.
class PendingOp {
  final String opId;
  final String type;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  int attempts;

  PendingOp({
    required this.opId,
    required this.type,
    required this.payload,
    required this.createdAt,
    this.attempts = 0,
  });

  Map<String, dynamic> toJson() => {
        'opId': opId,
        'type': type,
        'payload': payload,
        'createdAt': createdAt.toIso8601String(),
        'attempts': attempts,
      };

  factory PendingOp.fromJson(Map<String, dynamic> j) => PendingOp(
        opId: j['opId'] as String,
        type: j['type'] as String,
        payload: Map<String, dynamic>.from(j['payload'] as Map),
        createdAt: DateTime.parse(j['createdAt'] as String),
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
      );
}

/// Offline write queue. Ops are persisted to a JSON file (skipped on web,
/// where an in-memory queue is used) and flushed in order when connectivity
/// returns. Server-side client_id dedup makes retries safe.
class SyncQueue {
  SyncQueue._();
  static final SyncQueue instance = SyncQueue._();

  final List<PendingOp> _ops = [];
  bool _flushing = false;
  bool _loaded = false;

  List<PendingOp> get pending => List.unmodifiable(_ops);
  bool get isEmpty => _ops.isEmpty;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    if (kIsWeb) return;
    try {
      final text = await FileStore.readText('sync_queue.json');
      if (text != null) {
        final list = jsonDecode(text) as List;
        _ops.addAll(
          list.map((e) => PendingOp.fromJson(e as Map<String, dynamic>)),
        );
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    if (kIsWeb) return;
    try {
      await FileStore.writeText(
        'sync_queue.json',
        jsonEncode(_ops.map((o) => o.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<PendingOp> enqueue(String type, Map<String, dynamic> payload) async {
    await _ensureLoaded();
    final op = PendingOp(
      opId: const Uuid().v4(),
      type: type,
      payload: payload,
      createdAt: DateTime.now(),
    );
    _ops.add(op);
    await _persist();
    return op;
  }

  /// Replay queued ops in order. Stops at the first failure so ordering
  /// and dependencies (note must exist before its items) are preserved.
  Future<void> flush() async {
    await _ensureLoaded();
    if (_flushing || _ops.isEmpty) return;
    _flushing = true;
    try {
      while (_ops.isNotEmpty) {
        final op = _ops.first;
        try {
          await _execute(op);
          _ops.removeAt(0);
          await _persist();
        } catch (e) {
          op.attempts++;
          debugPrint('SyncQueue: op ${op.type} failed: $e');
          break; // keep order; retry next flush
        }
      }
    } finally {
      _flushing = false;
    }
  }

  Future<void> _execute(PendingOp op) async {
    final p = op.payload;
    switch (op.type) {
      case 'create_note':
        final fields = Map<String, dynamic>.from(p)
          ..remove('client_id');
        await NotesApi.createNote(
          id: p['id'] as String?,
          clientId: p['client_id'] as String?,
          title: fields['title'] as String?,
          content: fields['content'] as String? ?? '',
          isTask: fields['is_task'] as bool? ?? false,
          status: fields['status'] as String?,
          priority: fields['priority'] as String? ?? 'none',
          dueDate: fields['due_date'] as String?,
          dueTime: fields['due_time'] as String?,
        );
      case 'update_note':
        await NotesApi.updateNote(p['id'] as String, p['fields'] as Map<String, dynamic>);
      case 'delete_note':
        await NotesApi.deleteNote(p['id'] as String);
      case 'restore_note':
        await NotesApi.restoreNote(p['id'] as String);
      case 'add_item':
        await NotesApi.addItem(
          p['note_id'] as String,
          id: p['id'] as String?,
          clientId: p['client_id'] as String,
          text: p['text'] as String,
        );
      case 'update_item':
        await NotesApi.updateItem(
          p['id'] as String,
          p['fields'] as Map<String, dynamic>,
        );
      case 'delete_item':
        await NotesApi.deleteItem(p['id'] as String);
      case 'reorder_items':
        await NotesApi.reorderItems(
          p['note_id'] as String,
          (p['ids'] as List).cast<String>(),
        );
      case 'upload_attachment':
        final filePath = p['file_path'] as String;
        final bytes = await FileStore.readBytes(filePath);
        if (bytes == null) {
          throw Exception('pending upload file missing: $filePath');
        }
        await NotesApi.uploadAttachment(
          p['note_id'] as String,
          id: p['id'] as String?,
          clientId: p['client_id'] as String,
          fileName: pp.basename(filePath),
          bytes: bytes,
        );
      case 'delete_attachment':
        await NotesApi.deleteAttachment(p['id'] as String);
      default:
        debugPrint('SyncQueue: unknown op ${op.type}');
    }
  }
}
