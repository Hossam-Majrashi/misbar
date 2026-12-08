import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/interactive_pty_terminal.dart';
import '../widgets/misbar_widgets.dart';
import '../widgets/terminal_buffer.dart';

class InstallWizardView extends StatefulWidget {
  const InstallWizardView({
    super.key,
    required this.client,
    required this.onCompletedTool,
    required this.onCancel,
    this.initialCommand,
    this.pendingToolId,
  });

  final DaemonClient client;
  final ValueChanged<int?> onCompletedTool;
  final VoidCallback onCancel;
  final String? initialCommand;
  final int? pendingToolId;

  @override
  State<InstallWizardView> createState() => _InstallWizardViewState();
}

class _InstallWizardViewState extends State<InstallWizardView> {
  final _cmdCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  int _step = 1; // 1 = enter cmd, 2 = preview script, 3 = live PTY + tracker
  bool _loading = false;
  bool _polling = false;
  String? _error;

  ScriptPreview? _preview;
  String? _sessionId;
  Timer? _pollTimer;
  final TerminalBuffer _ptyOutput = TerminalBuffer();
  bool _ptyRunning = false;
  bool _cancelled = false;
  int _cleanedCount = 0;
  int? _exitCode;
  int? _createdToolId;
  List<DiscoveredArtifact> _discovered = [];

