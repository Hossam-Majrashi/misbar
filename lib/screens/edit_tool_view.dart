import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/misbar_models.dart';
import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/misbar_widgets.dart';

class EditToolView extends StatefulWidget {
  const EditToolView({
    super.key,
    required this.client,
    required this.details,
    required this.onSaved,
    required this.onCancel,
  });

  final DaemonClient client;
  final ToolDetails details;
  final VoidCallback onSaved;
  final VoidCallback onCancel;

  @override
  State<EditToolView> createState() => _EditToolViewState();
}

class _EditToolViewState extends State<EditToolView> {
  late ToolRecord _tool;

  late final TextEditingController _nameCtrl;
  late final TextEditingController _cliCtrl;
  late final TextEditingController _guiCtrl;
  late final TextEditingController _versionCtrl;
  late final TextEditingController _uninstallCtrl;
  late final TextEditingController _updateCtrl;
  late final TextEditingController _updateSourceCtrl;
  late final TextEditingController _rawInstallCtrl;

  bool _rawUnlocked = false;
  bool _saving = false;
  String? _error;
  CommandTestResult? _cliTestResult;
  CommandTestResult? _guiTestResult;
  CommandTestResult? _versionTestResult;

  @override
  void initState() {
    super.initState();
    _tool = widget.details.tool;
    _nameCtrl = TextEditingController(text: _tool.name.effective ?? '');
    _cliCtrl = TextEditingController(text: _tool.cliCmd.effective ?? '');
    _guiCtrl = TextEditingController(text: _tool.guiCmd.effective ?? '');
    _versionCtrl =
        TextEditingController(text: _tool.versionCmd.effective ?? '');
    _uninstallCtrl =
        TextEditingController(text: _tool.uninstallCmd.effective ?? '');
    _updateCtrl = TextEditingController(text: _tool.updateCmd.effective ?? '');
    _updateSourceCtrl =
        TextEditingController(text: _tool.updateSource.effective ?? '');
    _rawInstallCtrl = TextEditingController(text: _tool.rawInstallCmd);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _cliCtrl.dispose();
    _guiCtrl.dispose();
    _versionCtrl.dispose();
    _uninstallCtrl.dispose();
    _updateCtrl.dispose();
    _updateSourceCtrl.dispose();
    _rawInstallCtrl.dispose();
    super.dispose();
  }

