class EditableField {
  const EditableField({
    required this.detected,
    required this.custom,
    required this.effective,
    required this.isCustom,
  });

  final String? detected;
  final String? custom;
  final String? effective;
  final bool isCustom;

  factory EditableField.fromJson(Map<String, dynamic> json) {
    return EditableField(
      detected: json['detected'] as String?,
      custom: json['custom'] as String?,
      effective: json['effective'] as String?,
      isCustom: json['is_custom'] as bool? ?? false,
    );
  }
}

class ToolRecord {
  const ToolRecord({
    required this.id,
    required this.rawInstallCmd,
    required this.name,
    required this.cliCmd,
    required this.guiCmd,
    required this.uninstallCmd,
    required this.updateCmd,
    required this.versionCmd,
    required this.updateSource,
    required this.installedVersion,
    required this.latestVersion,
    required this.updateAvailable,
    required this.installStatus,
    required this.lastCheckedAt,
    required this.totalSizeBytes,
    required this.trackedPathsCount,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final String rawInstallCmd;
  final EditableField name;
  final EditableField cliCmd;
  final EditableField guiCmd;
  final EditableField uninstallCmd;
  final EditableField updateCmd;
  final EditableField versionCmd;
  final EditableField updateSource;
  final String? installedVersion;
  final String? latestVersion;
  final bool updateAvailable;
  final String installStatus;
  final String? lastCheckedAt;
  final int totalSizeBytes;
  final int trackedPathsCount;
  final String createdAt;
  final String updatedAt;

  String get displayName => name.effective ?? 'tool-$id';
  bool get isPendingInstall => installStatus == 'pending_install';

  factory ToolRecord.fromJson(Map<String, dynamic> json) {
    return ToolRecord(
      id: (json['id'] as num).toInt(),
      rawInstallCmd: json['raw_install_cmd'] as String? ?? '',
      name: EditableField.fromJson(json['name'] as Map<String, dynamic>),
      cliCmd: EditableField.fromJson(json['cli_cmd'] as Map<String, dynamic>),
      guiCmd: EditableField.fromJson(json['gui_cmd'] as Map<String, dynamic>),
      uninstallCmd:
          EditableField.fromJson(json['uninstall_cmd'] as Map<String, dynamic>),
      updateCmd:
          EditableField.fromJson(json['update_cmd'] as Map<String, dynamic>),
      versionCmd:
          EditableField.fromJson(json['version_cmd'] as Map<String, dynamic>),
      updateSource:
          EditableField.fromJson(json['update_source'] as Map<String, dynamic>),
      installedVersion: json['installed_version'] as String?,
      latestVersion: json['latest_version'] as String?,
      updateAvailable: json['update_available'] as bool? ?? false,
      installStatus: json['install_status'] as String? ?? 'installed',
      lastCheckedAt: json['last_checked_at'] as String?,
      totalSizeBytes: (json['total_size_bytes'] as num? ?? 0).toInt(),
      trackedPathsCount: (json['tracked_paths_count'] as num? ?? 0).toInt(),
      createdAt: json['created_at'] as String? ?? '',
      updatedAt: json['updated_at'] as String? ?? '',
    );
  }
}

class TrackedPath {
  const TrackedPath({
    required this.id,
    required this.toolId,
    required this.path,
    required this.category,
    required this.entryKind,
    required this.sizeBytes,
    required this.source,
    required this.isExecutable,
    required this.requiresRoot,
    required this.existsOnDisk,
    required this.createdAt,
  });

  final int id;
  final int toolId;
  final String path;
  final String category;
  final String entryKind;
  final int sizeBytes;
  final String source;
  final bool isExecutable;
  final bool requiresRoot;
  final bool existsOnDisk;
  final String createdAt;

  factory TrackedPath.fromJson(Map<String, dynamic> json) {
    return TrackedPath(
      id: (json['id'] as num).toInt(),
      toolId: (json['tool_id'] as num).toInt(),
      path: json['path'] as String,
      category: json['category'] as String? ?? 'other',
      entryKind: json['entry_kind'] as String? ?? 'file',
      sizeBytes: (json['size_bytes'] as num? ?? 0).toInt(),
      source: json['source'] as String? ?? 'auto',
      isExecutable: json['is_executable'] as bool? ?? false,
      requiresRoot: json['requires_root'] as bool? ?? false,
      existsOnDisk: json['exists_on_disk'] as bool? ?? true,
      createdAt: json['created_at'] as String? ?? '',
    );
  }
}

class ShellModification {
  const ShellModification({
    required this.id,
    required this.toolId,
    required this.shellFile,
    required this.addedLines,
  });

  final int id;
  final int toolId;
  final String shellFile;
  final List<String> addedLines;

  factory ShellModification.fromJson(Map<String, dynamic> json) {
    return ShellModification(
      id: (json['id'] as num).toInt(),
      toolId: (json['tool_id'] as num).toInt(),
      shellFile: json['shell_file'] as String,
      addedLines: (json['added_lines'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class ToolDetails {
  const ToolDetails({
    required this.tool,
    required this.paths,
    required this.shellModifications,
  });

  final ToolRecord tool;
  final List<TrackedPath> paths;
  final List<ShellModification> shellModifications;

  factory ToolDetails.fromJson(Map<String, dynamic> json) {
    return ToolDetails(
      tool: ToolRecord.fromJson(json['tool'] as Map<String, dynamic>),
      paths: (json['paths'] as List<dynamic>? ?? [])
          .map((e) => TrackedPath.fromJson(e as Map<String, dynamic>))
          .toList(),
      shellModifications: (json['shell_modifications'] as List<dynamic>? ?? [])
          .map((e) => ShellModification.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class ScriptPreview {
  const ScriptPreview({
    required this.rawInstallCmd,
    required this.previewable,
    required this.previewIsMetadataOnly,
    required this.packageKind,
    required this.scriptUrl,
    required this.interpreter,
    required this.interpreterArgs,
    required this.scriptContent,
    required this.scriptSha256,
    required this.usesSudo,
    required this.touchesShellRc,
    required this.warning,
  });

  final String rawInstallCmd;
  final bool previewable;
  final bool previewIsMetadataOnly;
  final String packageKind;
  final String? scriptUrl;
  final String? interpreter;
  final List<String> interpreterArgs;
  final String? scriptContent;
  final String? scriptSha256;
  final bool usesSudo;
  final List<String> touchesShellRc;
  final String? warning;

  factory ScriptPreview.fromJson(Map<String, dynamic> json) {
    return ScriptPreview(
      rawInstallCmd: json['raw_install_cmd'] as String? ?? '',
      previewable: json['previewable'] as bool? ?? false,
      previewIsMetadataOnly:
          json['preview_is_metadata_only'] as bool? ?? false,
      packageKind: json['package_kind'] as String? ?? 'curl',
      scriptUrl: json['script_url'] as String?,
      interpreter: json['interpreter'] as String?,
      interpreterArgs: (json['interpreter_args'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      scriptContent: json['script_content'] as String?,
      scriptSha256: json['script_sha256'] as String?,
      usesSudo: json['uses_sudo'] as bool? ?? false,
      touchesShellRc: (json['touches_shell_rc'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      warning: json['warning'] as String?,
    );
  }
}

class DiscoveredArtifact {
  const DiscoveredArtifact({
    required this.path,
    required this.category,
    required this.entryKind,
    required this.sizeBytes,
    required this.requiresRoot,
  });

  final String path;
  final String category;
  final String entryKind;
  final int sizeBytes;
  final bool requiresRoot;

  factory DiscoveredArtifact.fromJson(Map<String, dynamic> json) {
    return DiscoveredArtifact(
      path: json['path'] as String,
      category: json['category'] as String? ?? 'other',
      entryKind: json['entry_kind'] as String? ?? 'file',
      sizeBytes: (json['size_bytes'] as num? ?? 0).toInt(),
      requiresRoot: json['requires_root'] as bool? ?? false,
    );
  }
}

class PtySessionSnapshot {
  const PtySessionSnapshot({
    required this.sessionId,
    required this.running,
    required this.cancelled,
    required this.cleanedPathsCount,
    required this.exitCode,
    required this.outputChunks,
    required this.discoveredPaths,
    required this.toolId,
    required this.error,
  });

  final String sessionId;
  final bool running;
  final bool cancelled;
  final int cleanedPathsCount;
  final int? exitCode;
  final List<String> outputChunks;
  final List<DiscoveredArtifact> discoveredPaths;
  final int? toolId;
  final String? error;

  factory PtySessionSnapshot.fromJson(Map<String, dynamic> json) {
    return PtySessionSnapshot(
      sessionId: json['session_id'] as String,
      running: json['running'] as bool? ?? false,
      cancelled: json['cancelled'] as bool? ?? false,
      cleanedPathsCount: (json['cleaned_paths_count'] as num? ?? 0).toInt(),
      exitCode: (json['exit_code'] as num?)?.toInt(),
      outputChunks: (json['output_chunks'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      discoveredPaths: (json['discovered_paths'] as List<dynamic>? ?? [])
          .map((e) => DiscoveredArtifact.fromJson(e as Map<String, dynamic>))
          .toList(),
      toolId: (json['tool_id'] as num?)?.toInt(),
      error: json['error'] as String?,
    );
  }
}

class CommandTestResult {
  const CommandTestResult({
    required this.command,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.success,
  });

  final String command;
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool success;

  factory CommandTestResult.fromJson(Map<String, dynamic> json) {
    return CommandTestResult(
      command: json['command'] as String? ?? '',
      exitCode: (json['exit_code'] as num? ?? -1).toInt(),
      stdout: json['stdout'] as String? ?? '',
      stderr: json['stderr'] as String? ?? '',
      success: json['success'] as bool? ?? false,
    );
  }
}

class UninstallPlanItem {
  const UninstallPlanItem({
    required this.pathId,
    required this.path,
    required this.entryKind,
    required this.sizeBytes,
    required this.requiresRoot,
    required this.willDelete,
    required this.skipReason,
  });

  final int pathId;
  final String path;
  final String entryKind;
  final int sizeBytes;
  final bool requiresRoot;
  final bool willDelete;
  final String? skipReason;

  factory UninstallPlanItem.fromJson(Map<String, dynamic> json) {
    return UninstallPlanItem(
      pathId: (json['path_id'] as num).toInt(),
      path: json['path'] as String,
      entryKind: json['entry_kind'] as String? ?? 'file',
      sizeBytes: (json['size_bytes'] as num? ?? 0).toInt(),
      requiresRoot: json['requires_root'] as bool? ?? false,
      willDelete: json['will_delete'] as bool? ?? false,
      skipReason: json['skip_reason'] as String?,
    );
  }
}

class UninstallPlan {
  const UninstallPlan({
    required this.toolId,
    required this.toolName,
    required this.toolUninstallCmd,
    required this.items,
    required this.shellModifications,
    required this.requiresRootConfirmation,
  });

  final int toolId;
  final String toolName;
  final String? toolUninstallCmd;
  final List<UninstallPlanItem> items;
  final List<ShellModification> shellModifications;
  final bool requiresRootConfirmation;

  factory UninstallPlan.fromJson(Map<String, dynamic> json) {
    return UninstallPlan(
      toolId: (json['tool_id'] as num).toInt(),
      toolName: json['tool_name'] as String? ?? '',
      toolUninstallCmd: json['tool_uninstall_cmd'] as String?,
      items: (json['items'] as List<dynamic>? ?? [])
          .map((e) => UninstallPlanItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      shellModifications: (json['shell_modifications'] as List<dynamic>? ?? [])
          .map((e) => ShellModification.fromJson(e as Map<String, dynamic>))
          .toList(),
      requiresRootConfirmation:
          json['requires_root_confirmation'] as bool? ?? false,
    );
  }
}

class DaemonStatus {
  const DaemonStatus({
    required this.running,
    required this.trayActive,
    required this.dbPath,
    required this.socketPath,
    required this.toolsCount,
    required this.updatesAvailableCount,
    required this.pollIntervalSecs,
  });

  final bool running;
  final bool trayActive;
  final String dbPath;
  final String socketPath;
  final int toolsCount;
  final int updatesAvailableCount;
  final int pollIntervalSecs;

  factory DaemonStatus.fromJson(Map<String, dynamic> json) {
    return DaemonStatus(
      running: json['running'] as bool? ?? false,
      trayActive: json['tray_active'] as bool? ?? false,
      dbPath: json['db_path'] as String? ?? '',
      socketPath: json['socket_path'] as String? ?? '',
      toolsCount: (json['tools_count'] as num? ?? 0).toInt(),
      updatesAvailableCount:
          (json['updates_available_count'] as num? ?? 0).toInt(),
      pollIntervalSecs: (json['poll_interval_secs'] as num? ?? 21600).toInt(),
    );
  }
}
