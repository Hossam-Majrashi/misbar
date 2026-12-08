import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/daemon_client.dart';
import '../theme/misbar_theme.dart';
import '../widgets/misbar_widgets.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({
    super.key,
    required this.client,
    required this.themeMode,
    required this.onChangeTheme,
    required this.onBackupImported,
  });

  final DaemonClient client;
  final MisbarThemeMode themeMode;
  final ValueChanged<MisbarThemeMode> onChangeTheme;
  final VoidCallback onBackupImported;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  late final TextEditingController _backupPathCtrl;
  bool _busy = false;
  String? _backupMsg;
  bool _backupIsError = false;

  @override
  void initState() {
    super.initState();
    final home = Platform.environment['HOME'] ?? '/tmp';
    _backupPathCtrl = TextEditingController(text: '$home/misbar-backup.json');
  }

  @override
  void dispose() {
    _backupPathCtrl.dispose();
    super.dispose();
  }

  void _copy(BuildContext context, String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تم نسخ $label'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _openWebsite() async {
    try {
      await Process.start('xdg-open', [kMisbarDevWebsite],
          mode: ProcessStartMode.detached);
    } catch (_) {}
  }

  Future<void> _pickFile({required bool save}) async {
    try {
      final args = [
        '--file-selection',
        if (save) '--save',
        if (save) '--confirm-overwrite',
        '--filename=${_backupPathCtrl.text.trim()}',
        '--file-filter=Misbar JSON (*.json) | *.json',
      ];
      final res = await Process.run('zenity', args);
      if (res.exitCode == 0) {
        final chosen = res.stdout.toString().trim();
        if (chosen.isNotEmpty && mounted) {
          setState(() => _backupPathCtrl.text = chosen);
        }
      }
    } catch (_) {}
  }

  Future<void> _exportBackup() async {
    setState(() {
      _busy = true;
      _backupMsg = null;
      _backupIsError = false;
    });
    try {
      final p = _backupPathCtrl.text.trim();
      final res = await widget.client.exportBackup(path: p.isEmpty ? null : p);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _backupMsg =
            'تم حفظ نسخة احتياطية لـ ${res['tools_count']} أداة في: ${res['path']}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _backupIsError = true;
        _backupMsg = e.toString();
      });
    }
  }

  Future<void> _importBackup() async {
    final p = _backupPathCtrl.text.trim();
    if (p.isEmpty) return;
    setState(() {
      _busy = true;
      _backupMsg = null;
      _backupIsError = false;
    });
    try {
      final res = await widget.client.importBackup(p);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _backupMsg =
            'تم استيراد ${res['imported_count']} أداة بانتظار التثبيت (تخطي ${res['skipped_count']} موجودة).';
      });
      widget.onBackupImported();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _backupIsError = true;
        _backupMsg = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final isDark = widget.themeMode == MisbarThemeMode.dark;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: ListView(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'الإعدادات والمظهر ومعلومات التطبيق',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              MisbarBadge(
                label: 'Misbar $kMisbarAppVersion',
                bg: p.accentBg,
                fg: p.accent,
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Theme switcher card
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'مظهر التطبيق (Theme Mode)',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'اختر بين الوضع الليلي بألوانه الداكنة أو الوضع النهاري الهادئ بدرجات رمادية مريحة دون سطوع أبيض.',
                  style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  children: [
                    _ThemeOptionCard(
                      title: 'الوضع الليلي (Dark)',
                      subtitle: '#0B0F17 · #131A26 · #2DD4BF',
                      previewBg: MisbarPalette.dark.bgSurface,
                      previewFg: MisbarPalette.dark.textPrimary,
                      previewAccent: MisbarPalette.dark.accent,
                      selected: isDark,
                      onTap: () => widget.onChangeTheme(MisbarThemeMode.dark),
                    ),
                    _ThemeOptionCard(
                      title: 'الوضع النهاري الهادئ (Soft Day)',
                      subtitle: '#E6EAF0 · #DCE1E9 · #0F766E',
                      previewBg: MisbarPalette.softDay.bgElevated,
                      previewFg: MisbarPalette.softDay.textPrimary,
                      previewAccent: MisbarPalette.softDay.accent,
                      selected: !isDark,
                      onTap: () =>
                          widget.onChangeTheme(MisbarThemeMode.softDay),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          // Backup & Restore card
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'النسخ الاحتياطي والاستعادة لأوامر الأدوات',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'يحفظ ملف JSON أوامر التثبيت والخصائص فقط. عند استعادته على جهاز جديد، تظهر الأدوات بوضع «بانتظار التثبيت» لتنقر تثبيت لكل أداة.',
                  style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _backupPathCtrl,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12.5,
                            color: p.textPrimary,
                          ),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: '~/misbar-backup.json',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    MisbarButton(
                      label: 'اختيار ملف',
                      compact: true,
                      onPressed: _busy ? null : () => _pickFile(save: false),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    MisbarButton(
                      label: 'تصدير نسخة احتياطية (JSON)',
                      primary: true,
                      icon: Icons.upload_file,
                      onPressed: _busy ? null : _exportBackup,
                    ),
                    MisbarButton(
                      label: 'استيراد نسخة احتياطية',
                      icon: Icons.download_for_offline_outlined,
                      onPressed: _busy ? null : _importBackup,
                    ),
                  ],
                ),
                if (_backupMsg != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _backupIsError ? p.dangerBg : p.successBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _backupMsg!,
                      style: TextStyle(
                        fontSize: 12,
                        color: _backupIsError ? p.danger : p.success,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          // Developer & App Version Card
          Container(
            padding: const EdgeInsets.all(20),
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
                    Expanded(
                      child: Text(
                        'بيانات المطوّر وإصدار التطبيق',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    MisbarBadge(
                      label: 'الإصدار $kMisbarAppVersion',
                      bg: p.infoBg,
                      fg: p.info,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _InfoRow(
                  label: 'اسم المطوّر',
                  value: kMisbarDevName,
                  isLtr: false,
                  onCopy: () => _copy(context, kMisbarDevName, 'الاسم'),
                ),
                const SizedBox(height: 10),
                _InfoRow(
                  label: 'البريد الإلكتروني',
                  value: kMisbarDevEmail,
                  isLtr: true,
                  onCopy: () =>
                      _copy(context, kMisbarDevEmail, 'البريد الإلكتروني'),
                ),
                const SizedBox(height: 10),
                _InfoRow(
                  label: 'الموقع الإلكتروني',
                  value: kMisbarDevWebsite,
                  isLtr: true,
                  onCopy: () => _copy(context, kMisbarDevWebsite, 'رابط الموقع'),
                  extraAction: MisbarButton(
                    label: 'فتح',
                    compact: true,
                    icon: Icons.open_in_new,
                    onPressed: _openWebsite,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemeOptionCard extends StatelessWidget {
  const _ThemeOptionCard({
    required this.title,
    required this.subtitle,
    required this.previewBg,
    required this.previewFg,
    required this.previewAccent,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final Color previewBg;
  final Color previewFg;
  final Color previewAccent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 340,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: previewBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? previewAccent : p.borderStrong,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: previewFg,
                    ),
                  ),
                ),
                if (selected)
                  MisbarBadge(
                    label: 'مفعّل',
                    bg: previewAccent.withValues(alpha: 0.16),
                    fg: previewAccent,
                    border: previewAccent,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                subtitle,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: previewFg.withValues(alpha: 0.72),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    required this.isLtr,
    required this.onCopy,
    this.extraAction,
  });

  final String label;
  final String value;
  final bool isLtr;
  final VoidCallback onCopy;
  final Widget? extraAction;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.bgElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: p.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Directionality(
              textDirection: isLtr ? TextDirection.ltr : TextDirection.rtl,
              child: SelectableText(
                value,
                style: TextStyle(
                  fontFamily: isLtr ? 'monospace' : null,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: isLtr ? p.accent : p.textPrimary,
                ),
              ),
            ),
          ),
          if (extraAction != null) ...[
            const SizedBox(width: 8),
            extraAction!,
          ],
          const SizedBox(width: 8),
          MisbarButton(
            label: 'نسخ',
            compact: true,
            icon: Icons.copy,
            onPressed: onCopy,
          ),
        ],
      ),
    );
  }
}
