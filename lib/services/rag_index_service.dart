import 'dart:math';
import 'package:flutter/foundation.dart';

import '../models/imported_document.dart';
import '../models/note.dart';
import 'ai_context_filter.dart';
import 'embedding_service.dart';
import 'export_service.dart';

/// A single indexed chunk extracted from an unlocked, non-vault note.
class RagChunk {
  final int noteId;
  final String title;
  final String text;
  final Map<String, int> termFreq;
  final int tokenCount;
  final int chunkIndex;
  final int charOffset;

  const RagChunk({
    required this.noteId,
    required this.title,
    required this.text,
    required this.termFreq,
    required this.tokenCount,
    this.chunkIndex = 0,
    this.charOffset = 0,
  });
}

/// Ranked RAG retrieval result for a single note.
class RagSearchHit {
  final Note note;
  final double score;
  final double normalizedScore; // 0.0 -> 1.0 relative to top match
  final String bestChunk;
  final String snippet;
  final List<String> matchedTerms;
  final int charOffset;
  final double semanticScore;
  final String retrievalMode; // 'bm25' or 'hybrid'

  const RagSearchHit({
    required this.note,
    required this.score,
    required this.normalizedScore,
    required this.bestChunk,
    required this.snippet,
    required this.matchedTerms,
    this.charOffset = 0,
    this.semanticScore = 0.0,
    this.retrievalMode = 'bm25',
  });
}

/// Unified citation-ready hit across both Notes and Imported Documents (PDF/DOCX/XLSX).
class UnifiedRagHit {
  final String sourceType; // 'note' or 'doc'
  final int sourceId;
  final String title;
  final String? pageOrSheet;
  final String? fileType;
  final String? filePath;
  final Note? note;
  final ImportedDocument? document;
  final double score;
  final double normalizedScore;
  final double semanticScore;
  final String retrievalMode; // 'bm25' or 'hybrid'
  final String bestChunk;
  final String snippet;
  final int charOffset;

  const UnifiedRagHit({
    required this.sourceType,
    required this.sourceId,
    required this.title,
    this.pageOrSheet,
    this.fileType,
    this.filePath,
    this.note,
    this.document,
    required this.score,
    required this.normalizedScore,
    this.semanticScore = 0.0,
    this.retrievalMode = 'bm25',
    required this.bestChunk,
    required this.snippet,
    this.charOffset = 0,
  });

  String get citationLabel {
    if (sourceType == 'doc' && pageOrSheet != null && pageOrSheet!.isNotEmpty) {
      return '$title · $pageOrSheet';
    }
    return title.trim().isEmpty ? 'Không có tiêu đề' : title;
  }
}

/// Lightweight descriptor of a chunk that can be embedded and cached by contentHash.
class IndexableChunkDescriptor {
  final String sourceType; // 'note' or 'doc'
  final int sourceId;
  final int chunkIndex;
  final String contentHash;
  final String text;

  const IndexableChunkDescriptor({
    required this.sourceType,
    required this.sourceId,
    required this.chunkIndex,
    required this.contentHash,
    required this.text,
  });

  String get key => '$sourceType:$sourceId:$chunkIndex';
}

/// Top-level Isolate-safe cosine similarity scoring over a batch of vectors.
List<MapEntry<String, double>> _scoreVectorsInIsolate(
  ({
    Float32List queryVector,
    List<String> keys,
    List<Float32List> vectors,
  }) payload,
) {
  final q = payload.queryVector;
  final out = <MapEntry<String, double>>[];
  for (var i = 0; i < payload.keys.length; i++) {
    final sim = EmbeddingService.cosineSimilarity(q, payload.vectors[i]);
    if (sim > 0.15) {
      out.add(MapEntry(payload.keys[i], sim));
    }
  }
  out.sort((a, b) => b.value.compareTo(a.value));
  return out;
}

class _IndexedNoteDoc {
  final Note note;
  final String readable;
  final String foldedTitle;
  final String foldedTags;
  final String foldedBody;
  final Map<String, int> titleTf;
  final Map<String, int> tagTf;
  final Map<String, int> bodyTf;
  final int bodyTokenCount;
  final List<RagChunk> chunks;

