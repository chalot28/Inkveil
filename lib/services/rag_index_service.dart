import 'dart:math';

import '../models/note.dart';
import 'ai_context_filter.dart';
import 'export_service.dart';

/// A single indexed chunk extracted from an unlocked, non-vault note.
class RagChunk {
  final int noteId;
  final String title;
  final String text;
  final Map<String, int> termFreq;
  final int tokenCount;

  const RagChunk({
    required this.noteId,
    required this.title,
    required this.text,
    required this.termFreq,
    required this.tokenCount,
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

  const RagSearchHit({
    required this.note,
    required this.score,
    required this.normalizedScore,
    required this.bestChunk,
    required this.snippet,
    required this.matchedTerms,
  });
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

      final bestChunk = _selectBestChunk(doc, uniqueQueryTerms, foldedQuery);
      final snippet = _buildSnippet(bestChunk, uniqueQueryTerms, foldedQuery);

      hits.add(
        RagSearchHit(
          note: doc.note,
          score: score,
          normalizedScore: 0.0,
          bestChunk: bestChunk,
          snippet: snippet,
          matchedTerms: matched,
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
        ),
      ];
    }

    final chunks = <RagChunk>[];
    final current = StringBuffer();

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
        ),
      );
      current.clear();
    }

    for (final para in paragraphs) {
      if (current.length > 0 && current.length + para.length + 2 > _targetChunkChars) {
        flush();
      }
      if (para.length > _targetChunkChars) {
        // Split very long single paragraph cleanly
        var start = 0;
        while (start < para.length) {
          final end = min(start + _targetChunkChars, para.length);
          current.write(para.substring(start, end));
          flush();
          start = end - 60; // slight overlap for context continuity
          if (start <= 0 || end >= para.length) break;
        }
      } else {
        if (current.length > 0) current.write('\n\n');
        current.write(para);
      }
    }
    flush();

    return chunks;
  }

  String _selectBestChunk(
    _IndexedNoteDoc doc,
    Set<String> terms,
    String foldedQuery,
  ) {
    if (doc.chunks.isEmpty) return doc.readable;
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
    return best.text;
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
