 import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// Model for secure vault items (credentials, passwords, etc.)
/// All sensitive fields are stored encrypted
class VaultItem {
  final String id;
  final String title;        // Encrypted
  final String username;     // Encrypted
  final String password;     // Encrypted
  final String notes;        // Encrypted
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? userId;

  VaultItem({
    String? id,
    required this.title,
    required this.username,
    required this.password,
    this.notes = '',
    DateTime? createdAt,
    DateTime? updatedAt,
    this.userId,
  })  : id = id ?? _uuid.v4(),
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  factory VaultItem.fromJson(Map<String, dynamic> json) {
    return VaultItem(
      id: json['id'] as String,
      title: json['title'] as String,
      username: json['username'] as String,
      password: json['password'] as String,
      notes: json['notes'] as String? ?? '',
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
      userId: json['user_id'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'username': username,
      'password': password,
      'notes': notes,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'user_id': userId,
    };
  }

  VaultItem copyWith({
    String? title,
    String? username,
    String? password,
    String? notes,
    DateTime? updatedAt,
    String? userId,
  }) {
    return VaultItem(
      id: id,
      title: title ?? this.title,
      username: username ?? this.username,
      password: password ?? this.password,
      notes: notes ?? this.notes,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
      userId: userId ?? this.userId,
    );
  }
}
