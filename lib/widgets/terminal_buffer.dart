import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class _TermStyle {
  const _TermStyle({
    this.fg,
    this.bg,
    this.bold = false,
    this.dim = false,
    this.italic = false,
    this.underline = false,
    this.inverse = false,
  });

  static const empty = _TermStyle();

  final Color? fg;
  final Color? bg;
  final bool bold;
  final bool dim;
  final bool italic;
  final bool underline;
  final bool inverse;

  _TermStyle copyWith({
    Color? fg,
    bool clearFg = false,
    Color? bg,
    bool clearBg = false,
    bool? bold,
    bool? dim,
    bool? italic,
    bool? underline,
    bool? inverse,
  }) {
    return _TermStyle(
      fg: clearFg ? null : (fg ?? this.fg),
      bg: clearBg ? null : (bg ?? this.bg),
      bold: bold ?? this.bold,
      dim: dim ?? this.dim,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      inverse: inverse ?? this.inverse,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _TermStyle &&
          fg == other.fg &&
          bg == other.bg &&
          bold == other.bold &&
          dim == other.dim &&
          italic == other.italic &&
          underline == other.underline &&
          inverse == other.inverse;

  @override
  int get hashCode =>
      Object.hash(fg, bg, bold, dim, italic, underline, inverse);
}

class _TermCell {
  const _TermCell(this.ch, [this.style = _TermStyle.empty]);

  static const space = _TermCell(' ');

  final String ch;
  final _TermStyle style;
}

class _SavedScreen {
  _SavedScreen({
    required this.lines,
    required this.cursorRow,
    required this.cursorCol,
    required this.style,
  });

  final List<List<_TermCell>> lines;
  final int cursorRow;
  final int cursorCol;
  final _TermStyle style;
}

/// VT100/ANSI-aware rolling terminal buffer that accurately handles cursor
/// movement (`CUU`/`CUD`/`CHA`/`CUP`), line/screen erasure (`EL`/`ED`),
/// alternate screens, and SGR colors/styles so interactive CLI menus
/// (clack, inquirer, prompts, fzf, spinners) render cleanly in-place.
class TerminalBuffer {
  TerminalBuffer({
    this.maxLines = 600,
    int rows = 32,
    int cols = 110,
  })  : _rows = math.max(1, rows),
        _cols = math.max(1, cols);

  final int maxLines;
  int _rows;
  int _cols;

  List<List<_TermCell>> _lines = [<_TermCell>[]];
  int _cursorRow = 0;
  int _cursorCol = 0;
  int _savedRow = 0;
  int _savedCol = 0;
  _TermStyle _currentStyle = _TermStyle.empty;
  bool _cursorVisible = true;
  String _pendingEscape = '';
  _SavedScreen? _mainScreen;

  int get rows => _rows;
  int get cols => _cols;
  int get cursorRow => _cursorRow;
  int get cursorCol => _cursorCol;
  bool get cursorVisible => _cursorVisible;

  int get _viewportTop => math.max(0, _lines.length - _rows);

  void resize(int rows, int cols) {
    _rows = math.max(1, rows);
    _cols = math.max(1, cols);
  }

  void clear() {
    _lines = [<_TermCell>[]];
    _cursorRow = 0;
    _cursorCol = 0;
    _savedRow = 0;
    _savedCol = 0;
    _currentStyle = _TermStyle.empty;
    _cursorVisible = true;
    _pendingEscape = '';
    _mainScreen = null;
  }

  void write(String chunk) {
    if (chunk.isEmpty) return;
    final input = _pendingEscape.isEmpty ? chunk : '$_pendingEscape$chunk';
    _pendingEscape = '';

    final units = input.runes.toList(growable: false);
    var i = 0;
    while (i < units.length) {
      final code = units[i];

      if (code == 0x1B) {
        final consumed = _parseEscape(units, i);
        if (consumed < 0) {
          // Incomplete escape sequence at chunk boundary; buffer until next write.
          _pendingEscape = String.fromCharCodes(units.sublist(i));
          break;
        }
        i += consumed;
        continue;
      }

      if (code == 0x0D) {
        // '\r'
        _cursorCol = 0;
        i++;
        continue;
      }

      if (code == 0x0A) {
        // '\n'
        _cursorRow++;
        _ensureRow(_cursorRow);
        _cursorCol = 0;
        i++;
        continue;
      }

      if (code == 0x08) {
        // '\b'
        if (_cursorCol > 0) _cursorCol--;
        i++;
        continue;
      }

      if (code == 0x09) {
        // '\t'
        final nextStop = ((_cursorCol ~/ 8) + 1) * 8;
        _ensureCol(_cursorRow, nextStop);
        _cursorCol = nextStop;
        i++;
        continue;
      }

      if (code < 0x20 || code == 0x7F) {
        // Ignore other non-printable C0 control bytes (e.g. BEL 0x07).
        i++;
        continue;
      }

      _putChar(String.fromCharCode(code));
      i++;
    }
  }

  /// Parses an escape sequence starting at `units[start] == 0x1B`.
  /// Returns the number of runes consumed, or `-1` if incomplete.
  int _parseEscape(List<int> units, int start) {
    if (start + 1 >= units.length) return -1;
    final next = units[start + 1];

    // CSI: ESC [
    if (next == 0x5B) {
      var j = start + 2;
      while (j < units.length) {
        final b = units[j];
        if (b >= 0x40 && b <= 0x7E) {
          final body = String.fromCharCodes(units.sublist(start + 2, j));
          _handleCsi(body, String.fromCharCode(b));
          return (j - start) + 1;
        }
        // Unexpected control char cancels malformed sequence
        if (b < 0x20 && b != 0x1B) {
          return (j - start) + 1;
        }
        j++;
      }
      return -1;
    }

    // OSC: ESC ] ... (BEL or ST)
    if (next == 0x5D) {
      var j = start + 2;
      while (j < units.length) {
        if (units[j] == 0x07) {
          return (j - start) + 1;
        }
        if (units[j] == 0x1B) {
          if (j + 1 >= units.length) return -1;
          if (units[j + 1] == 0x5C) {
            return (j - start) + 2;
          }
        }
        j++;
      }
      return -1;
    }

    // Character set designation ESC ( X, ESC ) X, etc.
    if (next == 0x28 || next == 0x29 || next == 0x2A || next == 0x2B) {
      if (start + 2 >= units.length) return -1;
      return 3;
    }

    // Single-character ESC sequences
    switch (next) {
      case 0x37: // '7' DECSC
        _savedRow = _cursorRow;
        _savedCol = _cursorCol;
        break;
      case 0x38: // '8' DECRC
        _cursorRow = _savedRow;
        _ensureRow(_cursorRow);
        _cursorCol = _savedCol;
        break;
      case 0x4D: // 'M' Reverse Index
        if (_cursorRow > 0) {
          _cursorRow--;
        } else {
          _lines.insert(0, <_TermCell>[]);
          _trimScrollback();
        }
        break;
      case 0x63: // 'c' RIS
        clear();
        break;
      default:
        break;
    }
    return 2;
  }

  void _handleCsi(String body, String cmd) {
    var privatePrefix = '';
    var paramStr = body;
    if (paramStr.isNotEmpty &&
        (paramStr[0] == '?' || paramStr[0] == '>' || paramStr[0] == '=')) {
      privatePrefix = paramStr[0];
      paramStr = paramStr.substring(1);
    }

    final params = paramStr.isEmpty
        ? <int>[]
        : paramStr
            .split(';')
            .map((s) => int.tryParse(s.trim()) ?? 0)
            .toList();

    int p(int idx, [int fallback = 1]) {
      if (idx >= params.length) return fallback;
      final v = params[idx];
      return v <= 0 ? fallback : v;
    }

    if (privatePrefix == '?') {
      if (cmd == 'h' || cmd == 'l') {
        final enable = cmd == 'h';
        for (final code in params) {
          if (code == 25) {
            _cursorVisible = enable;
          } else if (code == 1049 || code == 1047 || code == 47) {
            if (enable) {
              _enterAltScreen();
            } else {
              _leaveAltScreen();
            }
          }
        }
      }
      return;
    }

    if (privatePrefix.isNotEmpty) return;

    switch (cmd) {
      case 'A': // CUU - Cursor Up
        _cursorRow = math.max(0, _cursorRow - p(0));
        break;
      case 'B': // CUD - Cursor Down
        _cursorRow += p(0);
        _ensureRow(_cursorRow);
        break;
      case 'C': // CUF - Cursor Forward
        _cursorCol += p(0);
        break;
      case 'D': // CUB - Cursor Back
        _cursorCol = math.max(0, _cursorCol - p(0));
        break;
      case 'E': // CNL - Cursor Next Line
        _cursorRow += p(0);
        _ensureRow(_cursorRow);
        _cursorCol = 0;
        break;
      case 'F': // CPL - Cursor Previous Line
        _cursorRow = math.max(0, _cursorRow - p(0));
        _cursorCol = 0;
        break;
      case 'G': // CHA - Cursor Horizontal Absolute
      case '`':
        _cursorCol = math.max(0, p(0) - 1);
        break;
      case 'd': // VPA - Vertical Position Absolute
        _cursorRow = _viewportTop + math.max(0, p(0) - 1);
        _ensureRow(_cursorRow);
        break;
      case 'H': // CUP - Cursor Position
      case 'f':
        final row = math.max(0, p(0) - 1);
        final col = math.max(0, p(1) - 1);
        _cursorRow = _viewportTop + row;
        _ensureRow(_cursorRow);
        _cursorCol = col;
        break;
      case 'J': // ED - Erase in Display
        final mode = params.isEmpty ? 0 : params[0];
        _eraseDisplay(mode);
        break;
      case 'K': // EL - Erase in Line
        final mode = params.isEmpty ? 0 : params[0];
        _eraseLine(mode);
        break;
      case 'X': // ECH - Erase Characters
        final count = p(0);
        final line = _lines[_cursorRow];
        _ensureCol(_cursorRow, _cursorCol + count);
        for (var k = 0; k < count; k++) {
          line[_cursorCol + k] = _TermCell(' ', _currentStyle);
        }
        break;
      case 'P': // DCH - Delete Characters
        final count = p(0);
        final line = _lines[_cursorRow];
        if (_cursorCol < line.length) {
          final end = math.min(line.length, _cursorCol + count);
          line.removeRange(_cursorCol, end);
        }
        break;
      case '@': // ICH - Insert Blank Characters
        final count = p(0);
        _ensureCol(_cursorRow, _cursorCol);
        final blanks = List<_TermCell>.filled(
          count,
          _TermCell(' ', _currentStyle),
        );
        _lines[_cursorRow].insertAll(_cursorCol, blanks);
        break;
      case 'L': // IL - Insert Lines
        final count = p(0);
        for (var k = 0; k < count; k++) {
          _lines.insert(_cursorRow, <_TermCell>[]);
        }
        _trimScrollback();
        break;
      case 'M': // DL - Delete Lines
        final count = p(0);
        final end = math.min(_lines.length, _cursorRow + count);
        _lines.removeRange(_cursorRow, end);
        if (_lines.isEmpty) {
          _lines.add(<_TermCell>[]);
          _cursorRow = 0;
        } else if (_cursorRow >= _lines.length) {
          _cursorRow = _lines.length - 1;
        }
        break;
      case 's':
        _savedRow = _cursorRow;
        _savedCol = _cursorCol;
        break;
      case 'u':
        _cursorRow = _savedRow;
        _ensureRow(_cursorRow);
        _cursorCol = _savedCol;
        break;
      case 'm': // SGR
        _applySgr(params.isEmpty ? <int>[0] : params);
        break;
      default:
        break;
    }
  }

  void _enterAltScreen() {
    if (_mainScreen != null) return;
    _mainScreen = _SavedScreen(
      lines: _lines.map((l) => List<_TermCell>.from(l)).toList(),
      cursorRow: _cursorRow,
      cursorCol: _cursorCol,
      style: _currentStyle,
    );
    _lines = [<_TermCell>[]];
    _cursorRow = 0;
    _cursorCol = 0;
  }

  void _leaveAltScreen() {
    final saved = _mainScreen;
    if (saved == null) return;
    _mainScreen = null;
    _lines = saved.lines;
    _cursorRow = saved.cursorRow;
    _cursorCol = saved.cursorCol;
    _currentStyle = saved.style;
    _ensureRow(_cursorRow);
  }

  void _eraseDisplay(int mode) {
    if (mode == 0) {
      // Erase from cursor to end of screen (removes stale lines below).
      final line = _lines[_cursorRow];
      if (_cursorCol < line.length) {
        line.removeRange(_cursorCol, line.length);
      }
      if (_cursorRow + 1 < _lines.length) {
        _lines.removeRange(_cursorRow + 1, _lines.length);
      }
    } else if (mode == 1) {
      final top = _viewportTop;
      for (var r = top; r < _cursorRow; r++) {
        _lines[r].clear();
      }
      final line = _lines[_cursorRow];
      final end = math.min(line.length, _cursorCol + 1);
      for (var c = 0; c < end; c++) {
        line[c] = _TermCell.space;
      }
    } else if (mode == 2) {
      final top = _viewportTop;
      for (var r = top; r < _lines.length; r++) {
        _lines[r].clear();
      }
    } else if (mode == 3) {
      _lines = [<_TermCell>[]];
      _cursorRow = 0;
      _cursorCol = 0;
    }
  }

  void _eraseLine(int mode) {
    final line = _lines[_cursorRow];
    if (mode == 0) {
      if (_cursorCol < line.length) {
        line.removeRange(_cursorCol, line.length);
      }
    } else if (mode == 1) {
      final end = math.min(line.length, _cursorCol + 1);
      for (var c = 0; c < end; c++) {
        line[c] = _TermCell.space;
      }
    } else if (mode == 2) {
      line.clear();
    }
  }

  void _ensureRow(int row) {
    while (_lines.length <= row) {
      _lines.add(<_TermCell>[]);
    }
    _trimScrollback();
  }

  void _trimScrollback() {
    while (_lines.length > maxLines) {
      _lines.removeAt(0);
      if (_cursorRow > 0) _cursorRow--;
      if (_savedRow > 0) _savedRow--;
    }
  }

  void _ensureCol(int row, int col) {
    _ensureRow(row);
    final line = _lines[row];
    while (line.length < col) {
      line.add(_TermCell.space);
    }
  }

  void _putChar(String ch) {
    _ensureCol(_cursorRow, _cursorCol);
    final line = _lines[_cursorRow];
    final cell = _TermCell(ch, _currentStyle);
    if (_cursorCol == line.length) {
      line.add(cell);
    } else {
      line[_cursorCol] = cell;
    }
    _cursorCol++;
  }

  void _applySgr(List<int> params) {
    var i = 0;
    while (i < params.length) {
      final p = params[i];
      if (p == 0) {
        _currentStyle = _TermStyle.empty;
      } else if (p == 1) {
        _currentStyle = _currentStyle.copyWith(bold: true);
      } else if (p == 2) {
        _currentStyle = _currentStyle.copyWith(dim: true);
      } else if (p == 3) {
        _currentStyle = _currentStyle.copyWith(italic: true);
      } else if (p == 4) {
        _currentStyle = _currentStyle.copyWith(underline: true);
      } else if (p == 7) {
        _currentStyle = _currentStyle.copyWith(inverse: true);
      } else if (p == 22) {
        _currentStyle = _currentStyle.copyWith(bold: false, dim: false);
      } else if (p == 23) {
        _currentStyle = _currentStyle.copyWith(italic: false);
      } else if (p == 24) {
        _currentStyle = _currentStyle.copyWith(underline: false);
      } else if (p == 27) {
        _currentStyle = _currentStyle.copyWith(inverse: false);
      } else if (p >= 30 && p <= 37) {
        _currentStyle = _currentStyle.copyWith(fg: _ansi16[p - 30]);
      } else if (p == 39) {
        _currentStyle = _currentStyle.copyWith(clearFg: true);
      } else if (p >= 40 && p <= 47) {
        _currentStyle = _currentStyle.copyWith(bg: _ansi16[p - 40]);
      } else if (p == 49) {
        _currentStyle = _currentStyle.copyWith(clearBg: true);
      } else if (p >= 90 && p <= 97) {
        _currentStyle = _currentStyle.copyWith(fg: _ansi16[8 + (p - 90)]);
      } else if (p >= 100 && p <= 107) {
        _currentStyle = _currentStyle.copyWith(bg: _ansi16[8 + (p - 100)]);
      } else if ((p == 38 || p == 48) && i + 1 < params.length) {
        final isFg = p == 38;
        final mode = params[i + 1];
        if (mode == 5 && i + 2 < params.length) {
          final color = _ansi256Color(params[i + 2]);
          _currentStyle = isFg
              ? _currentStyle.copyWith(fg: color)
              : _currentStyle.copyWith(bg: color);
          i += 2;
        } else if (mode == 2 && i + 4 < params.length) {
          final color = Color.fromARGB(
            255,
            params[i + 2].clamp(0, 255),
            params[i + 3].clamp(0, 255),
            params[i + 4].clamp(0, 255),
          );
          _currentStyle = isFg
              ? _currentStyle.copyWith(fg: color)
              : _currentStyle.copyWith(bg: color);
          i += 4;
        }
      }
      i++;
    }
  }

  String get text {
    final buf = StringBuffer();
    for (var r = 0; r < _lines.length; r++) {
      if (r > 0) buf.write('\n');
      for (final cell in _lines[r]) {
        buf.write(cell.ch);
      }
    }
    return buf.toString();
  }

  /// Builds a styled `TextSpan` preserving ANSI foreground/background colors,
  /// bold, dim, italic, underline, inverse (e.g. search cursor), and optionally
  /// highlights the active cursor cell when `showCursor` is true.
  TextSpan toTextSpan({
    required TextStyle baseStyle,
    Color defaultFg = const Color(0xFFF1F5F9),
    Color defaultBg = const Color(0xFF070A10),
    bool showCursor = false,
  }) {
    final children = <TextSpan>[];
    for (var r = 0; r < _lines.length; r++) {
      if (r > 0) {
        children.add(const TextSpan(text: '\n'));
      }
      final line = _lines[r];
      final cursorHere = showCursor && _cursorVisible && r == _cursorRow;

      if (line.isEmpty) {
        if (cursorHere && _cursorCol == 0) {
          children.add(TextSpan(
            text: ' ',
            style: baseStyle.copyWith(
              color: defaultBg,
              backgroundColor: defaultFg,
            ),
          ));
        }
        continue;
      }

      var idx = 0;
      while (idx < line.length) {
        final first = line[idx];
        final isCursorCell = cursorHere && idx == _cursorCol;
        if (isCursorCell) {
          children.add(TextSpan(
            text: first.ch,
            style: _resolveTextStyle(
              first.style,
              baseStyle,
              defaultFg,
              defaultBg,
              forceInverse: true,
            ),
          ));
          idx++;
          continue;
        }

        final st = first.style;
        final run = StringBuffer(first.ch);
        idx++;
        while (idx < line.length &&
            !(cursorHere && idx == _cursorCol) &&
            line[idx].style == st) {
          run.write(line[idx].ch);
          idx++;
        }
        children.add(TextSpan(
          text: run.toString(),
          style: _resolveTextStyle(st, baseStyle, defaultFg, defaultBg),
        ));
      }

      if (cursorHere && _cursorCol >= line.length) {
        final padCount = _cursorCol - line.length;
        if (padCount > 0) {
          children.add(TextSpan(text: ' ' * padCount));
        }
        children.add(TextSpan(
          text: ' ',
          style: baseStyle.copyWith(
            color: defaultBg,
            backgroundColor: defaultFg,
          ),
        ));
      }
    }

    return TextSpan(style: baseStyle.copyWith(color: defaultFg), children: children);
  }

  TextStyle _resolveTextStyle(
    _TermStyle st,
    TextStyle baseStyle,
    Color defaultFg,
    Color defaultBg, {
    bool forceInverse = false,
  }) {
    var fg = st.fg ?? defaultFg;
    var bg = st.bg;

    if (st.dim) {
      fg = fg.withValues(alpha: 0.62);
    }

    if (st.inverse || forceInverse) {
      final origFg = fg;
      fg = bg ?? defaultBg;
      bg = origFg;
    }

    return baseStyle.copyWith(
      color: fg,
      backgroundColor: bg,
      fontWeight: st.bold ? FontWeight.w700 : baseStyle.fontWeight,
      fontStyle: st.italic ? FontStyle.italic : baseStyle.fontStyle,
      decoration: st.underline ? TextDecoration.underline : null,
    );
  }
}

const List<Color> _ansi16 = <Color>[
  Color(0xFF1E293B), // 0 black
  Color(0xFFEF4444), // 1 red
  Color(0xFF22C55E), // 2 green
  Color(0xFFF59E0B), // 3 yellow
  Color(0xFF3B82F6), // 4 blue
  Color(0xFFC084FC), // 5 magenta
  Color(0xFF2DD4BF), // 6 cyan
  Color(0xFFE2E8F0), // 7 white
  Color(0xFF64748B), // 8 bright black
  Color(0xFFF87171), // 9 bright red
  Color(0xFF4ADE80), // 10 bright green
  Color(0xFFFBBF24), // 11 bright yellow
  Color(0xFF60A5FA), // 12 bright blue
  Color(0xFFE879F9), // 13 bright magenta
  Color(0xFF67E8F9), // 14 bright cyan
  Color(0xFFFFFFFF), // 15 bright white
];

Color _ansi256Color(int index) {
  final idx = index.clamp(0, 255);
  if (idx < 16) return _ansi16[idx];
  if (idx < 232) {
    final n = idx - 16;
    const levels = <int>[0, 95, 135, 175, 215, 255];
    final r = levels[(n ~/ 36) % 6];
    final g = levels[(n ~/ 6) % 6];
    final b = levels[n % 6];
    return Color.fromARGB(255, r, g, b);
  }
  final gray = 8 + (idx - 232) * 10;
  return Color.fromARGB(255, gray, gray, gray);
}