  const _IndexedNoteDoc({
    required this.note,
    required this.readable,
    required this.foldedTitle,
    required this.foldedTags,
    required this.foldedBody,
    required this.titleTf,
    required this.tagTf,
    required this.bodyTf,
    required this.bodyTokenCount,
    required this.chunks,
  });
}

/// Zero-Knowledge local RAG indexer with:
/// - Vietnamese diacritic folding (so "cau hinh" matches "cấu hình")
/// - Vietnamese + English stopword removal
/// - BM25 scoring with field boosting (Title > Tags > Body)
/// - Exact phrase bonus & subtle recency tie-breaker
/// - Smart paragraph chunking for focused LLM context
/// - Automatic in-memory index invalidation when notes change
class RagIndexService {
  static final RagIndexService _instance = RagIndexService._internal();
  factory RagIndexService() => _instance;
  RagIndexService._internal();

  static const double _k1 = 1.5;
  static const double _b = 0.75;
  static const double _titleWeight = 3.2;
  static const double _tagWeight = 2.4;
  static const double _bodyWeight = 1.0;
  static const double _phraseBonus = 2.5;
  static const int _targetChunkChars = 480;

  static const Set<String> _stopWords = {
    // Vietnamese (folded)
    'la', 'cua', 'va', 'co', 'cho', 'voi', 'cac', 'nhung', 'nay', 'kia', 'do',
    'thi', 'ma', 'hay', 'hoac', 'nhu', 'tu', 'den', 'tai', 'trong', 'tren',
    'duoi', 'ngoai', 've', 'gi', 'nao', 'sao', 'dau', 'khi', 'bao', 'nhieu',
    'mot', 'hai', 'ba', 'nha', 'nhe', 'ne', 'a', 'oi', 'ui', 'thoi', 'da',
    'dang', 'se', 'bi', 'duoc', 'toi', 'tui', 'minh', 'ban', 'anh', 'chi',
    'em', 'no', 'ho', 'min', 'cai', 'chiec', 'nguoi', 'viec', 'rat', 'qua',
    'lam', 'khong', 'chua', 'roi', 'cung', 'chiu', 'de', 'di', 'ra', 'vao',
    'len', 'xuong', 'vi', 'boi', 'nen', 'neu', 'theo', 'bang', 'hon',
    'nhat', 'moi', 'day', 'ay', 'vay',
    // English
    'the', 'is', 'are', 'was', 'were', 'be', 'been', 'being', 'have', 'has',
    'had', 'does', 'did', 'will', 'would', 'should', 'could', 'can',
    'may', 'might', 'an', 'and', 'or', 'but', 'if', 'in', 'on', 'at',
    'to', 'for', 'of', 'with', 'by', 'from', 'as', 'it', 'this', 'that',
    'what', 'which', 'who', 'where', 'when', 'why', 'how', 'my', 'your',
  };

  List<_IndexedNoteDoc> _docs = const [];
  Map<String, int> _docFreq = const {};
  double _avgBodyLen = 1.0;
  String _fingerprint = '';

  int get indexedNoteCount => _docs.length;
  int get indexedChunkCount =>
      _docs.fold<int>(0, (sum, doc) => sum + doc.chunks.length);

  /// Clears cached index (e.g. on logout or lock).
  void clear() {
    _docs = const [];
    _docFreq = const {};
    _avgBodyLen = 1.0;
    _fingerprint = '';
  }

  /// Ensures the in-memory inverted index matches the allowed notes set.
  void ensureIndex(List<Note> rawNotes) {
    final allowed = AiContextFilter.filterAllowedNotes(rawNotes);
    final fp = _computeFingerprint(allowed);
    if (fp == _fingerprint && _docs.length == allowed.length) {
      return;
    }
    _rebuild(allowed, fp);
  }

  /// Forces a complete rebuild of the index from [rawNotes].
  void rebuild(List<Note> rawNotes) {
    final allowed = AiContextFilter.filterAllowedNotes(rawNotes);
    _rebuild(allowed, _computeFingerprint(allowed));
  }

