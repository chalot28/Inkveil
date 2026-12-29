import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import '../models/note.dart';
import '../models/note_revision.dart';
import '../models/note_template.dart';
import '../services/ai_service.dart';
import '../services/collab_backup_service.dart';
import '../services/duplicate_detector.dart';
import '../services/encryption_service.dart';
import '../services/live_index_service.dart';
import '../services/local_database_service.dart';
import '../services/math_notes_parser.dart';
import '../services/meeting_recorder_service.dart';
import '../services/note_share_helper.dart';
import '../services/smart_sync_scheduler.dart';
import '../services/speech_service.dart';
import '../services/sync_service.dart';
import '../services/wiki_link_parser.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/ai_processing_overlay.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/collab_admin_panel.dart';
import '../widgets/collab_milestone_rail.dart';
import '../widgets/inline_revision_diff_view.dart';
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/live_index_panel.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/quill_table_embed.dart';
import '../widgets/time_machine_sheet.dart';
import 'gemini_screen.dart';
import 'sketch_canvas_screen.dart';

class QuillEditorScreen extends StatefulWidget {
  final Note? note;
  final bool embedded;
  final VoidCallback? onSavedInWorkspace;
  final ValueChanged<Note>? onNoteSaved;
  final int? initialCharOffset;
  final String? initialHighlightText;

  const QuillEditorScreen({
    super.key,
    this.note,
    this.embedded = false,
    this.onSavedInWorkspace,
    this.onNoteSaved,
    this.initialCharOffset,
    this.initialHighlightText,
  });

  @override
  State<QuillEditorScreen> createState() => _QuillEditorScreenState();
}

class _QuillEditorScreenState extends State<QuillEditorScreen> {
  final SyncService _syncService = SyncService();
  final AiService _aiService = AiService();
  final LocalDatabaseService _localDb = LocalDatabaseService();
  final SpeechService _speechService = SpeechService();
  final MeetingRecorderService _meetingRecorder = MeetingRecorderService();
  final LiveIndexService _liveIndexService = LiveIndexService();
  int _companionTabIndex = 0; // 0: Chỉ mục sống, 1: Chat AI
  List<Map<String, dynamic>> _companionChatHistory = [];
  late final SmartSyncScheduler _smartSync;
  bool _isDictating = false;
  int _dictationAnchorOffset = 0;
  int _dictationInsertedLen = 0;
  String _dictationCurrentText = '';
  Timer? _dictationTypewriterTimer;
  Timer? _dictationThrottleTimer;
  Timer? _dictationIndexTimer;
  String? _pendingDictationText;
  Timer? _mathDebounceTimer;
  Timer? _duplicateDebounceTimer;
  Timer? _liveIndexDebounceTimer;
  bool _documentMayHaveTables = false;

  late TextEditingController _titleController;
  late QuillController _quillController;
  final FocusNode _editorFocusNode = FocusNode();
  final ScrollController _editorScrollController = ScrollController();
  final TableInteractionGuard _tableGuard = TableInteractionGuard();

  bool _isSaving = false;
  bool _hasChanges = false;
  bool _isCompanionOpen = false;
  bool _isAdminPanelOpen = false;
  Timer? _presenceTimer;
  Timer? _contributionDebounceTimer;
  int _lastReportedCharCount = 0;
  int _lastReportedWordCount = 0;
  int _collabRefreshTick = 0;
  List<NoteRevision> _milestones = const [];
  int? _previewRevisionIndex;
  bool _showAllAuthorsDiff = false;
  bool _backupBusy = false;
  final CollabBackupService _backupService = CollabBackupService(
    idleDelay: const Duration(seconds: 30),
  );
  String _lastBackupBaselineText = '';
  int _lastBackupServerSeq = 0;
  bool _isAiProcessing = false;
  bool _hasSavedOnce = false;
  bool _didMutateNote = false;
  bool _exitSyncTriggered = false;
  bool _isExiting = false;
  Note? _pendingExitSnapshot;
  int? _noteId;
  String? _lastSavedRevisionTitle;
  String? _lastSavedRevisionContent;
  int _saveGeneration = 0;
  Timer? _autoSaveTimer;
  StreamSubscription? _docChangesSub;
  static const Duration _autoSaveDelay = Duration(milliseconds: 700);
  static const Duration _liveIndexDebounceDelay = Duration(milliseconds: 600);
  final ValueNotifier<({bool isSaving, bool hasChanges, bool hasSavedOnce})>
      _saveStatus = ValueNotifier((
    isSaving: false,
    hasChanges: false,
    hasSavedOnce: false,
  ));
  OverlayEntry? _selectionOverlay;
  final GlobalKey _editorAreaKey = GlobalKey();
  Offset? _pointerDownPos;
  int _pointerDownButtons = 0;

  String? _password;
  String? _passwordHash;
  bool _isPinned = false;
  bool _isVault = false;
  List<String> _tags = [];
  String? _collabProjectId;
  String? _shareNoteId;
  String? _myRole;
  String _shareDefaultRole = 'contributor';
  bool _isShared = false;

  MathEvalResult? _liveMathResult;
  List<Note> _allNotes = [];
  List<Note> _backlinks = [];
  List<DuplicateCandidate> _duplicates = [];

  bool get _isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  bool get _isEditing => _noteId != null;
  bool get _isLocked =>
      (_passwordHash != null && _passwordHash!.isNotEmpty) ||
      (_password != null && _password!.isNotEmpty);
  bool get _aiBlocked => _isVault || _isLocked;

