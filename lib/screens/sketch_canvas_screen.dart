import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../services/handwriting_recognition_service.dart';
import '../services/shape_recognizer.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/m3e_loading_indicator.dart';

class SketchResult {
  final String? imagePath;
  final String? recognizedText;

  const SketchResult({this.imagePath, this.recognizedText});
}

class _SketchStroke {
  final List<Offset> points;
  final List<HandwritingPoint> timedPoints;
  final Color color;
  final double strokeWidth;
  final bool isEraser;
  final RecognizedShape? shape;

  const _SketchStroke({
    required this.points,
    this.timedPoints = const [],
    required this.color,
    required this.strokeWidth,
    this.isEraser = false,
    this.shape,
  });
}

/// Apple Notes-inspired Smart Sketch Canvas with Quadratic Bézier smoothing
/// and lightweight geometric shape auto-snapping (Line, Circle, Rectangle, Triangle).
class SketchCanvasScreen extends StatefulWidget {
  const SketchCanvasScreen({super.key});

  @override
  State<SketchCanvasScreen> createState() => _SketchCanvasScreenState();
}

class _SketchCanvasScreenState extends State<SketchCanvasScreen> {
  final GlobalKey _canvasKey = GlobalKey();
  final HandwritingRecognitionService _handwritingService = HandwritingRecognitionService();
  final List<_SketchStroke> _strokes = [];
  final List<_SketchStroke> _redoStack = [];

  List<Offset> _activePoints = [];
  List<HandwritingPoint> _activeTimedPoints = [];
  Color _selectedColor = const Color(0xFF0F172A);
  double _selectedWidth = 3.5;
  bool _isEraser = false;
  bool _autoSnapShapes = true;
  bool _isSaving = false;
  bool _isRecognizing = false;

  @override
  void dispose() {
    _handwritingService.dispose();
    super.dispose();
  }

