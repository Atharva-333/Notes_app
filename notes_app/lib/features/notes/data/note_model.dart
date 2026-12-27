class ChecklistItem {
  final String id;
  final String noteId;
  final String? clientId;
  final String text;
  final bool isCompleted;
  final int position;

  const ChecklistItem({
    required this.id,
    required this.noteId,
    this.clientId,
    required this.text,
    required this.isCompleted,
    required this.position,
  });

  factory ChecklistItem.fromJson(Map<String, dynamic> json) {
    return ChecklistItem(
      id: json['id'] as String,
      noteId: json['note_id'] as String? ?? '',
      clientId: json['client_id'] as String?,
      text: json['text'] as String? ?? '',
      isCompleted: json['is_completed'] as bool? ?? false,
      position: (json['position'] as num?)?.toInt() ?? 0,
    );
  }

  ChecklistItem copyWith({
    String? id,
    String? text,
    bool? isCompleted,
    int? position,
  }) {
    return ChecklistItem(
      id: id ?? this.id,
      noteId: noteId,
      clientId: clientId,
      text: text ?? this.text,
      isCompleted: isCompleted ?? this.isCompleted,
      position: position ?? this.position,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'note_id': noteId,
        'client_id': clientId,
        'text': text,
        'is_completed': isCompleted,
        'position': position,
      };
}

class Attachment {
  final String id;
  final String? clientId;
  final String storagePath;
  final String? thumbnailPath;
  final String? fileName;
  final String? mimeType;
  final int? fileSize;
  final int position;

  const Attachment({
    required this.id,
    this.clientId,
    required this.storagePath,
    this.thumbnailPath,
    this.fileName,
    this.mimeType,
    this.fileSize,
    required this.position,
  });

  factory Attachment.fromJson(Map<String, dynamic> json) {
    return Attachment(
      id: json['id'] as String,
      clientId: json['client_id'] as String?,
      storagePath: json['storage_path'] as String? ?? '',
      thumbnailPath: json['thumbnail_path'] as String?,
      fileName: json['file_name'] as String?,
      mimeType: json['mime_type'] as String?,
      fileSize: (json['file_size'] as num?)?.toInt(),
      position: (json['position'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'client_id': clientId,
        'storage_path': storagePath,
        'thumbnail_path': thumbnailPath,
        'file_name': fileName,
        'mime_type': mimeType,
        'file_size': fileSize,
        'position': position,
      };
}

/// Full note as returned by GET /api/notes/:id (includes children).
class Note {
  final String id;
  final String? clientId;
  final String? title;
  final String content;
  final bool isTask;
  final String status; // active | completed
  final String priority; // none | low | medium | high
  final String? dueDate; // 'yyyy-MM-dd'
  final String? dueTime; // 'HH:mm:ss' or 'HH:mm'
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;
  final bool isArchived;
  final int version;
  final List<ChecklistItem> checklistItems;
  final List<Attachment> attachments;

  // List-view aggregates (only present on list responses)
  final int? itemCount;
  final int? itemsDone;
  final int? attachmentCount;
  final String? thumbPath;

  const Note({
    required this.id,
    this.clientId,
    this.title,
    required this.content,
    required this.isTask,
    required this.status,
    required this.priority,
    this.dueDate,
    this.dueTime,
    required this.createdAt,
    required this.updatedAt,
    this.completedAt,
    required this.isArchived,
    required this.version,
    this.checklistItems = const [],
    this.attachments = const [],
    this.itemCount,
    this.itemsDone,
    this.attachmentCount,
    this.thumbPath,
  });

  bool get isCompleted => status == 'completed';

  factory Note.fromJson(Map<String, dynamic> json) {
    List<T> parseList<T>(String key, T Function(Map<String, dynamic>) f) {
      final v = json[key];
      if (v is! List) return const [];
      return v.map((e) => f(e as Map<String, dynamic>)).toList();
    }

    return Note(
      id: json['id'] as String,
      clientId: json['client_id'] as String?,
      title: json['title'] as String?,
      content: json['content'] as String? ?? '',
      isTask: json['is_task'] as bool? ?? false,
      status: json['status'] as String? ?? 'active',
      priority: json['priority'] as String? ?? 'none',
      dueDate: json['due_date'] as String?,
      dueTime: json['due_time'] as String?,
      createdAt:
          DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updated_at'] as String? ?? '') ??
          DateTime.now(),
      completedAt: json['completed_at'] == null
          ? null
          : DateTime.tryParse(json['completed_at'] as String),
      isArchived: json['is_archived'] as bool? ?? false,
      version: (json['version'] as num?)?.toInt() ?? 1,
      checklistItems: parseList('checklist_items', ChecklistItem.fromJson),
      attachments: parseList('attachments', Attachment.fromJson),
      itemCount: (json['item_count'] as num?)?.toInt(),
      itemsDone: (json['items_done'] as num?)?.toInt(),
      attachmentCount: (json['attachment_count'] as num?)?.toInt(),
      thumbPath: json['thumb'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'client_id': clientId,
        'title': title,
        'content': content,
        'is_task': isTask,
        'status': status,
        'priority': priority,
        'due_date': dueDate,
        'due_time': dueTime,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'completed_at': completedAt?.toIso8601String(),
        'is_archived': isArchived,
        'version': version,
        'checklist_items': checklistItems.map((e) => e.toJson()).toList(),
        'attachments': attachments.map((e) => e.toJson()).toList(),
        'item_count': itemCount,
        'items_done': itemsDone,
        'attachment_count': attachmentCount,
        'thumb': thumbPath,
      };

  Note copyWith({
    String? title,
    String? content,
    bool? isTask,
    String? status,
    String? priority,
    String? dueDate,
    String? dueTime,
    bool? isArchived,
    int? version,
    List<ChecklistItem>? checklistItems,
    List<Attachment>? attachments,
    int? itemCount,
    int? itemsDone,
    int? attachmentCount,
    String? thumbPath,
  }) {
    return Note(
      id: id,
      clientId: clientId,
      title: title ?? this.title,
      content: content ?? this.content,
      isTask: isTask ?? this.isTask,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      dueDate: dueDate ?? this.dueDate,
      dueTime: dueTime ?? this.dueTime,
      createdAt: createdAt,
      updatedAt: updatedAt,
      completedAt: completedAt,
      isArchived: isArchived ?? this.isArchived,
      version: version ?? this.version,
      checklistItems: checklistItems ?? this.checklistItems,
      attachments: attachments ?? this.attachments,
      itemCount: itemCount ?? this.itemCount,
      itemsDone: itemsDone ?? this.itemsDone,
      attachmentCount: attachmentCount ?? this.attachmentCount,
      thumbPath: thumbPath ?? this.thumbPath,
    );
  }
}
