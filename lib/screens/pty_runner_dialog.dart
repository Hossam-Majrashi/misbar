import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/interactive_pty_terminal.dart';
import '../widgets/misbar_widgets.dart';
import '../widgets/terminal_buffer.dart';

class PtyRunnerDialog extends StatefulWidget {
  const PtyRunnerDialog({
    super.key,
    required this.client,
    required this.sessionId,
    required this.title,
    this.showTrackedPaths = false,
  });

  final DaemonClient client;
  final String sessionId;
  final String title;
  final bool showTrackedPaths;

  @override
  State<PtyRunnerDialog> createState() => _PtyRunnerDialogState();
}

class _PtyRunnerDialogState extends State<PtyRunnerDialog> {
  final _scrollCtrl = ScrollController();
  final TerminalBuffer _terminalBuffer = TerminalBuffer();

  Timer? _timer;
  bool _polling = false;
  bool _running = true;
  bool _cancelled = false;
  int _cleanedCount = 0;
  int? _exitCode;
  int? _toolId;
  String? _error;
  List<DiscoveredArtifact> _discovered = [];

  @override
  void initState() {
    super.initState();
    _poll();
    _timer = Timer.periodic(const Duration(milliseconds: 75), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final snap = await widget.client.ptyPoll(widget.sessionId);
      if (!mounted) return;
      final hasNewOutput = snap.outputChunks.isNotEmpty;
      setState(() {
        for (final chunk in snap.outputChunks) {
          _terminalBuffer.write(chunk);
        }
        _running = snap.running;
        _cancelled = snap.cancelled;
        _cleanedCount = snap.cleanedPathsCount;
        _exitCode = snap.exitCode;
        _toolId = snap.toolId;
        _error = snap.error;
        if (snap.discoveredPaths.isNotEmpty || snap.cancelled) {
          _discovered = snap.discoveredPaths;
        }
      });
      if (hasNewOutput && _scrollCtrl.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollCtrl.hasClients) {
            _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
          }
        });
      }
      if (!snap.running) {
        _timer?.cancel();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _running = false;
      });
      _timer?.cancel();
    } finally {
      _polling = false;
    }
  }

  void _triggerFastPoll() {
    Future<void>.delayed(const Duration(milliseconds: 25), () {
      if (mounted && _running) _poll();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return Dialog(
      backgroundColor: p.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.borderStrong),
      ),
      child: SizedBox(
        width: widget.showTrackedPaths ? 980 : 760,
        height: 580,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  MisbarBadge(
                    label: _running
                        ? 'PTY تفاعلي · نشط'
                        : (_cancelled
                            ? 'أُوقف ونُظّفت $_cleanedCount عناصر'
                            : 'انتهى (Exit: ${_exitCode ?? "?"})'),
                    bg: _running
                        ? p.accentBg
                        : (_cancelled
                            ? p.warningBg
                            : (_exitCode == 0 ? p.successBg : p.dangerBg)),
                    fg: _running
                        ? p.accent
                        : (_cancelled
                            ? p.warning
                            : (_exitCode == 0 ? p.success : p.danger)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: InteractivePtyTerminal(
                        client: widget.client,
                        sessionId: widget.sessionId,
                        buffer: _terminalBuffer,
                        scrollController: _scrollCtrl,
                        running: _running,
                        onAfterInput: _triggerFastPoll,
                      ),
                    ),
                    if (widget.showTrackedPaths) ...[
                      const SizedBox(width: 14),
                      Expanded(
                        flex: 2,
                        child: Container(
                          decoration: BoxDecoration(
                            color: p.bgElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: p.borderSubtle),
                          ),
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'المسارات المرصودة (${_discovered.length})',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Expanded(
                                child: ListView.builder(
                                  itemCount: _discovered.length,
                                  itemBuilder: (_, idx) {
                                    final item = _discovered[idx];
                                    return Container(
                                      margin: const EdgeInsets.only(bottom: 6),
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: p.bgSurface,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Directionality(
                                        textDirection: TextDirection.ltr,
                                        child: Text(
                                          '${item.category} · ${item.path}',
                                          style: TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 11,
                                            color: p.textSecondary,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: p.danger, fontSize: 12),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_running)
                    MisbarButton(
                      label: 'إيقاف العملية',
                      danger: true,
                      onPressed: () => widget.client.ptyStop(widget.sessionId),
                    ),
                  const SizedBox(width: 10),
                  MisbarButton(
                    label: 'إغلاق',
                    primary: !_running,
                    onPressed: () => Navigator.of(context).pop(_toolId),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
