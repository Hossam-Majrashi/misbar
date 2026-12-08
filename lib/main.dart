import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'models/misbar_models.dart';
import 'screens/dashboard_view.dart';
import 'screens/edit_tool_view.dart';
import 'screens/install_wizard_view.dart';
import 'screens/pty_runner_dialog.dart';
import 'screens/settings_view.dart';
import 'screens/tool_details_view.dart';
import 'services/daemon_client.dart';
import 'theme/misbar_theme.dart';
import 'widgets/misbar_widgets.dart';

void main() {
  runApp(MisbarApp());
}

class MisbarApp extends StatefulWidget {
  MisbarApp({super.key, DaemonClient? client, this.autoConnect = true})
      : client = client ?? DaemonClient();

  final DaemonClient client;
  final bool autoConnect;

  @override
  State<MisbarApp> createState() => _MisbarAppState();
}

class _MisbarAppState extends State<MisbarApp> {
  MisbarThemeMode _themeMode = MisbarThemeMode.dark;

  @override
  void initState() {
    super.initState();
    if (widget.autoConnect) {
      _loadThemePref();
    }
  }

  File _themePrefFile() {
    final home = Platform.environment['HOME'] ?? '/tmp';
    return File('$home/.local/share/misbar/ui_theme.txt');
  }

  Future<void> _loadThemePref() async {
    try {
      final f = _themePrefFile();
      if (await f.exists()) {
        final raw = (await f.readAsString()).trim();
        if (raw == 'soft_day' && mounted) {
          setState(() => _themeMode = MisbarThemeMode.softDay);
        }
      }
    } catch (_) {}
  }

  Future<void> _setThemeMode(MisbarThemeMode mode) async {
    setState(() => _themeMode = mode);
    if (!widget.autoConnect) return;
    try {
      final f = _themePrefFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(mode == MisbarThemeMode.softDay ? 'soft_day' : 'dark');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final palette = _themeMode == MisbarThemeMode.dark
        ? MisbarPalette.dark
        : MisbarPalette.softDay;

    return MisbarThemeScope(
      palette: palette,
      child: MaterialApp(
        title: 'مسبار · Misbar',
        debugShowCheckedModeBanner: false,
        theme: buildMisbarTheme(palette),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: MisbarShell(
            client: widget.client,
            autoConnect: widget.autoConnect,
            themeMode: _themeMode,
            onChangeTheme: _setThemeMode,
          ),
        ),
      ),
    );
  }
}

enum _PageMode { dashboard, install, details, edit, settings }

class MisbarShell extends StatefulWidget {
  const MisbarShell({
    super.key,
    required this.client,
    required this.autoConnect,
    required this.themeMode,
    required this.onChangeTheme,
  });

  final DaemonClient client;
  final bool autoConnect;
  final MisbarThemeMode themeMode;
  final ValueChanged<MisbarThemeMode> onChangeTheme;

  @override
  State<MisbarShell> createState() => _MisbarShellState();
}

class _MisbarShellState extends State<MisbarShell> {
  _PageMode _mode = _PageMode.dashboard;
  List<ToolRecord> _tools = [];
  DaemonStatus? _status;
  int? _selectedToolId;
  ToolDetails? _editingDetails;
  ToolRecord? _pendingInstallTool;
  bool _loading = false;
  bool _checkingUpdates = false;
  String? _bannerError;

