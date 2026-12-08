import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import 'misbar_widgets.dart';
import 'terminal_buffer.dart';

/// Maps a Flutter [KeyEvent] to the VT100/ANSI byte sequence expected by
/// interactive Linux PTY programs (`@clack/prompts`, `inquirer`, `fzf`, shells).
/// Returns `null` when the key is a bare modifier or has no terminal mapping.
String? vtSequenceForKeyEvent(
  KeyEvent event, {
  required bool isControlPressed,
  required bool isShiftPressed,
  required bool isAltPressed,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return null;
  }

  final key = event.logicalKey;

  // Ignore bare modifier key presses.
  if (key == LogicalKeyboardKey.shift ||
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.control ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.alt ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.meta ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight ||
      key == LogicalKeyboardKey.capsLock) {
    return null;
  }

  // Control combinations: Ctrl+A..Z -> 0x01..0x1A.
  if (isControlPressed && !isAltPressed) {
    final keyId = key.keyId;
    // LogicalKeyboardKey.keyA..keyZ are ASCII 'a' (0x61)..'z' (0x7a).
    if (keyId >= 0x61 && keyId <= 0x7A) {
      return String.fromCharCode(keyId - 0x60);
    }
    if (key == LogicalKeyboardKey.space) {
      return '\x00';
    }
    if (key == LogicalKeyboardKey.bracketLeft) {
      return '\x1B';
    }
    if (key == LogicalKeyboardKey.backslash) {
      return '\x1C';
    }
    if (key == LogicalKeyboardKey.bracketRight) {
      return '\x1D';
    }
  }

  switch (key) {
    case LogicalKeyboardKey.arrowUp:
      return '\x1B[A';
    case LogicalKeyboardKey.arrowDown:
      return '\x1B[B';
    case LogicalKeyboardKey.arrowRight:
      return '\x1B[C';
    case LogicalKeyboardKey.arrowLeft:
      return '\x1B[D';
    case LogicalKeyboardKey.home:
      return '\x1B[H';
    case LogicalKeyboardKey.end:
      return '\x1B[F';
    case LogicalKeyboardKey.pageUp:
      return '\x1B[5~';
    case LogicalKeyboardKey.pageDown:
      return '\x1B[6~';
    case LogicalKeyboardKey.insert:
      return '\x1B[2~';
    case LogicalKeyboardKey.delete:
      return '\x1B[3~';
    case LogicalKeyboardKey.enter:
    case LogicalKeyboardKey.numpadEnter:
      return '\r';
    case LogicalKeyboardKey.backspace:
      return '\x7F';
    case LogicalKeyboardKey.tab:
      return isShiftPressed ? '\x1B[Z' : '\t';
    case LogicalKeyboardKey.escape:
      return '\x1B';
    case LogicalKeyboardKey.space:
      return ' ';
    case LogicalKeyboardKey.f1:
      return '\x1BOP';
    case LogicalKeyboardKey.f2:
      return '\x1BOQ';
    case LogicalKeyboardKey.f3:
      return '\x1BOR';
    case LogicalKeyboardKey.f4:
      return '\x1BOS';
    case LogicalKeyboardKey.f5:
      return '\x1B[15~';
    case LogicalKeyboardKey.f6:
      return '\x1B[17~';
    case LogicalKeyboardKey.f7:
      return '\x1B[18~';
    case LogicalKeyboardKey.f8:
      return '\x1B[19~';
    case LogicalKeyboardKey.f9:
      return '\x1B[20~';
    case LogicalKeyboardKey.f10:
      return '\x1B[21~';
    case LogicalKeyboardKey.f11:
      return '\x1B[23~';
    case LogicalKeyboardKey.f12:
      return '\x1B[24~';
  }

  final ch = event.character;
  if (ch != null && ch.isNotEmpty) {
    final code = ch.codeUnitAt(0);
    if (code >= 0x20 && code != 0x7F) {
      return isAltPressed ? '\x1B$ch' : ch;
    }
  }
  return null;
}

class InteractivePtyTerminal extends StatefulWidget {
  const InteractivePtyTerminal({
    super.key,
    required this.client,
    required this.sessionId,
    required this.buffer,
    required this.scrollController,
    required this.running,
    this.onAfterInput,
    this.headerLeading,
  });

  final DaemonClient client;
  final String sessionId;
  final TerminalBuffer buffer;
  final ScrollController scrollController;
  final bool running;
  final VoidCallback? onAfterInput;
  final Widget? headerLeading;

  @override
  State<InteractivePtyTerminal> createState() => _InteractivePtyTerminalState();
}

class _InteractivePtyTerminalState extends State<InteractivePtyTerminal> {
  static const TextStyle _termStyle = TextStyle(
    fontFamily: 'monospace',
    fontSize: 12,
    height: 1.45,
    color: Color(0xFFF1F5F9),
  );

