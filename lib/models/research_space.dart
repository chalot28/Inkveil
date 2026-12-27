/// A persistent Research Space (Workspace) grouping shared local documents,
/// multiple sub-chat threads, and a shared self-learning Notebook (facts & lessons).
class ResearchSpace {
  final int? id;
  final String title;
  final String description;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? userId;

  const ResearchSpace({
    this.id,
    required this.title,
    this.description = '',
    required this.createdAt,
    required this.updatedAt,
    this.userId,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'title': title,
        'description': description,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'user_id': userId,
      };

  factory ResearchSpace.fromMap(Map<String, dynamic> map) {
    return ResearchSpace(
      id: (map['id'] as num?)?.toInt(),
      title: (map['title'] ?? '').toString(),
      description: (map['description'] ?? '').toString(),
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now(),
      updatedAt: DateTime.tryParse((map['updated_at'] ?? '').toString()) ??
          DateTime.now(),
      userId: map['user_id']?.toString(),
    );
  }
}

/// A structured memory entry inside a Research Space's Notebook ("Sổ tay AI").
/// Categories:
/// - `fact`: User-stated or verified fact (e.g. "Hằng phụ trách dự án A")
/// - `lesson`: Research strategy, pitfall, or mistake to avoid next time
/// - `decision`: Confirmed conclusion / decision across threads
/// - `open_question`: Unresolved question to follow up on
class SpaceMemoryEntry {
  final int? id;
  final int spaceId;
  final int? sessionId;
  final String category; // 'fact', 'lesson', 'decision', 'open_question'
  final String topic;
  final String content;
  final DateTime createdAt;
  final String? userId;

  const SpaceMemoryEntry({
    this.id,
    required this.spaceId,
    this.sessionId,
    required this.category,
    required this.topic,
    required this.content,
    required this.createdAt,
    this.userId,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'space_id': spaceId,
        'session_id': sessionId,
        'category': category,
        'topic': topic,
        'content': content,
        'created_at': createdAt.toIso8601String(),
        'user_id': userId,
      };

  factory SpaceMemoryEntry.fromMap(Map<String, dynamic> map) {
    return SpaceMemoryEntry(
      id: (map['id'] as num?)?.toInt(),
      spaceId: (map['space_id'] as num).toInt(),
      sessionId: (map['session_id'] as num?)?.toInt(),
      category: (map['category'] ?? 'fact').toString(),
      topic: (map['topic'] ?? '').toString(),
      content: (map['content'] ?? '').toString(),
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now(),
      userId: map['user_id']?.toString(),
    );
  }

  String get categoryLabel => switch (category) {
        'lesson' => 'Kinh nghiệm / Lỗi cần tránh',
        'decision' => 'Quyết định đã chốt',
        'open_question' => 'Câu hỏi mở',
        _ => 'Sự thật đã ghi nhận',
      };
}