  @override
  void initState() {
    super.initState();
    if (widget.autoConnect) {
      _bootstrap();
    }
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _bannerError = null;
    });
    try {
      await widget.client.ensureDaemonStarted();
      await _refreshAll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bannerError = 'تعذر الاتصال بمحرك Rust (misbar-daemon): $e';
        _loading = false;
      });
    }
  }

  Future<void> _refreshAll() async {
    setState(() => _loading = true);
    try {
      final status = await widget.client.getStatus();
      final tools = await widget.client.listTools();
      if (!mounted) return;
      setState(() {
        _status = status;
        _tools = tools;
        _loading = false;
        _bannerError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bannerError = e.toString();
        _loading = false;
      });
    }
  }

  String _formatUpdateCheckMessage(Map<String, dynamic> report) {
    final checkedTools = (report['checked_tools'] as num? ?? 0).toInt();
    final updatesFound = (report['updates_found'] as List<dynamic>? ?? const []);
    final errors = (report['errors'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();

    String shortErrors(List<String> errs) {
      if (errs.length <= 2) return errs.join('؛ ');
      return '${errs.take(2).join('؛ ')} (+${errs.length - 2} أخرى)';
    }

    final lines = <String>[];
    if (updatesFound.isNotEmpty) {
      lines.add('يوجد ${updatesFound.length} تحديث متوفر');
      final updatesList = updatesFound.map((item) {
        final m = item as Map<String, dynamic>;
        final name = (m['tool_name'] ?? '').toString();
        final curr = (m['installed_version'] ?? '؟').toString();
        final latest = (m['latest_version'] ?? '').toString();
        return '$name ($curr ← $latest)';
      }).join('، ');
      if (updatesList.isNotEmpty) {
        lines.add(updatesList);
      }
      if (errors.isNotEmpty) {
        lines.add('تعذّر فحص ${errors.length} أداة: ${shortErrors(errors)}');
      }
    } else if (errors.isNotEmpty) {
      lines.add('تعذّر فحص ${errors.length} أداة');
      lines.add(shortErrors(errors));
    } else {
      lines.add('جميع الأدوات محدّثة ($checkedTools أداة)');
    }

    return lines.join('\n');
  }

  Future<void> _checkAllUpdates() async {
    if (_checkingUpdates) return;
    setState(() => _checkingUpdates = true);
    try {
      final report = await widget.client.checkAllUpdates();
      await _refreshAll();
      if (!mounted) return;
      final message = _formatUpdateCheckMessage(report);
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 6),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = 'تعذّر فحص 1 أداة\n$e';
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(seconds: 6),
        ),
      );
      setState(() {
        _bannerError = e.toString();
        _loading = false;
      });
    } finally {
      if (mounted) {
        setState(() => _checkingUpdates = false);
      }
    }
  }

  Future<void> _launchTool(ToolRecord tool) async {
    try {
      if (tool.cliCmd.effective != null) {
        final sid = await widget.client.runCliPty(tool.id);
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => PtyRunnerDialog(
            client: widget.client,
            sessionId: sid,
            title: 'تشغيل ${tool.displayName}',
          ),
        );
      } else if (tool.guiCmd.effective != null) {
        await widget.client.runGui(tool.id);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _bannerError = e.toString());
    }
  }

  Future<void> _updateTool(ToolRecord tool) async {
    try {
      final sid = await widget.client.startUpdate(tool.id);
      if (!mounted) return;
      await showDialog<int?>(
        context: context,
        builder: (_) => PtyRunnerDialog(
          client: widget.client,
          sessionId: sid,
          title: 'تحديث ${tool.displayName}',
          showTrackedPaths: true,
        ),
      );
      await _refreshAll();
    } catch (e) {
      if (!mounted) return;
      setState(() => _bannerError = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final updatesCount = _tools.where((t) => t.updateAvailable).length;

    return Scaffold(
      body: Column(
        children: [
          _buildTopBar(p),
          if (_bannerError != null)
            Container(
              width: double.infinity,
              color: p.dangerBg,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _bannerError!,
                      style: TextStyle(color: p.danger, fontSize: 12),
                    ),
                  ),
                  MisbarButton(
                    label: 'إعادة المحاولة',
                    compact: true,
                    onPressed: _bootstrap,
                  ),
                ],
              ),
            ),
          Expanded(
            child: Row(
              children: [
                _buildSidebar(p, updatesCount),
                Expanded(child: _buildBody()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopBar(MisbarPalette p) {
    final daemonOk = _status?.running ?? false;
    final trayOk = _status?.trayActive ?? false;
    final isSettings = _mode == _PageMode.settings;

    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: p.bgSurface,
        border: Border(
          bottom: BorderSide(color: p.borderSubtle),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    'مسبار — مدير أدوات curl',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    'Linux · Flutter UI + Rust Engine',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: p.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          IconButton(
            tooltip: 'تبديل الوضع الليلي / النهاري الهادئ',
            icon: Icon(
              widget.themeMode == MisbarThemeMode.dark
                  ? Icons.wb_sunny_outlined
                  : Icons.dark_mode_outlined,
              color: p.textPrimary,
              size: 20,
            ),
            onPressed: () => widget.onChangeTheme(
              widget.themeMode == MisbarThemeMode.dark
                  ? MisbarThemeMode.softDay
                  : MisbarThemeMode.dark,
            ),
          ),
          IconButton(
            tooltip: 'الإعدادات والمطور',
            icon: Icon(
              Icons.settings,
              color: isSettings ? p.accent : p.textPrimary,
              size: 20,
            ),
            onPressed: () => setState(() => _mode = _PageMode.settings),
          ),
          const SizedBox(width: 8),
          MisbarBadge(
            label: daemonOk
                ? 'Rust Daemon متصل${trayOk ? " · Tray نشط" : ""}'
                : 'Rust Daemon غير متصل',
            bg: daemonOk ? p.successBg : p.warningBg,
            fg: daemonOk ? p.success : p.warning,
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar(MisbarPalette p, int updatesCount) {
    return Container(
      width: 244,
      decoration: BoxDecoration(
        color: p.bgSurface,
        border: Border(
          left: BorderSide(color: p.borderSubtle),
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.bgElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: p.accentBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.accent),
                  ),
                  child: Image.asset(
                    'assets/icons/misbar_256.png',
                    width: 24,
                    height: 24,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'مسبار · Misbar',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                          color: p.textPrimary,
                        ),
                      ),
                      Text(
                        '$kMisbarAppVersion · Rust + Flutter',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 10,
                          color: p.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _NavItem(
            label: 'الأدوات المثبّتة (${_tools.length})',
            icon: Icons.apps,
            active: _mode == _PageMode.dashboard ||
                _mode == _PageMode.details ||
                _mode == _PageMode.edit,
            onTap: () {
              setState(() => _mode = _PageMode.dashboard);
              if (widget.autoConnect) _refreshAll();
            },
          ),
          const SizedBox(height: 6),
          _NavItem(
            label: 'تثبيت جديد (curl · npm · npx)',
            icon: Icons.add_circle_outline,
            active: _mode == _PageMode.install,
            onTap: () => setState(() => _mode = _PageMode.install),
          ),
          const SizedBox(height: 6),
          _NavItem(
            label: _checkingUpdates
                ? 'جارٍ فحص التحديثات...'
                : 'فحص التحديثات ($updatesCount)',
            icon: Icons.system_update_alt,
            active: false,
            loading: _checkingUpdates,
            enabled: widget.autoConnect && !_checkingUpdates,
            onTap: _checkAllUpdates,
          ),
          const SizedBox(height: 6),
          _NavItem(
            label: 'الإعدادات والمطور ($kMisbarAppVersion)',
            icon: Icons.settings_outlined,
            active: _mode == _PageMode.settings,
            onTap: () => setState(() => _mode = _PageMode.settings),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.bgElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'حالة المحرك الخلفي',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'الأدوات: ${_status?.toolsCount ?? _tools.length}',
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
                Text(
                  'Tray: ${(_status?.trayActive ?? false) ? "نشط" : "متوقف/غير مدعوم"}',
                  style: TextStyle(fontSize: 11.5, color: p.accent),
                ),
                const SizedBox(height: 6),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    widget.client.socketPath,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: p.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    switch (_mode) {
      case _PageMode.dashboard:
        return DashboardView(
          tools: _tools,
          loading: _loading,
          checkingUpdates: _checkingUpdates,
          onNewInstall: () => setState(() {
            _pendingInstallTool = null;
            _mode = _PageMode.install;
          }),
          onCheckAllUpdates: _checkAllUpdates,
          onOpenTool: (t) => setState(() {
            _selectedToolId = t.id;
            _mode = _PageMode.details;
          }),
          onLaunchTool: _launchTool,
          onUpdateTool: _updateTool,
          onInstallPending: (t) => setState(() {
            _pendingInstallTool = t;
            _mode = _PageMode.install;
          }),
        );
      case _PageMode.install:
        return InstallWizardView(
          key: ValueKey('install-${_pendingInstallTool?.id ?? 0}'),
          client: widget.client,
          initialCommand: _pendingInstallTool?.rawInstallCmd,
          pendingToolId: _pendingInstallTool?.id,
          onCompletedTool: (toolId) {
            setState(() {
              _pendingInstallTool = null;
              if (toolId != null) {
                _selectedToolId = toolId;
                _mode = _PageMode.details;
              } else {
                _mode = _PageMode.dashboard;
              }
            });
            _refreshAll();
          },
          onCancel: () => setState(() {
            _pendingInstallTool = null;
            _mode = _PageMode.dashboard;
          }),
        );
      case _PageMode.details:
        return ToolDetailsView(
          key: ValueKey('details-${_selectedToolId ?? 0}'),
          client: widget.client,
          toolId: _selectedToolId!,
          onBack: () {
            setState(() => _mode = _PageMode.dashboard);
            _refreshAll();
          },
          onEdit: (details) => setState(() {
            _editingDetails = details;
            _mode = _PageMode.edit;
          }),
          onDeleted: () {
            setState(() {
              _selectedToolId = null;
              _mode = _PageMode.dashboard;
            });
            _refreshAll();
          },
        );
      case _PageMode.edit:
        return EditToolView(
          client: widget.client,
          details: _editingDetails!,
          onSaved: () => setState(() => _mode = _PageMode.details),
          onCancel: () => setState(() => _mode = _PageMode.details),
        );
      case _PageMode.settings:
        return SettingsView(
          client: widget.client,
          themeMode: widget.themeMode,
          onChangeTheme: widget.onChangeTheme,
          onBackupImported: () {
            if (widget.autoConnect) _refreshAll();
            setState(() => _mode = _PageMode.dashboard);
          },
        );
    }
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.loading = false,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final bool loading;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final isInteractive = enabled && !loading;
    return InkWell(
      onTap: isInteractive ? onTap : null,
      borderRadius: BorderRadius.circular(8),
      child: Opacity(
        opacity: enabled ? 1.0 : 0.65,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: active ? p.accentBg : p.bgSurface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? p.accent : p.bgSurface,
            ),
          ),
          child: Row(
            children: [
              if (loading)
                SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.accent,
                  ),
                )
              else
                Icon(
                  icon,
                  size: 17,
                  color: active ? p.accent : p.textSecondary,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                    color: active ? p.accent : p.textSecondary,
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