  final _terminalFocusNode = FocusNode(debugLabel: 'MisbarPtyTerminalFocus');
  final _lineFocusNode = FocusNode(debugLabel: 'MisbarPtyLineFocus');
  final _lineCtrl = TextEditingController();

  bool _terminalHasFocus = false;
  bool _selectionMode = false;
  bool _hideLineInput = false;
  bool _copied = false;
  int _lastRows = 0;
  int _lastCols = 0;
  Timer? _resizeDebounce;
  Timer? _copyResetTimer;

  @override
  void initState() {
    super.initState();
    _terminalFocusNode.addListener(_onFocusChanged);
    _lineFocusNode.onKeyEvent = _handleLineFieldKeyEvent;
  }

  @override
  void dispose() {
    _resizeDebounce?.cancel();
    _copyResetTimer?.cancel();
    _terminalFocusNode.removeListener(_onFocusChanged);
    _terminalFocusNode.dispose();
    _lineFocusNode.dispose();
    _lineCtrl.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    setState(() {
      _terminalHasFocus = _terminalFocusNode.hasFocus;
    });
  }

  Future<void> _sendRaw(String data) async {
    if (!widget.running || data.isEmpty) return;
    try {
      await widget.client.ptySendInput(widget.sessionId, data);
      widget.onAfterInput?.call();
    } catch (_) {}
  }

  Future<void> _sendLine() async {
    if (!widget.running) return;
    final text = _lineCtrl.text;
    _lineCtrl.clear();
    await _sendRaw('$text\r');
  }

