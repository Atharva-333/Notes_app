import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/local_store.dart';
import '../data/note_model.dart';
import '../data/notes_api.dart';
import '../data/realtime_service.dart';
import '../data/sync_queue.dart';

// ---------- Filter / search / connection state ----------
final filterProvider = StateProvider<String>((ref) => 'all');
final searchProvider = StateProvider<String>((ref) => '');
final connectionProvider = StateProvider<bool>((ref) => false);

const availableFilters = [
  'all',
  'tasks',
  'active_tasks',
  'today',
  'upcoming',
  'overdue',
  'completed',
  'archived',
];

// ---------- Notes list (local-first) ----------
final notesProvider =
    AsyncNotifierProvider<NotesController, List<Note>>(NotesController.new);

class NotesController extends AsyncNotifier<List<Note>> {
  StreamSubscription? _wsSub;
  StreamSubscription? _connSub;
  StreamSubscription? _discSub;
  Timer? _refreshDebounce;
  bool _wired = false;
  bool _disposed = false;

  @override
  Future<List<Note>> build() async {
    // Rebuilds (and refetches) when filter/search/connection change.
    ref.watch(filterProvider);
    ref.watch(searchProvider);
    ref.watch(connectionProvider);
    _ensureWired();

    // Serve cached list instantly, then reconcile with the server.
    final cached = await LocalStore.cachedNotes();
    if (cached.isNotEmpty) {
      unawaited(_syncFromServer());
      return cached;
    }
    return _syncFromServer();
  }

  void _ensureWired() {
    if (_wired) return;
    _wired = true;
    final rt = RealtimeService.instance;
    rt.connect();
    _wsSub = rt.events.listen(_onEvent);
    _connSub = rt.onConnected.listen((_) {
      ref.read(connectionProvider.notifier).state = true;
      // Reconnected -> replay offline ops, then refresh.
      SyncQueue.instance.flush().then((_) => refresh());
    });
    _discSub = rt.onDisconnected.listen((_) {
      ref.read(connectionProvider.notifier).state = false;
    });
    // Initial flush + reconcile.
    SyncQueue.instance.flush().then((_) => refresh());
    ref.onDispose(() {
      _disposed = true;
      _wsSub?.cancel();
      _connSub?.cancel();
      _discSub?.cancel();
      _refreshDebounce?.cancel();
    });
  }

  void _onEvent(Map<String, dynamic> event) {
    final type = event['type'];
    if (type == 'note.upsert' || type == 'note.delete') {
      _refreshDebounce?.cancel();
      _refreshDebounce = Timer(const Duration(milliseconds: 300), () {
        SyncQueue.instance.flush().then((_) => refresh());
      });
      final noteId = event['noteId'] as String?;
      if (noteId != null) ref.invalidate(noteDetailProvider(noteId));
    }
  }

  Future<List<Note>> _syncFromServer() async {
    try {
      final list = await NotesApi.listNotes(
        filter: ref.read(filterProvider),
        q: ref.read(searchProvider),
      );
      await LocalStore.saveNotes(list);
      if (_disposed) return list;
      state = AsyncData(list);
      return list;
    } catch (e, st) {
      // Offline with cache: keep serving cache.
      final cached = await LocalStore.cachedNotes();
      if (cached.isNotEmpty) {
        if (_disposed) return cached;
        state = AsyncData(cached);
        return cached;
      }
      if (_disposed) return const [];
      state = AsyncError(e, st);
      return const [];
    }
  }

  Future<void> refresh() async {
    await _syncFromServer();
  }

  // ---------- Local helpers ----------

  void _applyLocal(List<Note> Function(List<Note>) update) {
    final current = state.valueOrNull ?? const <Note>[];
    state = AsyncData(update(current));
  }

  // ---------- Mutations: local first, queue second ----------

  /// Create a note locally (instant) and queue the sync op.
  Future<Note> createNote({
    String? title,
    String content = '',
    bool isTask = false,
    String priority = 'none',
    String? dueDate,
    String? dueTime,
  }) async {
    final id = const Uuid().v4();
    final clientId = const Uuid().v4();
    final note = Note(
      id: id,
      clientId: clientId,
      title: title,
      content: content,
      isTask: isTask,
      status: 'active',
      priority: priority,
      dueDate: dueDate,
      dueTime: dueTime,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      isArchived: false,
      version: 1,
    );
    _applyLocal((list) => [note, ...list]);
    await LocalStore.upsertCachedNote(note);
    await LocalStore.saveDetail(note);
    await SyncQueue.instance.enqueue('create_note', {
      'id': id,
      'client_id': clientId,
      'title': title,
      'content': content,
      'is_task': isTask,
      'priority': priority,
      'due_date': dueDate,
      'due_time': dueTime,
    });
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
    return note;
  }

