import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:misbar/main.dart';
import 'package:misbar/models/misbar_models.dart';
import 'package:misbar/screens/dashboard_view.dart';
import 'package:misbar/screens/install_wizard_view.dart';
import 'package:misbar/services/daemon_client.dart';
import 'package:misbar/theme/misbar_theme.dart';
import 'package:misbar/widgets/interactive_pty_terminal.dart';
import 'package:misbar/widgets/terminal_buffer.dart';

void main() {
  testWidgets(
      'Misbar shell renders RTL navigation, settings icon, soft-day toggle, and developer info',
      (WidgetTester tester) async {
    await tester.pumpWidget(MisbarApp(autoConnect: false));

    expect(find.text('مسبار — مدير أدوات curl'), findsOneWidget);
    expect(find.text('تثبيت جديد (curl · npm · npx)'), findsOneWidget);
    expect(find.text('الأدوات المثبّتة (0)'), findsOneWidget);

    // Open Settings via settings icon
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();

    expect(find.text('الإعدادات والمظهر ومعلومات التطبيق'), findsOneWidget);
    expect(find.text('النسخ الاحتياطي والاستعادة لأوامر الأدوات'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text(kMisbarDevName), findsOneWidget);
    expect(find.text(kMisbarDevEmail), findsOneWidget);
    expect(find.text(kMisbarDevWebsite), findsOneWidget);

    // Scroll back up to tap theme switcher
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الوضع النهاري الهادئ (Soft Day)'));
    await tester.pumpAndSettle();

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    final ctx = tester.element(find.byType(Scaffold));
    expect(MisbarPalette.of(ctx).isDark, isFalse);
    expect(MisbarPalette.of(ctx).bgCanvas, equals(MisbarPalette.softDay.bgCanvas));
    expect(scaffold, isNotNull);
  });

  testWidgets('DashboardView renders update-available and pending-install cards without overflow',
      (WidgetTester tester) async {
    const f = EditableField(
      detected: 'ollama',
      custom: null,
      effective: 'ollama',
      isCustom: false,
    );
    const cli = EditableField(
      detected: '/usr/local/bin/ollama',
      custom: null,
      effective: '/usr/local/bin/ollama',
      isCustom: false,
    );
    const empty = EditableField(
      detected: null,
      custom: null,
      effective: null,
      isCustom: false,
    );

    final tools = [
      const ToolRecord(
        id: 1,
        rawInstallCmd: 'curl -fsSL https://ollama.com/install.sh | sh',
        name: f,
        cliCmd: cli,
        guiCmd: empty,
        uninstallCmd: empty,
        updateCmd: empty,
        versionCmd: empty,
        updateSource: empty,
        installedVersion: '0.40.19',
        latestVersion: '0.41.0',
        updateAvailable: true,
        installStatus: 'installed',
        lastCheckedAt: null,
        totalSizeBytes: 4187593113,
        trackedPathsCount: 98,
        createdAt: '',
        updatedAt: '',
      ),
      const ToolRecord(
        id: 2,
        rawInstallCmd: 'curl -LsSf https://astral.sh/uv/install.sh | sh',
        name: EditableField(
            detected: 'uv', custom: null, effective: 'uv', isCustom: false),
        cliCmd: empty,
        guiCmd: empty,
        uninstallCmd: empty,
        updateCmd: empty,
        versionCmd: empty,
        updateSource: empty,
        installedVersion: null,
        latestVersion: null,
        updateAvailable: false,
        installStatus: 'pending_install',
        lastCheckedAt: null,
        totalSizeBytes: 0,
        trackedPathsCount: 0,
        createdAt: '',
        updatedAt: '',
      ),
    ];

    await tester.pumpWidget(
      MisbarThemeScope(
        palette: MisbarPalette.dark,
        child: MaterialApp(
          theme: buildMisbarTheme(MisbarPalette.dark),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SizedBox(
                width: 340,
                height: 900,
                child: DashboardView(
                  tools: tools,
                  loading: false,
                  onNewInstall: () {},
                  onCheckAllUpdates: () {},
                  onOpenTool: (_) {},
                  onLaunchTool: (_) {},
                  onUpdateTool: (_) {},
                  onInstallPending: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تحديث'), findsOneWidget);
    await tester.drag(find.byType(GridView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('تثبيت الآن'), findsOneWidget);
  });

  test('TerminalBuffer strips ANSI and overwrites carriage-return progress lines',
      () {
    final buf = TerminalBuffer();
    buf.write('\x1B[32mDownloading 10%\x1B[0m\rDownloading 100%\nDone!\n');
    expect(buf.text, contains('Downloading 100%'));
    expect(buf.text, isNot(contains('10%')));
    expect(buf.text, contains('Done!'));
  });

  test('TerminalBuffer handles clack-style cursor-up + erase-display, spinners, and split ANSI chunks',
      () {
    final buf = TerminalBuffer();
    // Spinner update via CHA + EL
    buf.write('⠋ Cloning...\x1B[1G\x1B[0K⠙ Cloned!\n');
    expect(buf.text, isNot(contains('Cloning')));
    expect(buf.text, contains('⠙ Cloned!'));

    // Multi-option menu redraw via CUU + ED(0)
    buf.write(
      '◆  Select skills\n'
      '│ ❯ ○ animate\n'
      '│   ○ gestures\n'
      '│   ○ prototype\n'
      '└\n',
    );
    // Simulate pressing Down + Space: move up 4 lines and erase to end
    buf.write(
      '\x1B[4A\x1B[J'
      '│   ○ animate\n'
      '│ ❯ \x1B[32m●\x1B[39m gestures\n'
      '└\n',
    );
    final lines = buf.text.split('\n');
    expect(lines.where((l) => l.contains('Select skills')).length, equals(1));
    expect(lines.where((l) => l.contains('animate')).length, equals(1));
    expect(lines.where((l) => l.contains('gestures')).length, equals(1));
    expect(buf.text, contains('● gestures'));
    // Old fourth line ("prototype") was erased cleanly
    expect(buf.text, isNot(contains('prototype')));

    // Split ANSI escape across chunks + SGR inverse span
    buf.clear();
    buf.write('\x1B[');
    buf.write('7m \x1B[27m');
    expect(buf.text, equals(' '));
    final span = buf.toTextSpan(
      baseStyle: const TextStyle(fontFamily: 'monospace', fontSize: 12),
    );
    expect(span.toPlainText(), equals(' '));
  });

  testWidgets(
      'InteractivePtyTerminal sends arrow keys, Space, Enter, Ctrl+A via keyboard and quick buttons',
      (WidgetTester tester) async {
    final fakeClient = _FakeDaemonClient(Completer<Map<String, dynamic>>());
    final buf = TerminalBuffer();
    buf.write('◆  Select skills to install\n│ ❯ ○ animate\n│   ○ gestures\n');
    final scrollCtrl = ScrollController();
    addTearDown(scrollCtrl.dispose);

    await tester.pumpWidget(
      MisbarThemeScope(
        palette: MisbarPalette.dark,
        child: MaterialApp(
          theme: buildMisbarTheme(MisbarPalette.dark),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SizedBox(
                width: 760,
                height: 460,
                child: InteractivePtyTerminal(
                  client: fakeClient,
                  sessionId: 'pty-test-1',
                  buffer: buf,
                  scrollController: scrollCtrl,
                  running: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Direct keyboard navigation while terminal is autofocused
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(
      fakeClient.sentInputs,
      equals(['\x1B[B', ' ', '\x1B[A', '\x01', '\r']),
    );

    // Quick-key chips also work without needing manual focus changes
    fakeClient.sentInputs.clear();
    await tester.tap(find.text('↓'));
    await tester.tap(find.text('Space · تحديد'));
    await tester.tap(find.text('Enter · تأكيد'));
    await tester.pump();

    expect(fakeClient.sentInputs, equals(['\x1B[B', ' ', '\r']));
  });

  testWidgets('Check updates button and sidebar show loading and SnackBar result',
      (WidgetTester tester) async {
    final completer = Completer<Map<String, dynamic>>();
    final fakeClient = _FakeDaemonClient(completer);

    await tester.pumpWidget(MisbarApp(client: fakeClient, autoConnect: true));
    await tester.pumpAndSettle();

    await tester.tap(find.text('فحص التحديثات').first);
    await tester.pump();

    expect(find.text('جارٍ الفحص...'), findsOneWidget);
    expect(find.text('جارٍ فحص التحديثات...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNWidgets(2));

    completer.complete({
      'checked_tools': 6,
      'updates_found': <dynamic>[],
      'no_version_source_tools': ['llama', 'pi', 'ollama'],
      'errors': <dynamic>[],
    });
    await tester.pumpAndSettle();

    expect(
      find.text('جميع الأدوات محدّثة (6 أداة)'),
      findsOneWidget,
    );
    expect(find.textContaining('لا يوجد مصدر إصدارات للفحص'), findsNothing);
  });

  testWidgets('InstallWizardView surfaces preview warnings and non-zero exit error banner',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeClient = _FakeDaemonClient(Completer<Map<String, dynamic>>());

    await tester.pumpWidget(
      MisbarThemeScope(
        palette: MisbarPalette.dark,
        child: MaterialApp(
          theme: buildMisbarTheme(MisbarPalette.dark),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: InstallWizardView(
                client: fakeClient,
                initialCommand: 'npm install -g pnpm',
                onCompletedTool: (_) {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('تعذر تشغيل npm محلياً'), findsOneWidget);

    await tester.tap(find.text('تأكيد وتشغيل في الطرفية (PTY)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(find.textContaining('فشل التثبيت (Exit 127)'), findsOneWidget);
    expect(find.text('انتهى (Exit 127)'), findsOneWidget);
    expect(find.text('العودة للرئيسية'), findsOneWidget);
  });
}

class _FakeDaemonClient extends DaemonClient {
  _FakeDaemonClient(this._checkCompleter);

  final Completer<Map<String, dynamic>> _checkCompleter;
  final List<String> sentInputs = [];
  final List<(int, int)> resizedSizes = [];

  @override
  Future<void> ensureDaemonStarted() async {}

  @override
  Future<void> ptySendInput(String sessionId, String data) async {
    sentInputs.add(data);
  }

  @override
  Future<void> ptyResize(String sessionId, int rows, int cols) async {
    resizedSizes.add((rows, cols));
  }

  @override
  Future<DaemonStatus> getStatus() async => const DaemonStatus(
        running: true,
        trayActive: true,
        dbPath: '/tmp/test.db',
        socketPath: '/tmp/test.sock',
        toolsCount: 0,
        updatesAvailableCount: 0,
        pollIntervalSecs: 21600,
      );

  @override
  Future<List<ToolRecord>> listTools() async => [];

  @override
  Future<ScriptPreview> previewInstall(String rawInstallCmd) async =>
      ScriptPreview(
        rawInstallCmd: rawInstallCmd,
        previewable: true,
        previewIsMetadataOnly: true,
        packageKind: 'npm',
        scriptUrl: 'https://registry.npmjs.org/pnpm/latest',
        interpreter: null,
        interpreterArgs: const [],
        scriptContent: 'Command : $rawInstallCmd\nPrefix  : unavailable (exit 127)',
        scriptSha256: null,
        usesSudo: false,
        touchesShellRc: const [],
        warning: 'تعذر تشغيل npm محلياً بسبب نقص مكتبة نظام مشتركة في Node/npm',
      );

  @override
  Future<String> startInstall(ScriptPreview preview, {int? pendingToolId}) async =>
      'pty-fake-127';

  @override
  Future<PtySessionSnapshot> ptyPoll(String sessionId) async =>
      const PtySessionSnapshot(
        sessionId: 'pty-fake-127',
        running: false,
        cancelled: false,
        cleanedPathsCount: 0,
        exitCode: 127,
        outputChunks: [
          'node: error while loading shared libraries: libsimdjson.so.37: cannot open shared object file: No such file or directory\r\n',
        ],
        discoveredPaths: [],
        toolId: null,
        error:
            'فشل التثبيت (Exit 127): تعذر تشغيل بيئة الأمر بسبب نقص مكتبة نظام مشتركة. لم تُسجَّل الأداة في قاعدة البيانات.',
      );

  @override
  Future<Map<String, dynamic>> checkAllUpdates() => _checkCompleter.future;
}
