import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';

int _tableIdCounter = 0;

String _generateTableId() {
  _tableIdCounter++;
  return 't_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_$_tableIdCounter';
}

/// Expando attaching a stable ID to persistent [Embed] nodes in a Quill
/// [Document] so legacy tables without a serialized `id` keep a stable widget
/// key across `TextLine.build()` rebuilds.
final Expando<String> _legacyNodeIds = Expando<String>('quill_table_node_id');

/// Coordinates pointer/focus/keyboard interactions between embedded
/// interactive tables and the parent [QuillEditor].
///
/// Without this guard, `flutter_quill`'s transparent tap recognizer still
/// receives taps inside table cells and calls `_requestKeyboard()`, stealing
/// focus and jumping the cursor back into the main document.
class TableInteractionGuard {
  bool _pointerDownInTable = false;
  bool _pointerDownInCurrentDispatch = false;
  DateTime? _lastPointerDownAt;
  final Set<Object> _focusedTables = <Object>{};
  final ValueNotifier<bool> isFocused = ValueNotifier<bool>(false);
  VoidCallback? _flushCallback;

  bool get isTableFocused => _focusedTables.isNotEmpty;

  void markPointerDown() {
    _pointerDownInTable = true;
    _pointerDownInCurrentDispatch = true;
    _lastPointerDownAt = DateTime.now();
  }

  /// Synchronously consumes the flag set by the inner table [Listener] during
  /// the same `PointerDownEvent` bubble pass.
  bool consumePointerDownInTable() {
    if (_pointerDownInCurrentDispatch) {
      _pointerDownInCurrentDispatch = false;
      return true;
    }
    _pointerDownInTable = false;
    return false;
  }

  bool get isRecentPointerDown {
    if (!_pointerDownInTable) return false;
    final at = _lastPointerDownAt;
    if (at == null) return false;
    return DateTime.now().difference(at).inMilliseconds < 800;
  }

  /// Pass to [QuillEditorConfig.onTapDown].
  bool handleEditorTapDown() {
    return isRecentPointerDown;
  }

  /// Pass to [QuillEditorConfig.onTapUp].
  bool handleEditorTapUp() {
    if (_pointerDownInTable) {
      _pointerDownInTable = false;
      return true;
    }
    return false;
  }

  /// Cleanly exits focus from any active table cell and moves primary focus
  /// back to [editorFocusNode] so `QuillRawEditor` and the cell `TextField`
  /// never share the platform `TextInput` connection.
  void exitTableFocus({FocusNode? editorFocusNode}) {
    if (!isTableFocused) return;
    _flushCallback?.call();
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary != editorFocusNode) {
      primary.unfocus();
    }
    _focusedTables.clear();
    _flushCallback = null;
    if (isFocused.value) {
      isFocused.value = false;
    }
    if (editorFocusNode != null && !editorFocusNode.hasPrimaryFocus) {
      editorFocusNode.requestFocus();
    }
  }

  void setTableFocused(Object token, bool focused, {VoidCallback? onFlush}) {
    final wasFocused = _focusedTables.isNotEmpty;
    if (focused) {
      _focusedTables.add(token);
      if (onFlush != null) _flushCallback = onFlush;
    } else {
      _focusedTables.remove(token);
      if (_focusedTables.isEmpty) {
        _flushCallback = null;
      }
    }
    final nowFocused = _focusedTables.isNotEmpty;
    if (nowFocused != wasFocused) {
      isFocused.value = nowFocused;
    }
  }

  /// Forces the currently focused table (if any) to flush pending edits into
  /// the Quill document immediately (e.g., right before saving the note).
  void flushActiveTable() {
    _flushCallback?.call();
  }

  void dispose() {
    isFocused.dispose();
  }
}

/// Custom Quill [BlockEmbed] storing an interactive table as compact 2D JSON.
/// Pure text JSON ensures full compatibility with ZLib-9 compression,
/// XChaCha20-Poly1305 encryption, and text-only cloud sync.
class TableBlockEmbed extends CustomBlockEmbed {
  static const String tableType = 'table';