  @override
  void initState() {
    super.initState();
    if (widget.initialCommand != null && widget.initialCommand!.isNotEmpty) {
      _cmdCtrl.text = widget.initialCommand!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fetchPreview();
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _cmdCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchPreview() async {
    final cmd = _cmdCtrl.text;
    if (cmd.trim().isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prev = await widget.client.previewInstall(cmd);
      if (!mounted) return;
      setState(() {
        _preview = prev;
        _step = 2;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _confirmAndRun() async {
    final prev = _preview;
    if (prev == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _ptyOutput.clear();
      _discovered = [];
      _exitCode = null;
      _createdToolId = null;
      _cancelled = false;
      _cleanedCount = 0;
    });
    try {
      final sid = await widget.client
          .startInstall(prev, pendingToolId: widget.pendingToolId);
      if (!mounted) return;
      setState(() {
        _sessionId = sid;
        _step = 3;
        _ptyRunning = true;
        _loading = false;
      });
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(milliseconds: 75),
        (_) => _pollPty(),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _pollPty() async {
    final sid = _sessionId;
    if (sid == null || _polling) return;
    _polling = true;
    try {
      final snap = await widget.client.ptyPoll(sid);
      if (!mounted) return;
      final hasNewOutput = snap.outputChunks.isNotEmpty;
      setState(() {
        for (final c in snap.outputChunks) {
          _ptyOutput.write(c);
        }
        _ptyRunning = snap.running;
        _cancelled = snap.cancelled;
        _cleanedCount = snap.cleanedPathsCount;
        _exitCode = snap.exitCode;
        _createdToolId = snap.toolId;
        if (snap.discoveredPaths.isNotEmpty || snap.cancelled) {
          _discovered = snap.discoveredPaths;
        }
        if (snap.error != null) {
          _error = snap.error;
        } else if (!snap.running &&
            !snap.cancelled &&
            snap.exitCode != null &&
            snap.exitCode != 0 &&
            _error == null) {
          _error =
              'فشل التثبيت (رمز الخروج ${snap.exitCode}) — لم تُسجَّل الأداة في قاعدة البيانات. راجع مخرجات الطرفية أدناه.';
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
        _pollTimer?.cancel();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _ptyRunning = false;
      });
      _pollTimer?.cancel();
    } finally {
      _polling = false;
    }
  }

  void _triggerFastPoll() {
    Future<void>.delayed(const Duration(milliseconds: 25), () {
      if (mounted && _ptyRunning) _pollPty();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildStepper(p),
          const SizedBox(height: 16),
          if (_error != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.dangerBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.danger),
              ),
              child: SelectableText(
                _error!,
                style: TextStyle(color: p.danger, fontSize: 12),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: _step == 1
                ? _buildStep1Input(p)
                : _step == 2
                    ? _buildStep2Preview(p)
                    : _buildStep3Pty(p),
          ),
        ],
      ),
    );
  }

  Widget _buildStepper(MisbarPalette p) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        children: [
          Text(
            'تثبيت أداة جديدة',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const Spacer(),
          _StepChip(label: '1. لصق الأمر', active: _step == 1, done: _step > 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text('←', style: TextStyle(color: p.textMuted)),
          ),
          _StepChip(
              label: '2. المعاينة والتأكيد', active: _step == 2, done: _step > 2),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text('←', style: TextStyle(color: p.textMuted)),
          ),
          _StepChip(
              label: '3. الطرفية والرصد (PTY)',
              active: _step == 3,
              done: _step == 3 && !_ptyRunning && _exitCode == 0),
        ],
      ),
    );
  }

  Widget _buildStep1Input(MisbarPalette p) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ألصق أمر التثبيت كما هو — يدعم curl | sh و npm install -g و npx (يُحفظ حرفياً في SQLite):',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: _cmdCtrl,
              maxLines: 3,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13.5,
                color: p.accent,
              ),
              decoration: const InputDecoration(
                hintText:
                    'curl -LsSf https://llama.app/install.sh | sh   OR   npm install -g <pkg>',
              ),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              MisbarBadge(label: 'curl ... | sh', bg: p.accentBg, fg: p.accent),
              MisbarBadge(label: 'npm install -g', bg: p.infoBg, fg: p.info),
              MisbarBadge(label: 'npx <pkg>', bg: p.infoBg, fg: p.info),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'سيجلب «مسبار» السكربت أو بيانات حزمة npm أولاً ويعرضها لمراجعتك وتأكيدك، ثم يشغّلها في طرفية تفاعلية (PTY) مع رصد المسارات عبر Snapshot + inotify.',
            style: TextStyle(fontSize: 12.5, color: p.textSecondary),
          ),
          const Spacer(),
          Row(
            children: [
              MisbarButton(
                label: _loading ? 'جاري الجلب والمعاينة...' : 'جلب ومعاينة',
                primary: true,
                onPressed: _loading ? null : _fetchPreview,
              ),
              const SizedBox(width: 10),
              MisbarButton(label: 'إلغاء', onPressed: widget.onCancel),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep2Preview(MisbarPalette p) {
    final prev = _preview!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.bgSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.borderSubtle),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              MisbarBadge(
                label: 'النوع: ${prev.packageKind}',
                bg: p.infoBg,
                fg: p.info,
              ),
              MisbarBadge(
                label: prev.usesSudo
                    ? 'يحتوي sudo (يتطلب إدخال كلمة السر يدوياً في PTY)'
                    : 'لا يظهر استخدام sudo',
                bg: prev.usesSudo ? p.warningBg : p.successBg,
                fg: prev.usesSudo ? p.warning : p.success,
              ),
              if (prev.touchesShellRc.isNotEmpty)
                MisbarBadge(
                  label: 'يذكر ملفات Shell: ${prev.touchesShellRc.join(", ")}',
                  bg: p.infoBg,
                  fg: p.info,
                ),
              if (prev.previewable &&
                  !prev.previewIsMetadataOnly &&
                  prev.scriptSha256 != null)
                MisbarBadge(
                  label:
                      'حماية TOCTOU: SHA256 ${prev.scriptSha256!.substring(0, 12)}...',
                  bg: p.successBg,
                  fg: p.success,
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (prev.warning != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.warningBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.warning),
            ),
            child: Text(
              prev.warning!,
              style: TextStyle(color: p.warning, fontSize: 12.5),
            ),
          ),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: p.bgTerminal,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.borderStrong),
            ),
            padding: const EdgeInsets.all(14),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: SingleChildScrollView(
                child: SelectableText(
                  prev.scriptContent ?? prev.rawInstallCmd,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.55,
                    color: Color(0xFFF1F5F9),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            MisbarButton(
              label: _loading
                  ? 'جاري التشغيل...'
                  : 'تأكيد وتشغيل في الطرفية (PTY)',
              primary: true,
              onPressed: _loading ? null : _confirmAndRun,
            ),
            const SizedBox(width: 10),
            MisbarButton(
              label: 'رجوع',
              onPressed: () => setState(() => _step = 1),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStep3Pty(MisbarPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_cancelled && !_ptyRunning) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.warningBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.warning),
            ),
            child: Text(
              'تم إيقاف التثبيت وحذف $_cleanedCount عنصر/ملف جزئي تم إنشاؤه أثناء هذه الجلسة تلقائياً.',
              style: TextStyle(
                color: p.warning,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
        Expanded(
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: InteractivePtyTerminal(
                  client: widget.client,
                  sessionId: _sessionId ?? '',
                  buffer: _ptyOutput,
                  scrollController: _scrollCtrl,
                  running: _ptyRunning,
                  onAfterInput: _triggerFastPoll,
                  headerLeading: MisbarBadge(
                    label: _ptyRunning
                        ? 'PTY تفاعلي · يعمل'
                        : (_cancelled
                            ? 'أُوقف ونُظّفت الملفات'
                            : 'انتهى (Exit ${_exitCode ?? "?"})'),
                    bg: _ptyRunning
                        ? p.accentBg
                        : (_cancelled
                            ? p.warningBg
                            : (_exitCode == 0 ? p.successBg : p.dangerBg)),
                    fg: _ptyRunning
                        ? p.accent
                        : (_cancelled
                            ? p.warning
                            : (_exitCode == 0 ? p.success : p.danger)),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: Container(
                  decoration: BoxDecoration(
                    color: p.bgSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'الرصد المباشر (${_discovered.length} مساراً)',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: ListView.builder(
                          itemCount: _discovered.length,
                          itemBuilder: (_, idx) {
                            final d = _discovered[idx];
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: p.bgElevated,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: p.borderSubtle),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      MisbarBadge(
                                        label: d.category,
                                        bg: p.accentBg,
                                        fg: p.accent,
                                      ),
                                      const Spacer(),
                                      Text(
                                        formatBytes(d.sizeBytes),
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                          color: p.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Directionality(
                                    textDirection: TextDirection.ltr,
                                    child: Text(
                                      d.path,
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 11,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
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
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            MisbarButton(
              label: _createdToolId != null
                  ? 'فتح تفاصيل الأداة'
                  : 'العودة للرئيسية',
              primary: !_ptyRunning,
              onPressed: _ptyRunning
                  ? null
                  : () => widget.onCompletedTool(_createdToolId),
            ),
            const SizedBox(width: 10),
            if (_ptyRunning && _sessionId != null)
              MisbarButton(
                label: 'إيقاف وحذف الملفات الجزئية',
                danger: true,
                onPressed: () => widget.client.ptyStop(_sessionId!),
              ),
          ],
        ),
      ],
    );
  }
}

class _StepChip extends StatelessWidget {
  const _StepChip({
    required this.label,
    required this.active,
    required this.done,
  });

  final String label;
  final bool active;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return MisbarBadge(
      label: label,
      bg: active
          ? p.accentBg
          : (done ? p.successBg : p.bgElevated),
      fg: active
          ? p.accent
          : (done ? p.success : p.textMuted),
      border: active ? p.accent : p.borderSubtle,
    );
  }
}
