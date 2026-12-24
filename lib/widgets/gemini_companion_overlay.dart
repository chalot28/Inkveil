import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import '../services/ai_service.dart';
import '../services/speech_service.dart';
import '../theme/m3e_tokens.dart';
import 'inkveil_ai_mark.dart';
import 'm3e_loading_indicator.dart';

class GeminiCompanionOverlay extends StatefulWidget {
  final String currentContent;
  final String currentTitle;
  final bool isOpen;
  final VoidCallback? onToggle;
  final VoidCallback? onOpenChat;
  final ValueChanged<String>? onTranscriptReady;

  const GeminiCompanionOverlay({
    super.key,
    required this.currentContent,
    required this.currentTitle,
    required this.isOpen,
    this.onToggle,
    this.onOpenChat,
    this.onTranscriptReady,
  });

  @override
  State<GeminiCompanionOverlay> createState() => _GeminiCompanionOverlayState();
}

class _GeminiCompanionOverlayState extends State<GeminiCompanionOverlay> {
  final AiService _aiService = AiService();
  final SpeechService _speechService = SpeechService();
  String _displayText = "";
  String _liveTranscript = "";
  bool _isListening = false; 
  Timer? _typewriterTimer;
  bool _isLoading = false;
  Timer? _companionTimer;
  bool _hasIntroduced = false;
  DateTime _lastTypingTime = DateTime.now();
  DateTime _lastResponseTime = DateTime.now().subtract(const Duration(minutes: 5)); 
  bool? _lastProcessedIsIdle; 

  @override
  void initState() {
    super.initState();
    if (widget.isOpen) {
      _startIntroduction();
      _startSession();
    }
    _lastTypingTime = DateTime.now();
  }