  const TableBlockEmbed(String value) : super(tableType, value);

  static TableBlockEmbed fromData(TableData data) {
    return TableBlockEmbed(jsonEncode(data.toJson()));
  }
}

class TableData {
  final String id;
  final List<List<String>> rows;
  final List<double>? colWidths;

  const TableData(this.rows, {this.id = '', this.colWidths});

  int get rowCount => rows.length;
  int get colCount => rows.isEmpty ? 0 : rows.first.length;

  factory TableData.create({int rowCount = 3, int colCount = 3}) {
    final safeRows = rowCount.clamp(1, 30);
    final safeCols = colCount.clamp(1, 10);
    return TableData(
      List.generate(
        safeRows,
        (r) => List.generate(
          safeCols,
          (c) => r == 0 ? 'Cột ${c + 1}' : '',
        ),
      ),
      id: _generateTableId(),
    );
  }

  factory TableData.fromJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['rows'] is List) {
        final rawRows = decoded['rows'] as List;
        final parsed = rawRows
            .whereType<List>()
            .map((r) => r.map((cell) => cell?.toString() ?? '').toList())
            .toList();
        final id = decoded['id'] is String ? decoded['id'] as String : '';
        List<double>? colWidths;
        if (decoded['colWidths'] is List) {
          final parsedWidths = (decoded['colWidths'] as List)
              .map((w) => w is num ? w.toDouble().clamp(60.0, 1200.0) : null)
              .toList();
          if (parsedWidths.every((w) => w != null) && parsedWidths.isNotEmpty) {
            colWidths = parsedWidths.cast<double>();
          }
        }
        if (parsed.isNotEmpty) {
          final maxCols = parsed
              .map((r) => r.length)
              .fold<int>(1, (a, b) => a > b ? a : b);
          for (final row in parsed) {
            while (row.length < maxCols) {
              row.add('');
            }
          }
          if (colWidths != null && colWidths.length != maxCols) {
            colWidths = null;
          }
          return TableData(parsed, id: id, colWidths: colWidths);
        }
      }
    } catch (_) {
      // Fall back to default empty table if corrupted.
    }
    return TableData.create(rowCount: 2, colCount: 2);
  }

  Map<String, dynamic> toJson() => {
        if (id.isNotEmpty) 'id': id,
        'rows': rows,
        if (colWidths != null)
          'colWidths': colWidths!.map((w) => double.parse(w.toStringAsFixed(1))).toList(),
      };

  TableData copyWithId(String nextId) =>
      TableData(rows, id: nextId, colWidths: colWidths);

  TableData copyWithColWidths(List<double>? nextWidths) =>
      TableData(rows, id: id, colWidths: nextWidths);

  TableData copyWithCell(int r, int c, String value) {
    final next = rows.map((row) => List<String>.from(row)).toList();
    next[r][c] = value;
    return TableData(next, id: id, colWidths: colWidths);
  }

  TableData addRow() {
    final cols = colCount > 0 ? colCount : 2;
    final next = rows.map((row) => List<String>.from(row)).toList()
      ..add(List.filled(cols, ''));
    return TableData(next, id: id, colWidths: colWidths);
  }

  TableData removeLastRow() {
    if (rows.length <= 1) return this;
    final next = rows.map((row) => List<String>.from(row)).toList()
      ..removeLast();
    return TableData(next, id: id, colWidths: colWidths);
  }

  TableData addColumn() {
    final nextCol = colCount + 1;
    final next = <List<String>>[];
    for (var r = 0; r < rows.length; r++) {
      next.add([
        ...rows[r],
        r == 0 ? 'Cột $nextCol' : '',
      ]);
    }
    final nextWidths = colWidths != null ? [...colWidths!, 128.0] : null;
    return TableData(next, id: id, colWidths: nextWidths);
  }

  TableData removeLastColumn() {
    if (colCount <= 1) return this;
    final next = rows
        .map((row) => row.sublist(0, row.length - 1))
        .toList();
    final nextWidths = colWidths != null && colWidths!.length > 1
        ? colWidths!.sublist(0, colWidths!.length - 1)
        : null;
    return TableData(next, id: id, colWidths: nextWidths);
  }
}

