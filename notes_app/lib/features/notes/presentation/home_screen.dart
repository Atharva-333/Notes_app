import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/note_model.dart';
import '../data/notes_api.dart';
import 'notes_controller.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(searchProvider.notifier).state = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final notes = ref.watch(notesProvider);
    final filter = ref.watch(filterProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Notes')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextField(
              controller: _searchCtrl,
              decoration: const InputDecoration(
                hintText: 'Search notes, tasks, checklists...',
                prefixIcon: Icon(Icons.search),
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: _onSearchChanged,
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              itemCount: availableFilters.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final f = availableFilters[i];
                return ChoiceChip(
                  label: Text(_filterLabel(f)),
                  selected: filter == f,
                  onSelected: (_) =>
                      ref.read(filterProvider.notifier).state = f,
                );
              },
            ),
          ),
          Expanded(
            child: notes.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Error: $e', textAlign: TextAlign.center),
                    TextButton(
                      onPressed: () => ref.read(notesProvider.notifier).refresh(),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
              data: (list) => list.isEmpty
                  ? const Center(child: Text('No notes'))
                  : RefreshIndicator(
                      onRefresh: () =>
                          ref.read(notesProvider.notifier).refresh(),
                      child: ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (context, i) =>
                            _NoteCard(note: list[i]),
                      ),
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/note/new'),
        child: const Icon(Icons.add),
      ),
    );
  }

  String _filterLabel(String f) => switch (f) {
        'all' => 'All',
        'tasks' => 'Tasks',
        'active_tasks' => 'Active',
        'today' => 'Today',
        'upcoming' => 'Upcoming',
        'overdue' => 'Overdue',
        'completed' => 'Done',
        'archived' => 'Archived',
        _ => f,
      };
}

class _NoteCard extends ConsumerWidget {
  final Note note;
  const _NoteCard({required this.note});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final preview = note.content.isNotEmpty
        ? note.content
        : (note.title ?? '');
    final hasChecklist = (note.itemCount ?? 0) > 0;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/note/${note.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (note.isTask)
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 8),
                  child: GestureDetector(
                    onTap: () => ref
                        .read(notesProvider.notifier)
                        .setTaskCompleted(note.id, !note.isCompleted),
                    child: Icon(
                      note.isCompleted
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 22,
                      color: note.isCompleted
                          ? Colors.green
                          : _priorityColor(note.priority, theme),
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (note.title != null && note.title!.isNotEmpty)
                      Text(
                        note.title!,
                        style: theme.textTheme.titleSmall
                            ?.copyWith(
                              decoration: note.isCompleted
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (preview.isNotEmpty)
                      Text(
                        preview,
                        style: theme.textTheme.bodyMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (hasChecklist)
                          Text(
                            '${note.itemsDone}/${note.itemCount}',
                            style: theme.textTheme.labelSmall,
                          ),
                        if ((note.attachmentCount ?? 0) > 0)
                          Icon(Icons.image_outlined,
                              size: 14, color: theme.hintColor),
                        if (note.priority != 'none')
                          _PriorityDot(priority: note.priority),
                        if (note.dueDate != null)
                          Text(
                            _formatDue(note.dueDate!, note.dueTime),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: note.isTask &&
                                      note.status == 'active' &&
                                      _isOverdue(note.dueDate!)
                                  ? Colors.red
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (note.thumbPath != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: CachedNetworkImage(
                    imageUrl: NotesApi.fileUrl(note.thumbPath!, thumb: true),
                    httpHeaders: NotesApi.authHeaders,
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool _isOverdue(String dueDate) {
    final due = DateTime.tryParse(dueDate);
    if (due == null) return false;
    final now = DateTime.now();
    return DateTime(due.year, due.month, due.day)
        .isBefore(DateTime(now.year, now.month, now.day));
  }

  String _formatDue(String dueDate, String? dueTime) {
    final due = DateTime.tryParse(dueDate);
    if (due == null) return dueDate;
    final d = '${due.day}/${due.month}';
    if (dueTime == null) return d;
    final t = dueTime.length >= 5 ? dueTime.substring(0, 5) : dueTime;
    return '$d $t';
  }

  Color _priorityColor(String priority, ThemeData theme) {
    return switch (priority) {
      'high' => Colors.red,
      'medium' => Colors.orange,
      'low' => Colors.blue,
      _ => theme.hintColor,
    };
  }
}

class _PriorityDot extends StatelessWidget {
  final String priority;
  const _PriorityDot({required this.priority});

  @override
  Widget build(BuildContext context) {
    final color = switch (priority) {
      'high' => Colors.red,
      'medium' => Colors.orange,
      'low' => Colors.blue,
      _ => Colors.grey,
    };
    return Icon(Icons.flag, size: 14, color: color);
  }
}
