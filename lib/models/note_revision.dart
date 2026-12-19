class NoteRevision {
  final int? id;
  final int noteId;
  final String title;
  final String content;
  final String label;
  final DateTime savedAt;

  const NoteRevision({
    this.id,
    required this.noteId,
    required this.title,
    required this.content,
    required this.label,
    required this.savedAt,
  });

  factory NoteRevision.fromJson(Map<String, dynamic> json) {
    return NoteRevision(
      id: json['id'] as int?,
      noteId: json['note_id'] as int,
      title: json['title']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      label: json['label']?.toString() ?? 'Đã lưu',
      savedAt: DateTime.tryParse(json['saved_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'note_id': noteId,
        'title': title,
        'content': content,
        'label': label,
        'saved_at': savedAt.toIso8601String(),
      };
}