  static const List<Color> _palette = [
    Color(0xFF0F172A),
    Color(0xFFEF4444),
    Color(0xFFF97316),
    Color(0xFF10B981),
    Color(0xFF3B82F6),
    Color(0xFF6366F1),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_strokes.isEmpty && Theme.of(context).brightness == Brightness.dark) {
      _selectedColor = const Color(0xFFF1F5F9);
    }
  }

  void _onPanStart(DragStartDetails details) {
    final pos = details.localPosition;
    final t = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _activePoints = [pos];
      _activeTimedPoints = [HandwritingPoint(x: pos.dx, y: pos.dy, t: t)];
    });
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final pos = details.localPosition;
    final t = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _activePoints.add(pos);
      _activeTimedPoints.add(HandwritingPoint(x: pos.dx, y: pos.dy, t: t));
    });
  }

  void _onPanEnd(DragEndDetails details) {
    if (_activePoints.isEmpty) return;

    RecognizedShape? snapped;
    if (_autoSnapShapes && !_isEraser) {
      final recognized = ShapeRecognizer.recognize(_activePoints);
      if (recognized.type != RecognizedShapeType.freehand) {
        snapped = recognized;
      }
    }

    setState(() {
      _strokes.add(_SketchStroke(
        points: List<Offset>.from(_activePoints),
        timedPoints: _isEraser ? const [] : List<HandwritingPoint>.from(_activeTimedPoints),
        color: _selectedColor,
        strokeWidth: _isEraser ? 22 : _selectedWidth,
        isEraser: _isEraser,
        shape: snapped,
      ));
      _redoStack.clear();
      _activePoints = [];
      _activeTimedPoints = [];
    });
  }

  Future<void> _recognizeHandwriting() async {
    final rawStrokes = _strokes
        .where((s) => !s.isEraser && s.timedPoints.isNotEmpty)
        .map((s) => s.timedPoints)
        .toList();
    if (rawStrokes.isEmpty) {
      AppSnackBar.warning(context, 'Hãy viết chữ bằng tay trước khi nhận diện');
      return;
    }

    setState(() => _isRecognizing = true);
    final res = await _handwritingService.recognizeStrokes(rawStrokes);
    if (!mounted) return;
    setState(() => _isRecognizing = false);

    if (res.error != null) {
      AppSnackBar.warning(context, res.error!);
      return;
    }
    if (res.text.isEmpty) {
      AppSnackBar.info(context, 'Chưa nhận diện được chữ rõ ràng, thử viết lại nhé');
      return;
    }

    final controller = TextEditingController(text: res.text);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Chữ viết tay đã nhận diện', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                maxLines: 3,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Kết quả (có thể sửa nhanh)',
                ),
              ),
              if (res.candidates.length > 1) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: res.candidates
                      .map(
                        (cand) => ActionChip(
                          label: Text(cand, style: const TextStyle(fontSize: 12)),
                          onPressed: () => controller.text = cand,
                        ),
                      )
                      .toList(),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    final text = controller.text.trim();
                    Navigator.pop(ctx);
                    if (text.isNotEmpty) {
                      Navigator.pop(context, SketchResult(recognizedText: text));
                    }
                  },
                  icon: const Icon(Icons.check),
                  label: const Text('Chèn chữ vào ghi chú'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() {
      _redoStack.add(_strokes.removeLast());
    });
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _strokes.add(_redoStack.removeLast());
    });
  }

  Future<void> _saveSketch() async {
    if (_strokes.isEmpty) {
      AppSnackBar.warning(context, 'Vẽ một nét trước khi lưu');
      return;
    }
    setState(() => _isSaving = true);
    try {
      final boundary = _canvasKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;

      final dir = await getApplicationSupportDirectory();
      final sketchDir = Directory(p.join(dir.path, 'sketches'));
      await sketchDir.create(recursive: true);
      final file = File(p.join(sketchDir.path, 'sketch_${DateTime.now().millisecondsSinceEpoch}.png'));
      await file.writeAsBytes(byteData.buffer.asUint8List());

      if (mounted) {
        AppSnackBar.success(context, 'Đã lưu bản phác thảo');
        Navigator.pop(context, SketchResult(imagePath: file.path));
      }
    } catch (e) {
      if (mounted) AppSnackBar.error(context, 'Lỗi lưu hình vẽ: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final canvasBg = Theme.of(context).brightness == Brightness.dark
        ? M3ETokens.surfaceCardDark
        : Colors.white;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Phác thảo'),
        actions: [
          IconButton(
            tooltip: _autoSnapShapes ? 'Tự nhận diện hình: BẬT' : 'Tự nhận diện hình: TẮT',
            icon: Icon(
              Icons.auto_fix_high,
              color: _autoSnapShapes ? M3ETokens.aiIndigo : null,
            ),
            onPressed: () {
              setState(() => _autoSnapShapes = !_autoSnapShapes);
              AppSnackBar.info(
                context,
                _autoSnapShapes
                    ? 'Tự làm nét hình học: BẬT (đường thẳng, tròn, vuông, tam giác)'
                    : 'Tự làm nét hình học: TẮT',
              );
            },
          ),
          IconButton(
            tooltip: 'Hoàn tác',
            onPressed: _strokes.isEmpty ? null : _undo,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: 'Lưu bản vẽ',
            onPressed: _isSaving ? null : _saveSketch,
            icon: const Icon(Icons.check),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: RepaintBoundary(
                  key: _canvasKey,
                  child: GestureDetector(
                    onPanStart: _onPanStart,
                    onPanUpdate: _onPanUpdate,
                    onPanEnd: _onPanEnd,
                    child: Container(
                      color: canvasBg,
                      width: double.infinity,
                      height: double.infinity,
                      child: CustomPaint(
                        painter: _SketchPainter(
                          strokes: _strokes,
                          activePoints: _activePoints,
                          activeColor: _selectedColor,
                          activeWidth: _isEraser ? 22 : _selectedWidth,
                          isEraser: _isEraser,
                          bgColor: canvasBg,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _buildBottomToolBar(colorScheme),
        ],
      ),
    );
  }

  Widget _buildBottomToolBar(ColorScheme colorScheme) {
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(24),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ..._palette.map((c) {
                final selected = !_isEraser && _selectedColor == c;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => setState(() {
                      _isEraser = false;
                      _selectedColor = c;
                    }),
                    child: Container(
                      width: selected ? 28 : 24,
                      height: selected ? 28 : 24,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected ? colorScheme.primary : Colors.grey.withValues(alpha: 0.4),
                          width: selected ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Nhận diện chữ viết tay (ML Kit vi)',
                icon: _isRecognizing
                    ? const M3ELoadingIndicator(size: 18, color: M3ETokens.aiIndigo)
                    : const Icon(Icons.text_fields, color: M3ETokens.aiIndigo),
                onPressed: _isRecognizing ? null : _recognizeHandwriting,
              ),
              IconButton(
                tooltip: 'Tẩy',
                icon: Icon(
                  Icons.cleaning_services_outlined,
                  color: _isEraser ? colorScheme.primary : null,
                ),
                onPressed: () => setState(() => _isEraser = !_isEraser),
              ),
              IconButton(
                tooltip: 'Làm lại',
                onPressed: _redoStack.isEmpty ? null : _redo,
                icon: const Icon(Icons.redo),
              ),
              IconButton(
                tooltip: 'Xóa bảng',
                onPressed: _strokes.isEmpty
                    ? null
                    : () => setState(() {
                          _strokes.clear();
                          _redoStack.clear();
                        }),
                icon: const Icon(Icons.delete_outline),
              ),
              const SizedBox(width: 4),
              for (final w in [2.5, 4.5, 8.0])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => setState(() => _selectedWidth = w),
                    child: Container(
                      width: 28,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _selectedWidth == w
                            ? colorScheme.primaryContainer
                            : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Container(
                        width: w + 4,
                        height: w + 4,
                        decoration: BoxDecoration(
                          color: colorScheme.onSurface,
                          shape: BoxShape.circle,
                        ),
                      ),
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

class _SketchPainter extends CustomPainter {
  final List<_SketchStroke> strokes;
  final List<Offset> activePoints;
  final Color activeColor;
  final double activeWidth;
  final bool isEraser;
  final Color bgColor;

  _SketchPainter({
    required this.strokes,
    required this.activePoints,
    required this.activeColor,
    required this.activeWidth,
    required this.isEraser,
    required this.bgColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      final paint = Paint()
        ..color = s.isEraser ? bgColor : s.color
        ..strokeWidth = s.strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (s.shape != null) {
        _drawRecognizedShape(canvas, s.shape!, paint);
      } else {
        _drawSmoothPath(canvas, s.points, paint);
      }
    }

    if (activePoints.isNotEmpty) {
      final paint = Paint()
        ..color = isEraser ? bgColor : activeColor
        ..strokeWidth = activeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      _drawSmoothPath(canvas, activePoints, paint);
    }
  }

  void _drawRecognizedShape(Canvas canvas, RecognizedShape shape, Paint paint) {
    switch (shape.type) {
      case RecognizedShapeType.line:
        if (shape.snappedPoints.length == 2) {
          canvas.drawLine(shape.snappedPoints[0], shape.snappedPoints[1], paint);
        }
      case RecognizedShapeType.circle:
        if (shape.center != null && shape.radius != null) {
          canvas.drawCircle(shape.center!, shape.radius!, paint);
        }
      case RecognizedShapeType.oval:
        if (shape.rect != null) {
          canvas.drawOval(shape.rect!, paint);
        }
      case RecognizedShapeType.rectangle:
        if (shape.rect != null) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(shape.rect!, const Radius.circular(6)),
            paint,
          );
        }
      case RecognizedShapeType.triangle:
        if (shape.snappedPoints.length >= 3) {
          final path = Path()..moveTo(shape.snappedPoints.first.dx, shape.snappedPoints.first.dy);
          for (var i = 1; i < shape.snappedPoints.length; i++) {
            path.lineTo(shape.snappedPoints[i].dx, shape.snappedPoints[i].dy);
          }
          canvas.drawPath(path, paint);
        }
      case RecognizedShapeType.freehand:
        break;
    }
  }

  /// Quadratic Bézier midpoint smoothing for silky Apple Notes-style ink strokes.
  void _drawSmoothPath(Canvas canvas, List<Offset> pts, Paint paint) {
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      canvas.drawCircle(pts.first, paint.strokeWidth / 2, paint..style = PaintingStyle.fill);
      return;
    }
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length - 1; i++) {
      final mid = Offset((pts[i].dx + pts[i + 1].dx) / 2, (pts[i].dy + pts[i + 1].dy) / 2);
      path.quadraticBezierTo(pts[i].dx, pts[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(pts.last.dx, pts.last.dy);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_SketchPainter oldDelegate) => true;
}
