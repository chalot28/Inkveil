import 'dart:convert';

class Note {
  final int? id;
  final String title;
  final String content;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? password;
  final String? passwordHash;
  final String? encryptedContent;
  final DateTime? deletedAt;
  final bool isFavorite;
  final bool isPinned;
  final bool isVault;
  final List<String> tags;
  final String? userId;

  Note({
    this.id,
    required this.title,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
    this.password,
    this.passwordHash,
    this.encryptedContent,
    this.deletedAt,
    this.isFavorite = false,
    this.isPinned = false,
    this.isVault = false,
    this.tags = const [],
    this.userId,
  });

  bool get isLocked =>
      (passwordHash != null && passwordHash!.isNotEmpty) ||
      (password != null && password!.isNotEmpty);

  factory Note.fromJson(Map<String, dynamic> json) {
    int? parsedId;
    if (json['id'] != null) {
      if (json['id'] is int) {
        parsedId = json['id'] as int;
      } else {
        parsedId = int.tryParse(json['id'].toString());
      }
    }

    List<String> parsedTags = const [];
    final rawTags = json['tags'];
    if (rawTags is List) {
      parsedTags = rawTags.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
    } else if (rawTags is String && rawTags.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTags);
        if (decoded is List) {
          parsedTags = decoded.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
        }
      } catch (_) {
        parsedTags = rawTags
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    }

    bool parseBool(dynamic val) =>
        val == 1 || val == true || val == '1' || val == 'true';

    return Note(
      id: parsedId,
      title: json['title']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ?? DateTime.now(),
      updatedAt: DateTime.tryParse(json['updated_at']?.toString() ?? '') ?? DateTime.now(),
      password: json['password']?.toString(),
      passwordHash: json['password_hash']?.toString(),
      encryptedContent: json['encrypted_content']?.toString(),
      deletedAt: json['deleted_at'] != null
          ? DateTime.tryParse(json['deleted_at'].toString())
          : null,
      isFavorite: parseBool(json['is_favorite']),
      isPinned: parseBool(json['is_pinned']),
      isVault: parseBool(json['is_vault']),
      tags: parsedTags,
      userId: json['user_id']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'content': content,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'password': password,
      'password_hash': passwordHash,
      'encrypted_content': encryptedContent,
      'deleted_at': deletedAt?.toIso8601String(),
      'is_favorite': isFavorite ? 1 : 0,
      'is_pinned': isPinned ? 1 : 0,
      'is_vault': isVault ? 1 : 0,
      'tags': jsonEncode(tags),
      'user_id': userId,
    };
  }

  Note copyWith({
    int? id,
    String? title,
    String? content,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? password,
    bool clearPassword = false,
    String? passwordHash,
    bool clearPasswordHash = false,
    String? encryptedContent,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    bool? isFavorite,
    bool? isPinned,
    bool? isVault,
    List<String>? tags,
    String? userId,
  }) {
    return Note(
      id: id ?? this.id,
      title: title ?? this.title,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      password: clearPassword ? null : (password ?? this.password),
      passwordHash: clearPasswordHash ? null : (passwordHash ?? this.passwordHash),
      encryptedContent: encryptedContent ?? this.encryptedContent,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      isFavorite: isFavorite ?? this.isFavorite,
      isPinned: isPinned ?? this.isPinned,
      isVault: isVault ?? this.isVault,
      tags: tags ?? this.tags,
      userId: userId ?? this.userId,
    );
  }
}