  @override
  void didUpdateWidget(GeminiCompanionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen && !oldWidget.isOpen) {
      _startIntroduction();
      _startSession();
    } else if (!widget.isOpen && oldWidget.isOpen) {
      _stopListening();
    }
    if (widget.isOpen && widget.currentContent != oldWidget.currentContent) {
      _lastTypingTime = DateTime.now();
    }
  }

  void _startIntroduction() {
    if (_hasIntroduced) return;
    _startTypewriter("Chạm để hỏi AI về ghi chú này...");
    _hasIntroduced = true;
  }

  void _startTypewriter(String text) {
    _typewriterTimer?.cancel();
    _displayText = "";
    int index = 0;
    _typewriterTimer = Timer.periodic(const Duration(milliseconds: 40), (timer) {
      if (index < text.length) {
        if (mounted) setState(() => _displayText += text[index]);
        index++;
      } else {
        timer.cancel();
      }
    });
  }

  void _startSession() {
    _startCompanionCycle();
  }

  void _startCompanionCycle() {
    _companionTimer?.cancel();
    if (widget.isOpen) {
      _companionTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        _checkAndTriggerCompanion();
      });
    }
  }

  void _checkAndTriggerCompanion() {
    if (_isLoading || !widget.isOpen) return;
    final now = DateTime.now();
    if (now.difference(_lastResponseTime).inSeconds < 25) return; // Cooldown lâu hơn để tránh phiền

    final timeSinceTyping = now.difference(_lastTypingTime).inSeconds;
    final isIdle = timeSinceTyping >= 6; // Đợi lâu hơn gợi ý một chút

    if (isIdle != _lastProcessedIsIdle) {
      _lastProcessedIsIdle = isIdle;
      _processContent(isIdle: isIdle);
    }
  }

  void _stopListening() {
    _companionTimer?.cancel();
  }

  Future<void> _processContent({required bool isIdle}) async {
    final content = widget.currentContent.trim();
    if (content.isEmpty || !widget.isOpen) return;

    setState(() => _isLoading = true);
    try {
      String instruction = isIdle 
          ? "Người dùng đang dừng lại suy nghĩ. Hãy đưa ra 1 lời gợi ý ý tưởng hoặc câu hỏi ngắn gọn (1 câu)."
          : "Người dùng đang viết rất tích cực. Hãy đưa ra 1 lời cổ vũ cực ngắn và truyền cảm hứng.";
      
      final response = await _aiService.sendMessage(
        "$instruction\n\nTiêu đề: ${widget.currentTitle}\nNội dung: $content",
        mode: AiMode.companion,
        shouldCancel: () => !mounted || !widget.isOpen,
      );

      if (mounted && widget.isOpen) {
        _startTypewriter(response);
        _lastResponseTime = DateTime.now();
      }
    } catch (e) {
      debugPrint("Companion Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _companionTimer?.cancel();
    _typewriterTimer?.cancel();
    _speechService.cancel();
    super.dispose();
  }

  Future<void> _toggleMic() async {
    if (_isListening) {
      setState(() => _displayText = 'Đang chuyển giọng nói thành chữ...');
      final linuxTranscript = await _speechService.stopListening();
      final text = (linuxTranscript != null && linuxTranscript.trim().isNotEmpty)
          ? linuxTranscript.trim()
          : _liveTranscript.trim();
      if (!mounted) return;
      setState(() {
        _isListening = false;
        _liveTranscript = '';
      });
      if (text.isNotEmpty) {
        widget.onTranscriptReady?.call(text);
        _startTypewriter('Đã chèn: "$text"');
      } else {
        _startTypewriter('Chưa nghe rõ hoặc thiếu model offline.');
      }
      return;
    }

    _typewriterTimer?.cancel();
    setState(() {
      _isListening = true;
      _liveTranscript = '';
      _displayText = 'Đang nghe... hãy nói tiếng Việt.';
    });

    final err = await _speechService.startListening(
      onResult: (words, isFinal) {
        if (!mounted) return;
        setState(() {
          _liveTranscript = words;
          _displayText = words.isEmpty ? 'Đang nghe...' : '"$words"';
        });
        if (isFinal && words.trim().isNotEmpty) {
          final finalText = words.trim();
          setState(() {
            _isListening = false;
            _liveTranscript = '';
          });
          widget.onTranscriptReady?.call(finalText);
          _startTypewriter('Đã chèn: "$finalText"');
        }
      },
    );

    if (err != null && mounted) {
      setState(() => _isListening = false);
      _startTypewriter(err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final double width = MediaQuery.of(context).size.width;
    
    return Positioned(
      bottom: 16,
      right: 16,
      child: GestureDetector(
        onDoubleTap: widget.isOpen ? widget.onToggle : null,
        onTap: widget.isOpen ? widget.onOpenChat : widget.onToggle,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 800),
          curve: Curves.easeOutQuart,
          width: widget.isOpen ? width - 32 : 56,
          height: widget.isOpen ? 100 : 56,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(widget.isOpen ? 0.2 : 0.1),
                blurRadius: widget.isOpen ? 20 : 8,
                offset: Offset(0, widget.isOpen ? 10 : 4),
              )
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: widget.isOpen ? 20 : 0, sigmaY: widget.isOpen ? 20 : 0),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 800),
                decoration: BoxDecoration(
                  color: widget.isOpen 
                      ? theme.colorScheme.surface.withOpacity(0.15)
                      : theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: widget.isOpen ? Colors.white.withOpacity(0.1) : Colors.transparent),
                ),
                child: widget.isOpen 
                  ? _buildExpandedContent(theme)
                  : _buildCollapsedContent(theme),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCollapsedContent(ThemeData theme) {
    return Center(
      child: InkveilAiMark(
        size: 32,
        color: theme.colorScheme.onPrimaryContainer,
      ),
    );
  }

  Widget _buildExpandedContent(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_isLoading)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 4),
                      child: M3ELoadingIndicator(size: 16, color: M3ETokens.aiIndigo),
                    ),
                  Text(
                    _displayText,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.9),
                      height: 1.32,
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (widget.onOpenChat != null) ...[
            Tooltip(
              message: 'Hỏi AI trực tiếp',
              child: FilledButton.tonalIcon(
                onPressed: widget.onOpenChat,
                style: FilledButton.styleFrom(
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                label: const Text('Hỏi', style: TextStyle(fontSize: 13)),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Tooltip(
            message: _isListening ? 'Dừng & chèn chữ' : 'Đọc thành chữ (thuần STT)',
            child: Material(
              color: _isListening
                  ? Colors.redAccent.withValues(alpha: 0.9)
                  : theme.colorScheme.primaryContainer.withValues(alpha: 0.9),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _toggleMic,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(
                    _isListening ? Icons.stop : Icons.mic_none,
                    size: 20,
                    color: _isListening
                        ? Colors.white
                        : theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