  Future<void> _resetField(
    String fieldKey,
    TextEditingController ctrl,
    EditableField origField,
  ) async {
    try {
      final updated = await widget.client.resetField(_tool.id, fieldKey);
      if (!mounted) return;
      setState(() {
        _tool = updated;
        ctrl.text = origField.detected ?? '';
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _redetect() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final d = await widget.client.redetectTool(_tool.id);
      if (!mounted) return;
      setState(() {
        _tool = d.tool;
        _nameCtrl.text = _tool.name.effective ?? '';
        _cliCtrl.text = _tool.cliCmd.effective ?? '';
        _guiCtrl.text = _tool.guiCmd.effective ?? '';
        _versionCtrl.text = _tool.versionCmd.effective ?? '';
        _uninstallCtrl.text = _tool.uninstallCmd.effective ?? '';
        _updateCtrl.text = _tool.updateCmd.effective ?? '';
        _updateSourceCtrl.text = _tool.updateSource.effective ?? '';
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
    }
  }

  Future<void> _testCommand(
    String cmd,
    bool isCustom,
    void Function(CommandTestResult) onResult,
  ) async {
    if (cmd.trim().isEmpty) return;
    try {
      final res = await widget.client.testCommand(_tool.id, cmd, isCustom);
      if (!mounted) return;
      setState(() => onResult(res));
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      String? diffVal(TextEditingController c, EditableField f) {
        final v = c.text.trim();
        if (v == (f.detected ?? '').trim()) return null;
        return v;
      }

      final patch = <String, dynamic>{
        'name': diffVal(_nameCtrl, _tool.name),
        'cli_cmd': diffVal(_cliCtrl, _tool.cliCmd),
        'gui_cmd': diffVal(_guiCtrl, _tool.guiCmd),
        'version_cmd': diffVal(_versionCtrl, _tool.versionCmd),
        'uninstall_cmd': diffVal(_uninstallCtrl, _tool.uninstallCmd),
        'update_cmd': diffVal(_updateCtrl, _tool.updateCmd),
        'update_source': diffVal(_updateSourceCtrl, _tool.updateSource),
        if (_rawUnlocked && _rawInstallCtrl.text != _tool.rawInstallCmd)
          'raw_install_cmd': _rawInstallCtrl.text,
      };
      await widget.client.updateToolFields(_tool.id, patch);
      if (!mounted) return;
      widget.onSaved();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'تعديل خصائص الأداة: ${_tool.displayName}',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              MisbarButton(
                label: 'إعادة اكتشاف الخصائص',
                compact: true,
                icon: Icons.auto_fix_high,
                onPressed: _saving ? null : _redetect,
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_error != null) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: p.dangerBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _error!,
                style: TextStyle(color: p.danger, fontSize: 12),
              ),
            ),
          ],
          Expanded(
            child: ListView(
              children: [
                _buildRawInstallRow(p),
                _buildFieldRow(
                  p: p,
                  label: 'اسم الأداة',
                  ctrl: _nameCtrl,
                  field: _tool.name,
                  onReset: () => _resetField('name', _nameCtrl, _tool.name),
                ),
                _buildFieldRow(
                  p: p,
                  label: 'أمر التشغيل (CLI)',
                  ctrl: _cliCtrl,
                  field: _tool.cliCmd,
                  onReset: () =>
                      _resetField('cli_cmd', _cliCtrl, _tool.cliCmd),
                  onTest: () => _testCommand(
                    _cliCtrl.text,
                    _cliCtrl.text.trim() != (_tool.cliCmd.detected ?? '').trim(),
                    (r) => _cliTestResult = r,
                  ),
                  testResult: _cliTestResult,
                ),
                _buildFieldRow(
                  p: p,
                  label: 'أمر التشغيل (GUI)',
                  ctrl: _guiCtrl,
                  field: _tool.guiCmd,
                  onReset: () =>
                      _resetField('gui_cmd', _guiCtrl, _tool.guiCmd),
                  onTest: () => _testCommand(
                    _guiCtrl.text,
                    _guiCtrl.text.trim() != (_tool.guiCmd.detected ?? '').trim(),
                    (r) => _guiTestResult = r,
                  ),
                  testResult: _guiTestResult,
                ),
                _buildFieldRow(
                  p: p,
                  label: 'أمر معرفة الإصدار',
                  ctrl: _versionCtrl,
                  field: _tool.versionCmd,
                  onReset: () => _resetField(
                      'version_cmd', _versionCtrl, _tool.versionCmd),
                  onTest: () => _testCommand(
                    _versionCtrl.text,
                    _versionCtrl.text.trim() !=
                        (_tool.versionCmd.detected ?? '').trim(),
                    (r) => _versionTestResult = r,
                  ),
                  testResult: _versionTestResult,
                ),
                _buildFieldRow(
                  p: p,
                  label: 'أمر الحذف الخاص بالأداة',
                  ctrl: _uninstallCtrl,
                  field: _tool.uninstallCmd,
                  onReset: () => _resetField(
                      'uninstall_cmd', _uninstallCtrl, _tool.uninstallCmd),
                ),
                _buildFieldRow(
                  p: p,
                  label: 'أمر التحديث',
                  ctrl: _updateCtrl,
                  field: _tool.updateCmd,
                  hint: 'اتركه فارغاً لاستخدام أمر التثبيت المخزّن',
                  onReset: () =>
                      _resetField('update_cmd', _updateCtrl, _tool.updateCmd),
                ),
                _buildFieldRow(
                  p: p,
                  label: 'مصدر التحديث (GitHub / URL)',
                  ctrl: _updateSourceCtrl,
                  field: _tool.updateSource,
                  onReset: () => _resetField(
                      'update_source', _updateSourceCtrl, _tool.updateSource),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              MisbarButton(
                label: _saving ? 'جاري الحفظ...' : 'حفظ التعديلات',
                primary: true,
                onPressed: _saving ? null : _save,
              ),
              const SizedBox(width: 10),
              MisbarButton(label: 'إلغاء', onPressed: widget.onCancel),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFieldRow({
    required MisbarPalette p,
    required String label,
    required TextEditingController ctrl,
    required EditableField field,
    required VoidCallback onReset,
    VoidCallback? onTest,
    CommandTestResult? testResult,
    String? hint,
  }) {
    final modified = ctrl.text.trim() != (field.detected ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 185,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              MisbarBadge(
                label: modified ? 'معدّل يدوياً' : 'تلقائي',
                bg: modified ? p.warningBg : p.successBg,
                fg: modified ? p.warning : p.success,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: ctrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: p.textPrimary,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: hint,
                    ),
                  ),
                ),
              ),
              if (onTest != null) ...[
                const SizedBox(width: 8),
                MisbarButton(
                  label: 'تجربة',
                  compact: true,
                  onPressed: ctrl.text.trim().isEmpty ? null : onTest,
                ),
              ],
              const SizedBox(width: 8),
              MisbarButton(
                label: 'إرجاع للتلقائي',
                compact: true,
                onPressed: onReset,
              ),
            ],
          ),
          if (testResult != null) ...[
            const SizedBox(height: 8),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: p.bgTerminal,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Exit ${testResult.exitCode} · ${testResult.stdout.trim()} ${testResult.stderr.trim()}'
                      .trim(),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: testResult.success ? p.success : p.danger,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRawInstallRow(MisbarPalette p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 185,
                child: Text(
                  'أمر التثبيت المستخدم',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              MisbarBadge(
                label: _rawUnlocked ? 'مفتوح للتعديل' : 'قفل المستخدم',
                bg: p.warningBg,
                fg: p.warning,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: _rawInstallCtrl,
                    enabled: _rawUnlocked,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: p.accent,
                    ),
                    decoration: const InputDecoration(isDense: true),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MisbarButton(
                label: 'نسخ',
                compact: true,
                icon: Icons.copy,
                onPressed: () {
                  Clipboard.setData(
                      ClipboardData(text: _rawInstallCtrl.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('تم نسخ أمر التثبيت'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                },
              ),
              const SizedBox(width: 8),
              MisbarButton(
                label: _rawUnlocked ? 'قفل' : 'فتح القفل',
                warning: !_rawUnlocked,
                compact: true,
                onPressed: () => setState(() => _rawUnlocked = !_rawUnlocked),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'أمر التثبيت المخزّن لا يعدّله التطبيق أبداً — لا يتغيّر إلا بفتح القفل وتعديل المستخدم يدوياً.',
            style: TextStyle(fontSize: 11, color: p.warning),
          ),
        ],
      ),
    );
  }
}