/// Inserts a new interactive table embed at the current cursor position,
/// always isolating it on its own line (`\n[TABLE]\n`) so surrounding text
/// cannot merge into the table line.
void insertInteractiveTable(
  QuillController controller, {
  int rows = 3,
  int cols = 3,
}) {
  final doc = controller.document;
  final rawStart = controller.selection.baseOffset.clamp(0, doc.length - 1);
  final rawEnd = controller.selection.extentOffset.clamp(0, doc.length - 1);
  final start = rawStart < rawEnd ? rawStart : rawEnd;
  final end = rawStart < rawEnd ? rawEnd : rawStart;
  final safeLength = end - start;

  final needsLeadingNewline = start > 0 && _charBefore(doc, start) != '\n';
  final embed = TableBlockEmbed.fromData(
    TableData.create(rowCount: rows, colCount: cols),
  );

  var insertOffset = start;
  if (needsLeadingNewline) {
    controller.replaceText(
      insertOffset,
      safeLength,
      '\n',
      TextSelection.collapsed(offset: insertOffset + 1),
    );
    insertOffset += 1;
    controller.document.insert(insertOffset, embed);
  } else {
    controller.replaceText(
      insertOffset,
      safeLength,
      embed,
      TextSelection.collapsed(offset: insertOffset + 1),
    );
  }
  controller.document.insert(insertOffset + 1, '\n');
  controller.updateSelection(
    TextSelection.collapsed(offset: insertOffset + 2),
    ChangeSource.local,
  );
}

String? _charBefore(Document doc, int offset) {
  if (offset <= 0) return null;
  final plain = doc.toPlainText();
  if (offset - 1 < 0 || offset - 1 >= plain.length) return null;
  return plain[offset - 1];
}

bool _isTableEmbedNode(Node node) {
  if (node is! Embed) return false;
  final value = node.value;
  if (value.type == TableBlockEmbed.tableType) return true;
  if (value.type == BlockEmbed.customType) {
    try {
      final custom = CustomBlockEmbed.fromJsonString(value.data.toString());
      return custom.type == TableBlockEmbed.tableType;
    } catch (_) {
      return false;
    }
  }
  return false;
}

/// Ensures every table [Embed] sits alone on its own [Line] (`childCount == 1`).
///
/// Prevents pressing Backspace/Delete at the boundary of a table from merging
/// the paragraph below (or above) into the table's line and flooding text
/// alongside the table embed.
///
/// Returns `true` if any newline was inserted to restore isolation.
bool ensureTableBlockIsolation(QuillController controller) {
  final doc = controller.document;
  final insertions = <int>[];

  for (final block in doc.root.children) {
    if (block is! Line || block.childCount <= 1) continue;
    for (final child in block.children) {
      if (!_isTableEmbedNode(child)) continue;
      final offset = child.documentOffset;
      if (child.previous != null) {
        insertions.add(offset);
      }
      if (child.next != null) {
        insertions.add(offset + child.length);
      }
    }
  }

  if (insertions.isEmpty) return false;

  // Apply from back to front so earlier offsets stay valid.
  final uniqueSorted = insertions.toSet().toList()
    ..sort((a, b) => b.compareTo(a));

  final prevIgnore = controller.ignoreFocusOnTextChange;
  controller.ignoreFocusOnTextChange = true;
  var base = controller.selection.baseOffset;
  var extent = controller.selection.extentOffset;
  try {
    for (final pos in uniqueSorted) {
      if (pos < 0 || pos >= doc.length) continue;
      doc.insert(pos, '\n');
      if (base >= pos) base += 1;
      if (extent >= pos) extent += 1;
    }
    final maxOffset = (doc.length - 1).clamp(0, doc.length);
    controller.updateSelection(
      TextSelection(
        baseOffset: base.clamp(0, maxOffset),
        extentOffset: extent.clamp(0, maxOffset),
      ),
      ChangeSource.silent,
    );
  } finally {
    controller.ignoreFocusOnTextChange = prevIgnore;
  }
  return true;
}

