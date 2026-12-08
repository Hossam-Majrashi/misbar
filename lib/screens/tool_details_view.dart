import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/misbar_widgets.dart';
import 'pty_runner_dialog.dart';
import 'uninstall_dialog.dart';

class ToolDetailsView extends StatefulWidget {
  const ToolDetailsView({
    super.key,
    required this.client,
    required this.toolId,
    required this.onBack,
    required this.onEdit,
    required this.onDeleted,
  });

  final DaemonClient client;
  final int toolId;
  final VoidCallback onBack;
  final ValueChanged<ToolDetails> onEdit;
  final VoidCallback onDeleted;

  @override
  State<ToolDetailsView> createState() => _ToolDetailsViewState();
}

class _ToolDetailsViewState extends State<ToolDetailsView> {
  ToolDetails? _details;
  bool _loading = true;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = await widget.client.refreshSizes(widget.toolId);
      if (!mounted) return;
      setState(() {
        _details = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _message = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _addManualPathDialog() async {
    final p = MisbarPalette.of(context);
    final pathCtrl = TextEditingController();
    String? cat;
    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDState) => AlertDialog(
          backgroundColor: p.bgSurface,
          title: const Text('إضافة مسار يدوياً للتتبع'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: pathCtrl,
                    decoration: const InputDecoration(
                      hintText: '~/.config/mytool/settings.toml',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: cat,
                  decoration: const InputDecoration(labelText: 'التصنيف'),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('تلقائي')),
                    DropdownMenuItem(
                        value: 'binary', child: Text('ملفات تنفيذية')),
                    DropdownMenuItem(value: 'config', child: Text('إعدادات')),
                    DropdownMenuItem(value: 'data', child: Text('بيانات')),
                    DropdownMenuItem(value: 'cache', child: Text('كاش')),
                    DropdownMenuItem(
                        value: 'desktop', child: Text('ملفات .desktop')),
                    DropdownMenuItem(value: 'other', child: Text('أخرى')),
                  ],
                  onChanged: (v) => setDState(() => cat = v),
                ),
              ],
            ),
          ),
          actions: [
            MisbarButton(
              label: 'إلغاء',
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            MisbarButton(
              label: 'إضافة',
              primary: true,
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      ),
    );
    if (added == true && pathCtrl.text.trim().isNotEmpty) {
      await widget.client.addManualPath(
        widget.toolId,
        pathCtrl.text.trim(),
        category: cat,
      );
      await _load();
    }
  }

  Future<void> _launchInternalPty() async {
    try {
      final sid = await widget.client.runCliPty(widget.toolId);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => PtyRunnerDialog(
          client: widget.client,
          sessionId: sid,
          title: 'تشغيل CLI — ${_details!.tool.displayName}',
        ),
      );
    } catch (e) {
      setState(() => _message = e.toString());
    }
  }

  Future<void> _runUpdate() async {
    try {
      final sid = await widget.client.startUpdate(widget.toolId);
      if (!mounted) return;
      await showDialog<int?>(
        context: context,
        builder: (_) => PtyRunnerDialog(
          client: widget.client,
          sessionId: sid,
          title: 'تحديث ${_details!.tool.displayName}',
          showTrackedPaths: true,
        ),
      );
      await _load();
    } catch (e) {
      setState(() => _message = e.toString());
    }
  }

  Future<void> _openUninstall() async {
    try {
      final plan = await widget.client.getUninstallPlan(widget.toolId);
      if (!mounted) return;
      final deleted = await showDialog<bool>(
        context: context,
        builder: (_) => UninstallDialog(
          client: widget.client,
          plan: plan,
        ),
      );
      if (deleted == true) {
        widget.onDeleted();
      }
    } catch (e) {
      setState(() => _message = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    if (_loading && _details == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final d = _details;
    if (d == null) {
      return Center(
        child: Text(_message ?? 'تعذر تحميل التفاصيل'),
      );
    }
    final t = d.tool;

    final grouped = <String, List<TrackedPath>>{
      'binary': [],
      'desktop': [],
      'config': [],
      'data': [],
      'cache': [],
      'other': [],
    };
    for (final pathItem in d.paths) {
      (grouped[pathItem.category] ?? grouped['other']!).add(pathItem);
    }

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_message != null) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: p.infoBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _message!,
                style: TextStyle(fontSize: 12, color: p.textPrimary),
              ),
            ),
          ],
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    MisbarButton(
                      label: 'رجوع',
                      compact: true,
                      onPressed: widget.onBack,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      t.displayName,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    MisbarBadge(
                      label: 'الإصدار: ${t.installedVersion ?? "غير محدد"}',
                      bg: p.successBg,
                      fg: p.success,
                    ),
                    if (t.updateAvailable && t.latestVersion != null) ...[
                      const SizedBox(width: 8),
                      MisbarBadge(
                        label: 'تحديث متاح: ${t.latestVersion}',
                        bg: p.warningBg,
                        fg: p.warning,
                      ),
                    ],
                    const Spacer(),
                    Text(
                      '${d.paths.length} مسار · ${formatBytes(t.totalSizeBytes)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    MisbarButton(
                      label: 'تشغيل CLI (طرفية داخلية)',
                      primary: true,
                      compact: true,
                      onPressed:
                          t.cliCmd.effective != null ? _launchInternalPty : null,
                    ),
                    MisbarButton(
                      label: 'CLI خارجية',
                      compact: true,
                      onPressed: t.cliCmd.effective != null
                          ? () async {
                              try {
                                final term =
                                    await widget.client.runCliExternal(t.id);
                                setState(
                                    () => _message = 'تم التشغيل في $term');
                              } catch (e) {
                                setState(() => _message = e.toString());
                              }
                            }
                          : null,
                    ),
                    MisbarButton(
                      label: 'تشغيل GUI (.desktop)',
                      compact: true,
                      onPressed: t.guiCmd.effective != null
                          ? () async {
                              try {
                                await widget.client.runGui(t.id);
                              } catch (e) {
                                setState(() => _message = e.toString());
                              }
                            }
                          : null,
                    ),
                    MisbarButton(
                      label: 'فحص الإصدار',
                      compact: true,
                      onPressed: t.versionCmd.effective != null
                          ? () async {
                              try {
                                final v =
                                    await widget.client.checkVersion(t.id);
                                setState(() => _message =
                                    'الإصدار الفعلي: ${v ?? "غير مقروء"}');
                                await _load();
                              } catch (e) {
                                setState(() => _message = e.toString());
                              }
                            }
                          : null,
                    ),
                    MisbarButton(
                      label: 'تحديث الآن',
                      warning: true,
                      compact: true,
                      onPressed: _runUpdate,
                    ),
                    MisbarButton(
                      label: 'تعديل',
                      compact: true,
                      onPressed: () => widget.onEdit(d),
                    ),
                    MisbarButton(
                      label: 'حذف كامل',
                      danger: true,
                      compact: true,
                      onPressed: _openUninstall,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: ListView(
              children: [
                _buildCategoryGroup(p, 'الملفات التنفيذية',
                    grouped['binary']!, p.accent),
                _buildCategoryGroup(
                    p, 'ملفات .desktop', grouped['desktop']!, p.info),
                _buildCategoryGroup(
                    p, 'الإعدادات', grouped['config']!, p.textPrimary),
                _buildCategoryGroup(
                    p, 'البيانات', grouped['data']!, p.textSecondary),
                _buildCategoryGroup(
                    p, 'الكاش', grouped['cache']!, p.textMuted),
                _buildCategoryGroup(
                    p, 'مسارات أخرى', grouped['other']!, p.textMuted),
                _buildShellSection(p, d.shellModifications),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              MisbarButton(
                label: '+ إضافة مسار يدوياً',
                onPressed: _addManualPathDialog,
              ),
              const SizedBox(width: 10),
              MisbarButton(
                label: 'تحديث الأحجام',
                onPressed: _load,
              ),
              const Spacer(),
              Text(
                'إزالة مسار من التتبع لا تحذفه من القرص.',
                style: TextStyle(fontSize: 12, color: p.textMuted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryGroup(
    MisbarPalette pal,
    String title,
    List<TrackedPath> paths,
    Color titleColor,
  ) {
    if (paths.isEmpty) return const SizedBox.shrink();
    final total = paths.fold<int>(0, (a, b) => a + b.sizeBytes);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pal.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$title (${paths.length}) · ${formatBytes(total)}',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: titleColor,
            ),
          ),
          const SizedBox(height: 10),
          for (final item in paths)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: pal.bgElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: pal.borderSubtle),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        item.path,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: pal.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (item.source == 'manual')
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: MisbarBadge(
                        label: 'يدوي',
                        bg: pal.infoBg,
                        fg: pal.info,
                      ),
                    ),
                  if (item.requiresRoot)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: MisbarBadge(
                        label: 'root',
                        bg: pal.warningBg,
                        fg: pal.warning,
                      ),
                    ),
                  Text(
                    formatBytes(item.sizeBytes),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: pal.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  MisbarButton(
                    label: 'إزالة من التتبع',
                    compact: true,
                    onPressed: () async {
                      await widget.client.untrackPath(widget.toolId, item.id);
                      await _load();
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildShellSection(MisbarPalette pal, List<ShellModification> mods) {
    if (mods.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pal.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'تعديلات ملفات Shell (${mods.length})',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: pal.warning,
            ),
          ),
          const SizedBox(height: 10),
          for (final m in mods)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: pal.bgTerminal,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: pal.borderSubtle),
              ),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.shellFile,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFF1F5F9),
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final line in m.addedLines)
                      Text(
                        '+ $line',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          color: pal.success,
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
