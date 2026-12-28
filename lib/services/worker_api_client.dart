import 'dart:convert';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// Secure client for the Inkveil Cloudflare Worker proxy.
///
/// - Uses `--dart-define=SYNC_WORKER_URL=...` and `--dart-define=APP_SIGNING_SECRET=...`
///   so production builds do NOT need to bundle secrets inside `assets/.env`.
/// - Stores the per-user JWT inside OS Keychain/Keystore via [FlutterSecureStorage].
/// - Signs every request with HMAC-SHA256 + timestamp + single-use nonce.
class WorkerApiClient {
  static const String _jwtStorageKey = 'inkveil_worker_jwt_token_v1';
  static const String defaultWorkerUrl = 'https://note-api-server-n1.chalot28.cv';
  static const String _envWorkerUrl = String.fromEnvironment('SYNC_WORKER_URL');
  static const String _envAppSecret = String.fromEnvironment('APP_SIGNING_SECRET');

  static final WorkerApiClient _instance = WorkerApiClient._internal();
  factory WorkerApiClient() => _instance;
  WorkerApiClient._internal();

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  final Uuid _uuid = const Uuid();
  String? lastAuthError;
  String? lastAuthCode;
  String? lastAuthEmail;
  String? lastError;

  String get baseUrl {
    if (_envWorkerUrl.isNotEmpty) {
      return _envWorkerUrl.replaceAll(RegExp(r'/+$'), '');
    }
    final fromDotenv = dotenv.isInitialized ? (dotenv.env['SYNC_WORKER_URL'] ?? '') : '';
    final trimmed = fromDotenv.trim().replaceAll(RegExp(r'/+$'), '');
    return trimmed.isNotEmpty ? trimmed : defaultWorkerUrl;
  }

  String get _appSigningSecret {
    if (_envAppSecret.isNotEmpty) return _envAppSecret;
    if (!dotenv.isInitialized) return '';
    return (dotenv.env['APP_SIGNING_SECRET'] ?? '').trim();
  }

  bool get isConfigured => baseUrl.isNotEmpty && _appSigningSecret.isNotEmpty;

  Future<String?> getToken() => _secureStorage.read(key: _jwtStorageKey);

  Future<void> saveToken(String token) =>
      _secureStorage.write(key: _jwtStorageKey, value: token);

  Future<void> clearToken() => _secureStorage.delete(key: _jwtStorageKey);

