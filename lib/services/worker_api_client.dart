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
  static const String defaultWorkerUrl = 'https://inkveil-server.chalot28.cv';
  static const String _envWorkerUrl = String.fromEnvironment('SYNC_WORKER_URL');
  static const String _envAppSecret = String.fromEnvironment('APP_SIGNING_SECRET');

  static final WorkerApiClient _instance = WorkerApiClient._internal();
  factory WorkerApiClient() => _instance;
  WorkerApiClient._internal();

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  final Uuid _uuid = const Uuid();
  String? lastAuthError;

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
      case 'DELETE':
        return await http.delete(uri, headers: headers).timeout(const Duration(seconds: 20));
      default:
        throw UnsupportedError('Unsupported HTTP method: $method');
    }
  }

  Future<Map<String, dynamic>?> register({
    required String username,
    required String password,
    String? email,
  }) async {
    lastAuthError = null;
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/auth/register',
      requireAuth: false,
      body: {
        'username': username,
        'password': password,
        if (email != null) 'email': email,
      },
    );
    if (res.statusCode == 201) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      if (token != null) await saveToken(token);
      return data;
    }
    try {
      final err = jsonDecode(res.body);
      lastAuthError = (err is Map && err['error'] != null)
          ? err['error'].toString()
          : 'Lỗi đăng ký (${res.statusCode})';
    } catch (_) {
      lastAuthError = 'Lỗi đăng ký (${res.statusCode})';
    }
    return null;
  }

  Future<Map<String, dynamic>?> login({
    required String username,
    required String password,
  }) async {
    lastAuthError = null;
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
    try {
      final err = jsonDecode(res.body);
      lastAuthError = (err is Map && err['error'] != null)
          ? err['error'].toString()
          : 'Lỗi đăng nhập (${res.statusCode})';
    } catch (_) {
      lastAuthError = 'Lỗi đăng nhập (${res.statusCode})';
    }
    return null;
  }

  Future<Map<String, dynamic>> getQuota() async {
    final res = await sendSignedRequest(method: 'GET', path: '/api/quota');
    if (res.statusCode != 200) {
      throw StateError('Failed to fetch quota (${res.statusCode})');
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
      throw StateError('Failed to fetch notes (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['notes'] as List<dynamic>? ?? []);
    return list.cast<Map<String, dynamic>>();
  }

  Future<bool> syncCompact({
    required List<Map<String, dynamic>> notes,
    List<int> purgeIds = const [],
  }) async {
    final res = await sendSignedRequest(
      method: 'POST',
      path: '/api/notes/sync-compact',
      body: {
        'notes': notes,
        'purge_ids': purgeIds,
      },
    );
    return res.statusCode == 200;
  }

  Future<bool> deleteNote(int noteId) async {
    final res = await sendSignedRequest(
      method: 'DELETE',
      path: '/api/notes/$noteId',
    );
    return res.statusCode == 200;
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
