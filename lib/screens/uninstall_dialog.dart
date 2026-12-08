import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/misbar_widgets.dart';

class UninstallDialog extends StatefulWidget {
  const UninstallDialog({
    super.key,
    required this.client,
    required this.plan,
  });

  final DaemonClient client;
  final UninstallPlan plan;

  @override
  State<UninstallDialog> createState() => _UninstallDialogState();
}

class _UninstallDialogState extends State<UninstallDialog> {
  late bool _runToolUninstaller;
  late Set<int> _selectedIds;
  bool _approveRoot = false;
  bool _running = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _runToolUninstaller = widget.plan.toolUninstallCmd != null;
    _selectedIds = widget.plan.items
        .where((i) => i.willDelete)
        .map((i) => i.pathId)
        .toSet();
  }

  Future<void> _execute() async {
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      await widget.client.executeUninstall(
        toolId: widget.plan.toolId,
        runToolUninstaller: _runToolUninstaller,
        selectedPathIds: _selectedIds.toList(),
        approveRootPrompt: _approveRoot,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = MisbarPalette.of(context);
    final p = widget.plan;
    return Dialog(
      backgroundColor: pal.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.borderStrong),
      ),
      child: SizedBox(
        width: 740,
        height: 640,
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'الحذف الكامل الآمن — ${p.toolName}',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  MisbarBadge(
                    label: 'مراجعة قبل الحذف',
                    bg: pal.dangerBg,
                    fg: pal.danger,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (p.toolUninstallCmd != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: pal.bgElevated,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: CheckboxListTile(
                    value: _runToolUninstaller,
                    onChanged: (v) =>
                        setState(() => _runToolUninstaller = v ?? false),
                    title: const Text(
                      '1. تشغيل أمر الحذف الخاص بالأداة أولاً',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    subtitle: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        p.toolUninstallCmd!,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          color: pal.accent,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                'المسارات المسجّلة (${p.items.length}) — لن يُحذف أي مسار غير مسجّل أو مجلد يحوي ملفات غير مسجّلة:',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: pal.bgElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: pal.borderSubtle),
                  ),
                  child: ListView.builder(
                    itemCount: p.items.length,
                    itemBuilder: (_, idx) {
                      final item = p.items[idx];
                      final checked = _selectedIds.contains(item.pathId);
                      return CheckboxListTile(
                        value: item.willDelete ? checked : false,
                        onChanged: item.willDelete
                            ? (v) {
                                setState(() {
                                  if (v == true) {
                                    _selectedIds.add(item.pathId);
                                  } else {
                                    _selectedIds.remove(item.pathId);
                                  }
                                });
                              }
                            : null,
                        title: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            item.path,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11.5,
                              color: item.willDelete
                                  ? pal.textPrimary
                                  : pal.textMuted,
                            ),
                          ),
                        ),
                        subtitle: item.skipReason != null
                            ? Text(
                                item.skipReason!,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: pal.warning,
                                ),
                              )
                            : Text(
                                '${item.entryKind} · ${formatBytes(item.sizeBytes)}${item.requiresRoot ? " · root" : ""}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: pal.textSecondary,
                                ),
                              ),
                      );
                    },
                  ),
                ),
              ),
              if (p.shellModifications.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: pal.bgTerminal,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: pal.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'التراجع الجراحي عن تعديلات ملفات Shell (إزالة الأسطر المضافة فقط):',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: pal.success,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final sm in p.shellModifications)
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            '${sm.shellFile}: - ${sm.addedLines.join(" | ")}',
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: pal.danger,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (p.requiresRootConfirmation) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  value: _approveRoot,
                  onChanged: (v) => setState(() => _approveRoot = v ?? false),
                  title: Text(
                    'الموافقة على طلب صلاحيات root تفاعلياً (pkexec) للمسارات المحمية',
                    style: TextStyle(fontSize: 12, color: pal.warning),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(
                  _error!,
                  style: TextStyle(color: pal.danger, fontSize: 12),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  MisbarButton(
                    label: 'إلغاء',
                    onPressed:
                        _running ? null : () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: 10),
                  MisbarButton(
                    label: _running ? 'جاري الحذف...' : 'تنفيذ الحذف النهائي',
                    danger: true,
                    onPressed: _running ? null : _execute,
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
