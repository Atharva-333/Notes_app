import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../data/file_store.dart';
import '../data/note_model.dart';
import '../data/notes_api.dart';
import '../data/sync_queue.dart';
import 'notes_controller.dart';

/// Editor for one note. [noteId] == 'new' creates a note lazily on first save.
class NoteEditorScreen extends ConsumerStatefulWidget {
  final String noteId;
  const NoteEditorScreen({super.key, required this.noteId});

  @override
  ConsumerState<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends ConsumerState<NoteEditorScreen> {
  final _titleCtrl = TextEditingController();
  final _contentCtrl = TextEditingController();
  final _itemCtrl = TextEditingController();
  final _picker = ImagePicker();

  String? _noteId; // null until created
  bool _isTask = false;
  String _status = 'active';
  String _priority = 'none';
  String? _dueDate; // yyyy-MM-dd
  String? _dueTime; // HH:mm
  bool _loaded = false;
  bool _saving = false;

  Timer? _saveDebounce;

  bool get _isNew => widget.noteId == 'new';

  @override
  void initState() {
    super.initState();
    if (!_isNew) _noteId = widget.noteId;
    _titleCtrl.addListener(_scheduleSave);
    _contentCtrl.addListener(_scheduleSave);
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _titleCtrl.dispose();
    _contentCtrl.dispose();
    _itemCtrl.dispose();
    super.dispose();
  }

  // ---------- Save ----------

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 800), _persist);
  }

  Map<String, dynamic> _scalarFields() => {
        'title': _titleCtrl.text.isEmpty ? null : _titleCtrl.text,
        'content': _contentCtrl.text,
        'is_task': _isTask,
        'status': _status,
        'priority': _priority,
        'due_date': _dueDate,
        'due_time': _dueTime,
      };

  Future<void> _persist() async {
    if (_saving) return;
    _saving = true;
    try {
      if (_noteId == null) {
        final note = await ref.read(notesProvider.notifier).createNote(
              title: _titleCtrl.text.isEmpty ? null : _titleCtrl.text,
              content: _contentCtrl.text,
              isTask: _isTask,
              priority: _priority,
              dueDate: _dueDate,
              dueTime: _dueTime,
            );
        _noteId = note.id;
      } else {
        await ref
            .read(notesProvider.notifier)
            .updateNoteFields(_noteId!, _scalarFields());
      }
    } finally {
      _saving = false;
    }
  }

  /// Ensure the note row exists before child operations (items/attachments).
  Future<String> _ensureNoteId() async {
    if (_noteId != null) return _noteId!;
    await _persist();
    return _noteId!;
  }

  // ---------- Checklist ----------

  Future<void> _addItem() async {
    final text = _itemCtrl.text;
    if (text.trim().isEmpty) return;
    _itemCtrl.clear();
    final noteId = await _ensureNoteId();
    await ref.read(notesProvider.notifier).addItem(noteId, text);
  }

  Future<void> _editItem(ChecklistItem item) async {
    final ctrl = TextEditingController(text: item.text);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit item'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || result.trim().isEmpty || result == item.text) return;
    final noteId = _noteId;
    if (noteId == null) return;
    await ref
        .read(notesProvider.notifier)
        .updateItemText(noteId, item.id, result.trim());
  }

  Future<void> _moveItem(List<ChecklistItem> items, int index, int dir) async {
    final newIndex = index + dir;
    if (newIndex < 0 || newIndex >= items.length) return;
    final ids = items.map((e) => e.id).toList();
    final tmp = ids[index];
    ids[index] = ids[newIndex];
    ids[newIndex] = tmp;
    final noteId = await _ensureNoteId();
    await ref.read(notesProvider.notifier).reorderItems(noteId, ids);
  }

  // ---------- Attachments ----------

  Future<void> _pickImages() async {
    final noteId = await _ensureNoteId();
    try {
      final picked = await _picker.pickMultiImage(imageQuality: 90);
      for (final xfile in picked) {
        await _uploadOne(noteId, xfile);
      }
      ref.invalidate(noteDetailProvider(noteId));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Image pick failed: $e')));
      }
    }
  }

  Future<void> _uploadOne(String noteId, XFile xfile) async {
    final id = const Uuid().v4();
    final clientId = const Uuid().v4();
    try {
      var bytes = await xfile.readAsBytes();
      var fileName = xfile.name;

      // Compress before upload (skip tiny images / web HEIC edge cases).
      if (!kIsWeb && bytes.length > 300 * 1024) {
        try {
          final compressed = await FlutterImageCompress.compressWithList(
            bytes,
            quality: 80,
            minWidth: 1920,
            minHeight: 1920,
          );
          bytes = compressed;
          fileName = fileName.replaceAll(RegExp(r'\.[^.]+$'), '.jpg');
        } catch (_) {}
      }

      await NotesApi.uploadAttachment(
        noteId,
        id: id,
        clientId: clientId,
        fileName: fileName,
        bytes: bytes,
        mimeType: xfile.mimeType,
      );
    } catch (_) {
      // Offline or failed: persist bytes for later retry (skipped on web).
      if (kIsWeb) rethrow;
      try {
        final raw = await xfile.readAsBytes();
        final savedPath = await FileStore.savePendingUpload(
            xfile.name, raw);
        await SyncQueue.instance.enqueue('upload_attachment', {
          'note_id': noteId,
          'id': id,
          'client_id': clientId,
          'file_path': savedPath,
        });
        unawaited(SyncQueue.instance.flush());
      } catch (_) {}
    }
  }

  // ---------- Task fields ----------

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final initial = _dueDate != null ? DateTime.tryParse(_dueDate!) : null;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 10),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _dueDate =
          '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
      _scheduleSave();
    });
  }

  Future<void> _pickDueTime() async {
    final initial = _dueTime != null
        ? TimeOfDay(
            hour: int.tryParse(_dueTime!.split(':')[0]) ?? 0,
            minute: int.tryParse(_dueTime!.split(':')[1]) ?? 0,
          )
        : TimeOfDay.now();
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) return;
    setState(() {
      _dueTime =
          '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      _scheduleSave();
    });
  }

  // ---------- Build ----------

  @override
  Widget build(BuildContext context) {
    final detail = _noteId == null
        ? null
        : ref.watch(noteDetailProvider(_noteId!));

    // Hydrate local state once detail arrives.
    if (!_loaded && detail != null && detail.hasValue) {
      _loaded = true;
      final n = detail.value!;
      _titleCtrl.text = n.title ?? '';
      _contentCtrl.text = n.content;
      _isTask = n.isTask;
      _status = n.status;
      _priority = n.priority;
      _dueDate = n.dueDate;
      _dueTime = n.dueTime != null && n.dueTime!.length >= 5
          ? n.dueTime!.substring(0, 5)
          : n.dueTime;
    }

    final note = detail?.valueOrNull;
    final items = note?.checklistItems ?? const <ChecklistItem>[];
    final attachments = note?.attachments ?? const <Attachment>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew && _noteId == null ? 'New note' : 'Note'),
        actions: [
          if (_noteId != null)
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'archive') {
                  await ref.read(notesProvider.notifier).updateNoteFields(
                      _noteId!, {'is_archived': true});
                  if (context.mounted) Navigator.pop(context);
                } else if (v == 'delete') {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Delete note?'),
                      content: const Text(
                          'This will move the note to trash (soft delete).'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Delete'),
                        ),
                      ],
                    ),
                  );
                  if (ok == true && context.mounted) {
                    await ref
                        .read(notesProvider.notifier)
                        .deleteNote(_noteId!);
                    if (context.mounted) Navigator.pop(context);
                  }
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'archive', child: Text('Archive')),
                PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _titleCtrl,
            decoration: const InputDecoration(
              hintText: 'Title',
              border: InputBorder.none,
              isDense: true,
            ),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _contentCtrl,
            decoration: const InputDecoration(
              hintText: 'Write anything here...',
              border: InputBorder.none,
            ),
            minLines: 4,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            autofocus: _isNew,
          ),
          const Divider(height: 32),

          // ---- Checklist ----
          Text('CHECKLIST',
              style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 4),
          for (var i = 0; i < items.length; i++)
            _ChecklistTile(
              item: items[i],
              index: i,
              count: items.length,
              onToggle: (v) {
                final id = _noteId;
                if (id != null) {
                  ref
                      .read(notesProvider.notifier)
                      .setItemCompleted(id, items[i].id, v);
                }
              },
              onDelete: () {
                final id = _noteId;
                if (id != null) {
                  ref
                      .read(notesProvider.notifier)
                      .deleteItem(id, items[i].id);
                }
              },
              onEdit: () => _editItem(items[i]),
              onMove: (dir) => _moveItem(items, i, dir),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _itemCtrl,
                  decoration: const InputDecoration(
                    hintText: 'Add item',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _addItem(),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add),
                onPressed: _addItem,
              ),
            ],
          ),
          const Divider(height: 32),

          // ---- Task fields ----
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mark as Task'),
            value: _isTask,
            onChanged: (v) {
              setState(() {
                _isTask = v;
                if (!v) {
                  _status = 'active';
                  _priority = 'none';
                  _dueDate = null;
                  _dueTime = null;
                }
                _scheduleSave();
              });
            },
          ),
          if (_isTask) ...[
            Wrap(
              spacing: 8,
              children: [
                _chip('Status', _status == 'completed' ? 'Done' : 'Active',
                    () {
                  setState(() {
                    _status =
                        _status == 'completed' ? 'active' : 'completed';
                    _scheduleSave();
                  });
                }),
                for (final p in ['none', 'low', 'medium', 'high'])
                  ChoiceChip(
                    label: Text(p[0].toUpperCase() + p.substring(1)),
                    selected: _priority == p,
                    onSelected: (_) {
                      setState(() {
                        _priority = p;
                        _scheduleSave();
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.event),
                    label: Text(_dueDate ?? 'Due date'),
                    onPressed: _pickDueDate,
                  ),
                ),
                if (_dueDate != null)
                  IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () {
                      setState(() {
                        _dueDate = null;
                        _dueTime = null;
                        _scheduleSave();
                      });
                    },
                  ),
              ],
            ),
            if (_dueDate != null)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.schedule),
                      label: Text(_dueTime ?? 'Due time (optional)'),
                      onPressed: _pickDueTime,
                    ),
                  ),
                  if (_dueTime != null)
                    IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        setState(() {
                          _dueTime = null;
                          _scheduleSave();
                        });
                      },
                    ),
                ],
              ),
          ],
          const Divider(height: 32),

          // ---- Attachments ----
          Row(
            children: [
              Text('ATTACHMENTS',
                  style: Theme.of(context).textTheme.labelMedium),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.add_photo_alternate_outlined),
                tooltip: 'Add images',
                onPressed: _pickImages,
              ),
            ],
          ),
          if (attachments.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No images'),
            )
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate:
                  const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemCount: attachments.length,
              itemBuilder: (context, i) {
                final a = attachments[i];
                final noteId = _noteId;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      onTap: () => _viewImage(a),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: CachedNetworkImage(
                          imageUrl: a.thumbnailPath != null
                              ? NotesApi.fileUrl(a.thumbnailPath!,
                                  thumb: true)
                              : NotesApi.fileUrl(a.storagePath),
                          httpHeaders: NotesApi.authHeaders,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) =>
                              const Icon(Icons.broken_image_outlined),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 2,
                      right: 2,
                      child: GestureDetector(
                        onTap: () {
                          if (noteId != null) {
                            ref
                                .read(notesProvider.notifier)
                                .deleteAttachment(noteId, a.id);
                          }
                        },
                        child: Container(
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.close,
                              size: 16, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _chip(String label, String value, VoidCallback onTap) {
    return ActionChip(
      label: Text('$label: $value'),
      onPressed: onTap,
    );
  }

  void _viewImage(Attachment a) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(backgroundColor: Colors.black),
          body: Center(
            child: InteractiveViewer(
              child: CachedNetworkImage(
                imageUrl: NotesApi.fileUrl(a.storagePath),
                httpHeaders: NotesApi.authHeaders,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChecklistTile extends StatelessWidget {
  final ChecklistItem item;
  final int index;
  final int count;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;
  final VoidCallback onEdit;
  final ValueChanged<int> onMove;

  const _ChecklistTile({
    required this.item,
    required this.index,
    required this.count,
    required this.onToggle,
    required this.onDelete,
    required this.onEdit,
    required this.onMove,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Checkbox(
          value: item.isCompleted,
          onChanged: (v) => onToggle(v ?? false),
          visualDensity: VisualDensity.compact,
        ),
        Expanded(
          child: GestureDetector(
            onTap: onEdit,
            child: Text(
              item.text,
              style: TextStyle(
                decoration:
                    item.isCompleted ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.arrow_upward, size: 16),
          visualDensity: VisualDensity.compact,
          onPressed: index > 0 ? () => onMove(-1) : null,
        ),
        IconButton(
          icon: const Icon(Icons.arrow_downward, size: 16),
          visualDensity: VisualDensity.compact,
          onPressed: index < count - 1 ? () => onMove(1) : null,
        ),
        IconButton(
          icon: const Icon(Icons.delete_outline, size: 18),
          visualDensity: VisualDensity.compact,
          onPressed: onDelete,
        ),
      ],
    );
  }
}
