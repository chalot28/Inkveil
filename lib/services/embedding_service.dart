import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Compact binary vector encoding + Gemini Batch Embedding API client
/// for Hybrid RAG (BM25 + Semantic Vector Search).
class EmbeddingService {
  static final EmbeddingService _instance = EmbeddingService._internal();
  factory EmbeddingService() => _instance;
  EmbeddingService._internal();

  static const String defaultModel = 'gemini-embedding-001';
  static const String fallbackModel = 'text-embedding-004';
  static const int maxBatchSize = 32;

  /// Computes a deterministic SHA-256 content hash for cache invalidation.
  static String computeContentHash(String text) {
    return sha256.convert(utf8.encode(text)).toString();
  }

  /// Serializes a [Float32List] into a compact little-endian [Uint8List] BLOB.
  static Uint8List encodeVector(Float32List vector) {
    final byteData = ByteData(vector.length * 4);
    for (var i = 0; i < vector.length; i++) {
      byteData.setFloat32(i * 4, vector[i], Endian.little);
    }
    return byteData.buffer.asUint8List();
  }

  /// Deserializes a little-endian [Uint8List] BLOB back into a [Float32List].
  static Float32List decodeVector(Uint8List bytes) {
    final len = bytes.lengthInBytes ~/ 4;
    final out = Float32List(len);
    final byteData = ByteData.sublistView(bytes);
    for (var i = 0; i < len; i++) {
      out[i] = byteData.getFloat32(i * 4, Endian.little);
    }
    return out;
  }

  /// Computes cosine similarity in [-1.0, 1.0]. Returns 0.0 for invalid/empty vectors.
  static double cosineSimilarity(Float32List a, Float32List b) {
    if (a.isEmpty || a.length != b.length) return 0.0;
    var dot = 0.0;
    var normA = 0.0;
    var normB = 0.0;
    for (var i = 0; i < a.length; i++) {
      final av = a[i];
      final bv = b[i];
      dot += av * bv;
      normA += av * av;
      normB += bv * bv;
    }
    if (normA <= 0.0 || normB <= 0.0) return 0.0;
    return (dot / (sqrt(normA) * sqrt(normB))).clamp(-1.0, 1.0);
  }

  /// L2-normalizes a vector in-place / returns a unit-length copy.
  static Float32List normalizeVector(List<num> values) {
    final vec = Float32List(values.length);
    var normSq = 0.0;
    for (var i = 0; i < values.length; i++) {
      final v = values[i].toDouble();
      vec[i] = v;
      normSq += v * v;
    }
    if (normSq > 0) {
      final invNorm = 1.0 / sqrt(normSq);
      for (var i = 0; i < vec.length; i++) {
        vec[i] = vec[i] * invNorm;
      }
    }
    return vec;
  }

  /// Embeds a single query string via Gemini API. Returns null if offline or no key.
  Future<Float32List?> embedQuery(
    String query, {
    required String? apiKey,
    String model = defaultModel,
    http.Client? client,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || apiKey == null || apiKey.trim().isEmpty) {
      return null;
    }
    final batch = await embedBatch(
      [trimmed],
      apiKey: apiKey,
      model: model,
      taskType: 'RETRIEVAL_QUERY',
      client: client,
    );
    if (batch == null || batch.isEmpty) return null;
    return batch.first;
  }

  /// Embeds a list of document/note chunks in batches of [maxBatchSize].
  /// Returns null on network/API failure so callers cleanly fall back to BM25.
  Future<List<Float32List>?> embedBatch(
    List<String> texts, {
    required String? apiKey,
    String model = defaultModel,
    String taskType = 'RETRIEVAL_DOCUMENT',
    http.Client? client,
  }) async {
    if (texts.isEmpty) return const [];
    final key = apiKey?.trim() ?? '';
    if (key.isEmpty) return null;

    final httpClient = client ?? http.Client();
    final shouldClose = client == null;
    try {
      final results = <Float32List>[];
      var activeModel = model;

      for (var offset = 0; offset < texts.length; offset += maxBatchSize) {
        final end = min(offset + maxBatchSize, texts.length);
        final slice = texts.sublist(offset, end);

        var vectors = await _callBatchEmbedApi(
          httpClient: httpClient,
          apiKey: key,
          model: activeModel,
          texts: slice,
          taskType: taskType,
        );

        // Fallback to text-embedding-004 if primary model isn't available
        if (vectors == null && activeModel == defaultModel) {
          activeModel = fallbackModel;
          vectors = await _callBatchEmbedApi(
            httpClient: httpClient,
            apiKey: key,
            model: activeModel,
            texts: slice,
            taskType: taskType,
          );
        }

        if (vectors == null || vectors.length != slice.length) {
          return null;
        }
        results.addAll(vectors);
      }

      return results;
    } catch (_) {
      return null;
    } finally {
      if (shouldClose) httpClient.close();
    }
  }

  Future<List<Float32List>?> _callBatchEmbedApi({
    required http.Client httpClient,
    required String apiKey,
    required String model,
    required List<String> texts,
    required String taskType,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:batchEmbedContents?key=$apiKey',
    );
    final payload = {
      'requests': texts
          .map(
            (text) => {
              'model': 'models/$model',
              'taskType': taskType,
              'content': {
                'parts': [
                  {'text': text.length > 2000 ? text.substring(0, 2000) : text}
                ],
              },
            },
          )
          .toList(),
    };

    final response = await httpClient
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 12));

    if (response.statusCode != 200) return null;

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final embeddings = decoded['embeddings'] as List<dynamic>?;
    if (embeddings == null) return null;

    final out = <Float32List>[];
    for (final item in embeddings) {
      final values = (item as Map<String, dynamic>)['values'] as List<dynamic>?;
      if (values == null || values.isEmpty) return null;
      out.add(normalizeVector(values.cast<num>()));
    }
    return out;
  }
}