  Future<void> _copyOutput() async {
    await Clipboard.setData(ClipboardData(text: widget.buffer.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _copyResetTimer?.cancel();
    _copyResetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  KeyEventResult _handleTerminalKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.running) return KeyEventResult.ignored;

    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed;
    final shift = kb.isShiftPressed;
    final alt = kb.isAltPressed;

    // Ctrl+Shift+C copies terminal text instead of sending SIGINT.
    if (ctrl &&
        shift &&
        !alt &&
        (event is KeyDownEvent || event is KeyRepeatEvent) &&
        event.logicalKey == LogicalKeyboardKey.keyC) {
      _copyOutput();
      return KeyEventResult.handled;
    }

    final seq = vtSequenceForKeyEvent(
      event,
      isControlPressed: ctrl,
      isShiftPressed: shift,
      isAltPressed: alt,
    );
    if (seq == null) return KeyEventResult.ignored;

    _sendRaw(seq);
    return KeyEventResult.handled;
  }

  KeyEventResult _handleLineFieldKeyEvent(FocusNode node, KeyEvent event) {
    // When the line field is empty, forward arrow keys directly to the PTY so
    // users can navigate menus even before clicking back into the terminal.
    if (!widget.running || _lineCtrl.text.isNotEmpty) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
        _sendRaw('\x1B[A');
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _sendRaw('\x1B[B');
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _scheduleResizeIfNeeded(double maxWidth, double maxHeight) {
    if (!widget.running || maxWidth <= 0 || maxHeight <= 0) return;

    final painter = TextPainter(
      text: const TextSpan(text: 'M', style: _termStyle),
      textDirection: TextDirection.ltr,
    )..layout();

    final charW = painter.width > 0 ? painter.width : 7.2;
    final lineH = painter.height > 0 ? painter.height : 17.4;

    final cols = (maxWidth / charW).floor().clamp(60, 220);
    final rows = (maxHeight / lineH).floor().clamp(16, 60);

    if (cols == _lastCols && rows == _lastRows) return;
    _lastCols = cols;
    _lastRows = rows;
    widget.buffer.resize(rows, cols);

    _resizeDebounce?.cancel();
    _resizeDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || !widget.running) return;
      widget.client.ptyResize(widget.sessionId, rows, cols).catchError((_) {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final borderColor = (widget.running && _terminalHasFocus && !_selectionMode)
        ? p.accent
        : p.borderStrong;

    return Container(
      decoration: BoxDecoration(
        color: p.bgTerminal,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: borderColor,
          width: (widget.running && _terminalHasFocus && !_selectionMode) ? 1.5 : 1,
        ),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (widget.headerLeading != null) ...[
                widget.headerLeading!,
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  !widget.running
                      ? 'انتهت جلسة الطرفية'
                      : (_selectionMode
                          ? 'وضع تحديد النص · أعده للتفاعل باللوحة'
                          : (_terminalHasFocus
                              ? 'لوحة المفاتيح نشطة · ↑ ↓ ← → · Space · Enter · Ctrl+A'
                              : 'انقر داخل الطرفية لاستخدام الأسهم والكتابة مباشرة')),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: (widget.running && _terminalHasFocus && !_selectionMode)
                        ? p.accent
                        : p.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _MiniHeaderBtn(
                icon: _selectionMode ? Icons.keyboard_alt_outlined : Icons.text_fields,
                label: _selectionMode ? 'وضع التفاعل' : 'تحديد نص',
                active: _selectionMode,
                onTap: () {
                  setState(() => _selectionMode = !_selectionMode);
                  if (!_selectionMode) {
                    _terminalFocusNode.requestFocus();
                  }
                },
              ),
              const SizedBox(width: 6),
              _MiniHeaderBtn(
                icon: _copied ? Icons.check : Icons.copy,
                label: _copied ? 'نُسخ' : 'نسخ',
                active: _copied,
                onTap: _copyOutput,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    _scheduleResizeIfNeeded(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                  }
                });

                final span = widget.buffer.toTextSpan(
                  baseStyle: _termStyle,
                  defaultFg: const Color(0xFFF1F5F9),
                  defaultBg: p.bgTerminal,
                  showCursor: widget.running && _terminalHasFocus && !_selectionMode,
                );

                final viewport = Directionality(
                  textDirection: TextDirection.ltr,
                  child: SingleChildScrollView(
                    controller: widget.scrollController,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: _selectionMode
                          ? SelectableText.rich(span)
                          : RichText(text: span),
                    ),
                  ),
                );

                if (_selectionMode) {
                  return viewport;
                }

                return Focus(
                  focusNode: _terminalFocusNode,
                  autofocus: true,
                  onKeyEvent: _handleTerminalKeyEvent,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _terminalFocusNode.requestFocus(),
                    child: viewport,
                  ),
                );
              },
            ),
          ),
          if (widget.running) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _QuickKeyChip(
                  label: '↑',
                  tooltip: 'سهم للأعلى',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x1B[A');
                  },
                ),
                _QuickKeyChip(
                  label: '↓',
                  tooltip: 'سهم للأسفل',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x1B[B');
                  },
                ),
                _QuickKeyChip(
                  label: '←',
                  tooltip: 'سهم لليسار',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x1B[D');
                  },
                ),
                _QuickKeyChip(
                  label: '→',
                  tooltip: 'سهم لليمين',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x1B[C');
                  },
                ),
                _QuickKeyChip(
                  label: 'Space · تحديد',
                  tooltip: 'تحديد/إلغاء تحديد الخيار الحالي',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw(' ');
                  },
                ),
                _QuickKeyChip(
                  label: 'Enter · تأكيد',
                  tooltip: 'تأكيد الاختيار أو المتابعة',
                  accent: true,
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\r');
                  },
                ),
                _QuickKeyChip(
                  label: 'Ctrl+A · الكل',
                  tooltip: 'تحديد الكل',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x01');
                  },
                ),
                _QuickKeyChip(
                  label: 'Esc',
                  tooltip: 'إلغاء / خروج من القائمة',
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x1B');
                  },
                ),
                _QuickKeyChip(
                  label: 'Ctrl+C',
                  tooltip: 'إرسال إشارة مقاطعة (SIGINT)',
                  danger: true,
                  onTap: () {
                    _terminalFocusNode.requestFocus();
                    _sendRaw('\x03');
                  },
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _lineCtrl,
                  focusNode: _lineFocusNode,
                  enabled: widget.running,
                  obscureText: _hideLineInput,
                  style: const TextStyle(color: Color(0xFFF1F5F9), fontSize: 12.5),
                  onSubmitted: (_) => _sendLine(),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFF131A26),
                    hintText: 'أدخل نصاً أو كلمة سر sudo واضغط إرسال...',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: _hideLineInput ? 'إظهار الإدخال' : 'إخفاء كلمة السر',
                      icon: Icon(
                        _hideLineInput ? Icons.visibility : Icons.visibility_off,
                        size: 17,
                        color: p.textMuted,
                      ),
                      onPressed: () =>
                          setState(() => _hideLineInput = !_hideLineInput),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MisbarButton(
                label: 'إرسال',
                primary: true,
                compact: true,
                onPressed: widget.running ? _sendLine : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _QuickKeyChip extends StatelessWidget {
  const _QuickKeyChip({
    required this.label,
    required this.onTap,
    this.tooltip,
    this.accent = false,
    this.danger = false,
  });

  final String label;
  final VoidCallback onTap;
  final String? tooltip;
  final bool accent;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final bg = danger
        ? p.dangerBg
        : (accent ? p.accentBg : const Color(0xFF131A26));
    final fg = danger
        ? p.danger
        : (accent ? p.accent : const Color(0xFFE2E8F0));
    final border = danger
        ? p.danger.withValues(alpha: 0.45)
        : (accent ? p.accent.withValues(alpha: 0.6) : p.borderSubtle);

    final chip = InkWell(
      canRequestFocus: false,
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );

    if (tooltip == null) return chip;
    return Tooltip(message: tooltip!, child: chip);
  }
}

class _MiniHeaderBtn extends StatelessWidget {
  const _MiniHeaderBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return InkWell(
      canRequestFocus: false,
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: active ? p.accentBg : const Color(0xFF131A26),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: active ? p.accent : p.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: active ? p.accent : p.textSecondary),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: active ? p.accent : p.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