  /// Instant local hybrid retrieval (no network call).
  List<RagSearchHit> search(
    List<Note> rawNotes,
    String query, {
    int limit = 5,
  }) {
    ensureIndex(rawNotes);
    if (_docs.isEmpty) return const [];

    final foldedQuery = normalizeText(query);
    final queryTokens = tokenize(query);
    final fallbackTokens =
        queryTokens.isNotEmpty ? queryTokens : tokenizeRaw(query);

    if (foldedQuery.isEmpty) {
      final recent = List<_IndexedNoteDoc>.from(_docs)
        ..sort((a, b) => b.note.updatedAt.compareTo(a.note.updatedAt));
      return recent
          .take(limit)
          .map(
            (doc) => RagSearchHit(
              note: doc.note,
              score: 1.0,
              normalizedScore: 1.0,
              bestChunk: _truncate(doc.readable, _targetChunkChars),
              snippet: _truncate(doc.readable.replaceAll('\n', ' '), 140),
              matchedTerms: const [],
            ),
          )
          .toList();
    }

    final n = _docs.length;
    final hits = <RagSearchHit>[];
    final uniqueQueryTerms = fallbackTokens.toSet();
    final now = DateTime.now();

    for (final doc in _docs) {
      var score = 0.0;
      final matched = <String>[];

      for (final term in uniqueQueryTerms) {
        final df = _docFreq[term] ?? 0;
        final idf = log(((n - df + 0.5) / (df + 0.5)) + 1.0);

        final titleCount = doc.titleTf[term] ?? 0;
        final tagCount = doc.tagTf[term] ?? 0;
        final bodyCount = doc.bodyTf[term] ?? 0;

        var termHit = false;
        if (titleCount > 0) {
          score += _titleWeight * idf * _bm25Tf(titleCount, 8, 8);
          termHit = true;
        }
        if (tagCount > 0) {
          score += _tagWeight * idf * _bm25Tf(tagCount, 6, 6);
          termHit = true;
        }
        if (bodyCount > 0) {
          score += _bodyWeight *
              idf *
              _bm25Tf(bodyCount, doc.bodyTokenCount, _avgBodyLen);
          termHit = true;
        }

        // Prefix/substring rescue for partial Vietnamese words / typos
        if (!termHit && term.length >= 3) {
          if (doc.foldedTitle.contains(term)) {
            score += _titleWeight * 0.55;
            termHit = true;
          } else if (doc.foldedTags.contains(term)) {
            score += _tagWeight * 0.5;
            termHit = true;
          } else if (doc.foldedBody.contains(term)) {
            score += _bodyWeight * 0.45;
            termHit = true;
          }
        }

        if (termHit) matched.add(term);
      }

      // Exact phrase bonus
      if (foldedQuery.length >= 3) {
        if (doc.foldedTitle.contains(foldedQuery)) {
          score += _phraseBonus * 1.4;
        } else if (doc.foldedBody.contains(foldedQuery)) {
          score += _phraseBonus;
        }
      }

      if (score <= 0) continue;

      // Subtle recency tie-breaker (max +0.25)
      final ageDays = max(0, now.difference(doc.note.updatedAt).inDays);
      score += 0.25 / (1.0 + (ageDays / 30.0));

      final bestChunkObj = _selectBestChunkObj(doc, uniqueQueryTerms, foldedQuery);
      final bestChunk = bestChunkObj?.text ?? doc.readable;
      final charOffset = bestChunkObj?.charOffset ?? 0;
      final snippet = _buildSnippet(bestChunk, uniqueQueryTerms, foldedQuery);

      hits.add(
        RagSearchHit(
          note: doc.note,
          score: score,
          normalizedScore: 0.0,
          bestChunk: bestChunk,
          snippet: snippet,
          matchedTerms: matched,
          charOffset: charOffset,
        ),
      );
    }

    hits.sort((a, b) => b.score.compareTo(a.score));
    if (hits.isEmpty) return const [];

    final topScore = hits.first.score;
    return hits
        .take(limit)
        .map(
          (h) => RagSearchHit(
            note: h.note,
            score: h.score,
            normalizedScore: topScore > 0 ? (h.score / topScore).clamp(0.0, 1.0) : 0.0,
            bestChunk: h.bestChunk,
            snippet: h.snippet,
            matchedTerms: h.matchedTerms,
            charOffset: h.charOffset,
            semanticScore: h.semanticScore,
            retrievalMode: h.retrievalMode,
          ),
        )
        .toList();
  }

