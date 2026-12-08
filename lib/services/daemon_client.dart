import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/misbar_models.dart';

class DaemonClient {
  DaemonClient({String? socketPath})
      : socketPath = socketPath ?? resolveDefaultSocketPath();

  final String socketPath;
  int _nextId = 1;

  static String resolveDefaultSocketPath() {
    final xdg = Platform.environment['XDG_RUNTIME_DIR'];
    if (xdg != null && xdg.isNotEmpty) {
      return '$xdg/misbar.sock';
    }
    return '/tmp/misbar-${Platform.environment['USER'] ?? 'user'}.sock';
  }

  /// Ensures `misbar-daemon` is reachable; if not, attempts to start it detached.
  Future<void> ensureDaemonStarted() async {
    if (await File(socketPath).exists()) {
      try {
        await getStatus();
        return;
      } catch (_) {}
    }

    final candidates = <String>[
      '${Directory.current.path}/rust/target/release/misbar-daemon',
      '${Directory.current.path}/rust/target/debug/misbar-daemon',
      '${File(Platform.resolvedExecutable).parent.path}/misbar-daemon',
      '/usr/bin/misbar-daemon',
      'misbar-daemon',
    ];

    for (final bin in candidates) {
      final exists = bin == 'misbar-daemon' || await File(bin).exists();
      if (!exists) continue;
      try {
        await Process.start(
          bin,
          ['--socket', socketPath, '--ui-bin', Platform.resolvedExecutable],
          mode: ProcessStartMode.detached,
        );
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          if (await File(socketPath).exists()) {
            return;
          }
        }
      } catch (_) {}
    }
  }

  Future<dynamic> call(String method, [Map<String, dynamic>? params]) async {
    final addr = InternetAddress(socketPath, type: InternetAddressType.unix);
    final socket = await Socket.connect(addr, 0);
    try {
      final id = _nextId++;
      final payload = jsonEncode({
        'id': id,
        'method': method,
        'params': params ?? <String, dynamic>{},
      });
      socket.writeln(payload);
      await socket.flush();

      final completer = Completer<dynamic>();
      final lines = utf8.decoder
          .bind(socket)
          .transform(const LineSplitter());

      late StreamSubscription<String> sub;
      sub = lines.listen(
        (line) {
          if (line.trim().isEmpty) return;
          final decoded = jsonDecode(line) as Map<String, dynamic>;
          if (decoded['error'] != null) {
            completer.completeError(Exception(decoded['error'].toString()));
          } else {
            completer.complete(decoded['result']);
          }
          sub.cancel();
        },
        onError: (Object err) {
          if (!completer.isCompleted) completer.completeError(err);
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.completeError(Exception('Daemon closed connection'));
          }
        },
      );

      return await completer.future.timeout(const Duration(seconds: 90));
    } finally {
      await socket.close();
    }
  }

  Future<DaemonStatus> getStatus() async {
    final res = await call('daemon.status') as Map<String, dynamic>;
    return DaemonStatus.fromJson(res);
  }

  Future<void> shutdownDaemon() async {
    await call('daemon.shutdown');
  }

  Future<List<ToolRecord>> listTools() async {
    final res = await call('tools.list') as List<dynamic>;
    return res
        .map((e) => ToolRecord.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<ToolDetails> getToolDetails(int toolId) async {
    final res =
        await call('tools.get_details', {'tool_id': toolId}) as Map<String, dynamic>;
    return ToolDetails.fromJson(res);
  }

  Future<ToolDetails> refreshSizes(int toolId) async {
    final res = await call('tools.refresh_sizes', {'tool_id': toolId})
        as Map<String, dynamic>;
    return ToolDetails.fromJson(res);
  }

  Future<ToolDetails> redetectTool(int toolId) async {
    final res = await call('tools.redetect', {'tool_id': toolId})
        as Map<String, dynamic>;
    return ToolDetails.fromJson(res);
  }

  Future<ToolRecord> updateToolFields(
    int toolId,
    Map<String, dynamic> patch,
  ) async {
    final res = await call('tools.update_fields', {
      'tool_id': toolId,
      'patch': patch,
    }) as Map<String, dynamic>;
    return ToolRecord.fromJson(res);
  }

  Future<ToolRecord> resetField(int toolId, String field) async {
    final res = await call('tools.reset_field', {
      'tool_id': toolId,
      'field': field,
    }) as Map<String, dynamic>;
    return ToolRecord.fromJson(res);
  }

  Future<TrackedPath> addManualPath(
    int toolId,
    String path, {
    String? category,
  }) async {
    final res = await call('tools.add_manual_path', {
      'tool_id': toolId,
      'path': path,
      'category': ?category,
    }) as Map<String, dynamic>;
    return TrackedPath.fromJson(res);
  }

  Future<void> untrackPath(int toolId, int pathId) async {
    await call('tools.untrack_path', {'tool_id': toolId, 'path_id': pathId});
  }

  Future<ScriptPreview> previewInstall(String rawInstallCmd) async {
    final res = await call('install.preview', {
      'raw_install_cmd': rawInstallCmd,
    }) as Map<String, dynamic>;
    return ScriptPreview.fromJson(res);
  }

  Future<String> startInstall(ScriptPreview preview, {int? pendingToolId}) async {
    final res = await call('install.start', {
      'raw_install_cmd': preview.rawInstallCmd,
      'preview_is_metadata_only': preview.previewIsMetadataOnly,
      if (preview.scriptContent != null && !preview.previewIsMetadataOnly)
        'verified_script': preview.scriptContent,
      if (preview.scriptSha256 != null && !preview.previewIsMetadataOnly)
        'expected_sha256': preview.scriptSha256,
      if (preview.scriptUrl != null) 'script_url': preview.scriptUrl,
      if (preview.interpreter != null) 'interpreter': preview.interpreter,
      'interpreter_args': preview.interpreterArgs,
      'pending_tool_id': ?pendingToolId,
    }) as Map<String, dynamic>;
    return res['session_id'] as String;
  }

  Future<Map<String, dynamic>> exportBackup({String? path}) async {
    final res = await call('backup.export', {
      'path': ?path,
    }) as Map<String, dynamic>;
    return res;
  }

  Future<Map<String, dynamic>> importBackup(String path) async {
    final res = await call('backup.import', {
      'path': path,
    }) as Map<String, dynamic>;
    return res;
  }

  Future<void> ptySendInput(String sessionId, String data) async {
    await call('pty.send_input', {'session_id': sessionId, 'data': data});
  }

  Future<void> ptyResize(String sessionId, int rows, int cols) async {
    await call('pty.resize', {
      'session_id': sessionId,
      'rows': rows,
      'cols': cols,
    });
  }

  Future<PtySessionSnapshot> ptyPoll(String sessionId) async {
    final res = await call('pty.poll', {'session_id': sessionId, 'drain': true})
        as Map<String, dynamic>;
    return PtySessionSnapshot.fromJson(res);
  }

  Future<void> ptyStop(String sessionId) async {
    await call('pty.stop', {'session_id': sessionId});
  }

  Future<String> runCliPty(int toolId) async {
    final res = await call('run.cli_pty', {'tool_id': toolId})
        as Map<String, dynamic>;
    return res['session_id'] as String;
  }

  Future<String> runCliExternal(int toolId) async {
    final res = await call('run.cli_external', {'tool_id': toolId})
        as Map<String, dynamic>;
    return res['terminal'] as String;
  }

  Future<void> runGui(int toolId) async {
    await call('run.gui', {'tool_id': toolId});
  }

  Future<String?> checkVersion(int toolId) async {
    final res = await call('run.version_check', {'tool_id': toolId})
        as Map<String, dynamic>;
    return res['version'] as String?;
  }

  Future<CommandTestResult> testCommand(
    int toolId,
    String command,
    bool isCustom,
  ) async {
    final res = await call('run.test_command', {
      'tool_id': toolId,
      'command': command,
      'is_custom': isCustom,
    }) as Map<String, dynamic>;
    return CommandTestResult.fromJson(res);
  }

  Future<UninstallPlan> getUninstallPlan(int toolId) async {
    final res = await call('uninstall.plan', {'tool_id': toolId})
        as Map<String, dynamic>;
    return UninstallPlan.fromJson(res);
  }

  Future<Map<String, dynamic>> executeUninstall({
    required int toolId,
    required bool runToolUninstaller,
    required List<int> selectedPathIds,
    required bool approveRootPrompt,
  }) async {
    final res = await call('uninstall.execute', {
      'tool_id': toolId,
      'run_tool_uninstaller': runToolUninstaller,
      'selected_path_ids': selectedPathIds,
      'approve_root_prompt': approveRootPrompt,
    }) as Map<String, dynamic>;
    return res;
  }

  Future<Map<String, dynamic>> checkAllUpdates() async {
    final res = await call('updates.check_all', {'notify': false})
        as Map<String, dynamic>;
    return res;
  }

  Future<String> startUpdate(int toolId) async {
    final res = await call('updates.start', {'tool_id': toolId})
        as Map<String, dynamic>;
    return res['session_id'] as String;
  }
}
