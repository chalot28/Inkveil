import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:uuid/uuid.dart';
import '../models/user.dart';
import 'local_database_service.dart';
import 'encryption_service.dart';
import 'turso_service.dart';
import 'worker_api_client.dart';

class AuthService extends ChangeNotifier {
  static const String _userKey = 'current_user';
  static final AuthService _instance = AuthService._internal();

  factory AuthService() {
    return _instance;
  }

  AuthService._internal();

  User? _currentUser;
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: ['email', 'profile'],
  );
  
  final EncryptionService _encryptionService = EncryptionService();
  final TursoService _tursoService = TursoService();
  final WorkerApiClient _workerClient = WorkerApiClient();

  Future<User?> getCurrentUser() async {
    if (_currentUser != null) return _currentUser;

    final prefs = await SharedPreferences.getInstance();
    final userStr = prefs.getString(_userKey);
    if (userStr != null) {
      _currentUser = User.fromJson(jsonDecode(userStr));
    }
    return _currentUser;
  }

  /// Migrate orphan data (data with userId = null) to current user
  Future<void> _migrateOrphanData(String userId) async {
    try {
      print('🔄 Migrating orphan data to user: $userId');
      final localDb = LocalDatabaseService();
      final db = await localDb.database;

      // Migrate notes without user_id
      final orphanNotesCount = await db.rawUpdate(
        'UPDATE notes SET user_id = ? WHERE user_id IS NULL',
        [userId],
      );
      print('✅ Migrated $orphanNotesCount orphan notes');

      // Migrate chat sessions without user_id
      final orphanSessionsCount = await db.rawUpdate(
        'UPDATE chat_sessions SET user_id = ? WHERE user_id IS NULL',
        [userId],
      );
      print('✅ Migrated $orphanSessionsCount orphan chat sessions');

      // Migrate chat history without user_id
      final orphanChatsCount = await db.rawUpdate(
        'UPDATE chat_history SET user_id = ? WHERE user_id IS NULL',
        [userId],
      );
      print('✅ Migrated $orphanChatsCount orphan chat messages');

      // Migrate AI settings without user_id
      final orphanSettingsCount = await db.rawUpdate(
        'UPDATE ai_settings SET user_id = ? WHERE user_id IS NULL',
        [userId],
      );
      print('✅ Migrated $orphanSettingsCount orphan AI settings');

    } catch (e) {
      print('❌ Error migrating orphan data: $e');
    }
  }

  /// Login with username and password (Verify via secure Worker PBKDF2 when configured)
  Future<bool> login(String username, String password) async {
    try {
      print('🔐 Attempting login for: $username');

      if (!_workerClient.isConfigured) {
        _workerClient.lastAuthError =
            'Chưa cấu hình APP_SIGNING_SECRET. Hãy chạy app kèm --dart-define=APP_SIGNING_SECRET=...';
        return false;
      }

      if (_workerClient.isConfigured) {
        final result = await _workerClient.login(username: username, password: password);
        if (result == null || result['user'] == null) {
          print('❌ Worker login failed');
          return false;
        }
        final u = result['user'] as Map<String, dynamic>;

        // Seamless Zero-Knowledge multi-device E2EE key sync:
        // If server has a wrapped master key, unwrap & install automatically.
        // If not yet uploaded (legacy account), wrap local key & upload silently.
        final serverWrappedKey = u['encrypted_master_key'] as String?;
        try {
          if (serverWrappedKey != null && serverWrappedKey.isNotEmpty) {
            await _encryptionService.unwrapAndInstallMasterKeyWithPassword(
              password,
              serverWrappedKey,
            );
            print('✅ Auto-synced E2EE master key from cloud');
          } else {
            final wrapped = await _encryptionService.wrapMasterKeyWithPassword(password);
            await _workerClient.uploadKeyBundle(wrapped);
            print('✅ Uploaded wrapped E2EE master key for multi-device sync');
          }
        } catch (e) {
          print('⚠️ E2EE key sync warning: $e');
        }

        final user = User(
          id: u['id'].toString(),
          username: u['username'].toString(),
          email: u['email']?.toString(),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_userKey, jsonEncode(user.toJson()));
        _currentUser = user;
        await _migrateOrphanData(user.id);
        notifyListeners();
        return true;
      }

      // Ensure Turso is ready (legacy dev fallback)
      await _tursoService.initializeDatabase();
      
      // Get user from Turso
      final userData = await _tursoService.getUser(username);
      
      if (userData == null) {
        print('❌ User not found');
        return false;
      }

      final storedEncryptedPassword = userData['password'] as String;
      
      // Decrypt stored password to compare
      final decryptedPassword = await _encryptionService.decrypt(storedEncryptedPassword);
      
      if (decryptedPassword != password) {
        print('❌ Incorrect password');
        return false;
      }

      // Success
      final user = User(
        id: userData['id'],
        username: userData['username'],
        email: userData['email'],
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_userKey, jsonEncode(user.toJson()));
      _currentUser = user;

      // Migrate orphan data to this user
      await _migrateOrphanData(user.id);

      notifyListeners();
      return true;
    } catch (e) {
      print('❌ Login error: $e');
      return false;
    }
  }

  /// Register new user (Hashed with PBKDF2-SHA256 on Worker when configured)
  Future<bool> register(String username, String password) async {
    try {
      print('📝 Registering user: $username');

      if (_workerClient.isConfigured) {
        String? wrappedMasterKey;
        try {
          wrappedMasterKey = await _encryptionService.wrapMasterKeyWithPassword(password);
        } catch (e) {
          print('⚠️ Could not wrap master key during register: $e');
        }
        final result = await _workerClient.register(
          username: username,
          password: password,
          encryptedMasterKey: wrappedMasterKey,
        );
        if (result == null || result['user'] == null) {
          print('❌ Worker register failed');
          return false;
        }
        final u = result['user'] as Map<String, dynamic>;
        final user = User(
          id: u['id'].toString(),
          username: u['username'].toString(),
          email: u['email']?.toString(),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_userKey, jsonEncode(user.toJson()));
        _currentUser = user;
        await _migrateOrphanData(user.id);
        notifyListeners();
        return true;
      }

      // Ensure Turso is ready (legacy dev fallback)
      await _tursoService.initializeDatabase();
      
      // Check if user exists
      final existing = await _tursoService.getUser(username);
      if (existing != null) {
        print('❌ Username already exists');
        return false;
      }

      // Encrypt password before sending to server
      final encryptedPassword = await _encryptionService.encrypt(password);
      
      // Create user record
      final userId = const Uuid().v4();
      final success = await _tursoService.registerUser(userId, username, encryptedPassword);
      
      if (!success) {
        print('❌ Failed to register user in Turso');
        return false;
      }

      final user = User(
        id: userId,
        username: username,
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_userKey, jsonEncode(user.toJson()));
      _currentUser = user;

      // Migrate orphan data to this user
      await _migrateOrphanData(user.id);

      notifyListeners();
      return true;
    } catch (e) {
      print('❌ Register error: $e');
      return false;
    }
  }

  /// Login with Google
  Future<bool> loginWithGoogle() async {
    try {
      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
      
      if (googleUser == null) {
        // User cancelled the sign-in
        return false;
      }

      final user = User(
        id: googleUser.id,
        username: googleUser.displayName ?? googleUser.email,
        email: googleUser.email,
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_userKey, jsonEncode(user.toJson()));
      _currentUser = user;

      // Migrate orphan data to this user
      await _migrateOrphanData(user.id);

      notifyListeners();
      return true;
    } catch (e, stackTrace) {
      print('❌ Google Sign-In error: $e');
      print('StackTrace: $stackTrace');
      return false;
    }
  }

  /// Logout and optionally delete all user data
  Future<void> logout({bool deleteData = false}) async {
    try {
      if (deleteData && _currentUser != null) {
        print('🗑️ Deleting all user data for: ${_currentUser!.id}');
        final localDb = LocalDatabaseService();
        final db = await localDb.database;

        // Delete all user's notes
        await db.delete(
          'notes',
          where: 'user_id = ?',
          whereArgs: [_currentUser!.id],
        );

        // Delete all user's chat sessions
        await db.delete(
          'chat_sessions',
          where: 'user_id = ?',
          whereArgs: [_currentUser!.id],
        );

        // Delete all user's chat history
        await db.delete(
          'chat_history',
          where: 'user_id = ?',
          whereArgs: [_currentUser!.id],
        );

        // Delete all user's AI settings
        await db.delete(
          'ai_settings',
          where: 'user_id = ?',
          whereArgs: [_currentUser!.id],
        );

        print('✅ All user data deleted');
      }

      // Sign out from Google if logged in with Google
      if (await _googleSignIn.isSignedIn()) {
        await _googleSignIn.signOut();
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_userKey);
      await _workerClient.clearToken();
      _currentUser = null;
      notifyListeners();
    } catch (e) {
      print('❌ Logout error: $e');
    }
  }

  /// Changes the account password and atomically re-wraps the E2EE master key.
  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (!_workerClient.isConfigured) {
      _workerClient.lastAuthError = 'Chưa cấu hình máy chủ đồng bộ.';
      return false;
    }
    try {
      final rewrappedKey = await _encryptionService.wrapMasterKeyWithPassword(newPassword);
      return await _workerClient.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
        encryptedMasterKey: rewrappedKey,
      );
    } catch (e) {
      _workerClient.lastAuthError = 'Lỗi đổi mật khẩu: $e';
      return false;
    }
  }

  /// Deletes the user's cloud account + notes on Worker and wipes local session/data.
  Future<bool> deleteAccount({String? password}) async {
    if (_workerClient.isConfigured) {
      final ok = await _workerClient.deleteAccount(password: password);
      if (!ok) return false;
    }
    await logout(deleteData: true);
    return true;
  }

  bool get isLoggedIn => _currentUser != null;
  String? get lastAuthError => _workerClient.lastAuthError;
}
