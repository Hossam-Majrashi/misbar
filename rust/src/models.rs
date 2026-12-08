use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PathCategory {
    Binary,
    Config,
    Data,
    Cache,
    Desktop,
    Other,
}

impl PathCategory {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Binary => "binary",
            Self::Config => "config",
            Self::Data => "data",
            Self::Cache => "cache",
            Self::Desktop => "desktop",
            Self::Other => "other",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s {
            "binary" => Self::Binary,
            "config" => Self::Config,
            "data" => Self::Data,
            "cache" => Self::Cache,
            "desktop" => Self::Desktop,
            _ => Self::Other,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EntryKind {
    File,
    Dir,
    Symlink,
}

impl EntryKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::File => "file",
            Self::Dir => "dir",
            Self::Symlink => "symlink",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s {
            "dir" => Self::Dir,
            "symlink" => Self::Symlink,
            _ => Self::File,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TrackSource {
    Auto,
    Manual,
}

impl TrackSource {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Manual => "manual",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s {
            "manual" => Self::Manual,
            _ => Self::Auto,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EditableField {
    pub detected: Option<String>,
    pub custom: Option<String>,
    pub effective: Option<String>,
    pub is_custom: bool,
}

impl EditableField {
    pub fn from_pair(detected: Option<String>, custom: Option<String>) -> Self {
        let is_custom = custom.is_some();
        let effective = custom.clone().or_else(|| detected.clone());
        Self {
            detected,
            custom,
            effective,
            is_custom,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolRecord {
    pub id: i64,
    /// Stored verbatim as pasted by the user; Misbar never mutates it automatically.
    pub raw_install_cmd: String,
    pub name: EditableField,
    pub cli_cmd: EditableField,
    pub gui_cmd: EditableField,
    pub uninstall_cmd: EditableField,
    pub update_cmd: EditableField,
    pub version_cmd: EditableField,
    pub update_source: EditableField,
    pub installed_version: Option<String>,
    pub latest_version: Option<String>,
    pub update_available: bool,
    pub install_status: String,
    pub last_checked_at: Option<String>,
    pub total_size_bytes: u64,
    pub tracked_paths_count: usize,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrackedPath {
    pub id: i64,
    pub tool_id: i64,
    pub path: String,
    pub category: PathCategory,
    pub entry_kind: EntryKind,
    pub size_bytes: u64,
    pub source: TrackSource,
    pub is_executable: bool,
    pub requires_root: bool,
    pub exists_on_disk: bool,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShellModification {
    pub id: i64,
    pub tool_id: i64,
    pub shell_file: String,
    pub added_lines: Vec<String>,
    pub before_sha256: String,
    pub after_sha256: String,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolDetails {
    pub tool: ToolRecord,
    pub paths: Vec<TrackedPath>,
    pub shell_modifications: Vec<ShellModification>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScriptPreview {
    pub raw_install_cmd: String,
    pub previewable: bool,
    pub preview_is_metadata_only: bool,
    pub package_kind: String,
    pub script_url: Option<String>,
    pub interpreter: Option<String>,
    pub interpreter_args: Vec<String>,
    pub script_content: Option<String>,
    pub script_sha256: Option<String>,
    pub uses_sudo: bool,
    pub touches_shell_rc: Vec<String>,
    pub warning: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolEditPatch {
    pub name: Option<Option<String>>,
    pub cli_cmd: Option<Option<String>>,
    pub gui_cmd: Option<Option<String>>,
    pub uninstall_cmd: Option<Option<String>>,
    pub update_cmd: Option<Option<String>>,
    pub version_cmd: Option<Option<String>>,
    pub update_source: Option<Option<String>>,
    /// Only changed when the user explicitly unlocks and modifies the stored install command.
    pub raw_install_cmd: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResettableField {
    Name,
    CliCmd,
    GuiCmd,
    UninstallCmd,
    UpdateCmd,
    VersionCmd,
    UpdateSource,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CommandTestResult {
    pub command: String,
    pub exit_code: i32,
    pub stdout: String,
    pub stderr: String,
    pub success: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UninstallPlanItem {
    pub path_id: i64,
    pub path: String,
    pub entry_kind: EntryKind,
    pub size_bytes: u64,
    pub requires_root: bool,
    pub will_delete: bool,
    pub skip_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UninstallPlan {
    pub tool_id: i64,
    pub tool_name: String,
    pub tool_uninstall_cmd: Option<String>,
    pub items: Vec<UninstallPlanItem>,
    pub shell_modifications: Vec<ShellModification>,
    pub requires_root_confirmation: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UninstallReport {
    pub ran_tool_uninstaller: bool,
    pub tool_uninstaller_exit: Option<i32>,
    pub deleted_paths: Vec<String>,
    pub skipped_paths: Vec<(String, String)>,
    pub reverted_shell_files: Vec<String>,
    pub errors: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PtySessionSnapshot {
    pub session_id: String,
    pub running: bool,
    pub cancelled: bool,
    pub cleaned_paths_count: usize,
    pub exit_code: Option<i32>,
    pub output_chunks: Vec<String>,
    pub discovered_paths: Vec<DiscoveredArtifact>,
    pub shell_diffs: Vec<PendingShellDiff>,
    pub tool_id: Option<i64>,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiscoveredArtifact {
    pub path: String,
    pub category: PathCategory,
    pub entry_kind: EntryKind,
    pub size_bytes: u64,
    pub is_executable: bool,
    pub requires_root: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingShellDiff {
    pub shell_file: String,
    pub added_lines: Vec<String>,
    pub before_sha256: String,
    pub after_sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UpdateCheckReport {
    pub checked_tools: usize,
    pub updates_found: Vec<ToolUpdateInfo>,
    #[serde(default)]
    pub no_version_source_tools: Vec<String>,
    pub errors: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolUpdateInfo {
    pub tool_id: i64,
    pub tool_name: String,
    pub installed_version: Option<String>,
    pub latest_version: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DaemonStatus {
    pub running: bool,
    pub tray_active: bool,
    pub db_path: String,
    pub socket_path: String,
    pub tools_count: usize,
    pub updates_available_count: usize,
    pub poll_interval_secs: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupEditableField {
    pub detected: Option<String>,
    pub custom: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolBackupEntry {
    pub raw_install_cmd: String,
    pub name: BackupEditableField,
    pub cli_cmd: BackupEditableField,
    pub gui_cmd: BackupEditableField,
    pub uninstall_cmd: BackupEditableField,
    pub update_cmd: BackupEditableField,
    pub version_cmd: BackupEditableField,
    pub update_source: BackupEditableField,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MisbarBackupFile {
    pub format_version: u32,
    pub app_version: String,
    pub exported_at: String,
    pub tools: Vec<ToolBackupEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupExportResult {
    pub path: String,
    pub tools_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupImportResult {
    pub imported_count: usize,
    pub skipped_count: usize,
}