  @override
  void initState() {
    super.initState();
    _noteId = widget.note?.id;
    _lastSavedRevisionTitle = widget.note?.title;
    _lastSavedRevisionContent = widget.note?.content;
    _titleController = TextEditingController(text: widget.note?.title ?? '');
    _password = widget.note?.password;
    _passwordHash = widget.note?.passwordHash;
    _isPinned = widget.note?.isPinned ?? false;
    _isVault = widget.note?.isVault ?? false;
    _tags = List<String>.from(widget.note?.tags ?? const []);
    _collabProjectId = widget.note?.collabProjectId;
    _shareNoteId = widget.note?.shareNoteId;
    _myRole = widget.note?.myRole;
    _shareDefaultRole = widget.note?.shareDefaultRole ?? 'contributor';
    _isShared = widget.note?.isShared ?? false;

    _loadContent();
    _initCollabPresenceIfNeeded();
    _loadLinksContext();
    _liveIndexService.attachNote(
      noteId: _noteId?.toString(),
      initialText: _quillController.document.toPlainText(),
      aiBlocked: _aiBlocked,
    );

    _smartSync = SmartSyncScheduler(
      onSync: (reason) async {
        final snapshot = _pendingExitSnapshot ?? (mounted ? _buildNoteSnapshot() : null);
        if (snapshot == null) return false;
        final result = await _syncService.saveNote(
          snapshot,
          isNew: _noteId == null,
          waitForSync: false,
          syncToCloud: true,
        );
        if (result.success && result.id != null) {
          _noteId = result.id;
        }
        return result.isSynced;
      },
    );
    if (widget.note != null) {
      _smartSync.markSynced(
        title: widget.note!.title,
        content: widget.note!.content,
      );
    }

    _titleController.addListener(_onTextChanged);
    _docChangesSub = _quillController.document.changes.listen((event) {
      if (!_documentMayHaveTables) {
        for (final op in event.change.toList()) {
          if (op.data is Map && (op.data as Map).containsKey('table')) {
            _documentMayHaveTables = true;
            break;
          }
        }
      }
      _onTextChanged();
    });
    _quillController.addListener(_onSelectionChanged);

    if (widget.initialCharOffset != null ||
        (widget.initialHighlightText != null &&
            widget.initialHighlightText!.trim().isNotEmpty)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _jumpToInitialCitation();
      });
    }
  }

  void _jumpToInitialCitation() {
    if (!mounted) return;
    final plain = _quillController.document.toPlainText();
    if (plain.isEmpty) return;

    int? startOffset;
    int highlightLen = 0;

    final queryText = widget.initialHighlightText?.trim();
    if (queryText != null && queryText.isNotEmpty) {
      final probe = queryText.length > 48 ? queryText.substring(0, 48) : queryText;
      final idx = plain.toLowerCase().indexOf(probe.toLowerCase());
      if (idx >= 0) {
        startOffset = idx;
        highlightLen = probe.length;
      }
    }

    startOffset ??= widget.initialCharOffset;
    if (startOffset == null) return;

    final maxOffset = (plain.length - 1).clamp(0, plain.length);
    final safeStart = startOffset.clamp(0, maxOffset);
    final safeEnd = (safeStart + highlightLen).clamp(safeStart, maxOffset);

    _editorFocusNode.requestFocus();
    _quillController.updateSelection(
      TextSelection(baseOffset: safeStart, extentOffset: safeEnd),
      ChangeSource.local,
    );
  }

  void _loadContent() {
    final content = widget.note?.content ?? '';
    _documentMayHaveTables = content.contains('"table"');
    Document doc;
    if (content.isEmpty) {
      doc = Document();
    } else {
      try {
        final List<dynamic> json = jsonDecode(content);
        doc = Document.fromJson(json);
      } catch (_) {
        doc = Document()..insert(0, content);
      }
    }
    _quillController = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
  }

  Future<void> _loadLinksContext() async {
    try {
      final notes = await _localDb.getAllNotes();
      if (!mounted) return;
      setState(() {
        _allNotes = notes;
        if (widget.note != null) {
          _backlinks = WikiLinkParser.findBacklinks(
            targetNote: widget.note!,
            allNotes: notes,
          );
        }
      });
    } catch (_) {}
  }

  bool _isNormalizingTables = false;

  void _notifySaveStatus() {
    final next = (
      isSaving: _isSaving,
      hasChanges: _hasChanges,
      hasSavedOnce: _hasSavedOnce,
    );
    if (_saveStatus.value != next) {
      _saveStatus.value = next;
    }
  }

  void _onTextChanged() {
    _scheduleContributionFlush();
    if (!_isDictating) {
      _scheduleAutoBackup();
    }
    // Skip expensive per-chunk document scans while streaming dictation so the UI stays 60fps.
    if (!_isDictating) {
      if (_documentMayHaveTables && !_isNormalizingTables) {
        _isNormalizingTables = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          try {
            if (mounted) ensureTableBlockIsolation(_quillController);
          } finally {
            _isNormalizingTables = false;
          }
        });
      }
      _scheduleDeferredEditorChecks();
    }
    _markDirty();
  }

  void _scheduleDeferredEditorChecks() {
    _mathDebounceTimer?.cancel();
    _mathDebounceTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted && !_isDictating) _evaluateCurrentLineMath();
    });

    if (!_aiBlocked) {
      _liveIndexDebounceTimer?.cancel();
      _liveIndexDebounceTimer = Timer(_liveIndexDebounceDelay, () {
        if (!mounted || _isDictating || _aiBlocked) return;
        _liveIndexService.onContentChanged(_quillController.document.toPlainText());
      });
    }

    if (!_aiBlocked && _allNotes.isNotEmpty) {
      _duplicateDebounceTimer?.cancel();
      _duplicateDebounceTimer = Timer(const Duration(milliseconds: 650), () {
        if (!mounted || _isDictating || _aiBlocked || _allNotes.isEmpty) return;
        final matches = DuplicateDetector.findSimilarNotes(
          draftTitle: _titleController.text,
          draftContent: _quillController.document.toPlainText(),
          existingNotes: _allNotes,
          excludeNoteId: _noteId ?? widget.note?.id,
        );
        if (matches.length != _duplicates.length) {
          setState(() => _duplicates = matches);
        }
      });
    }
  }

  void _markDirty() {
    _saveGeneration++;
    if (!_hasChanges) {
      _hasChanges = true;
      _notifySaveStatus();
    }
    _scheduleAutoSave();
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(_autoSaveDelay, () {
      if (mounted && _hasChanges && !_isSaving) {
        _saveNote(isManual: false);
      }
    });
  }

  Note? _buildNoteSnapshot() {
    final title = _titleController.text.trim();
    final plainText = _quillController.document.toPlainText().trim();
    if (title.isEmpty && plainText.isEmpty) {
      return null;
    }
    final jsonContent = jsonEncode(_quillController.document.toDelta().toJson());
    final now = DateTime.now().toUtc();
    return Note(
      id: _noteId,
      title: title.isEmpty ? 'Không có tiêu đề' : title,
      content: jsonContent,
      createdAt: (widget.note?.createdAt ?? now).toUtc(),
      updatedAt: now,
      password: _password,
      passwordHash: _passwordHash,
      isFavorite: widget.note?.isFavorite ?? false,
      isPinned: _isPinned,
      isVault: _isVault,
      tags: List<String>.from(_tags),
      userId: widget.note?.userId,
      collabProjectId: _collabProjectId,
      shareNoteId: _shareNoteId,
      myRole: _myRole,
      shareDefaultRole: _shareDefaultRole,
      isShared: _isShared,
    );
  }

  Future<void> _openShareSheet() async {
    if (_noteId == null) {
      await _saveNote(isManual: true);
    }
    final snapshot = _buildNoteSnapshot() ??
        Note(
          id: _noteId,
          title: _titleController.text.trim().isEmpty
              ? 'Ghi chú chưa đặt tên'
              : _titleController.text.trim(),
          content: jsonEncode(_quillController.document.toDelta().toJson()),
          createdAt: widget.note?.createdAt ?? DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
          password: _password,
          passwordHash: _passwordHash,
          isFavorite: widget.note?.isFavorite ?? false,
          isPinned: _isPinned,
          isVault: _isVault,
          tags: List<String>.from(_tags),
          userId: widget.note?.userId,
          collabProjectId: _collabProjectId,
          shareNoteId: _shareNoteId,
          myRole: _myRole,
          shareDefaultRole: _shareDefaultRole,
          isShared: _isShared,
        );
    if (!mounted) return;
    final updated = await NoteShareHelper.openShareSheetForNote(context, snapshot);
    if (updated != null && mounted) {
      setState(() {
        _collabProjectId = updated.collabProjectId;
        _shareNoteId = updated.shareNoteId;
        _myRole = updated.myRole;
        _shareDefaultRole = updated.shareDefaultRole;
        _isShared = updated.isShared;
        _didMutateNote = true;
      });
      _initCollabPresenceIfNeeded();
    }
  }

  int _countWords(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  void _initCollabPresenceIfNeeded() {
    _presenceTimer?.cancel();
    _contributionDebounceTimer?.cancel();
    if (!_isShared || _collabProjectId == null || _collabProjectId!.isEmpty) {
      return;
    }
    final plain = _quillController.document.toPlainText();
    _lastReportedCharCount = plain.trim().length;
    _lastReportedWordCount = _countWords(plain);
    _lastBackupBaselineText = plain;
    final pid = _collabProjectId!;
    unawaited(NoteShareHelper.sendPresence(projectId: pid).catchError((_) {}));
    unawaited(_syncRemoteBackupHead(pid));
    _presenceTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (!mounted || !_isShared || _collabProjectId == null) return;
      unawaited(
        NoteShareHelper.sendPresence(projectId: _collabProjectId!)
            .catchError((_) {}),
      );
      _flushContributionDelta();
    });
    unawaited(_refreshMilestones());
  }

  Future<List<NoteRevision>> _loadMergedMilestones() async {
    final nid = _noteId;
    if (nid == null) return const [];
    final local = await _localDb.getNoteRevisions(nid);
    final merged = List<NoteRevision>.from(local);

    if (_isShared && _collabProjectId != null && _collabProjectId!.isNotEmpty) {
      try {
        final remote = await NoteShareHelper.fetchDecodedBackupRevisions(
          noteId: nid,
          projectId: _collabProjectId!,
        );
        if (remote.nextSeq > _lastBackupServerSeq) {
          _lastBackupServerSeq = remote.nextSeq;
        }
        for (final r in remote.revisions) {
          final isDup = merged.any(
            (m) =>
                m.label == r.label &&
                (m.savedAt.difference(r.savedAt).inSeconds).abs() <= 5,
          );
          if (!isDup) {
            merged.add(r);
          }
        }
      } catch (_) {}
    }

    merged.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return merged;
  }

  Future<void> _refreshMilestones() async {
    final nid = _noteId;
    if (nid == null) return;
    try {
      final revs = await _loadMergedMilestones();
      if (!mounted) return;
      setState(() => _milestones = revs);
    } catch (_) {}
  }

  Future<void> _syncRemoteBackupHead(String projectId) async {
    try {
      final res = await NoteShareHelper.listBackupCommits(
        projectId: projectId,
        afterSeq: _lastBackupServerSeq,
      );
      if (res.nextSeq > _lastBackupServerSeq) {
        _lastBackupServerSeq = res.nextSeq;
      }
    } catch (_) {}
  }

  void _scheduleAutoBackup() {
    if (_myRole == 'viewer' || _isVault) return;
    final currentText = _quillController.document.toPlainText();
    final baseline = _lastBackupBaselineText;
    if (baseline.isEmpty && currentText.trim().isEmpty) return;
    _backupService.recordEdit(
      previousBaseline: baseline,
      currentText: currentText,
      onCommit: (baseText, nextText, shouldEmitKeyframe, startedAt, committedAt) async {
        if (!mounted || nextText == baseText) return;
        await _persistBackupMilestone(
          baseText: baseText,
          nextText: nextText,
          label: 'Tự động sao lưu',
          forceKeyframe: shouldEmitKeyframe || _lastBackupServerSeq == 0,
          startedAt: startedAt,
          committedAt: committedAt,
        );
      },
    );
  }

  String get _currentAuthorLabel {
    return 'Bạn';
  }

  Future<void> _persistBackupMilestone({
    required String baseText,
    required String nextText,
    required String label,
    required bool forceKeyframe,
    required DateTime startedAt,
    required DateTime committedAt,
  }) async {
    if (_noteId == null) {
      await _saveNote(isManual: false);
    }
    final nid = _noteId;
    if (nid == null) return;
    final taggedLabel = label.contains('·')
        ? label
        : '$label · $_currentAuthorLabel';
    final content = jsonEncode(_quillController.document.toDelta().toJson());
    await _localDb.saveNoteRevision(
      NoteRevision(
        noteId: nid,
        title: _titleController.text.trim(),
        content: content,
        label: taggedLabel,
        savedAt: DateTime.now(),
      ),
    );
    _lastBackupBaselineText = nextText;
    await _refreshMilestones();

    if (_isShared &&
        _collabProjectId != null &&
        _collabProjectId!.isNotEmpty &&
        _myRole != 'viewer') {
      try {
        final pushed = await NoteShareHelper.pushBackupCommit(
          projectId: _collabProjectId!,
          previousText: baseText,
          currentText: nextText,
          forceKeyframe: forceKeyframe,
          parentSeq: _lastBackupServerSeq,
          baseSeq: _lastBackupServerSeq,
          startedAt: startedAt,
          committedAt: committedAt,
        );
        if (pushed != null && pushed.serverSeq > _lastBackupServerSeq) {
          _lastBackupServerSeq = pushed.serverSeq;
        }
      } catch (_) {}
    }
  }

  Future<void> _createManualBackupMilestone() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      if (_noteId == null) {
        await _saveNote(isManual: true);
      }
      final nid = _noteId;
      if (nid == null) return;
      final now = DateTime.now().toUtc();
      final nextText = _quillController.document.toPlainText();
      await _persistBackupMilestone(
        baseText: _lastBackupBaselineText,
        nextText: nextText,
        label: 'Mốc sao lưu',
        forceKeyframe: _lastBackupServerSeq == 0,
        startedAt: now,
        committedAt: now,
      );
      if (!mounted) return;
      AppSnackBar.success(context, 'Đã tạo mốc sao lưu');
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.error(context, 'Không tạo được mốc sao lưu: $e');
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  void _scheduleContributionFlush() {
    if (!_isShared || _collabProjectId == null || _myRole == 'viewer') return;
    _contributionDebounceTimer?.cancel();
    _contributionDebounceTimer = Timer(
      const Duration(milliseconds: 1200),
      _flushContributionDelta,
    );
  }

  void _flushContributionDelta() {
    if (!_isShared || _collabProjectId == null || _myRole == 'viewer') return;
    final plain = _quillController.document.toPlainText().trim();
    final chars = plain.length;
    final words = _countWords(plain);
    final charsAdded = chars - _lastReportedCharCount;
    final wordsAdded = words - _lastReportedWordCount;
    if (charsAdded > 0 || wordsAdded > 0) {
      _lastReportedCharCount = chars;
      _lastReportedWordCount = words;
      unawaited(
        NoteShareHelper.reportContribution(
          projectId: _collabProjectId!,
          charsAdded: charsAdded > 0 ? charsAdded : 0,
          wordsAdded: wordsAdded > 0 ? wordsAdded : 0,
        ).then((_) {
          if (mounted) {
            setState(() => _collabRefreshTick++);
          }
        }).catchError((_) {}),
      );
    }
  }

  Future<void> _toggleAdminPanel() async {
    if (_isVault || _isLocked) {
      AppSnackBar.info(
        context,
        'Hãy tắt Vault hoặc gỡ khóa ghi chú trước khi chia sẻ.',
      );
      return;
    }
    if (_noteId == null) {
      await _saveNote(isManual: true);
    }
    final baseNote = _buildNoteSnapshot() ??
        Note(
          id: _noteId,
          title: _titleController.text.trim().isEmpty
              ? 'Ghi chú chưa đặt tên'
              : _titleController.text.trim(),
          content: jsonEncode(_quillController.document.toDelta().toJson()),
          createdAt: widget.note?.createdAt ?? DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
          password: _password,
          passwordHash: _passwordHash,
          isFavorite: widget.note?.isFavorite ?? false,
          isPinned: _isPinned,
          isVault: _isVault,
          tags: List<String>.from(_tags),
          userId: widget.note?.userId,
          collabProjectId: _collabProjectId,
          shareNoteId: _shareNoteId,
          myRole: _myRole,
          shareDefaultRole: _shareDefaultRole,
          isShared: _isShared,
        );
    final pid = NoteShareHelper.ensureProjectId(baseNote);
    if (_collabProjectId != pid) {
      setState(() => _collabProjectId = pid);
    }
    if (!mounted) return;
    final isWide = MediaQuery.of(context).size.width >= 900;
    if (isWide) {
      setState(() {
        _isAdminPanelOpen = !_isAdminPanelOpen;
        if (_isAdminPanelOpen) _isCompanionOpen = false;
      });
    } else {
      CollabAdminPanel.showAsSheet(
        context,
        projectId: pid,
        isOwner: _myRole == null || _myRole == 'owner',
        note: baseNote.copyWith(collabProjectId: pid),
        onNoteMetaChanged: (updated) {
          if (!mounted) return;
          setState(() {
            _collabProjectId = updated.collabProjectId;
            _shareNoteId = updated.shareNoteId;
            _myRole = updated.myRole;
            _shareDefaultRole = updated.shareDefaultRole;
            _isShared = updated.isShared;
            _didMutateNote = true;
          });
          _initCollabPresenceIfNeeded();
        },
      );
    }
  }

  Future<void> _flushAndSaveOnExit() async {
    if (_exitSyncTriggered) return;
    _autoSaveTimer?.cancel();
    _tableGuard.flushActiveTable();

    final shouldPersist = _hasChanges || (!_hasSavedOnce && _noteId == null);
    if (!shouldPersist) return;

    final snapshot = _buildNoteSnapshot();
    if (snapshot == null) return;

    _exitSyncTriggered = true;
    _pendingExitSnapshot = snapshot;
    final callback = widget.onSavedInWorkspace;
    final noteSavedCallback = widget.onNoteSaved;
    final isNew = _noteId == null;

    try {
      // Persist to local SQLite immediately using the pre-captured snapshot
      // (never re-read controllers after dispose), while cloud sync runs in background.
      final result = await _syncService.saveNote(
        snapshot,
        isNew: isNew,
        waitForSync: false,
        syncToCloud: true,
      );
      if (result.success && result.id != null) {
        _noteId = result.id;
        _hasSavedOnce = true;
        _didMutateNote = true;
        _hasChanges = false;
        _lastSavedRevisionTitle = snapshot.title;
        _lastSavedRevisionContent = snapshot.content;
        _smartSync.markSynced(
          title: snapshot.title,
          content: snapshot.content,
        );
        if (noteSavedCallback != null) {
          noteSavedCallback(snapshot.copyWith(id: result.id));
        } else {
          callback?.call();
        }
      }
    } catch (e) {
      debugPrint('Auto-save on exit failed: $e');
    }
  }

  void _flushAndSyncOnExit() {
    _flushAndSaveOnExit().ignore();
  }

  void _onSelectionChanged() {
    if (_quillController.selection.isCollapsed) {
      _removeSelectionOverlay();
      if (!_isDictating) {
        _mathDebounceTimer?.cancel();
        _mathDebounceTimer = Timer(const Duration(milliseconds: 180), () {
          if (mounted && !_isDictating) _evaluateCurrentLineMath();
        });
      }
    }
  }

  void _removeSelectionOverlay() {
    _selectionOverlay?.remove();
    _selectionOverlay = null;
  }

  void _handleEditorPointerUp(PointerUpEvent event) {
    if (_isMobilePlatform) return; // Mobile uses unified contextMenuBuilder (no Copy/Paste conflict)
    // Only show floating palette on primary (left) button drag; right-click opens contextMenuBuilder.
    if (_pointerDownButtons != kPrimaryMouseButton) {
      _removeSelectionOverlay();
      return;
    }
    final downPos = _pointerDownPos ?? event.position;
    if (!_quillController.selection.isCollapsed) {
      _showSelectionOverlayAt(downPos, event.position);
      return;
    }
    // Fallback to microtask (instant, does not wait for next vsync/cursor-blink frame)
    Future.microtask(() {
      if (!mounted) return;
      if (_quillController.selection.isCollapsed) {
        _removeSelectionOverlay();
      } else {
        _showSelectionOverlayAt(downPos, event.position);
      }
    });
  }

  Widget _buildCompactPaletteWidget(ColorScheme colorScheme, {bool showClose = true}) {
    const textColors = <({String label, String? hex, Color color})>[
      (label: 'Mặc định', hex: null, color: Colors.transparent),
      (label: 'Đỏ', hex: '#EF4444', color: Color(0xFFEF4444)),
      (label: 'Cam', hex: '#F97316', color: Color(0xFFF97316)),
      (label: 'Vàng', hex: '#EAB308', color: Color(0xFFEAB308)),
      (label: 'Xanh lá', hex: '#10B981', color: Color(0xFF10B981)),
      (label: 'Xanh dương', hex: '#3B82F6', color: Color(0xFF3B82F6)),
      (label: 'Tím', hex: '#6366F1', color: Color(0xFF6366F1)),
    ];

    const highlightColors = <({String label, String? hex, Color color})>[
      (label: 'Bỏ nền', hex: null, color: Colors.transparent),
      (label: 'Vàng', hex: '#FEF08A', color: Color(0xFFFEF08A)),
      (label: 'Xanh lá', hex: '#BBF7D0', color: Color(0xFFBBF7D0)),
      (label: 'Xanh dương', hex: '#BFDBFE', color: Color(0xFFBFDBFE)),
      (label: 'Tím', hex: '#DDD6FE', color: Color(0xFFDDD6FE)),
      (label: 'Hồng', hex: '#FBCFE8', color: Color(0xFFFBCFE8)),
    ];

    void applyAttr(String key, String? hex) {
      _quillController.formatSelection(Attribute.fromKeyValue(key, hex));
    }

    return Container(
      width: 280,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _miniFormatBtn(
                icon: Icons.format_bold,
                onTap: () => _quillController.formatSelection(Attribute.bold),
              ),
              _miniFormatBtn(
                icon: Icons.format_italic,
                onTap: () => _quillController.formatSelection(Attribute.italic),
              ),
              _miniFormatBtn(
                icon: Icons.format_underline,
                onTap: () => _quillController.formatSelection(Attribute.underline),
              ),
              const SizedBox(width: 4),
              ...textColors.map(
                (c) => Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: Tooltip(
                    message: 'Chữ ${c.label}',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => applyAttr('color', c.hex),
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: c.hex == null ? colorScheme.surface : c.color,
                          shape: BoxShape.circle,
                          border: Border.all(color: colorScheme.outline.withValues(alpha: 0.45)),
                        ),
                        child: c.hex == null
                            ? Icon(Icons.format_color_reset, size: 12, color: colorScheme.onSurfaceVariant)
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                'Nền:',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: colorScheme.onSurfaceVariant),
              ),
              const SizedBox(width: 8),
              ...highlightColors.map(
                (c) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Tooltip(
                    message: 'Nền ${c.label}',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => applyAttr('background', c.hex),
                      child: Container(
                        width: 22,
                        height: 20,
                        decoration: BoxDecoration(
                          color: c.hex == null ? colorScheme.surface : c.color,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colorScheme.outline.withValues(alpha: 0.4)),
                        ),
                        child: c.hex == null
                            ? Icon(Icons.block, size: 12, color: colorScheme.onSurfaceVariant)
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
              if (showClose) ...[
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _removeSelectionOverlay,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(Icons.close, size: 16, color: colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUnifiedContextMenu(BuildContext context, QuillRawEditorState rawEditorState) {
    final colorScheme = Theme.of(context).colorScheme;
    final anchors = rawEditorState.contextMenuAnchors;
    final buttons = AdaptiveTextSelectionToolbar.getAdaptiveButtons(
      context,
      rawEditorState.contextMenuButtonItems,
    ).toList();

    // On Desktop or when cursor is collapsed (e.g. Paste only), show clean native context menu
    if (!_isMobilePlatform || _quillController.selection.isCollapsed) {
      return AdaptiveTextSelectionToolbar(anchors: anchors, children: buttons);
    }

    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      toolbarBuilder: (ctx, child) => Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(16),
        color: colorScheme.surfaceContainerHigh,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 300),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.35)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                child,
                Divider(height: 1, color: colorScheme.outlineVariant.withValues(alpha: 0.3)),
                _buildCompactPaletteWidget(colorScheme, showClose: false),
              ],
            ),
          ),
        ),
      ),
      children: buttons,
    );
  }

  void _showSelectionOverlayAt(Offset startPos, Offset endPos) {
    _removeSelectionOverlay();
    final overlay = Overlay.of(context);
    final screenSize = MediaQuery.of(context).size;
    final colorScheme = Theme.of(context).colorScheme;

    final editorBox = _editorAreaKey.currentContext?.findRenderObject() as RenderBox?;
    final editorTop = editorBox != null ? editorBox.localToGlobal(Offset.zero).dy : 180.0;
    final editorBottom = editorBox != null ? editorTop + editorBox.size.height : screenSize.height - 24.0;

    final selectionTopY = startPos.dy < endPos.dy ? startPos.dy : endPos.dy;
    final selectionBottomY = startPos.dy > endPos.dy ? startPos.dy : endPos.dy;
    final centerX = (startPos.dx + endPos.dx) / 2;

    const double popupWidth = 280;
    const double popupHeight = 84;
    const double gap = 16;

    final double left = (centerX - popupWidth / 2).clamp(12.0, screenSize.width - popupWidth - 12.0);

    // Prefer placing above selectionTopY if it fits cleanly inside editor bounds;
    // otherwise flip below selectionBottomY so it never overlaps the toolbar or highlighted text.
    double top = selectionTopY - popupHeight - gap;
    if (top < editorTop + 4) {
      top = selectionBottomY + gap;
    }
    top = top.clamp(editorTop + 4, (editorBottom - popupHeight - 8).clamp(editorTop + 4, screenSize.height));

    _selectionOverlay = OverlayEntry(
      builder: (ctx) => Positioned(
        left: left,
        top: top,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(16),
          color: colorScheme.surfaceContainerHigh,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.35)),
            ),
            child: _buildCompactPaletteWidget(colorScheme, showClose: true),
          ),
        ),
      ),
    );
    overlay.insert(_selectionOverlay!);
  }

  Widget _miniFormatBtn({required IconData icon, required VoidCallback onTap}) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 16),
      ),
    );
  }

  void _evaluateCurrentLineMath() {
    final plain = _quillController.document.toPlainText();
    final offset = _quillController.selection.baseOffset.clamp(0, plain.length);
    final before = plain.substring(0, offset);
    final lineStart = before.lastIndexOf('\n') + 1;
    final lineEndRaw = plain.indexOf('\n', offset);
    final lineEnd = lineEndRaw == -1 ? plain.length : lineEndRaw;
    final currentLine = plain.substring(lineStart, lineEnd);
    final eval = MathNotesParser.evaluateLine(currentLine);

    if (eval?.formatted != _liveMathResult?.formatted) {
      setState(() => _liveMathResult = eval);
    }
  }

  void _insertMathResult() {
    if (_liveMathResult == null) return;
    final offset = _quillController.selection.baseOffset;
    _quillController.document.insert(offset, ' ${_liveMathResult!.formatted}');
    _quillController.updateSelection(
      TextSelection.collapsed(offset: offset + _liveMathResult!.formatted.length + 1),
      ChangeSource.local,
    );
    setState(() => _liveMathResult = null);
  }

  @override
  void dispose() {
    _dictationTypewriterTimer?.cancel();
    _dictationThrottleTimer?.cancel();
    _dictationIndexTimer?.cancel();
    _mathDebounceTimer?.cancel();
    _duplicateDebounceTimer?.cancel();
    _liveIndexDebounceTimer?.cancel();
    _presenceTimer?.cancel();
    _contributionDebounceTimer?.cancel();
    _backupService.dispose();
    if (_isShared && _collabProjectId != null) {
      _flushContributionDelta();
      unawaited(
        NoteShareHelper.sendPresence(
          projectId: _collabProjectId!,
          clear: true,
        ).catchError((_) {}),
      );
    }
    _saveStatus.dispose();
    _speechService.cancel();
    _flushAndSyncOnExit();
    _liveIndexService.dispose();
    _smartSync.dispose();
    _autoSaveTimer?.cancel();
    _docChangesSub?.cancel();
    _removeSelectionOverlay();
    _titleController.dispose();
    _quillController.removeListener(_onSelectionChanged);
    _quillController.dispose();
    _editorFocusNode.dispose();
    _editorScrollController.dispose();
    _tableGuard.dispose();
    super.dispose();
  }

  Future<void> _saveNote({bool isManual = true}) async {
    _autoSaveTimer?.cancel();
    _tableGuard.flushActiveTable();
    final noteToSave = _buildNoteSnapshot();

    if (noteToSave == null) {
      if (isManual && mounted) {
        AppSnackBar.warning(context, 'Vui lòng nhập tiêu đề hoặc nội dung');
      }
      return;
    }

    final genAtStart = _saveGeneration;
    final isNew = _noteId == null;
    _isSaving = true;
    _notifySaveStatus();
    try {
      if (isManual &&
          _isEditing &&
          _noteId != null &&
          _lastSavedRevisionContent != null) {
        await _localDb.saveNoteRevision(NoteRevision(
          noteId: _noteId!,
          title: _lastSavedRevisionTitle ?? noteToSave.title,
          content: _lastSavedRevisionContent!,
          label: 'Trước khi lưu',
          savedAt: DateTime.now().toUtc(),
        ));
        unawaited(_refreshMilestones());
      }

      final result = await _syncService.saveNote(
        noteToSave,
        isNew: isNew,
        waitForSync: isManual,
        syncToCloud: isManual,
      );

      if (result.success && result.id != null) {
        _noteId = result.id;
        _didMutateNote = true;
        _lastSavedRevisionTitle = noteToSave.title;
        _lastSavedRevisionContent = noteToSave.content;
      }

      if (isManual && result.isSynced) {
        _smartSync.markSynced(
          title: noteToSave.title,
          content: noteToSave.content,
        );
      } else if (!isManual) {
        // Adaptive smart cloud sync based on edit delta, idle pause, and max dirty age
        _smartSync.notifyLocalSaved(
          title: noteToSave.title,
          content: noteToSave.content,
        );
      }

      if (mounted) {
        _hasSavedOnce = true;
        if (_saveGeneration == genAtStart) {
          _hasChanges = false;
        }
        _notifySaveStatus();
        if (result.success) {
          if (widget.onNoteSaved != null) {
            widget.onNoteSaved!(noteToSave.copyWith(id: _noteId));
          } else {
            widget.onSavedInWorkspace?.call();
          }
        }
        if (isManual) {
          AppSnackBar.success(context, 'Đã lưu & mã hóa XChaCha20');
        }
      }
    } catch (e) {
      if (isManual && mounted) {
        AppSnackBar.error(context, 'Lỗi khi lưu: $e');
      }
    } finally {
      if (mounted) {
        _isSaving = false;
        _notifySaveStatus();
        // If user kept typing while saving, schedule another auto-save.
        if (_hasChanges) {
          _scheduleAutoSave();
        }
      }
    }
  }

  Future<void> _openSketchCanvas() async {
    final result = await Navigator.push<SketchResult>(
      context,
      MaterialPageRoute(builder: (_) => const SketchCanvasScreen()),
    );
    if (result != null && mounted) {
      final idx = _quillController.selection.baseOffset.clamp(0, _quillController.document.length - 1);
      if (result.recognizedText != null && result.recognizedText!.isNotEmpty) {
        _quillController.document.insert(idx, '${result.recognizedText} ');
      } else if (result.imagePath != null) {
        _quillController.document.insert(idx, '\n[Bản phác thảo]: ${result.imagePath}\n');
      }
      setState(() => _hasChanges = true);
    }
  }

  Future<void> _toggleInlineRevisionPreview(int index) async {
    if (!_isEditing || _noteId == null) {
      AppSnackBar.info(context, 'Hãy lưu ghi chú ít nhất 1 lần để có lịch sử phiên bản');
      return;
    }
    if (!_showAllAuthorsDiff && _previewRevisionIndex == index) {
      setState(() => _previewRevisionIndex = null);
      return;
    }
    // Open instantly from in-memory milestones (0ms), then sync new server
    // commits silently in the background via incremental `after_seq`.
    if (_milestones.isNotEmpty) {
      setState(() {
        _showAllAuthorsDiff = false;
        _previewRevisionIndex = index.clamp(0, _milestones.length - 1);
      });
      unawaited(_refreshMilestones());
      return;
    }
    final local = await _localDb.getNoteRevisions(_noteId!);
    if (!mounted) return;
    if (local.isEmpty) {
      unawaited(_refreshMilestones());
      return;
    }
    setState(() {
      _milestones = local;
      _showAllAuthorsDiff = false;
      _previewRevisionIndex = index.clamp(0, local.length - 1);
    });
    unawaited(_refreshMilestones());
  }

  Future<void> _toggleAllAuthorsDiffView() async {
    if (!_isEditing || _noteId == null) {
      AppSnackBar.info(context, 'Hãy lưu ghi chú ít nhất 1 lần để xem lịch sử chỉnh sửa');
      return;
    }
    if (_showAllAuthorsDiff) {
      setState(() => _showAllAuthorsDiff = false);
      return;
    }
    // Open instantly from local/cached milestones, refresh server in background.
    if (_milestones.isNotEmpty) {
      setState(() {
        _previewRevisionIndex = null;
        _showAllAuthorsDiff = true;
      });
      unawaited(_refreshMilestones());
      return;
    }
    final local = await _localDb.getNoteRevisions(_noteId!);
    if (!mounted) return;
    if (local.isEmpty) {
      AppSnackBar.info(context, 'Chưa có mốc sao lưu nào để so sánh');
      unawaited(_refreshMilestones());
      return;
    }
    setState(() {
      _milestones = local;
      _previewRevisionIndex = null;
      _showAllAuthorsDiff = true;
    });
    unawaited(_refreshMilestones());
  }

  void _restoreRevision(NoteRevision rev) {
    final oldController = _quillController;
    _docChangesSub?.cancel();
    oldController.removeListener(_onSelectionChanged);

    Document doc;
    try {
      final decoded = jsonDecode(rev.content);
      doc = decoded is List
          ? Document.fromJson(decoded)
          : (Document()..insert(0, rev.content));
    } catch (_) {
      doc = Document()..insert(0, rev.content);
    }

    final newController = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _documentMayHaveTables = rev.content.contains('"table"');

    setState(() {
      _titleController.text = rev.title;
      _quillController = newController;
      _hasChanges = true;
      _previewRevisionIndex = null;
    });
    oldController.dispose();

    _docChangesSub = _quillController.document.changes.listen((event) {
      if (!_documentMayHaveTables) {
        for (final op in event.change.toList()) {
          if (op.data is Map && (op.data as Map).containsKey('table')) {
            _documentMayHaveTables = true;
            break;
          }
        }
      }
      _onTextChanged();
    });
    _quillController.addListener(_onSelectionChanged);
    _markDirty();
    AppSnackBar.success(context, 'Đã khôi phục phiên bản "${rev.label}"');
  }

  Future<void> _openTimeMachine({int initialIndex = 0}) async {
    if (!_isEditing || _noteId == null) {
      AppSnackBar.info(context, 'Hãy lưu ghi chú ít nhất 1 lần để có lịch sử phiên bản');
      return;
    }
    final revisions = await _localDb.getNoteRevisions(_noteId!);
    if (!mounted) return;
    setState(() => _milestones = revisions);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => TimeMachineSheet(
        revisions: revisions,
        initialIndex: initialIndex,
        canRestore: _myRole == null || _myRole == 'owner',
        currentPlainText: _quillController.document.toPlainText(),
        onRestore: _restoreRevision,
      ),
    );
  }

  void _showLockDialog() {
    final passwordController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_isLocked ? 'Quản lý khóa ghi chú' : 'Khóa ghi chú (PBKDF2)'),
        content: TextField(
          controller: passwordController,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Mật khẩu mới (để trống để gỡ khóa)',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          FilledButton(
            onPressed: () {
              final raw = passwordController.text;
              setState(() {
                if (raw.isEmpty) {
                  _password = null;
                  _passwordHash = null;
                } else {
                  _password = null; // Never store plaintext once hashed
                  _passwordHash = PasswordHasher.hashPassword(raw);
                  _isCompanionOpen = false;
                }
                _hasChanges = true;
              });
              Navigator.pop(ctx);
              AppSnackBar.info(
                context,
                _isLocked ? 'Đã bật khóa PBKDF2 + Sinh trắc học' : 'Đã gỡ khóa ghi chú',
              );
            },
            child: const Text('Áp dụng'),
          ),
        ],
      ),
    );
  }

  void _showAddTagDialog() {
    final tagController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Thêm thẻ #tag'),
        content: TextField(
          controller: tagController,
          decoration: const InputDecoration(
            hintText: 'ví dụ: pc, dự-án, prompt',
            prefixText: '#',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          FilledButton(
            onPressed: () {
              final clean = tagController.text.trim().replaceAll('#', '').toLowerCase();
              if (clean.isNotEmpty && !_tags.contains(clean)) {
                setState(() {
                  _tags.add(clean);
                  _hasChanges = true;
                });
              }
              Navigator.pop(ctx);
            },
            child: const Text('Thêm'),
          ),
        ],
      ),
    );
  }

  void _showWikiLinkPicker() {
    final candidates = _allNotes.where((n) => n.id != (_noteId ?? widget.note?.id) && !n.isVault).toList();
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Liên kết tới ghi chú [[...]]', style: Theme.of(ctx).textTheme.headlineSmall),
              const SizedBox(height: 10),
              if (candidates.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Chưa có ghi chú nào khác để liên kết.'),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    itemBuilder: (_, i) {
                      final target = candidates[i];
                      return ListTile(
                        leading: const Icon(Icons.article_outlined),
                        title: Text(target.title),
                        onTap: () {
                          Navigator.pop(ctx);
                          final idx = _quillController.selection.baseOffset;
                          _quillController.document.insert(idx, '[[${target.title}]] ');
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _insertTemplateDialog() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: NoteTemplate.presets
              .map(
                (t) => ListTile(
                  leading: Text(t.icon, style: const TextStyle(fontSize: 20)),
                  title: Text(t.name),
                  onTap: () {
                    Navigator.pop(ctx);
                    final idx = _quillController.selection.baseOffset;
                    _quillController.document.insert(idx, '\n${t.content}');
                  },
                ),
              )
              .toList(),
        ),
      ),
    );
  }

  Future<void> _runInlineAiAction(String actionLabel, String instruction) async {
    if (_aiBlocked) {
      AppSnackBar.warning(context, 'Ghi chú Veil Keep/Khóa được cô lập hoàn toàn khỏi AI');
      return;
    }

    final sel = _quillController.selection;
    final fullText = _quillController.document.toPlainText();
    final hasSelection = !sel.isCollapsed && sel.end <= fullText.length;
    final targetText = hasSelection ? fullText.substring(sel.start, sel.end) : fullText;

    if (targetText.trim().isEmpty) {
      AppSnackBar.warning(context, 'Chưa có nội dung để AI xử lý');
      return;
    }

    setState(() => _isAiProcessing = true);
    try {
      final result = await _aiService.sendMessage(
        '$instruction\n\nNội dung:\n$targetText',
        mode: AiMode.noteExpert,
      );
      if (!mounted) return;
      if (hasSelection) {
        _quillController.replaceText(
          sel.start,
          sel.end - sel.start,
          result.trim(),
          null,
        );
      } else {
        final endIdx = _quillController.document.length - 1;
        _quillController.document.insert(endIdx, '\n\n--- ✦ AI ($actionLabel) ---\n${result.trim()}\n');
      }
      AppSnackBar.success(context, 'AI đã hoàn tất: $actionLabel');
    } catch (e) {
      if (mounted) AppSnackBar.error(context, 'Lỗi AI: $e');
    } finally {
      if (mounted) setState(() => _isAiProcessing = false);
    }
  }

  Future<void> _autoTagWithAi() async {
    if (_aiBlocked) {
      AppSnackBar.warning(context, 'Không thể Auto-Tag ghi chú Veil Keep/Khóa');
      return;
    }
    setState(() => _isAiProcessing = true);
    try {
      final draft = Note(
        title: _titleController.text,
        content: _quillController.document.toPlainText(),
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        isVault: _isVault,
        passwordHash: _passwordHash,
        password: _password,
      );
      final suggested = await _aiService.autoTagNote(draft);
      if (mounted && suggested.isNotEmpty) {
        var addedAny = false;
        setState(() {
          for (final t in suggested) {
            if (!_tags.contains(t)) {
              _tags.add(t);
              addedAny = true;
            }
          }
        });
        if (addedAny) {
          _markDirty();
        }
        AppSnackBar.success(context, 'AI đã gắn ${suggested.length} thẻ');
      }
    } finally {
      if (mounted) setState(() => _isAiProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isWide = MediaQuery.of(context).size.width >= 900;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _isExiting) return;
        _isExiting = true;
        await _flushAndSaveOnExit();
        if (context.mounted) {
          Navigator.of(context).pop(result ?? _didMutateNote);
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isDictating)
              const Text(
                '● Đang nghe...',
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.redAccent,
                  fontWeight: FontWeight.w600,
                ),
              )
            else
              ValueListenableBuilder<({bool isSaving, bool hasChanges, bool hasSavedOnce})>(
                valueListenable: _saveStatus,
                builder: (context, status, _) {
                  if (status.isSaving) {
                    return Text(
                      'Đang lưu...',
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w400,
                      ),
                    );
                  }
                  if (status.hasChanges) {
                    return Text(
                      'Chưa lưu',
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w400,
                      ),
                    );
                  }
                  if (status.hasSavedOnce) {
                    final shareLabel = _isShared
                        ? (_myRole == 'viewer'
                            ? ' • Chỉ xem'
                            : _myRole == 'proposer'
                                ? ' • Gợi ý sửa'
                                : ' • Đang chia sẻ')
                        : '';
                    return Text(
                      'Đã tự lưu$shareLabel',
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    );
                  }
                  if (_isShared) {
                    return Text(
                      _myRole == 'viewer'
                          ? 'Đang chia sẻ • Chỉ xem'
                          : _myRole == 'proposer'
                              ? 'Đang chia sẻ • Gợi ý sửa'
                              : 'Đang chia sẻ',
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Cộng tác',
            icon: Icon(
              _isShared ? Icons.group_rounded : Icons.share_outlined,
              size: 21,
              color: ((isWide && _isAdminPanelOpen) || _isShared)
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
            ),
            onPressed: _toggleAdminPanel,
          ),
          _isDictating
              ? IconButton.filledTonal(
                  tooltip: 'Dừng & chèn chữ',
                  style: IconButton.styleFrom(
                    backgroundColor: colorScheme.errorContainer,
                    foregroundColor: colorScheme.onErrorContainer,
                  ),
                  icon: const Icon(Icons.stop_rounded, size: 20),
                  onPressed: _toggleDictation,
                )
              : IconButton(
                  tooltip: 'Đọc thành chữ',
                  icon: Icon(
                    Icons.mic_none_rounded,
                    size: 21,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  onPressed: _toggleDictation,
                ),
          if (!_aiBlocked) ...[
            const SizedBox(width: 2),
            _isCompanionOpen
                ? IconButton.filledTonal(
                    tooltip: 'Đóng trợ lý',
                    style: IconButton.styleFrom(
                      backgroundColor: colorScheme.primaryContainer,
                      foregroundColor: colorScheme.onPrimaryContainer,
                    ),
                    icon: InkveilAiMark(
                      size: 26,
                      color: colorScheme.onPrimaryContainer,
                    ),
                    onPressed: () {
                      final isWide = MediaQuery.of(context).size.width >= 900;
                      if (isWide) {
                        setState(() {
                          _isCompanionOpen = !_isCompanionOpen;
                          if (_isCompanionOpen) _isAdminPanelOpen = false;
                        });
                      } else {
                        _openMobileAiChatSheet();
                      }
                    },
                  )
                : IconButton(
                    tooltip: 'Mở trợ lý',
                    icon: InkveilAiMark(
                      size: 26,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    onPressed: () {
                      final isWide = MediaQuery.of(context).size.width >= 900;
                      if (isWide) {
                        setState(() {
                          _isCompanionOpen = !_isCompanionOpen;
                          if (_isCompanionOpen) _isAdminPanelOpen = false;
                        });
                      } else {
                        _openMobileAiChatSheet();
                      }
                    },
                  ),
          ],
          const SizedBox(width: 2),
          PopupMenuButton<String>(
            tooltip: 'Tùy chọn ghi chú',
            icon: Icon(
              (_isVault || _isLocked) ? Icons.shield_outlined : Icons.more_vert_rounded,
              size: 21,
              color: (_isVault || _isLocked)
                  ? M3ETokens.vaultSafeEmerald
                  : colorScheme.onSurfaceVariant,
            ),
            padding: const EdgeInsets.only(right: 4),
            onSelected: (value) {
              switch (value) {
                case 'pin':
                  setState(() {
                    _isPinned = !_isPinned;
                    _hasChanges = true;
                  });
                case 'vault':
                  setState(() {
                    _isVault = !_isVault;
                    if (_isVault) _isCompanionOpen = false;
                    _hasChanges = true;
                  });
                case 'lock':
                  _showLockDialog();
                case 'tag':
                  _showAddTagDialog();
                case 'autotag':
                  _autoTagWithAi();
                case 'history':
                  _openTimeMachine();
                case 'backup_now':
                  _createManualBackupMilestone();
                case 'all_authors':
                  _toggleAllAuthorsDiffView();
                case 'sketch':
                  _openSketchCanvas();
                case 'table':
                  _showInsertTableDialog();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'pin',
                child: ListTile(
                  dense: true,
                  leading: Icon(_isPinned ? Icons.push_pin : Icons.push_pin_outlined),
                  title: Text(_isPinned ? 'Bỏ ghim' : 'Ghim lên đầu'),
                ),
              ),
              PopupMenuItem(
                value: 'vault',
                child: ListTile(
                  dense: true,
                  leading: Icon(
                    _isVault ? Icons.shield : Icons.shield_outlined,
                    color: _isVault ? M3ETokens.vaultSafeEmerald : null,
                  ),
                  title: Text(_isVault ? 'Tắt chế độ Vault' : 'Đưa vào Vault (Chặn AI)'),
                ),
              ),
              PopupMenuItem(
                value: 'lock',
                child: ListTile(
                  dense: true,
                  leading: Icon(_isLocked ? Icons.lock : Icons.lock_open_outlined),
                  title: Text(_isLocked ? 'Quản lý khóa' : 'Khóa ghi chú'),
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'tag',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.label_outline),
                  title: Text('Thêm #tag'),
                ),
              ),
              if (!_aiBlocked)
                PopupMenuItem(
                  value: 'autotag',
                  child: ListTile(
                    dense: true,
                    leading: InkveilAiMark(
                      size: 24,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    title: const Text('Tự gắn thẻ bằng AI'),
                  ),
                ),
              const PopupMenuItem(
                value: 'history',
                child: ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.history),
                  title: Text('Time Machine (Lịch sử)'),
                ),
              ),
              if (!isWide && _noteId != null && _isShared) ...[
                const PopupMenuItem(
                  value: 'all_authors',
                  child: ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.difference_outlined),
                    title: Text('Lịch sử theo tác giả'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'backup_now',
                  child: ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.bookmark_add_outlined),
                    title: Text('Tạo mốc sao lưu'),
                  ),
                ),
              ],
              const PopupMenuItem(
                value: 'table',
                child: ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.table_chart_outlined),
                  title: Text('Chèn bảng'),
                ),
              ),
              const PopupMenuItem(
                value: 'sketch',
                child: ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.draw_outlined),
                  title: Text('Phác thảo vẽ tay'),
                ),
              ),
            ],
          ),
          ValueListenableBuilder<({bool isSaving, bool hasChanges, bool hasSavedOnce})>(
            valueListenable: _saveStatus,
            builder: (context, status, _) {
              if (!status.isSaving) return const SizedBox.shrink();
              return const Padding(
                padding: EdgeInsets.all(14),
                child: M3ELoadingIndicator(size: 18),
              );
            },
          ),
        ],
      ),
      body: Row(
        children: [
          Expanded(
            flex: 3,
            child: Stack(
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final sidePad =
                        ((constraints.maxWidth - 960) / 2).clamp(24.0, 96.0);
                    return Column(
                      children: [
                        if (_aiBlocked)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                            color: M3ETokens.vaultSafeEmerald.withValues(alpha: 0.14),
                            child: const Row(
                              children: [
                                Icon(Icons.shield, size: 15, color: M3ETokens.vaultSafeEmerald),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Chế độ Zero-Knowledge: Ghi chú này bị cấm tuyệt đối gửi cho AI.',
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(sidePad, 22, sidePad, 6),
                          child: TextField(
                            controller: _titleController,
                            maxLines: null,
                            textCapitalization: TextCapitalization.sentences,
                            style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w700,
                              height: 1.24,
                              letterSpacing: -0.5,
                              color: colorScheme.onSurface,
                            ),
                            decoration: InputDecoration(
                              hintText: 'Tiêu đề ghi chú...',
                              hintStyle: TextStyle(
                                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.42),
                                fontWeight: FontWeight.w700,
                              ),
                              border: InputBorder.none,
                              isCollapsed: true,
                            ),
                          ),
                        ),
                        if (_tags.isNotEmpty)
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: (sidePad - 16).clamp(0.0, double.infinity)),
                            child: _buildTagsBar(colorScheme),
                          ),
                        if (_duplicates.isNotEmpty)
                          Container(
                            margin: EdgeInsets.symmetric(horizontal: sidePad, vertical: 4),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: M3ETokens.vaultOpenAmber.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.content_copy_outlined, size: 16, color: M3ETokens.vaultOpenAmber),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Có thể trùng với "${_duplicates.first.note.title}" (${(_duplicates.first.similarity * 100).round()}%)',
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                TextButton(
                                  onPressed: () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(builder: (_) => QuillEditorScreen(note: _duplicates.first.note)),
                                    );
                                  },
                                  child: const Text('Xem'),
                                ),
                              ],
                            ),
                          ),
                        if (_liveMathResult != null) _buildMathBanner(colorScheme),
                        _buildMeetingBanner(colorScheme),
                        Expanded(
                          key: _editorAreaKey,
                          child: (_showAllAuthorsDiff ||
                                  (_previewRevisionIndex != null &&
                                      _previewRevisionIndex! < _milestones.length))
                              ? Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    sidePad,
                                    8,
                                    sidePad,
                                    16,
                                  ),
                                  child: InlineRevisionDiffView(
                                    showAllAuthors: _showAllAuthorsDiff,
                                    allRevisions: _milestones,
                                    revision: (!_showAllAuthorsDiff &&
                                            _previewRevisionIndex != null &&
                                            _previewRevisionIndex! < _milestones.length)
                                        ? _milestones[_previewRevisionIndex!]
                                        : null,
                                    currentPlainText:
                                        _quillController.document.toPlainText(),
                                    canRestore:
                                        _myRole == null || _myRole == 'owner',
                                    onRestore: (!_showAllAuthorsDiff &&
                                            _previewRevisionIndex != null &&
                                            _previewRevisionIndex! < _milestones.length)
                                        ? () => _restoreRevision(
                                              _milestones[_previewRevisionIndex!],
                                            )
                                        : null,
                                    onClose: () => setState(() {
                                      _previewRevisionIndex = null;
                                      _showAllAuthorsDiff = false;
                                    }),
                                  ),
                                )
                              : Listener(
                            onPointerDown: (e) {
                              _pointerDownPos = e.position;
                              _pointerDownButtons = e.buttons;
                              _removeSelectionOverlay();
                              // When the user clicks outside any table cell into
                              // QuillEditor prose, immediately unfocus the table
                              // cell so its TextInputConnection closes before
                              // QuillRawEditor opens its own.
                              final insideTable =
                                  _tableGuard.consumePointerDownInTable();
                              if (_tableGuard.isTableFocused && !insideTable) {
                                _tableGuard.exitTableFocus(
                                  editorFocusNode: _editorFocusNode,
                                );
                              }
                            },
                            onPointerUp: _handleEditorPointerUp,
                            child: RepaintBoundary(
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _tableGuard.isFocused,
                                builder: (context, tableFocused, _) {
                                  return QuillEditor.basic(
                                  controller: _quillController,
                                  focusNode: _editorFocusNode,
                                  scrollController: _editorScrollController,
                                  config: QuillEditorConfig(
                                    showCursor: !tableFocused,
                                    paintCursorAboveText: true,
                                    customStyles: _buildEditorStyles(colorScheme),
                                    onTapDown: (_, _) =>
                                        _tableGuard.handleEditorTapDown(),
                                    onTapUp: (_, _) =>
                                        _tableGuard.handleEditorTapUp(),
                                    onKeyPressed: (_, _) =>
                                        _tableGuard.isTableFocused
                                            ? KeyEventResult.ignored
                                            : null,
                                    embedBuilders: [
                                      TableEmbedBuilder(
                                        editorFocusNode: _editorFocusNode,
                                        guard: _tableGuard,
                                      ),
                                    ],
                                    contextMenuBuilder: _buildUnifiedContextMenu,
                                    padding: EdgeInsets.fromLTRB(
                                      sidePad,
                                      10,
                                      sidePad,
                                      96,
                                    ),
                                    placeholder:
                                        'Bắt đầu viết... (/ lệnh nhanh, [[ nối note, = tính toán)',
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                        if (_backlinks.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 74),
                            child: _buildBacklinksFooter(colorScheme),
                          ),
                      ],
                    );
                  },
                ),
                // AI / Dictation / Offline Transcription translucent veil overlay
                ValueListenableBuilder<bool>(
                  valueListenable: _meetingRecorder.isTranscribing,
                  builder: (context, isTranscribing, _) {
                    final showProcessing = _isAiProcessing || isTranscribing;
                    final showOverlay = showProcessing || _isDictating;
                    final label = isTranscribing
                        ? 'AI đang chép lời offline...'
                        : _isAiProcessing
                            ? 'AI đang xử lý ghi chú...'
                            : 'Đang nghe giọng nói...';
                    return Positioned.fill(
                      child: AiProcessingOverlay(
                        visible: showOverlay,
                        mode: showProcessing
                            ? AiOverlayMode.processing
                            : AiOverlayMode.listening,
                        label: label,
                        blockInteraction: true,
                        onStop: _isDictating && !showProcessing
                            ? _toggleDictation
                            : null,
                      ),
                    );
                  },
                ),
                // M3 Expressive floating formatting pill dock at bottom
                if (_previewRevisionIndex == null && !_showAllAuthorsDiff)
                  AnimatedPositioned(
                  duration: M3ETokens.springDuration,
                  curve: M3ETokens.springCurve,
                  left: 14,
                  right: 14,
                  bottom: 14,
                  child: SafeArea(
                    top: false,
                    child: _FloatingQuillToolbar(
                      controller: _quillController,
                      colorScheme: colorScheme,
                    ),
                  ),
                  ),
              ],
            ),
          ),
          if (isWide && ((_isCompanionOpen && !_aiBlocked) || (_isAdminPanelOpen && _collabProjectId != null)))
            RepaintBoundary(
              child: SizedBox(
                width: 340,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 140),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: (_isAdminPanelOpen && _collabProjectId != null)
                      ? KeyedSubtree(
                          key: const ValueKey('panel_collab'),
                          child: CollabAdminPanel(
                            projectId: _collabProjectId!,
                            isOwner: _myRole == null || _myRole == 'owner',
                            refreshTick: _collabRefreshTick,
                            note: _buildNoteSnapshot()?.copyWith(
                                  collabProjectId: _collabProjectId,
                                ) ??
                                Note(
                                  id: _noteId,
                                  title: _titleController.text.trim(),
                                  content: jsonEncode(
                                    _quillController.document.toDelta().toJson(),
                                  ),
                                  createdAt: widget.note?.createdAt ??
                                      DateTime.now().toUtc(),
                                  updatedAt: DateTime.now().toUtc(),
                                  collabProjectId: _collabProjectId,
                                  shareNoteId: _shareNoteId,
                                  myRole: _myRole,
                                  shareDefaultRole: _shareDefaultRole,
                                  isShared: _isShared,
                                ),
                            onNoteMetaChanged: (updated) {
                              if (!mounted) return;
                              setState(() {
                                _collabProjectId = updated.collabProjectId;
                                _shareNoteId = updated.shareNoteId;
                                _myRole = updated.myRole;
                                _shareDefaultRole = updated.shareDefaultRole;
                                _isShared = updated.isShared;
                                _didMutateNote = true;
                              });
                              _initCollabPresenceIfNeeded();
                            },
                            onClose: () =>
                                setState(() => _isAdminPanelOpen = false),
                          ),
                        )
                      : Container(
                          key: const ValueKey('panel_ai'),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerLow,
                            border: Border(
                              left: BorderSide(
                                color: colorScheme.outlineVariant
                                    .withValues(alpha: 0.3),
                              ),
                            ),
                          ),
                          child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: _buildCompanionTabSwitcher(colorScheme),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: 'Đóng',
                            icon: Icon(
                              Icons.close_rounded,
                              size: 19,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            onPressed: () => setState(() => _isCompanionOpen = false),
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: colorScheme.outlineVariant.withValues(alpha: 0.22),
                    ),
                    Expanded(
                      child: ClipRect(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            IgnorePointer(
                              ignoring: _companionTabIndex != 0,
                              child: AnimatedOpacity(
                                opacity: _companionTabIndex == 0 ? 1.0 : 0.0,
                                duration: const Duration(milliseconds: 140),
                                curve: Curves.easeOut,
                                child: LiveIndexPanel(
                                  service: _liveIndexService,
                                  onJumpToOffset: _jumpToEditorOffset,
                                  onInsertTodo: _insertTodoFromIndex,
                                ),
                              ),
                            ),
                            IgnorePointer(
                              ignoring: _companionTabIndex != 1,
                              child: AnimatedOpacity(
                                opacity: _companionTabIndex == 1 ? 1.0 : 0.0,
                                duration: const Duration(milliseconds: 140),
                                curve: Curves.easeOut,
                                child: GeminiScreen(
                                  initialNote: {
                                    'title': _titleController.text,
                                    'content': _quillController.document.toPlainText(),
                                  },
                                  getLiveNoteTitle: () => _titleController.text,
                                  getLiveNoteContent: () =>
                                      _quillController.document.toPlainText(),
                                  onInsertToNote: _insertAiTextIntoNote,
                                  onReplaceNote: _replaceNoteContentWithAi,
                                  companionMessages: _companionChatHistory,
                                  onCompanionMessagesChanged: (msgs) {
                                    _companionChatHistory = msgs;
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ),
              ),
            ),
          if (isWide && _noteId != null && _isShared)
            CollabMilestoneRail(
              revisions: _milestones,
              selectedIndex: _showAllAuthorsDiff ? null : _previewRevisionIndex,
              showingAllAuthors: _showAllAuthorsDiff,
              busy: _backupBusy,
              onCreateBackup: _createManualBackupMilestone,
              onShowAllAuthors: _toggleAllAuthorsDiffView,
              onSelectRevision: _toggleInlineRevisionPreview,
            ),
        ],
      ),
      ),
    );
  }

  Widget _buildCompanionTabSwitcher(
    ColorScheme cs, {
    int? selectedIndex,
    ValueChanged<int>? onChanged,
    double verticalPadding = 7,
  }) {
    final activeIdx = selectedIndex ?? _companionTabIndex;
    const animDuration = Duration(milliseconds: 260);
    const animCurve = Curves.easeOutCubic;

    Widget tab(int idx, String label, IconData icon) {
      final selected = activeIdx == idx;
      final targetColor = selected ? cs.onPrimaryContainer : cs.onSurfaceVariant;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (activeIdx == idx) return;
            if (onChanged != null) {
              onChanged(idx);
            } else {
              setState(() => _companionTabIndex = idx);
            }
          },
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: verticalPadding, horizontal: 10),
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: targetColor),
              duration: animDuration,
              curve: animCurve,
              builder: (context, color, _) {
                final c = color ?? targetColor;
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 14, color: c),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                          color: c,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedAlign(
              alignment: activeIdx == 0 ? Alignment.centerLeft : Alignment.centerRight,
              duration: animDuration,
              curve: animCurve,
              child: FractionallySizedBox(
                widthFactor: 0.5,
                heightFactor: 1.0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                ),
              ),
            ),
          ),
          Row(
            children: [
              tab(0, 'Mục lục', Icons.subject_rounded),
              tab(1, 'Chat', Icons.chat_bubble_outline_rounded),
            ],
          ),
        ],
      ),
    );
  }

  /// Jumps directly to an original passage in the editor (0-token local navigation).
  void _jumpToEditorOffset(int startOffset, int endOffset) {
    final docLen = _quillController.document.length;
    if (docLen <= 0) return;
    final maxIdx = docLen - 1;
    final safeStart = startOffset.clamp(0, maxIdx);
    final safeEnd = endOffset.clamp(safeStart, maxIdx);
    // Highlight briefly so the user visually spots the original passage
    final highlightEnd = safeEnd > safeStart
        ? (safeStart + 160).clamp(safeStart, safeEnd)
        : safeStart;
    _editorFocusNode.requestFocus();
    _quillController.updateSelection(
      TextSelection(baseOffset: safeStart, extentOffset: highlightEnd),
      ChangeSource.local,
    );
  }

  /// Inserts an extracted action item straight into the note as a checklist line.
  void _insertTodoFromIndex(String todoText) {
    final clean = todoText.trim();
    if (clean.isEmpty) return;
    final docLen = _quillController.document.length;
    final insertAt = docLen > 0 ? docLen - 1 : 0;
    final prefix = insertAt > 0 ? '\n' : '';
    final line = '$prefix$clean';
    final textStart = insertAt + prefix.length;
    _quillController.document.insert(insertAt, line);
    _quillController.document.format(textStart, clean.length, Attribute.unchecked);
    _quillController.updateSelection(
      TextSelection.collapsed(offset: insertAt + line.length),
      ChangeSource.local,
    );
    _markDirty();
    if (mounted) {
      AppSnackBar.success(context, 'Đã thêm vào checklist trong ghi chú');
    }
  }

  void _openMobileAiChatSheet() {
    var sheetTab = _companionTabIndex;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.86,
              child: Column(
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(top: 10, bottom: 8),
                      decoration: BoxDecoration(
                        color: cs.outlineVariant.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                    child: _buildCompanionTabSwitcher(
                      cs,
                      selectedIndex: sheetTab,
                      onChanged: (idx) => setSheetState(() => sheetTab = idx),
                      verticalPadding: 9,
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.18),
                  ),
                  Expanded(
                    child: IndexedStack(
                      index: sheetTab,
                      children: [
                        LiveIndexPanel(
                          service: _liveIndexService,
                          onJumpToOffset: (s, e) {
                            Navigator.pop(ctx);
                            _jumpToEditorOffset(s, e);
                          },
                          onInsertTodo: (todo) {
                            _insertTodoFromIndex(todo);
                            Navigator.pop(ctx);
                          },
                        ),
                        GeminiScreen(
                          initialNote: {
                            'title': _titleController.text,
                            'content': _quillController.document.toPlainText(),
                          },
                          getLiveNoteTitle: () => _titleController.text,
                          getLiveNoteContent: () =>
                              _quillController.document.toPlainText(),
                          onInsertToNote: (text) {
                            _insertAiTextIntoNote(text);
                            Navigator.pop(ctx);
                          },
                          onReplaceNote: (text) {
                            _replaceNoteContentWithAi(text);
                            Navigator.pop(ctx);
                          },
                          companionMessages: _companionChatHistory,
                          onCompanionMessagesChanged: (msgs) {
                            _companionChatHistory = msgs;
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Schedules a throttled live dictation update (~100ms) so rapid partial
  /// hypotheses never spam Quill rebuilds, while flushing immediately when
  /// [finalize] is true.
  void _applyLiveDictationText(String rawText, {bool finalize = false}) {
    if (finalize) {
      _dictationThrottleTimer?.cancel();
      _dictationThrottleTimer = null;
      _pendingDictationText = null;
      _commitLiveDictationText(rawText, finalize: true);
      _scheduleDeferredEditorChecks();
      return;
    }

    _pendingDictationText = rawText;
    if (_dictationThrottleTimer?.isActive == true) return;

    _commitLiveDictationText(rawText, finalize: false);
    _pendingDictationText = null;
    _dictationThrottleTimer = Timer(const Duration(milliseconds: 100), () {
      final queued = _pendingDictationText;
      _pendingDictationText = null;
      if (queued != null && mounted) {
        _commitLiveDictationText(queued, finalize: false);
      }
    });
  }

  /// Replaces only the changed suffix at [_dictationAnchorOffset] so live
  /// speech streams straight into the cursor with zero flicker.
  void _commitLiveDictationText(String rawText, {bool finalize = false}) {
    final docLen = _quillController.document.length;
    final maxIdx = docLen > 0 ? docLen - 1 : 0;

    final base = _dictationAnchorOffset.clamp(0, maxIdx);
    final oldLen = _dictationInsertedLen.clamp(0, maxIdx - base);

    final cleaned = rawText.trimLeft();
    final nextText = finalize && cleaned.trimRight().isNotEmpty
        ? '${cleaned.trimRight()} '
        : cleaned;

    // Find common prefix to minimize Quill delta churn / flicker
    var prefix = 0;
    final minLen =
        _dictationCurrentText.length < nextText.length
            ? _dictationCurrentText.length
            : nextText.length;
    while (prefix < minLen &&
        _dictationCurrentText.codeUnitAt(prefix) ==
            nextText.codeUnitAt(prefix)) {
      prefix++;
    }

    final deleteStart = (base + prefix).clamp(0, maxIdx);
    final deleteLen = (oldLen - prefix).clamp(0, maxIdx - deleteStart);
    final insertPart = nextText.substring(prefix);

    if (deleteLen > 0 || insertPart.isNotEmpty) {
      _quillController.replaceText(
        deleteStart,
        deleteLen,
        insertPart,
        TextSelection.collapsed(offset: base + nextText.length),
      );
      _hasChanges = true;
    }

    _dictationAnchorOffset = base;
    _dictationCurrentText = finalize ? '' : nextText;
    _dictationInsertedLen = finalize ? 0 : nextText.length;

    // Follow the bottom smoothly without competing animations when dictating at end.
    final updatedDocLen = _quillController.document.length;
    final isNearEnd = (updatedDocLen - 1) - (base + nextText.length) <= 4;
    if (isNearEnd && (insertPart.isNotEmpty || finalize)) {
      _scrollEditorToBottomForDictation();
    }

    // Feed live index throttled during dictation so Smart Flush can index while speaking!
    if (!_aiBlocked) {
      if (finalize) {
        _dictationIndexTimer?.cancel();
        _dictationIndexTimer = null;
        _liveIndexService.onContentChanged(_quillController.document.toPlainText());
      } else if (_dictationIndexTimer?.isActive != true) {
        _dictationIndexTimer = Timer(const Duration(milliseconds: 1500), () {
          if (!mounted || _aiBlocked) return;
          _liveIndexService.onContentChanged(_quillController.document.toPlainText());
        });
      }
    }
  }

  bool _scrollToBottomScheduled = false;

  void _scrollEditorToBottomForDictation() {
    if (_scrollToBottomScheduled) return;
    _scrollToBottomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToBottomScheduled = false;
      if (!mounted || !_editorScrollController.hasClients) return;
      final pos = _editorScrollController.position;
      if (pos.maxScrollExtent <= 0) return;
      final gap = pos.maxScrollExtent - pos.pixels;
      // Use jumpTo (no competing animateTo fighting Quill's own cursor scroll)
      // and only follow when text grows slightly past the current bottom.
      if (gap > 2 && gap < 420) {
        _editorScrollController.jumpTo(pos.maxScrollExtent);
      }
    });
  }

  /// Streams final transcript word-by-word at the cursor so offline STT
  /// (e.g. Linux Vosk) feels just as natural as real-time dictation.
  void _streamDictationAtCursor(String finalTranscript) {
    _dictationTypewriterTimer?.cancel();
    final words = finalTranscript
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return;

    var idx = 0;
    final buffer = StringBuffer();
    _dictationTypewriterTimer =
        Timer.periodic(const Duration(milliseconds: 35), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (idx < words.length) {
        if (idx > 0) buffer.write(' ');
        buffer.write(words[idx]);
        idx++;
        _applyLiveDictationText(
          buffer.toString(),
          finalize: idx >= words.length,
        );
      } else {
        timer.cancel();
      }
    });
  }

  Future<void> _toggleDictation() async {
    if (_isDictating) {
      final alreadyStreamed = _dictationCurrentText.isNotEmpty;
      // Hide the overlay and unlock the editor immediately on tap (don't wait for arecord/Vosk shutdown).
      setState(() => _isDictating = false);
      final linuxTranscript = await _speechService.stopListening();
      if (!mounted) return;

      if (!alreadyStreamed &&
          linuxTranscript != null &&
          linuxTranscript.trim().isNotEmpty &&
          _dictationCurrentText.isEmpty) {
        // Non-streaming fallback backend returns full transcript on stop
        _streamDictationAtCursor(linuxTranscript);
      } else if (_dictationCurrentText.trim().isNotEmpty) {
        // Commit trailing space cleanly if live stream didn't finalize yet
        _applyLiveDictationText(_dictationCurrentText, finalize: true);
      }
      _scheduleDeferredEditorChecks();
      return;
    }

    // Cancel any previous unfinished typewriter/throttle timers cleanly
    _dictationTypewriterTimer?.cancel();
    _dictationThrottleTimer?.cancel();
    _pendingDictationText = null;

    // Anchor strictly at the current cursor position
    final docLen = _quillController.document.length;
    final maxIdx = docLen > 0 ? docLen - 1 : 0;
    final sel = _quillController.selection;
    final startOffset = sel.isValid ? sel.start.clamp(0, maxIdx) : maxIdx;
    final selLen = sel.isValid ? (sel.end - sel.start).clamp(0, maxIdx - startOffset) : 0;
    if (selLen > 0) {
      // Replace selected text cleanly, just like typing with keyboard
      _quillController.replaceText(
        startOffset,
        selLen,
        '',
        TextSelection.collapsed(offset: startOffset),
      );
    }

    _dictationAnchorOffset = startOffset;
    _dictationInsertedLen = 0;
    _dictationCurrentText = '';

    setState(() => _isDictating = true);

    final err = await _speechService.startListening(
      onResult: (words, isFinal) {
        if (!mounted) return;
        _applyLiveDictationText(words, finalize: isFinal);
        if (isFinal) {
          setState(() => _isDictating = false);
        }
      },
    );

    if (err != null && mounted) {
      setState(() => _isDictating = false);
      AppSnackBar.error(context, err);
    }
  }

  Future<void> _toggleMeetingRecording() async {
    if (_meetingRecorder.isRecording.value) {
      final result = await _meetingRecorder.stopAndTranscribe(language: 'vi');
      if (!mounted) return;
      if (result.success && result.transcript.isNotEmpty) {
        final dur = MeetingRecorderService.formatDuration(result.duration);
        final block = '\nBiên bản ghi âm ($dur):\n${result.transcript}\n';
        final docLen = _quillController.document.length;
        final maxIdx = docLen > 0 ? docLen - 1 : 0;
        final idx = _quillController.selection.isValid
            ? _quillController.selection.baseOffset.clamp(0, maxIdx)
            : maxIdx;
        _quillController.replaceText(
          idx,
          0,
          block,
          TextSelection.collapsed(offset: idx + block.length),
        );
        setState(() => _hasChanges = true);
        AppSnackBar.success(
          context,
          result.audioBackupPath != null
              ? 'Đã chép lời xong & lưu bản ghi âm dự phòng cục bộ'
              : 'Đã chép lời cuộc họp xong',
        );
      } else if (result.error != null) {
        AppSnackBar.error(context, result.error!);
      } else {
        AppSnackBar.info(context, 'Không nhận diện được lời thoại nào');
      }
      return;
    }

    final err = await _meetingRecorder.startMeetingRecording();
    if (err != null && mounted) {
      AppSnackBar.error(context, err);
    } else if (mounted) {
      setState(() {});
    }
  }

  Widget _buildMeetingBanner(ColorScheme colorScheme) {
    return ValueListenableBuilder<bool>(
      valueListenable: _meetingRecorder.isRecording,
      builder: (context, recording, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: _meetingRecorder.isTranscribing,
          builder: (context, transcribing, _) {
            if (!recording && !transcribing) return const SizedBox.shrink();
            return Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: recording
                    ? Colors.redAccent.withValues(alpha: 0.12)
                    : colorScheme.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: recording
                      ? Colors.redAccent.withValues(alpha: 0.35)
                      : colorScheme.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  if (recording) ...[
                    const Icon(Icons.fiber_manual_record, size: 12, color: Colors.redAccent),
                    const SizedBox(width: 8),
                    ValueListenableBuilder<Duration>(
                      valueListenable: _meetingRecorder.elapsed,
                      builder: (_, dur, __) => Text(
                        'Đang ghi họp ${MeetingRecorderService.formatDuration(dur)}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.redAccent,
                        ),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () async {
                        await _meetingRecorder.cancelRecording();
                        if (mounted) setState(() {});
                      },
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      child: const Text('Hủy'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: _toggleMeetingRecording,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        shape: const StadiumBorder(),
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.stop_rounded, size: 16),
                      label: const Text('Dừng & chép lời', style: TextStyle(fontSize: 12)),
                    ),
                  ] else ...[
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Đang chuyển lời thoại cuộc họp offline...',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTagsBar(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ..._tags.map(
              (tag) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: InputChip(
                  label: Text('#$tag', style: const TextStyle(fontSize: 12)),
                  onDeleted: () => setState(() {
                    _tags.remove(tag);
                    _hasChanges = true;
                  }),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
            ActionChip(
              avatar: const Icon(Icons.add, size: 15),
              label: const Text('Tag', style: TextStyle(fontSize: 12)),
              onPressed: _showAddTagDialog,
              visualDensity: VisualDensity.compact,
            ),
            if (!_aiBlocked) ...[
              const SizedBox(width: 6),
              ActionChip(
                avatar: InkveilAiMark(
                  size: 16,
                  color: colorScheme.primary,
                ),
                label: const Text('Auto-Tag', style: TextStyle(fontSize: 12)),
                onPressed: _isAiProcessing ? null : _autoTagWithAi,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMathBanner(ColorScheme colorScheme) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: M3ETokens.aiIndigo.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.calculate_outlined, size: 18, color: M3ETokens.aiIndigo),
          const SizedBox(width: 8),
          Text(
            'Math Notes: = ${_liveMathResult!.formatted}',
            style: M3ETokens.monoStyle(fontSize: 13, fontWeight: FontWeight.w700, color: M3ETokens.aiIndigo),
          ),
          const Spacer(),
          TextButton(
            onPressed: _insertMathResult,
            child: const Text('Chèn kết quả'),
          ),
        ],
      ),
    );
  }

  void _showInsertTableDialog() {
    const presets = [
      (rows: 2, cols: 2, label: '2 × 2'),
      (rows: 3, cols: 3, label: '3 × 3'),
      (rows: 4, cols: 3, label: '4 × 3'),
      (rows: 4, cols: 4, label: '4 × 4'),
    ];
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Chèn bảng'),
        content: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: presets.map((p) {
            return FilledButton.tonal(
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
              onPressed: () {
                Navigator.pop(ctx);
                _documentMayHaveTables = true;
                insertInteractiveTable(
                  _quillController,
                  rows: p.rows,
                  cols: p.cols,
                );
                _markDirty();
              },
              child: Text(p.label),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Hủy'),
          ),
        ],
      ),
    );
  }

  Widget _buildActionRibbon(ColorScheme colorScheme) {
    final chipBg = colorScheme.surfaceContainerHighest.withValues(alpha: 0.55);
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
        child: Row(
          children: [
            ActionChip(
              avatar: const Icon(Icons.link, size: 15),
              label: const Text('Nối note', style: TextStyle(fontSize: 12)),
              backgroundColor: chipBg,
              side: BorderSide.none,
              shape: const StadiumBorder(),
              visualDensity: VisualDensity.compact,
              onPressed: _showWikiLinkPicker,
            ),
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(Icons.table_chart_outlined, size: 15),
              label: const Text('Bảng', style: TextStyle(fontSize: 12)),
              backgroundColor: chipBg,
              side: BorderSide.none,
              shape: const StadiumBorder(),
              visualDensity: VisualDensity.compact,
              onPressed: _showInsertTableDialog,
            ),
            if (Platform.isLinux) ...[
              const SizedBox(width: 8),
              ActionChip(
                avatar: Icon(
                  _meetingRecorder.isRecording.value
                      ? Icons.stop_circle_rounded
                      : Icons.record_voice_over_outlined,
                  size: 15,
                  color: _meetingRecorder.isRecording.value ? Colors.redAccent : null,
                ),
                label: Text(
                  _meetingRecorder.isRecording.value ? 'Dừng họp' : 'Ghi họp',
                  style: const TextStyle(fontSize: 12),
                ),
                backgroundColor: _meetingRecorder.isRecording.value
                    ? Colors.redAccent.withValues(alpha: 0.14)
                    : chipBg,
                side: BorderSide.none,
                shape: const StadiumBorder(),
                visualDensity: VisualDensity.compact,
                onPressed: _toggleMeetingRecording,
              ),
            ],
            if (!_aiBlocked) ...[
              const SizedBox(width: 8),
              ActionChip(
                label: const Text('Viết lại', style: TextStyle(fontSize: 12)),
                backgroundColor: chipBg,
                side: BorderSide.none,
                shape: const StadiumBorder(),
                visualDensity: VisualDensity.compact,
                onPressed: _isAiProcessing
                    ? null
                    : () => _runInlineAiAction('Viết lại', 'Hãy viết lại đoạn văn sau cho chuyên nghiệp, rõ ràng và mạch lạc hơn:'),
              ),
              const SizedBox(width: 8),
              ActionChip(
                label: const Text('Tóm tắt', style: TextStyle(fontSize: 12)),
                backgroundColor: chipBg,
                side: BorderSide.none,
                shape: const StadiumBorder(),
                visualDensity: VisualDensity.compact,
                onPressed: _isAiProcessing
                    ? null
                    : () => _runInlineAiAction('Tóm tắt', 'Hãy tóm tắt nội dung sau thành các gạch đầu dòng ngắn gọn:'),
              ),
              const SizedBox(width: 8),
              ActionChip(
                label: const Text('To-do', style: TextStyle(fontSize: 12)),
                backgroundColor: chipBg,
                side: BorderSide.none,
                shape: const StadiumBorder(),
                visualDensity: VisualDensity.compact,
                onPressed: _isAiProcessing
                    ? null
                    : () => _runInlineAiAction('To-do', 'Hãy chuyển nội dung sau thành danh sách việc cần làm (checklist):'),
              ),
            ],
            if (_isAiProcessing)
              const Padding(
                padding: EdgeInsets.only(left: 10),
                child: M3ELoadingIndicator(size: 18, color: M3ETokens.aiIndigo),
              ),
          ],
        ),
      ),
    );
  }

  DefaultStyles _buildEditorStyles(ColorScheme colorScheme) {
    final bodyColor = colorScheme.onSurface.withValues(alpha: 0.92);
    final mutedColor = colorScheme.onSurfaceVariant;
    final baseBodyStyle = TextStyle(
      fontSize: 15.5,
      height: 1.62,
      color: bodyColor,
      letterSpacing: 0.05,
    );

    return DefaultStyles(
      paragraph: DefaultTextBlockStyle(
        baseBodyStyle,
        HorizontalSpacing.zero,
        const VerticalSpacing(4, 4),
        VerticalSpacing.zero,
        null,
      ),
      h1: DefaultTextBlockStyle(
        TextStyle(
          fontSize: 25,
          fontWeight: FontWeight.w700,
          height: 1.3,
          letterSpacing: -0.35,
          color: colorScheme.onSurface,
        ),
        HorizontalSpacing.zero,
        const VerticalSpacing(18, 6),
        VerticalSpacing.zero,
        null,
      ),
      h2: DefaultTextBlockStyle(
        TextStyle(
          fontSize: 20.5,
          fontWeight: FontWeight.w700,
          height: 1.35,
          letterSpacing: -0.2,
          color: colorScheme.onSurface,
        ),
        HorizontalSpacing.zero,
        const VerticalSpacing(14, 4),
        VerticalSpacing.zero,
        null,
      ),
      h3: DefaultTextBlockStyle(
        TextStyle(
          fontSize: 17.5,
          fontWeight: FontWeight.w600,
          height: 1.4,
          color: colorScheme.onSurface,
        ),
        HorizontalSpacing.zero,
        const VerticalSpacing(12, 3),
        VerticalSpacing.zero,
        null,
      ),
      lists: DefaultListBlockStyle(
        baseBodyStyle,
        HorizontalSpacing.zero,
        const VerticalSpacing(3, 3),
        VerticalSpacing.zero,
        null,
        null,
      ),
      quote: DefaultTextBlockStyle(
        TextStyle(
          fontSize: 15.5,
          height: 1.6,
          color: mutedColor,
          fontStyle: FontStyle.italic,
        ),
        const HorizontalSpacing(14, 0),
        const VerticalSpacing(8, 8),
        VerticalSpacing.zero,
        BoxDecoration(
          border: Border(
            left: BorderSide(
              color: colorScheme.primary.withValues(alpha: 0.65),
              width: 3,
            ),
          ),
        ),
      ),
      inlineCode: InlineCodeStyle(
        style: TextStyle(
          fontSize: 14,
          fontFamily: 'monospace',
          color: colorScheme.primary,
          backgroundColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        ),
        radius: const Radius.circular(5),
      ),
      placeHolder: DefaultTextBlockStyle(
        TextStyle(
          fontSize: 15.5,
          height: 1.62,
          color: mutedColor.withValues(alpha: 0.42),
        ),
        HorizontalSpacing.zero,
        const VerticalSpacing(4, 4),
        VerticalSpacing.zero,
        null,
      ),
    );
  }

  void _insertAiTextIntoNote(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final docLen = _quillController.document.length;
    final sel = _quillController.selection;
    final insertAt = (sel.isValid && sel.extentOffset >= 0 && sel.extentOffset < docLen)
        ? sel.extentOffset
        : (docLen > 0 ? docLen - 1 : 0);
    final prefix = insertAt > 0 ? '\n' : '';
    _quillController.replaceText(
      insertAt,
      0,
      '$prefix$clean\n',
      TextSelection.collapsed(offset: insertAt + prefix.length + clean.length + 1),
      ignoreFocus: true,
    );
    _editorFocusNode.requestFocus();
    _onTextChanged();
  }

  void _replaceNoteContentWithAi(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final len = _quillController.document.length;
    final replaceLen = len > 0 ? len - 1 : 0;
    _quillController.replaceText(
      0,
      replaceLen,
      clean,
      TextSelection.collapsed(offset: clean.length),
      ignoreFocus: true,
    );
    _editorFocusNode.requestFocus();
    _onTextChanged();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã cập nhật nội dung ghi chú (bấm Hoàn tác nếu muốn quay lại)'),
          duration: Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildBacklinksFooter(ColorScheme colorScheme) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.3))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Được nhắc đến trong (${_backlinks.length})',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: colorScheme.primary),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: _backlinks
                .map(
                  (b) => ActionChip(
                    avatar: const Icon(Icons.subdirectory_arrow_right, size: 14),
                    label: Text(b.title, style: const TextStyle(fontSize: 12)),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => QuillEditorScreen(note: b)),
                      );
                    },
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }
}