  /// Extracts all indexable non-vault note chunks for incremental embedding caching.
  List<IndexableChunkDescriptor> extractIndexableNoteChunks(List<Note> rawNotes) {
    ensureIndex(rawNotes);
    final out = <IndexableChunkDescriptor>[];
    for (final doc in _docs) {
      final noteId = doc.note.id ?? 0;
      if (noteId <= 0) continue;
      for (final chunk in doc.chunks) {
        final composite = '${doc.note.title}\n${chunk.text}'.trim();
        out.add(
          IndexableChunkDescriptor(
            sourceType: 'note',
            sourceId: noteId,
            chunkIndex: chunk.chunkIndex,
            contentHash: EmbeddingService.computeContentHash(composite),
            text: composite,
          ),
        );
      }
    }
    return out;
  }

  /// Hybrid search combining BM25 + Semantic Vector Cosine via Reciprocal Rank Fusion (RRF)
  /// across both non-vault Notes and ready ImportedDocuments.
  /// Automatically offloads vector similarity to a background Isolate when > 300 vectors.
  Future<List<UnifiedRagHit>> hybridSearch({
    required List<Note> rawNotes,
    required String query,
    List<ImportedDocument> documents = const [],
    List<DocumentChunk> documentChunks = const [],
    Float32List? queryEmbedding,
    Map<String, ChunkEmbeddingRecord> cachedEmbeddings = const {},
    int limit = 8,
  }) async {
    ensureIndex(rawNotes);
    final foldedQuery = normalizeText(query);
    final queryTokens = tokenize(query);
    final fallbackTokens =
        queryTokens.isNotEmpty ? queryTokens : tokenizeRaw(query);
    final uniqueTerms = fallbackTokens.toSet();

    // 1. BM25 candidates from notes
    final bm25NoteHits = search(rawNotes, query, limit: max(limit * 3, 20));
    final bm25Candidates = <String, UnifiedRagHit>{};
    final bm25Order = <String>[];

    for (final h in bm25NoteHits) {
      final key = 'note:${h.note.id ?? 0}';
      bm25Order.add(key);
      bm25Candidates[key] = UnifiedRagHit(
        sourceType: 'note',
        sourceId: h.note.id ?? 0,
        title: h.note.title,
        note: h.note,
        score: h.score,
        normalizedScore: h.normalizedScore,
        bestChunk: h.bestChunk,
        snippet: h.snippet,
        charOffset: h.charOffset,
        retrievalMode: 'bm25',
      );
    }

    // 2. BM25 candidates from imported document chunks
    final docById = <int, ImportedDocument>{
      for (final d in documents)
        if (d.id != null && d.status == 'ready') d.id!: d,
    };

    if (docById.isNotEmpty && documentChunks.isNotEmpty && foldedQuery.isNotEmpty) {
      final docHits = <({
        ImportedDocument doc,
        DocumentChunk chunk,
        double score,
      })>[];
      for (final chunk in documentChunks) {
        final doc = docById[chunk.docId];
        if (doc == null) continue;
        final foldedChunk = normalizeText('${doc.title} ${chunk.heading ?? ''} ${chunk.content}');
        var score = 0.0;
        for (final term in uniqueTerms) {
          if (foldedChunk.contains(term)) {
            score += 1.4;
          }
        }
        if (foldedQuery.length >= 3 && foldedChunk.contains(foldedQuery)) {
          score += _phraseBonus;
        }
        if (score > 0) {
          docHits.add((doc: doc, chunk: chunk, score: score));
        }
      }
      docHits.sort((a, b) => b.score.compareTo(a.score));

      // Keep top chunk per document + allow up to 2 chunks from same large doc if distinct pages
      final perDocCount = <int, int>{};
      for (final hit in docHits.take(max(limit * 3, 20))) {
        final count = perDocCount[hit.doc.id!] ?? 0;
        if (count >= 2) continue;
        perDocCount[hit.doc.id!] = count + 1;
        final key = 'doc:${hit.doc.id}:${hit.chunk.chunkIndex}';
        bm25Order.add(key);
        bm25Candidates[key] = UnifiedRagHit(
          sourceType: 'doc',
          sourceId: hit.doc.id!,
          title: hit.doc.title,
          pageOrSheet: hit.chunk.pageOrSheet,
          fileType: hit.doc.fileType,
          filePath: hit.doc.filePath,
          document: hit.doc,
          score: hit.score,
          normalizedScore: 0.0,
          bestChunk: hit.chunk.content,
          snippet: _buildSnippet(hit.chunk.content, uniqueTerms, foldedQuery),
          retrievalMode: 'bm25',
        );
      }
    }

    // 3. Semantic vector similarity (offloaded to Isolate for > 300 cached chunks)
    final hasSemantic = queryEmbedding != null && cachedEmbeddings.isNotEmpty;
    final vectorScoresBySource = <String, ({double sim, int chunkIndex})>{};
    final vectorOrder = <String>[];

    if (hasSemantic) {
      // Strictly filter cached embeddings to only currently allowed non-vault notes + ready docs
      final allowedNoteIds = _docs.map((d) => d.note.id).whereType<int>().toSet();
      final keys = <String>[];
      final vectors = <Float32List>[];

      for (final rec in cachedEmbeddings.values) {
        if (rec.sourceType == 'note' && !allowedNoteIds.contains(rec.sourceId)) {
          continue;
        }
        if (rec.sourceType == 'doc' && !docById.containsKey(rec.sourceId)) {
          continue;
        }
        keys.add(rec.key);
        vectors.add(rec.vector);
      }

      if (keys.isNotEmpty) {
        final payload = (
          queryVector: queryEmbedding,
          keys: keys,
          vectors: vectors,
        );
        final scored = keys.length > 300
            ? await compute(_scoreVectorsInIsolate, payload)
            : _scoreVectorsInIsolate(payload);

        for (final entry in scored.take(max(limit * 4, 30))) {
          final parts = entry.key.split(':');
          if (parts.length != 3) continue;
          final type = parts[0];
          final id = int.tryParse(parts[1]) ?? 0;
          final chunkIdx = int.tryParse(parts[2]) ?? 0;
          final aggKey = type == 'note' ? 'note:$id' : 'doc:$id:$chunkIdx';
          final existing = vectorScoresBySource[aggKey];
          if (existing == null || entry.value > existing.sim) {
            vectorScoresBySource[aggKey] = (sim: entry.value, chunkIndex: chunkIdx);
          }
        }

        final sortedVec = vectorScoresBySource.entries.toList()
          ..sort((a, b) => b.value.sim.compareTo(a.value.sim));
        for (final e in sortedVec) {
          vectorOrder.add(e.key);
        }
      }
    }

    // 4. Reciprocal Rank Fusion (RRF, k = 60)
    const rrfK = 60.0;
    final rrfScores = <String, double>{};
    for (var i = 0; i < bm25Order.length; i++) {
      final k = bm25Order[i];
      rrfScores[k] = (rrfScores[k] ?? 0.0) + (1.0 / (rrfK + i + 1));
    }
    for (var i = 0; i < vectorOrder.length; i++) {
      final k = vectorOrder[i];
      // Slight boost for semantic vector rank so synonyms & conceptual queries shine
      rrfScores[k] = (rrfScores[k] ?? 0.0) + (1.15 / (rrfK + i + 1));
    }

    if (rrfScores.isEmpty) return const [];

    // Materialize any semantic-only candidates that weren't in BM25
    final docByNoteId = <int, _IndexedNoteDoc>{
      for (final d in _docs)
        if (d.note.id != null) d.note.id!: d,
    };
    final docChunkLookup = <String, DocumentChunk>{
      for (final c in documentChunks) 'doc:${c.docId}:${c.chunkIndex}': c,
    };

    final merged = <UnifiedRagHit>[];
    for (final entry in rrfScores.entries) {
      final key = entry.key;
      final rrf = entry.value;
      final vecInfo = vectorScoresBySource[key];
      final semScore = vecInfo?.sim ?? 0.0;
      final mode = hasSemantic && semScore > 0 ? 'hybrid' : 'bm25';

      final existing = bm25Candidates[key];
      if (existing != null) {
        merged.add(
          UnifiedRagHit(
            sourceType: existing.sourceType,
            sourceId: existing.sourceId,
            title: existing.title,
            pageOrSheet: existing.pageOrSheet,
            fileType: existing.fileType,
            filePath: existing.filePath,
            note: existing.note,
            document: existing.document,
            score: rrf,
            normalizedScore: 0.0,
            semanticScore: semScore,
            retrievalMode: mode,
            bestChunk: existing.bestChunk,
            snippet: existing.snippet,
            charOffset: existing.charOffset,
          ),
        );
      } else if (key.startsWith('note:')) {
        final noteId = int.tryParse(key.substring(5)) ?? 0;
        final doc = docByNoteId[noteId];
        if (doc == null) continue;
        final chunkIdx = vecInfo?.chunkIndex ?? 0;
        final chunk = (chunkIdx >= 0 && chunkIdx < doc.chunks.length)
            ? doc.chunks[chunkIdx]
            : (doc.chunks.isNotEmpty ? doc.chunks.first : null);
        final chunkText = chunk?.text ?? doc.readable;
        merged.add(
          UnifiedRagHit(
            sourceType: 'note',
            sourceId: noteId,
            title: doc.note.title,
            note: doc.note,
            score: rrf,
            normalizedScore: 0.0,
            semanticScore: semScore,
            retrievalMode: mode,
            bestChunk: chunkText,
            snippet: _truncate(chunkText.replaceAll(RegExp(r'\s+'), ' '), 140),
            charOffset: chunk?.charOffset ?? 0,
          ),
        );
      } else if (key.startsWith('doc:')) {
        final chunk = docChunkLookup[key];
        if (chunk == null) continue;
        final doc = docById[chunk.docId];
        if (doc == null) continue;
        merged.add(
          UnifiedRagHit(
            sourceType: 'doc',
            sourceId: doc.id!,
            title: doc.title,
            pageOrSheet: chunk.pageOrSheet,
            fileType: doc.fileType,
            filePath: doc.filePath,
            document: doc,
            score: rrf,
            normalizedScore: 0.0,
            semanticScore: semScore,
            retrievalMode: mode,
            bestChunk: chunk.content,
            snippet: _truncate(chunk.content.replaceAll(RegExp(r'\s+'), ' '), 140),
          ),
        );
      }
    }

    merged.sort((a, b) => b.score.compareTo(a.score));
    if (merged.isEmpty) return const [];
    final topScore = merged.first.score;

    return merged
        .take(limit)
        .map(
          (h) => UnifiedRagHit(
            sourceType: h.sourceType,
            sourceId: h.sourceId,
            title: h.title,
            pageOrSheet: h.pageOrSheet,
            fileType: h.fileType,
            filePath: h.filePath,
            note: h.note,
            document: h.document,
            score: h.score,
            normalizedScore:
                topScore > 0 ? (h.score / topScore).clamp(0.0, 1.0) : 0.0,
            semanticScore: h.semanticScore,
            retrievalMode: h.retrievalMode,
            bestChunk: h.bestChunk,
            snippet: h.snippet,
            charOffset: h.charOffset,
          ),
        )
        .toList();
  }