  Map<String, String> _buildSignedHeaders({
    required String method,
    required String path,
    required List<int> bodyBytes,
    String? jwt,
  }) {
    final timestamp = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final nonce = _uuid.v4().replaceAll('-', '');
    final bodyHash = crypto.sha256.convert(bodyBytes).toString();
    final canonical = '$method\n$path\n$timestamp\n$nonce\n$bodyHash';

    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(_appSigningSecret));
    final signature = hmac.convert(utf8.encode(canonical)).toString();

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent': 'Inkveil/1.0',
      'X-App-Timestamp': timestamp,
      'X-App-Nonce': nonce,
      'X-App-Signature': signature,
    };
    if (jwt != null && jwt.isNotEmpty) {
      headers['Authorization'] = 'Bearer $jwt';
    }
    return headers;
  }

  Future<http.Response> sendSignedRequest({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    Map<String, dynamic>? body,
    bool requireAuth = true,
  }) async {
    if (!isConfigured) {
      throw StateError('Worker API is not configured (missing SYNC_WORKER_URL or APP_SIGNING_SECRET).');
    }

    final uri = Uri.parse('$baseUrl$path').replace(queryParameters: queryParameters);
    final bodyString = body == null ? '' : jsonEncode(body);
    final bodyBytes = utf8.encode(bodyString);
    final jwt = requireAuth ? await getToken() : null;

    final headers = _buildSignedHeaders(
      method: method.toUpperCase(),
      path: path,
      bodyBytes: bodyBytes,
      jwt: jwt,
    );

    switch (method.toUpperCase()) {
      case 'GET':
        return await http.get(uri, headers: headers).timeout(const Duration(seconds: 20));
      case 'POST':
        return await http.post(uri, headers: headers, body: bodyBytes).timeout(const Duration(seconds: 30));
      case 'PUT':
        return await http.put(uri, headers: headers, body: bodyBytes).timeout(const Duration(seconds: 30));
      case 'PATCH':
        return await http.patch(uri, headers: headers, body: bodyBytes).timeout(const Duration(seconds: 30));
      case 'DELETE':
        return await http.delete(uri, headers: headers).timeout(const Duration(seconds: 20));
      default:
        throw UnsupportedError('Unsupported HTTP method: $method');
    }
  }

  String _extractErrorMessage(http.Response res, String fallback) {
    try {
      final err = jsonDecode(res.body);
      if (err is Map && err['error'] != null) {
        final msg = err['error'].toString().trim();
        if (msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    if (res.statusCode == 401) {
      return 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.';
    }
    if (res.statusCode == 402) {
      return 'Bạn đã hết lượt AI (credit) trong tháng này.';
    }
    if (res.statusCode == 413) {
      return 'Đã vượt quá dung lượng đám mây (100 MiB text).';
    }
    if (res.statusCode == 429) {
      return 'Thao tác quá nhiều lần. Vui lòng thử lại sau ít phút.';
    }
    return '$fallback (${res.statusCode})';
  }

  Future<Map<String, dynamic>?> register({
    required String username,
    required String password,
    required String email,
    String? encryptedMasterKey,
  }) async {
    lastAuthError = null;
    lastAuthCode = null;
    lastAuthEmail = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/register',
      requireAuth: false,
      body: {
        'username': username,
        'password': password,
        'email': email,
        if (encryptedMasterKey != null && encryptedMasterKey.isNotEmpty)
          'encrypted_master_key': encryptedMasterKey,
      },
    );
    if (res.statusCode == 201) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      if (token != null && token.isNotEmpty) {
        await saveToken(token);
      }
      if (data['requires_otp'] == true) {
        lastAuthCode = 'EMAIL_NOT_VERIFIED';
        lastAuthEmail = data['email']?.toString() ?? email;
      }
      return data;
    }
    lastAuthError = _extractErrorMessage(res, 'Lỗi đăng ký');
    return null;
  }

  Future<Map<String, dynamic>?> login({
    required String username,
    required String password,
  }) async {
    lastAuthError = null;
    lastAuthCode = null;
    lastAuthEmail = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/login',
      requireAuth: false,
      body: {'username': username, 'password': password},
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      if (token != null) await saveToken(token);
      return data;
    }
    if (res.statusCode == 403) {
      try {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (data['code'] == 'EMAIL_NOT_VERIFIED' || data['requires_otp'] == true) {
          lastAuthCode = 'EMAIL_NOT_VERIFIED';
          lastAuthEmail = data['email']?.toString();
        }
      } catch (_) {}
    }
    lastAuthError = _extractErrorMessage(res, 'Lỗi đăng nhập');
    return null;
  }

  Future<Map<String, dynamic>?> verifyEmailOtp({
    required String email,
    required String code,
  }) async {
    lastAuthError = null;
    lastAuthCode = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/verify-email-otp',
      requireAuth: false,
      body: {'email': email.trim(), 'code': code.trim()},
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      if (token != null && token.isNotEmpty) {
        await saveToken(token);
      }
      return data;
    }
    lastAuthError = _extractErrorMessage(res, 'Xác minh OTP thất bại');
    return null;
  }

  Future<bool> resendEmailOtp({
    required String email,
    String purpose = 'verify_email',
  }) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/resend-email-otp',
      requireAuth: false,
      body: {'email': email.trim(), 'purpose': purpose},
    );
    if (res.statusCode == 200) return true;
    lastAuthError = _extractErrorMessage(res, 'Không thể gửi lại mã OTP');
    return false;
  }

  Future<bool> forgotPassword({required String email}) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/forgot-password',
      requireAuth: false,
      body: {'email': email.trim()},
    );
    if (res.statusCode == 200) return true;
    lastAuthError = _extractErrorMessage(res, 'Không thể gửi mã đặt lại mật khẩu');
    return false;
  }

  Future<bool> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/reset-password',
      requireAuth: false,
      body: {
        'email': email.trim(),
        'code': code.trim(),
        'new_password': newPassword,
      },
    );
    if (res.statusCode == 200) return true;
    lastAuthError = _extractErrorMessage(res, 'Không thể đặt lại mật khẩu');
    return false;
  }

  Future<bool> refreshToken() async {
    try {
      final res = await sendSignedRequest(method: 'POST', path: '/api/auth/refresh');
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final token = data['token'] as String?;
        if (token != null) {
          await saveToken(token);
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> getKeyBundle() async {
    final res = await sendSignedRequest(method: 'GET', path: '/api/auth/key');
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final key = data['encrypted_master_key'];
    return key is String && key.isNotEmpty ? key : null;
  }

  Future<bool> uploadKeyBundle(String encryptedMasterKey) async {
    final res = await sendSignedRequest(
      method: 'PUT',
      path: '/api/auth/key',
      body: {'encrypted_master_key': encryptedMasterKey},
    );
    return res.statusCode == 200;
  }

  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
    String? encryptedMasterKey,
  }) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/change-password',
      body: {
        'current_password': currentPassword,
        'new_password': newPassword,
        if (encryptedMasterKey != null && encryptedMasterKey.isNotEmpty)
          'encrypted_master_key': encryptedMasterKey,
      },
    );
    if (res.statusCode == 200) return true;
    lastAuthError = _extractErrorMessage(res, 'Không thể đổi mật khẩu');
    return false;
  }

  Future<bool> deleteAccount({String? password}) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'DELETE',
      path: '/api/account',
      body: password != null && password.isNotEmpty ? {'password': password} : null,
    );
    if (res.statusCode == 200) return true;
    lastAuthError = _extractErrorMessage(res, 'Không thể xóa tài khoản');
    return false;
  }

  Future<Map<String, dynamic>> getQuota() async {
    final res = await sendSignedRequest(method: 'GET', path: '/api/quota');
    if (res.statusCode != 200) {
      lastError = _extractErrorMessage(res, 'Không thể tải dung lượng');
      throw StateError(lastError!);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Fetches the authenticated user's AI subscription tier & monthly credit balance.
  Future<Map<String, dynamic>> getAiQuota() async {
    final res = await sendSignedRequest(method: 'GET', path: '/api/ai/quota');
    if (res.statusCode != 200) {
      lastError = _extractErrorMessage(res, 'Không thể tải hạn mức AI');
      throw StateError(lastError!);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Sends a signed AI prompt through the Go server proxy (deducts server-side credits).
  Future<Map<String, dynamic>> sendAiChat({
    required String prompt,
    String modelTier = 'fast',
    String systemPrompt = '',
    double? temperature,
    int maxTokens = 1024,
    bool jsonMode = false,
  }) async {
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/ai/chat',
      body: {
        'prompt': prompt,
        'model_tier': modelTier,
        if (systemPrompt.isNotEmpty) 'system_prompt': systemPrompt,
        if (temperature != null) 'temperature': temperature,
        'max_tokens': maxTokens,
        if (jsonMode) 'json_mode': true,
      },
    );
    if (res.statusCode != 200) {
      lastError = _extractErrorMessage(res, 'Không thể gọi AI từ máy chủ');
      throw StateError(lastError!);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> listNotes({bool includeDeleted = true}) async {
    final res = await sendSignedRequest(
      method: 'GET',
      path: '/api/notes',
      queryParameters: includeDeleted ? {'includeDeleted': '1'} : null,
    );
    if (res.statusCode != 200) {
      lastError = _extractErrorMessage(res, 'Không thể tải ghi chú từ cloud');
      throw StateError(lastError!);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['notes'] as List<dynamic>? ?? []);
    return list.cast<Map<String, dynamic>>();
  }

  Future<bool> syncCompact({
    required List<Map<String, dynamic>> notes,
    List<int> purgeIds = const [],
  }) async {
    lastError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/notes/sync-compact',
      body: {
        'notes': notes,
        'purge_ids': purgeIds,
      },
    );
    if (res.statusCode == 200) return true;
    lastError = _extractErrorMessage(res, 'Đồng bộ thất bại');
    return false;
  }

  Future<bool> deleteNote(int noteId) async {
    lastError = null;
    final res = await sendSignedRequest(
      method: 'DELETE',
      path: '/api/notes/$noteId',
    );
    if (res.statusCode == 200) return true;
    lastError = _extractErrorMessage(res, 'Không thể xóa ghi chú trên cloud');
    return false;
  }

  Future<bool> cleanupOldDeletedNotes({int days = 30}) async {
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/notes/cleanup',
      body: {'days': days},
    );
    return res.statusCode == 200;
  }
}