/// Finds the persistent [Embed] node inside [doc] that represents the table
/// matching [tableId] or [rawData].
///
/// In `flutter_quill`, `TextLine.build` wraps `BlockEmbed.customType` nodes in
/// a brand-new detached `Embed(CustomBlockEmbed.fromJsonString(...))` on every
/// rebuild. Scanning `doc.root.children` lets us recover the real attached
/// node so updates/deletes work and keys stay stable.
Embed? _findAttachedTableEmbed(
  Document doc, {
  String tableId = '',
  String? rawJson,
}) {
  for (final block in doc.root.children) {
    if (block is! Line) continue;
    for (final child in block.children) {
      if (child is! Embed) continue;
      final value = child.value;
      if (value.type == TableBlockEmbed.tableType) {
        final raw = value.data?.toString() ?? '';
        if (tableId.isNotEmpty) {
          if (_legacyNodeIds[child] == tableId) return child;
          final parsed = TableData.fromJsonString(raw);
          if (parsed.id == tableId) return child;
        }
        if (rawJson != null && raw == rawJson) {
          return child;
        }
      } else if (value.type == BlockEmbed.customType) {
        try {
          final custom = CustomBlockEmbed.fromJsonString(value.data.toString());
          if (custom.type != TableBlockEmbed.tableType) continue;
          final raw = custom.data?.toString() ?? '';
          if (tableId.isNotEmpty) {
            if (_legacyNodeIds[child] == tableId) return child;
            final parsed = TableData.fromJsonString(raw);
            if (parsed.id == tableId) return child;
          }
          if (rawJson != null && raw == rawJson) {
            return child;
          }
        } catch (_) {
          // Ignore unrelated/malformed custom embeds.
        }
      }
    }
  }
  return null;
}

class TableEmbedBuilder extends EmbedBuilder {
  final FocusNode? editorFocusNode;
  final TableInteractionGuard? guard;

  TableEmbedBuilder({this.editorFocusNode, this.guard});

  @override
  String get key => TableBlockEmbed.tableType;

  @override
  bool get expanded => true;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final raw = embedContext.node.value.data?.toString() ?? '{}';
    var initialData = TableData.fromJsonString(raw);
    String stableId = initialData.id;

    if (stableId.isEmpty) {
      // Legacy table saved without an `id`: attach a persistent ID to the
      // underlying document Embed node so TextLine rebuilds reuse our State.
      final attached = embedContext.node.parent != null
          ? embedContext.node
          : _findAttachedTableEmbed(
              embedContext.controller.document,
              rawJson: raw,
            );
      if (attached != null) {
        stableId = _legacyNodeIds[attached] ??= _generateTableId();
      } else {
        stableId = 'legacy_${raw.hashCode}';
      }
      initialData = initialData.copyWithId(stableId);
    }

    return _InteractiveTableWidget(
      key: ValueKey('quill_table_$stableId'),
      tableId: stableId,
      rawJson: raw,
      initialData: initialData,
      controller: embedContext.controller,
      node: embedContext.node,
      readOnly: embedContext.readOnly,
      editorFocusNode: editorFocusNode,
      guard: guard,
    );
  }
}

class _InteractiveTableWidget extends StatefulWidget {
  final String tableId;
  final String rawJson;
  final TableData initialData;
  final QuillController controller;
  final Embed node;
  final bool readOnly;
  final FocusNode? editorFocusNode;
  final TableInteractionGuard? guard;

  const _InteractiveTableWidget({
    super.key,
    required this.tableId,
    required this.rawJson,
    required this.initialData,
    required this.controller,
    required this.node,
    required this.readOnly,
    this.editorFocusNode,
    this.guard,
  });

  @override
  State<_InteractiveTableWidget> createState() => _InteractiveTableWidgetState();
}

