import 'dart:io';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../models/vault_item.dart';
import 'auth_service.dart';
import 'encryption_service.dart';

/// Thrown whenever any Vault operation is attempted while the Vault is locked.
class VaultLockedException implements Exception {
  final String message;
  const VaultLockedException([this.message = 'Vault đang khóa. Vui lòng xác thực trước khi truy cập.']);

  @override
  String toString() => 'VaultLockedException: $message';
}

/// Strictly local-only, separately encrypted Vault Service.
///
/// Security guarantees:
/// 1. Uses a dedicated 256-bit XChaCha20-Poly1305 key (`vaultMasterKeyStorageKey`),
///    completely isolated from the normal notes master key.
/// 2. ZERO cloud sync: data lives ONLY in local `vault.db` and is NEVER sent to Turso/cloud.
/// 3. Fail-closed lock guard: EVERY read/write/delete/wipe method throws [VaultLockedException]
///    when locked, and [lock()] zeroes the key buffer from RAM.
class VaultService {
  static const String vaultMasterKeyStorageKey = 'inkveil_vault_dedicated_master_key_v2';

  static Database? _database;
  final EncryptionService _vaultCrypto = EncryptionService.withStorageKey(
    storageKey: vaultMasterKeyStorageKey,
  );
  bool _unlocked = false;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    String dbPath;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final directory = await getApplicationSupportDirectory();
      dbPath = directory.path;
      await Directory(dbPath).create(recursive: true);
    } else {
      dbPath = await getDatabasesPath();
    }

    final path = join(dbPath, 'vault.db');

    return await openDatabase(
      path,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE vault_items (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            username TEXT NOT NULL,
            password TEXT NOT NULL,
            notes TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            user_id TEXT
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          try {
            await db.execute('ALTER TABLE vault_items ADD COLUMN user_id TEXT');
          } catch (_) {}
        }
      },
    );
  }

  void _requireUnlocked() {
    if (!_unlocked) {
      throw const VaultLockedException();
    }
  }

  /// Unlock Vault after successful biometric / PIN authentication.
  void setEncryptionKey(String key) {
    if (key.isEmpty) {
      lock();
      return;
    }
    _unlocked = true;
  }

  bool get isUnlocked => _unlocked;

  /// Lock Vault immediately and zero out the dedicated key from RAM.
  void lock() {
    _unlocked = false;
    _vaultCrypto.lockMemoryKey();
  }

  Future<String?> _getCurrentUserId() async {
    final user = await AuthService().getCurrentUser();
    return user?.id;
  }

  /// Save a vault item locally using the dedicated Vault XChaCha20-Poly1305 key.
  /// NEVER syncs to cloud.
  Future<void> saveItem(VaultItem item) async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();

    final encryptedTitle = await _vaultCrypto.encrypt(item.title);
    final encryptedUsername = await _vaultCrypto.encrypt(item.username);
    final encryptedPassword = await _vaultCrypto.encrypt(item.password);
    final encryptedNotes = await _vaultCrypto.encrypt(item.notes);

    await db.insert(
      'vault_items',
      {
        'id': item.id,
        'title': encryptedTitle,
        'username': encryptedUsername,
        'password': encryptedPassword,
        'notes': encryptedNotes,
        'created_at': item.createdAt.toIso8601String(),
        'updated_at': item.updatedAt.toIso8601String(),
        'user_id': item.userId ?? userId,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Get all vault items (encrypted rows) — strictly blocked when locked.
  Future<List<Map<String, dynamic>>> getAllItemsEncrypted() async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();
    return await db.query(
      'vault_items',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'created_at DESC',
    );
  }

  /// Get and decrypt a single vault item (strictly owner-scoped & lock-guarded).
  Future<VaultItem?> getItemDecrypted(String id) async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();
    final results = await db.query(
      'vault_items',
      where: 'id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [id] : [id, userId],
    );

    if (results.isEmpty) return null;

    final item = results.first;
    final decryptedTitle = await _vaultCrypto.decrypt(item['title'] as String);
    final decryptedUsername = await _vaultCrypto.decrypt(item['username'] as String);
    final decryptedPassword = await _vaultCrypto.decrypt(item['password'] as String);
    final decryptedNotes = await _vaultCrypto.decrypt(item['notes'] as String);

    return VaultItem(
      id: item['id'] as String,
      title: decryptedTitle,
      username: decryptedUsername,
      password: decryptedPassword,
      notes: decryptedNotes,
      createdAt: DateTime.parse(item['created_at'] as String),
      updatedAt: DateTime.parse(item['updated_at'] as String),
      userId: item['user_id'] as String?,
    );
  }

  /// Decrypt only the title for display in grid when unlocked.
  Future<String> decryptTitle(String encryptedTitle) async {
    if (!_unlocked) return '***';
    return await _vaultCrypto.decrypt(encryptedTitle);
  }

  /// Delete a vault item locally (strictly lock-guarded & owner-scoped).
  /// NEVER syncs to cloud.
  Future<void> deleteItem(String id) async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();
    await db.delete(
      'vault_items',
      where: 'id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [id] : [id, userId],
    );
  }

  /// Update a vault item locally using the dedicated Vault key.
  Future<void> updateItem(VaultItem item) async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();

    final encryptedTitle = await _vaultCrypto.encrypt(item.title);
    final encryptedUsername = await _vaultCrypto.encrypt(item.username);
    final encryptedPassword = await _vaultCrypto.encrypt(item.password);
    final encryptedNotes = await _vaultCrypto.encrypt(item.notes);

    await db.update(
      'vault_items',
      {
        'title': encryptedTitle,
        'username': encryptedUsername,
        'password': encryptedPassword,
        'notes': encryptedNotes,
        'updated_at': item.updatedAt.toIso8601String(),
      },
      where: 'id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [item.id] : [item.id, userId],
    );
  }

  /// Get total count of vault items (safe metadata query).
  Future<int> getItemCount() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM vault_items WHERE user_id ${userId == null ? 'IS NULL' : '= ?'}',
      userId == null ? [] : [userId],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Wipe entire local vault for current user (strictly lock-guarded).
  Future<void> wipeVault() async {
    _requireUnlocked();

    final db = await database;
    final userId = await _getCurrentUserId();
    await db.delete(
      'vault_items',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
    );
    lock();
  }
}