class _FloatingQuillToolbar extends StatefulWidget {
  const _FloatingQuillToolbar({
    required this.controller,
    required this.colorScheme,
  });

  final QuillController controller;
  final ColorScheme colorScheme;

  @override
  State<_FloatingQuillToolbar> createState() => _FloatingQuillToolbarState();
}

class _FloatingQuillToolbarState extends State<_FloatingQuillToolbar> {
  final ScrollController _scrollController = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateScrollHints);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollHints());
  }

  @override
  void dispose() {
    _scrollController.removeListener(_updateScrollHints);
    _scrollController.dispose();
    super.dispose();
  }

  void _updateScrollHints() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final left = pos.pixels > pos.minScrollExtent + 1;
    final right = pos.pixels < pos.maxScrollExtent - 1;
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && _scrollController.hasClients) {
      final delta = event.scrollDelta.dy != 0
          ? event.scrollDelta.dy
          : event.scrollDelta.dx;
      final target = (_scrollController.offset + delta).clamp(
        _scrollController.position.minScrollExtent,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    }
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildEdgeArrow({
    required IconData icon,
    required VoidCallback onTap,
    required ColorScheme colorScheme,
    required bool visible,
  }) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 160),
        child: Material(
          color: colorScheme.surfaceContainerHigh.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          shape: const CircleBorder(),
          elevation: 0,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                icon,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = widget.colorScheme;
    final fadeColorLeft = _canScrollLeft ? Colors.transparent : Colors.black;
    final fadeColorRight = _canScrollRight ? Colors.transparent : Colors.black;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Material(
          type: MaterialType.transparency,
          child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _updateScrollHints();
          return false;
        },
        child: Listener(
          onPointerSignal: _onPointerSignal,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    fadeColorLeft,
                    Colors.black,
                    Colors.black,
                    fadeColorRight,
                  ],
                  stops: const [0.0, 0.07, 0.93, 1.0],
                ).createShader(bounds),
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    scrollbars: false,
                    overscroll: false,
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                  ),
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 26,
                      vertical: 3,
                    ),
                    child: QuillSimpleToolbar(
                      controller: widget.controller,
                      config: QuillSimpleToolbarConfig(
                        color: Colors.transparent,
                        multiRowsDisplay: true,
                        toolbarSize: 32,
                        sectionDividerColor:
                            colorScheme.outlineVariant.withValues(alpha: 0.55),
                        showAlignmentButtons: false,
                        showBackgroundColorButton: true,
                        showColorButton: true,
                        showFontFamily: false,
                        showFontSize: false,
                        showSearchButton: false,
                        showSubscript: false,
                        showSuperscript: false,
                        toolbarSectionSpacing: 2,
                        buttonOptions: QuillSimpleToolbarButtonOptions(
                          base: QuillToolbarBaseButtonOptions(
                            iconSize: 15,
                            iconTheme: QuillIconTheme(
                              iconButtonSelectedData: IconButtonData(
                                color: colorScheme.onPrimaryContainer,
                                style: IconButton.styleFrom(
                                  backgroundColor: colorScheme.primaryContainer,
                                  shape: const CircleBorder(),
                                ),
                              ),
                              iconButtonUnselectedData: IconButtonData(
                                color: colorScheme.onSurfaceVariant,
                                style: IconButton.styleFrom(
                                  shape: const CircleBorder(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 6,
                child: _buildEdgeArrow(
                  icon: Icons.chevron_left_rounded,
                  onTap: () => _scrollBy(-180),
                  colorScheme: colorScheme,
                  visible: _canScrollLeft,
                ),
              ),
              Positioned(
                right: 6,
                child: _buildEdgeArrow(
                  icon: Icons.chevron_right_rounded,
                  onTap: () => _scrollBy(180),
                  colorScheme: colorScheme,
                  visible: _canScrollRight,
                ),
              ),
            ],
          ),
        ),
      ),
        ),
      ),
    );
  }
}