  /// Normalizes Vietnamese text by lowercasing and removing diacritics.
  static String normalizeText(String input) {
    final lower = input.toLowerCase();
    final buf = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      buf.write(_diacriticMap[ch] ?? ch);
    }
    return buf
        .toString()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Tokenizes text with Vietnamese diacritic folding and stopword removal.
  static List<String> tokenize(String input) {
    final norm = normalizeText(input);
    if (norm.isEmpty) return const [];
    return norm
        .split(' ')
        .where((t) => t.length >= 2 && !_stopWords.contains(t))
        .toList();
  }

  /// Tokenizes text without stopword filtering (fallback for very short queries).
  static List<String> tokenizeRaw(String input) {
    final norm = normalizeText(input);
    if (norm.isEmpty) return const [];
    return norm.split(' ').where((t) => t.isNotEmpty).toList();
  }

  void _rebuild(List<Note> allowed, String fp) {
    final docs = <_IndexedNoteDoc>[];
    final df = <String, int>{};
    var totalBodyLen = 0;

    for (final note in allowed) {
      final readable = ExportService.extractReadableContent(note.content).trim();
      final foldedTitle = normalizeText(note.title);
      final foldedTags = normalizeText(note.tags.join(' '));
      final foldedBody = normalizeText(readable);

      final titleTokens = tokenize(note.title);
      final tagTokens = tokenize(note.tags.join(' '));
      final bodyTokens = tokenize(readable);

      final titleTf = _countFreq(titleTokens);
      final tagTf = _countFreq(tagTokens);
      final bodyTf = _countFreq(bodyTokens);

      final seenTerms = <String>{
        ...titleTf.keys,
        ...tagTf.keys,
        ...bodyTf.keys,
      };
      for (final t in seenTerms) {
        df[t] = (df[t] ?? 0) + 1;
      }

      totalBodyLen += bodyTokens.length;
      final chunks = _buildChunks(note.id ?? 0, note.title, readable);

      docs.add(
        _IndexedNoteDoc(
          note: note,
          readable: readable,
          foldedTitle: foldedTitle,
          foldedTags: foldedTags,
          foldedBody: foldedBody,
          titleTf: titleTf,
          tagTf: tagTf,
          bodyTf: bodyTf,
          bodyTokenCount: bodyTokens.length,
          chunks: chunks,
        ),
      );
    }

    _docs = docs;
    _docFreq = df;
    _avgBodyLen = docs.isEmpty ? 1.0 : max(1.0, totalBodyLen / docs.length);
    _fingerprint = fp;
  }