  /// Update scalar note fields locally, then queue.
  Future<void> updateNoteFields(String id, Map<String, dynamic> fields) async {
    _applyLocal((list) => [
          for (final n in list)
            if (n.id == id)
              Note.fromJson({...n.toJson(), ...fields})
            else
              n,
        ]);
    await LocalStore.applyLocalUpdate(id, fields);
    await SyncQueue.instance.enqueue('update_note', {'id': id, 'fields': fields});
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }

  Future<void> setTaskCompleted(String id, bool completed) {
    return updateNoteFields(id, {'status': completed ? 'completed' : 'active'});
  }

  Future<void> deleteNote(String id) async {
    _applyLocal((list) => list.where((n) => n.id != id).toList());
    await LocalStore.removeCachedNote(id);
    await LocalStore.removeDetail(id);
    await SyncQueue.instance.enqueue('delete_note', {'id': id});
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
    ref.invalidate(noteDetailProvider(id));
  }

  // ---------- Checklist (local-first via detail cache) ----------

  Future<void> addItem(String noteId, String text) async {
    final id = const Uuid().v4();
    final clientId = const Uuid().v4();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    // Apply locally to the cached detail.
    final detail = await LocalStore.cachedDetail(noteId);
    if (detail != null) {
      final items = [
        ...detail.checklistItems,
        ChecklistItem(
          id: id,
          noteId: noteId,
          clientId: clientId,
          text: trimmed,
          isCompleted: false,
          position: detail.checklistItems.length,
        ),
      ];
      await LocalStore.saveDetail(detail.copyWith(checklistItems: items));
    }
    ref.invalidate(noteDetailProvider(noteId));

    await SyncQueue.instance.enqueue('add_item', {
      'note_id': noteId,
      'id': id,
      'client_id': clientId,
      'text': trimmed,
    });
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }

  Future<void> setItemCompleted(String noteId, String itemId, bool value) {
    return _updateItem(noteId, itemId, {'is_completed': value});
  }

  Future<void> updateItemText(String noteId, String itemId, String text) {
    return _updateItem(noteId, itemId, {'text': text});
  }

  Future<void> _updateItem(
    String noteId,
    String itemId,
    Map<String, dynamic> fields,
  ) async {
    final detail = await LocalStore.cachedDetail(noteId);
    if (detail != null) {
      final items = [
        for (final it in detail.checklistItems)
          if (it.id == itemId)
            ChecklistItem.fromJson({...it.toJson(), ...fields})
          else
            it,
      ];
      await LocalStore.saveDetail(detail.copyWith(checklistItems: items));
    }
    ref.invalidate(noteDetailProvider(noteId));

    await SyncQueue.instance.enqueue('update_item', {'id': itemId, 'fields': fields});
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }

  Future<void> deleteItem(String noteId, String itemId) async {
    final detail = await LocalStore.cachedDetail(noteId);
    if (detail != null) {
      await LocalStore.saveDetail(detail.copyWith(
        checklistItems:
            detail.checklistItems.where((e) => e.id != itemId).toList(),
      ));
    }
    ref.invalidate(noteDetailProvider(noteId));

    await SyncQueue.instance.enqueue('delete_item', {'id': itemId});
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }

  Future<void> reorderItems(String noteId, List<String> orderedIds) async {
    final detail = await LocalStore.cachedDetail(noteId);
    if (detail != null) {
      final byId = {for (final it in detail.checklistItems) it.id: it};
      final items = [
        for (var i = 0; i < orderedIds.length; i++)
          if (byId[orderedIds[i]] != null)
            byId[orderedIds[i]]!.copyWith(position: i),
      ];
      await LocalStore.saveDetail(detail.copyWith(checklistItems: items));
    }
    ref.invalidate(noteDetailProvider(noteId));

    await SyncQueue.instance.enqueue('reorder_items', {
      'note_id': noteId,
      'ids': orderedIds,
    });
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }

  // ---------- Attachments ----------

  Future<void> deleteAttachment(String noteId, String attachmentId) async {
    final detail = await LocalStore.cachedDetail(noteId);
    if (detail != null) {
      await LocalStore.saveDetail(detail.copyWith(
        attachments:
            detail.attachments.where((e) => e.id != attachmentId).toList(),
      ));
    }
    ref.invalidate(noteDetailProvider(noteId));

    await SyncQueue.instance.enqueue(
        'delete_attachment', {'id': attachmentId});
    unawaited(SyncQueue.instance.flush().then((_) => refresh()));
  }
}

// ---------- Note detail (editor): online -> remote, offline -> cache ----------
final noteDetailProvider =
    FutureProvider.family<Note, String>((ref, id) async {
  final online = ref.watch(connectionProvider);
  if (online) {
    try {
      final note = await NotesApi.getNote(id);
      await LocalStore.saveDetail(note);
      return note;
    } catch (_) {
      // Fall through to cache on network failure.
    }
  }
  final cached = await LocalStore.cachedDetail(id);
  if (cached != null) return cached;
  // No cache: last resort network attempt (may still be connecting).
  final note = await NotesApi.getNote(id);
  await LocalStore.saveDetail(note);
  return note;
});
