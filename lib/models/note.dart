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
  final String? collabProjectId;
  final String? shareNoteId;
  final String? myRole; // 'owner' | 'contributor' | 'proposer' | 'viewer'
  final String shareDefaultRole; // 'contributor' | 'proposer' | 'viewer'
  final bool isShared;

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
    this.collabProjectId,
    this.shareNoteId,
    this.myRole,
    this.shareDefaultRole = 'contributor',
    this.isShared = false,
  });

  bool get isLocked =>
      (passwordHash != null && passwordHash!.isNotEmpty) ||
      (password != null && password!.isNotEmpty);

  bool get isShareOwner => !isShared || myRole == null || myRole == 'owner';
  bool get isReadOnlyShare => isShared && myRole == 'viewer';
  bool get isProposerShare => isShared && myRole == 'proposer';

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
      collabProjectId: json['collab_project_id']?.toString(),
      shareNoteId: json['share_note_id']?.toString(),
      myRole: json['my_role']?.toString(),
      shareDefaultRole: json['share_default_role']?.toString().isNotEmpty == true
          ? json['share_default_role'].toString()
          : 'contributor',
      isShared: parseBool(json['is_shared']),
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
      'collab_project_id': collabProjectId,
      'share_note_id': shareNoteId,
      'my_role': myRole,
      'share_default_role': shareDefaultRole,
      'is_shared': isShared ? 1 : 0,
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
    String? collabProjectId,
    String? shareNoteId,
    bool clearShareNoteId = false,
    String? myRole,
    String? shareDefaultRole,
    bool? isShared,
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
      collabProjectId: collabProjectId ?? this.collabProjectId,
      shareNoteId: clearShareNoteId ? null : (shareNoteId ?? this.shareNoteId),
      myRole: myRole ?? this.myRole,
      shareDefaultRole: shareDefaultRole ?? this.shareDefaultRole,
      isShared: isShared ?? this.isShared,
    );
  }
}
