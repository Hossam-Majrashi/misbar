import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../theme/misbar_theme.dart';
import '../widgets/misbar_widgets.dart';

class DashboardView extends StatefulWidget {
  const DashboardView({
    super.key,
    required this.tools,
    required this.loading,
    this.checkingUpdates = false,
    required this.onNewInstall,
    required this.onCheckAllUpdates,
    required this.onOpenTool,
    required this.onLaunchTool,
    required this.onUpdateTool,
    required this.onInstallPending,
  });

  final List<ToolRecord> tools;
  final bool loading;
  final bool checkingUpdates;
  final VoidCallback onNewInstall;
  final VoidCallback onCheckAllUpdates;
  final ValueChanged<ToolRecord> onOpenTool;
  final ValueChanged<ToolRecord> onLaunchTool;
  final ValueChanged<ToolRecord> onUpdateTool;
  final ValueChanged<ToolRecord> onInstallPending;

  @override
  State<DashboardView> createState() => _DashboardViewState();
}

class _DashboardViewState extends State<DashboardView> {
  String _query = '';
  String _filter = 'all';

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final filtered = widget.tools.where((t) {
      if (_filter == 'updates' && !t.updateAvailable) return false;
      if (_filter == 'cli' && t.cliCmd.effective == null) return false;
      if (_filter == 'gui' && t.guiCmd.effective == null) return false;
      if (_query.trim().isNotEmpty) {
        final q = _query.trim().toLowerCase();
        return t.displayName.toLowerCase().contains(q) ||
            t.rawInstallCmd.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    final updatesCount = widget.tools.where((t) => t.updateAvailable).length;
    final totalBytes =
        widget.tools.fold<int>(0, (acc, t) => acc + t.totalSizeBytes);

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final searchField = TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: 'ابحث بالاسم أو أمر التثبيت...',
                  prefixIcon: Icon(Icons.search, color: p.textMuted),
                  isDense: true,
                ),
              );
              final checkBtn = MisbarButton(
                label: widget.checkingUpdates ? 'جارٍ الفحص...' : 'فحص التحديثات',
                icon: Icons.refresh,
                loading: widget.checkingUpdates,
                onPressed: (widget.loading || widget.checkingUpdates)
                    ? null
                    : widget.onCheckAllUpdates,
              );
              final addBtn = MisbarButton(
                label: '+ تثبيت أداة جديدة',
                primary: true,
                onPressed: widget.onNewInstall,
              );
              if (constraints.maxWidth >= 680) {
                return Row(
                  children: [
                    Expanded(child: searchField),
                    const SizedBox(width: 12),
                    checkBtn,
                    const SizedBox(width: 10),
                    addBtn,
                  ],
                );
              }
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(width: constraints.maxWidth, child: searchField),
                  checkBtn,
                  addBtn,
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _FilterPill(
                label: 'الكل (${widget.tools.length})',
                selected: _filter == 'all',
                onTap: () => setState(() => _filter = 'all'),
              ),
              _FilterPill(
                label: 'تحديث متاح ($updatesCount)',
                selected: _filter == 'updates',
                onTap: () => setState(() => _filter = 'updates'),
              ),
              _FilterPill(
                label: 'CLI',
                selected: _filter == 'cli',
                onTap: () => setState(() => _filter = 'cli'),
              ),
              _FilterPill(
                label: 'GUI (.desktop)',
                selected: _filter == 'gui',
                onTap: () => setState(() => _filter = 'gui'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: p.bgSurface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.borderSubtle),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.terminal_rounded,
                              size: 40,
                              color: p.accent,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'لا توجد أدوات مسجّلة مطابقة بعد',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'أضف أمر تثبيت مثل curl -LsSf ... | sh أو npm install -g أو npx ليتم فحصه ورصد كل المسارات في SQLite.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: p.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 16),
                            MisbarButton(
                              label: 'تثبيت أداة جديدة',
                              primary: true,
                              onPressed: widget.onNewInstall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : GridView.builder(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 520,
                      mainAxisExtent: 268,
                      crossAxisSpacing: 16,
                      mainAxisSpacing: 16,
                    ),
                    itemCount: filtered.length,
                    itemBuilder: (_, idx) {
                      final tool = filtered[idx];
                      return _ToolCard(
                        tool: tool,
                        onDetails: () => widget.onOpenTool(tool),
                        onLaunch: () => widget.onLaunchTool(tool),
                        onUpdate: () => widget.onUpdateTool(tool),
                        onInstallPending: () => widget.onInstallPending(tool),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'يحفظ «مسبار» أمر التثبيت حرفياً دون تعديل، ولا يشغّل أي ملف غير مسجّل أو صلاحيات root بصمت.',
                  style: TextStyle(
                    fontSize: 12,
                    color: p.textSecondary,
                  ),
                ),
                MisbarBadge(
                  label: 'المساحة المسجّلة: ${formatBytes(totalBytes)}',
                  bg: p.bgElevated,
                  fg: p.textPrimary,
                  border: p.borderStrong,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: MisbarBadge(
        label: label,
        bg: selected ? p.accentBg : p.bgSurface,
        fg: selected ? p.accent : p.textSecondary,
        border: selected ? p.accent : p.borderSubtle,
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.tool,
    required this.onDetails,
    required this.onLaunch,
    required this.onUpdate,
    required this.onInstallPending,
  });

  final ToolRecord tool;
  final VoidCallback onDetails;
  final VoidCallback onLaunch;
  final VoidCallback onUpdate;
  final VoidCallback onInstallPending;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final isPending = tool.isPendingInstall;
    final kindLabel = tool.guiCmd.effective != null ? 'GUI' : 'CLI';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isPending ? p.info : p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.borderStrong),
                ),
                child: Text(
                  tool.displayName
                      .substring(0, tool.displayName.length >= 2 ? 2 : 1)
                      .toUpperCase(),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tool.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    Text(
                      isPending
                          ? 'مستورد من نسخة احتياطية'
                          : 'الإصدار: ${tool.installedVersion ?? "غير محدد"}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  MisbarBadge(
                    label: kindLabel,
                    bg: p.infoBg,
                    fg: p.info,
                  ),
                  const SizedBox(height: 4),
                  if (isPending)
                    MisbarBadge(
                      label: 'بانتظار التثبيت',
                      bg: p.infoBg,
                      fg: p.info,
                    )
                  else if (tool.updateAvailable && tool.latestVersion != null)
                    MisbarBadge(
                      label: 'تحديث ${tool.latestVersion}',
                      bg: p.warningBg,
                      fg: p.warning,
                    )
                  else
                    MisbarBadge(
                      label: 'محدّث',
                      bg: p.successBg,
                      fg: p.success,
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: p.bgTerminal,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                tool.rawInstallCmd,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: Color(0xFF94A3B8),
                ),
              ),
            ),
          ),
          const Spacer(),
          Text(
            isPending
                ? 'جاهز للتثبيت'
                : '${tool.trackedPathsCount} مسار · ${formatBytes(tool.totalSizeBytes)}',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: p.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (isPending)
                MisbarButton(
                  label: 'تثبيت الآن',
                  primary: true,
                  compact: true,
                  onPressed: onInstallPending,
                )
              else ...[
                if (tool.updateAvailable)
                  MisbarButton(
                    label: 'تحديث',
                    warning: true,
                    compact: true,
                    onPressed: onUpdate,
                  ),
                MisbarButton(
                  label: 'تشغيل',
                  primary: true,
                  compact: true,
                  onPressed: (tool.cliCmd.effective != null ||
                          tool.guiCmd.effective != null)
                      ? onLaunch
                      : null,
                ),
              ],
              MisbarButton(
                label: 'التفاصيل',
                compact: true,
                onPressed: onDetails,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