class _InteractiveTableWidgetState extends State<_InteractiveTableWidget> {
  late TableData _data;
  late List<List<TextEditingController>> _controllers;
  late List<List<FocusNode>> _focusNodes;
  bool _isDirty = false;
  bool _isFlushing = false;
  bool _isDisposed = false;
  Timer? _flushTimer;
  int? _hoveredDivider;
  int? _draggingDivider;

  static const double _minResizableColWidth = 72.0;
  static const double _maxResizableColWidth = 900.0;
  static const double _defaultMinColWidth = 128.0;
  static const double _resizeHandleHitWidth = 10.0;

  List<double> _resolveColumnWidths(double availableWidth) {
    final colCount = _data.colCount;
    if (colCount <= 0) return const [];
    final custom = _data.colWidths;
    if (custom != null && custom.length == colCount) {
      return List<double>.from(custom);
    }
    final width = (colCount * _defaultMinColWidth) < availableWidth
        ? availableWidth / colCount
        : _defaultMinColWidth;
    return List<double>.filled(colCount, width);
  }

  void _onDividerDragUpdate(
    int colIndex,
    double delta,
    double availableWidth,
    List<double> currentWidths,
  ) {
    if (delta == 0) return;
    final next = List<double>.from(currentWidths);
    final totalBefore = next.fold<double>(0, (sum, w) => sum + w);
    final isInnerDivider = colIndex < next.length - 1;
    final fitsContainer = totalBefore <= availableWidth + 1.0;

    if (isInnerDivider && fitsContainer) {
      // Split-resize between adjacent columns so the table stays flush with
      // the container edges.
      final maxDelta = (next[colIndex + 1] - _minResizableColWidth)
          .clamp(0.0, _maxResizableColWidth);
      final minDelta = (_minResizableColWidth - next[colIndex])
          .clamp(-_maxResizableColWidth, 0.0);
      final clamped = delta.clamp(minDelta, maxDelta);
      if (clamped == 0) return;
      next[colIndex] += clamped;
      next[colIndex + 1] -= clamped;
    } else {
      next[colIndex] = (next[colIndex] + delta)
          .clamp(_minResizableColWidth, _maxResizableColWidth);
    }

    setState(() {
      _data = _data.copyWithColWidths(next);
      _isDirty = true;
    });
  }

  void _onDividerDragEnd() {
    setState(() => _draggingDivider = null);
    if (_isDirty) {
      _flushToDocument();
    }
  }

  void _resetColumnWidths() {
    if (_data.colWidths == null) return;
    setState(() {
      _data = _data.copyWithColWidths(null);
      _isDirty = true;
    });
    _flushToDocument();
  }

  @override
  void initState() {
    super.initState();
    _data = widget.initialData;
    _initCellHandles();
  }

  bool get _anyCellHasFocus {
    for (final row in _focusNodes) {
      for (final node in row) {
        if (node.hasFocus) return true;
      }
    }
    return false;
  }

  void _initCellHandles() {
    _controllers = List.generate(
      _data.rowCount,
      (r) => List.generate(
        _data.colCount,
        (c) => TextEditingController(text: _data.rows[r][c]),
      ),
    );
    _focusNodes = List.generate(
      _data.rowCount,
      (r) => List.generate(
        _data.colCount,
        (c) {
          final node = FocusNode(debugLabel: 'table_${widget.tableId}_${r}_$c');
          node.addListener(() => _handleCellFocusChange(node));
          return node;
        },
      ),
    );
  }

  void _handleCellFocusChange(FocusNode node) {
    if (_isDisposed) return;
    if (node.hasFocus) {
      widget.guard?.setTableFocused(
        this,
        true,
        onFlush: () {
          if (_isDirty) _flushToDocument();
        },
      );
      return;
    }
    // Defer the check by a microtask so moving focus between two cells in the
    // same table does not flush mid-transition or trigger unnecessary rebuilds.
    scheduleMicrotask(() {
      if (_isDisposed) return;
      if (!_anyCellHasFocus) {
        widget.guard?.setTableFocused(this, false);
        if (_isDirty) {
          _flushToDocument();
        }
      }
    });
  }