  List<RagChunk> _buildChunks(int noteId, String title, String readable) {
    if (readable.isEmpty) return const [];
    final paragraphs = readable
        .split(RegExp(r'\n{2,}'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();

    if (paragraphs.isEmpty) {
      final tokens = tokenize(readable);
      return [
        RagChunk(
          noteId: noteId,
          title: title,
          text: _truncate(readable, _targetChunkChars),
          termFreq: _countFreq(tokens),
          tokenCount: tokens.length,
          chunkIndex: 0,
          charOffset: 0,
        ),
      ];
    }

    final chunks = <RagChunk>[];
    final current = StringBuffer();
    var currentStartOffset = 0;
    var searchCursor = 0;

    void flush() {
      final text = current.toString().trim();
      if (text.isEmpty) return;
      final tokens = tokenize(text);
      chunks.add(
        RagChunk(
          noteId: noteId,
          title: title,
          text: text,
          termFreq: _countFreq(tokens),
          tokenCount: tokens.length,
          chunkIndex: chunks.length,
          charOffset: currentStartOffset,
        ),
      );
      current.clear();
    }

    for (final para in paragraphs) {
      final foundAt = readable.indexOf(para, searchCursor);
      final paraOffset = foundAt >= 0 ? foundAt : searchCursor;
      if (foundAt >= 0) {
        searchCursor = foundAt + para.length;
      }

      if (current.length > 0 && current.length + para.length + 2 > _targetChunkChars) {
        flush();
      }
      if (para.length > _targetChunkChars) {
        var start = 0;
        while (start < para.length) {
          final end = min(start + _targetChunkChars, para.length);
          currentStartOffset = paraOffset + start;
          current.write(para.substring(start, end));
          flush();
          start = end - 60;
          if (start <= 0 || end >= para.length) break;
        }
      } else {
        if (current.isEmpty) {
          currentStartOffset = paraOffset;
        } else {
          current.write('\n\n');
        }
        current.write(para);
      }
    }
    flush();

    return chunks;
  }

  RagChunk? _selectBestChunkObj(
    _IndexedNoteDoc doc,
    Set<String> terms,
    String foldedQuery,
  ) {
    if (doc.chunks.isEmpty) return null;
    var best = doc.chunks.first;
    var bestScore = -1.0;

    for (final chunk in doc.chunks) {
      var s = 0.0;
      final foldedChunk = normalizeText(chunk.text);
      if (foldedQuery.length >= 3 && foldedChunk.contains(foldedQuery)) {
        s += 4.0;
      }
      for (final term in terms) {
        final tf = chunk.termFreq[term] ?? 0;
        if (tf > 0) {
          s += 1.0 + log(tf + 1);
        } else if (term.length >= 3 && foldedChunk.contains(term)) {
          s += 0.5;
        }
      }
      if (s > bestScore) {
        bestScore = s;
        best = chunk;
      }
    }
    return best;
  }

  String _buildSnippet(
    String chunkText,
    Set<String> terms,
    String foldedQuery,
  ) {
    final compact = chunkText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= 140) return compact;

    final folded = normalizeText(compact);
    var matchIdx = -1;
    if (foldedQuery.length >= 3) {
      matchIdx = folded.indexOf(foldedQuery);
    }
    if (matchIdx < 0) {
      for (final t in terms) {
        final i = folded.indexOf(t);
        if (i >= 0) {
          matchIdx = i;
          break;
        }
      }
    }
    if (matchIdx <= 0) {
      return _truncate(compact, 140);
    }

    final start = max(0, matchIdx - 40);
    final end = min(compact.length, start + 140);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < compact.length ? '…' : '';
    return '$prefix${compact.substring(start, end).trim()}$suffix';
  }

  double _bm25Tf(int tf, int docLen, double avgDocLen) {
    final denom = tf + _k1 * (1 - _b + _b * (docLen / max(1.0, avgDocLen)));
    return (tf * (_k1 + 1)) / denom;
  }

  Map<String, int> _countFreq(List<String> tokens) {
    final map = <String, int>{};
    for (final t in tokens) {
      map[t] = (map[t] ?? 0) + 1;
    }
    return map;
  }

  String _computeFingerprint(List<Note> notes) {
    var latestMs = 0;
    var contentHash = 0;
    for (final n in notes) {
      final ms = n.updatedAt.millisecondsSinceEpoch;
      if (ms > latestMs) latestMs = ms;
      contentHash = (contentHash ^ n.id.hashCode ^ n.title.hashCode ^ n.content.length) & 0x7fffffff;
    }
    return '${notes.length}:$latestMs:$contentHash';
  }

  String _truncate(String s, int maxLen) {
    final t = s.trim();
    if (t.length <= maxLen) return t;
    return '${t.substring(0, maxLen).trimRight()}…';
  }

  static const Map<String, String> _diacriticMap = {
    'à': 'a', 'á': 'a', 'ạ': 'a', 'ả': 'a', 'ã': 'a',
    'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ậ': 'a', 'ẩ': 'a', 'ẫ': 'a',
    'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ặ': 'a', 'ẳ': 'a', 'ẵ': 'a',
    'è': 'e', 'é': 'e', 'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
    'ê': 'e', 'ề': 'e', 'ế': 'e', 'ệ': 'e', 'ể': 'e', 'ễ': 'e',
    'ì': 'i', 'í': 'i', 'ị': 'i', 'ỉ': 'i', 'ĩ': 'i',
    'ò': 'o', 'ó': 'o', 'ọ': 'o', 'ỏ': 'o', 'õ': 'o',
    'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ộ': 'o', 'ổ': 'o', 'ỗ': 'o',
    'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ợ': 'o', 'ở': 'o', 'ỡ': 'o',
    'ù': 'u', 'ú': 'u', 'ụ': 'u', 'ủ': 'u', 'ũ': 'u',
    'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ự': 'u', 'ử': 'u', 'ữ': 'u',
    'ỳ': 'y', 'ý': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
    'đ': 'd',
  };
}