  void _disposeHandles(
    List<List<TextEditingController>> controllers,
    List<List<FocusNode>> focusNodes,
  ) {
    for (final row in controllers) {
      for (final c in row) {
        c.dispose();
      }
    }
    for (final row in focusNodes) {
      for (final f in row) {
        f.dispose();
      }
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _flushTimer?.cancel();
    widget.guard?.setTableFocused(this, false);
    if (_isDirty) {
      _flushToDocument();
    }
    _disposeHandles(_controllers, _focusNodes);
    super.dispose();
  }

  int? _findTableOffset() {
    final doc = widget.controller.document;
    if (widget.node.parent != null) {
      final offset = widget.node.documentOffset;
      if (offset >= 0 && offset < doc.length) return offset;
    }
    final attached = _findAttachedTableEmbed(
      doc,
      tableId: _data.id.isNotEmpty ? _data.id : widget.tableId,
      rawJson: widget.rawJson,
    );
    if (attached != null && attached.parent != null) {
      final offset = attached.documentOffset;
      if (offset >= 0 && offset < doc.length) return offset;
    }
    return null;
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 400), () {
      if (!_isDisposed && _isDirty) {
        _flushToDocument();
      }
    });
  }

  /// Flushes the latest table JSON into the Quill document cleanly using a
  /// stable widget key so active cell controllers and cursors are never reset.
  void _flushToDocument({TableData? override}) {
    if (_isFlushing) return;
    _flushTimer?.cancel();
    final next = override ?? _data;
    final offset = _findTableOffset();
    if (offset == null) return;

    final doc = widget.controller.document;
    // Document.queryChild(offset) returns the containing Line block, not the
    // Embed leaf inside it. Resolve the actual Embed node first so flushes
    // persist table edits and structure changes reliably.
    Embed? found = _findAttachedTableEmbed(
      doc,
      tableId: _data.id.isNotEmpty ? _data.id : widget.tableId,
      rawJson: widget.rawJson,
    );
    if (found == null) {
      final queried = doc.queryChild(offset).node;
      if (queried is Embed) {
        found = queried;
      } else if (queried is Line) {
        final localOffset = offset - queried.documentOffset;
        final leaf = queried.queryChild(localOffset, false).node;
        if (leaf is Embed) found = leaf;
      }
    }
    if (found == null) return;
    final isTable = found.value.type == TableBlockEmbed.tableType ||
        (found.value.type == BlockEmbed.customType &&
            _isTableCustomEmbed(found));
    if (!isTable) return;

    final targetOffset =
        found.parent != null ? found.documentOffset : offset;

    // Ensure the table persists its stable ID from the first flush onward.
    final persisted = next.id.isEmpty ? next.copyWithId(widget.tableId) : next;

    _isFlushing = true;
    final prevIgnore = widget.controller.ignoreFocusOnTextChange;
    widget.controller.ignoreFocusOnTextChange = true;
    try {
      doc.replace(
        targetOffset,
        1,
        TableBlockEmbed.fromData(persisted),
      );
      _data = persisted;
      _isDirty = false;
    } finally {
      widget.controller.ignoreFocusOnTextChange = prevIgnore;
      _isFlushing = false;
    }
  }

  bool _isTableCustomEmbed(Embed node) {
    try {
      final custom = CustomBlockEmbed.fromJsonString(node.value.data.toString());
      return custom.type == TableBlockEmbed.tableType;
    } catch (_) {
      return false;
    }
  }

  void _applyStructureChange(TableData next) {
    final oldControllers = _controllers;
    final oldFocusNodes = _focusNodes;
    FocusScope.of(context).unfocus();
    setState(() {
      _data = next;
      _initCellHandles();
    });
    _flushToDocument(override: next);
    // Dispose old handles only after the new TextFields replace them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _disposeHandles(oldControllers, oldFocusNodes);
    });
  }

  void _deleteTable() {
    _flushTimer?.cancel();
    widget.guard?.setTableFocused(this, false);
    FocusScope.of(context).unfocus();
    final offset = _findTableOffset();
    if (offset == null) return;
    widget.controller.replaceText(
      offset,
      1,
      '',
      TextSelection.collapsed(offset: offset),
    );
  }

  void _focusCell(int r, int c) {
    if (r < 0 || r >= _data.rowCount || c < 0 || c >= _data.colCount) return;
    _focusNodes[r][c].requestFocus();
  }

  Future<void> _pasteIntoCell(int r, int c) async {
    if (widget.readOnly) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) return;
    if (r >= _controllers.length || c >= _controllers[r].length) return;

    final controller = _controllers[r][c];
    final current = controller.text;
    final sel = controller.selection;
    final start =
        sel.isValid ? sel.start.clamp(0, current.length) : current.length;
    final end =
        sel.isValid ? sel.end.clamp(start, current.length) : current.length;
    final nextText = current.replaceRange(start, end, text);
    final nextOffset = start + text.length;

    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    _data = _data.copyWithCell(r, c, nextText);
    _isDirty = true;
    _scheduleFlush();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final borderColor = cs.outlineVariant.withValues(alpha: 0.65);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) {
        // Prevent QuillEditor's transparent tap recognizer from moving its
        // selection or stealing the keyboard back via _requestKeyboard().
        widget.guard?.markPointerDown();
        // Only unfocus QuillEditor when it holds PRIMARY focus (cursor in
        // prose). Never call unfocus() when `hasFocus` is true because a
        // focused table cell IS a descendant of QuillEditor's Focus node!
        if (widget.editorFocusNode?.hasPrimaryFocus == true) {
          widget.editorFocusNode?.unfocus();
        }
      },
      child: TextFieldTapRegion(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final colCount = _data.colCount;
                  final availableWidth = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : colCount * _defaultMinColWidth;
                  final colWidths = _resolveColumnWidths(availableWidth);
                  final totalWidth = colWidths.fold<double>(
                    0,
                    (sum, w) => sum + w,
                  );

                  final columnWidthMap = <int, TableColumnWidth>{
                    for (var i = 0; i < colWidths.length; i++)
                      i: FixedColumnWidth(colWidths[i]),
                  };

                  final dividerPositions = <double>[];
                  double acc = 0;
                  for (var c = 0; c < colWidths.length; c++) {
                    acc += colWidths[c];
                    dividerPositions.add(acc);
                  }

                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: totalWidth,
                      child: Stack(
                        children: [
                          Table(
                            columnWidths: columnWidthMap,
                            border: TableBorder.symmetric(
                              inside: BorderSide(color: borderColor, width: 0.8),
                            ),
                            children: List.generate(_data.rowCount, (r) {
                              final isHeader = r == 0;
                              return TableRow(
                                key: ValueKey('row_${widget.tableId}_$r'),
                                decoration: isHeader
                                    ? BoxDecoration(
                                        color: cs.primaryContainer
                                            .withValues(alpha: 0.45),
                                      )
                                    : null,
                                children: List.generate(_data.colCount, (c) {
                                  return Shortcuts(
                                    shortcuts: const <ShortcutActivator, Intent>{
                                      SingleActivator(
                                        LogicalKeyboardKey.keyV,
                                        control: true,
                                      ): PasteTextIntent(
                                        SelectionChangedCause.keyboard,
                                      ),
                                      SingleActivator(
                                        LogicalKeyboardKey.keyV,
                                        meta: true,
                                      ): PasteTextIntent(
                                        SelectionChangedCause.keyboard,
                                      ),
                                    },
                                    child: Actions(
                                      actions: <Type, Action<Intent>>{
                                        PasteTextIntent:
                                            CallbackAction<PasteTextIntent>(
                                          onInvoke: (_) {
                                            _pasteIntoCell(r, c);
                                            return null;
                                          },
                                        ),
                                      },
                                      child: TextField(
                                        key: ValueKey(
                                            'cell_${widget.tableId}_${r}_$c'),
                                        controller: _controllers[r][c],
                                        focusNode: _focusNodes[r][c],
                                        readOnly: widget.readOnly,
                                        minLines: 1,
                                        maxLines: isHeader ? 2 : 5,
                                        textInputAction: TextInputAction.next,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: isHeader
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: isHeader
                                              ? cs.onPrimaryContainer
                                              : cs.onSurface,
                                        ),
                                        decoration: InputDecoration(
                                          border: InputBorder.none,
                                          isDense: true,
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 10,
                                          ),
                                          hintText: '...',
                                          hintStyle: TextStyle(
                                            color: cs.outline
                                                .withValues(alpha: 0.6),
                                          ),
                                        ),
                                        onChanged: (val) {
                                          _data = _data.copyWithCell(r, c, val);
                                          _isDirty = true;
                                          _scheduleFlush();
                                        },
                                        onSubmitted: (_) {
                                          if (c + 1 < _data.colCount) {
                                            _focusCell(r, c + 1);
                                          } else if (r + 1 < _data.rowCount) {
                                            _focusCell(r + 1, 0);
                                          } else {
                                            _flushToDocument();
                                            FocusScope.of(context).unfocus();
                                          }
                                        },
                                      ),
                                    ),
                                  );
                                }),
                              );
                            }),
                          ),
                          if (!widget.readOnly)
                            for (var c = 0; c < dividerPositions.length; c++)
                              Positioned(
                                left: c == dividerPositions.length - 1
                                    ? null
                                    : dividerPositions[c] -
                                        _resizeHandleHitWidth / 2,
                                right: c == dividerPositions.length - 1
                                    ? 0
                                    : null,
                                top: 0,
                                bottom: 0,
                                width: c == dividerPositions.length - 1
                                    ? _resizeHandleHitWidth / 2 + 2
                                    : _resizeHandleHitWidth,
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.resizeColumn,
                                  onEnter: (_) =>
                                      setState(() => _hoveredDivider = c),
                                  onExit: (_) {
                                    if (_hoveredDivider == c) {
                                      setState(() => _hoveredDivider = null);
                                    }
                                  },
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    onHorizontalDragStart: (_) =>
                                        setState(() => _draggingDivider = c),
                                    onHorizontalDragUpdate: (details) =>
                                        _onDividerDragUpdate(
                                      c,
                                      details.delta.dx,
                                      availableWidth,
                                      colWidths,
                                    ),
                                    onHorizontalDragEnd: (_) =>
                                        _onDividerDragEnd(),
                                    onHorizontalDragCancel: () =>
                                        _onDividerDragEnd(),
                                    onDoubleTap: _resetColumnWidths,
                                    child: Align(
                                      alignment:
                                          c == dividerPositions.length - 1
                                              ? Alignment.centerRight
                                              : Alignment.center,
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 100),
                                        width: (_hoveredDivider == c ||
                                                _draggingDivider == c)
                                            ? 2.5
                                            : 0,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              if (!widget.readOnly)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    border: Border(
                      top: BorderSide(color: borderColor, width: 0.7),
                    ),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        TextButton.icon(
                          onPressed: () => _applyStructureChange(_data.addRow()),
                          icon: const Icon(Icons.add, size: 15),
                          label: const Text('Hàng', style: TextStyle(fontSize: 12)),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () =>
                              _applyStructureChange(_data.addColumn()),
                          icon: const Icon(Icons.add, size: 15),
                          label: const Text('Cột', style: TextStyle(fontSize: 12)),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        if (_data.rowCount > 1)
                          IconButton(
                            tooltip: 'Xóa hàng cuối',
                            icon: const Icon(Icons.remove, size: 16),
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                _applyStructureChange(_data.removeLastRow()),
                          ),
                        if (_data.colCount > 1)
                          IconButton(
                            tooltip: 'Xóa cột cuối',
                            icon: const Icon(Icons.view_column_outlined, size: 16),
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                _applyStructureChange(_data.removeLastColumn()),
                          ),
                        IconButton(
                          tooltip: 'Xóa bảng',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 16,
                            color: cs.error,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _deleteTable,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
