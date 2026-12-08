use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::sync::{Arc, Mutex};

use anyhow::{Context, Result, anyhow};
use chrono::Utc;
use rusqlite::{Connection, OptionalExtension, params};

use crate::models::{
    BackupEditableField, BackupExportResult, BackupImportResult, DiscoveredArtifact, EditableField,
    EntryKind, MisbarBackupFile, PathCategory, PendingShellDiff, ResettableField,
    ShellModification, ToolBackupEntry, ToolDetails, ToolEditPatch, ToolRecord, TrackSource,
    TrackedPath,
};

#[derive(Clone)]
pub struct Database {
    conn: Arc<Mutex<Connection>>,
    db_path: String,
}

pub struct NewToolInput {
    pub raw_install_cmd: String,
    pub detected_name: String,
    pub detected_cli_cmd: Option<String>,
    pub detected_gui_cmd: Option<String>,
    pub detected_uninstall_cmd: Option<String>,
    pub detected_update_cmd: Option<String>,
    pub detected_version_cmd: Option<String>,
    pub detected_update_source: Option<String>,
    pub installed_version: Option<String>,
    pub artifacts: Vec<DiscoveredArtifact>,
    pub shell_diffs: Vec<PendingShellDiff>,
}

impl Database {
    pub fn open(path: &Path) -> Result<Self> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("failed to create db directory {}", parent.display()))?;
        }
        let conn = Connection::open(path)
            .with_context(|| format!("failed to open sqlite db at {}", path.display()))?;
        conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL;")?;
        let db = Self {
            conn: Arc::new(Mutex::new(conn)),
            db_path: path.to_string_lossy().to_string(),
        };
        db.migrate()?;
        Ok(db)
    }

    pub fn db_path(&self) -> &str {
        &self.db_path
    }

    fn migrate(&self) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS tools (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                raw_install_cmd TEXT NOT NULL,
                detected_name TEXT NOT NULL,
                custom_name TEXT,
                detected_cli_cmd TEXT,
                custom_cli_cmd TEXT,
                detected_gui_cmd TEXT,
                custom_gui_cmd TEXT,
                detected_uninstall_cmd TEXT,
                custom_uninstall_cmd TEXT,
                detected_update_cmd TEXT,
                custom_update_cmd TEXT,
                detected_version_cmd TEXT,
                custom_version_cmd TEXT,
                detected_update_source TEXT,
                custom_update_source TEXT,
                installed_version TEXT,
                latest_version TEXT,
                install_status TEXT NOT NULL DEFAULT 'installed',
                last_checked_at TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS tracked_paths (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                tool_id INTEGER NOT NULL REFERENCES tools(id) ON DELETE CASCADE,
                path TEXT NOT NULL,
                category TEXT NOT NULL,
                entry_kind TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                source TEXT NOT NULL,
                is_executable INTEGER NOT NULL DEFAULT 0,
                requires_root INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                UNIQUE(tool_id, path)
            );

            CREATE TABLE IF NOT EXISTS shell_modifications (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                tool_id INTEGER NOT NULL REFERENCES tools(id) ON DELETE CASCADE,
                shell_file TEXT NOT NULL,
                added_lines_json TEXT NOT NULL,
                before_sha256 TEXT NOT NULL,
                after_sha256 TEXT NOT NULL,
                created_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS install_runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                tool_id INTEGER REFERENCES tools(id) ON DELETE SET NULL,
                raw_cmd TEXT NOT NULL,
                script_sha256 TEXT,
                exit_code INTEGER,
                started_at TEXT NOT NULL,
                finished_at TEXT
            );
            "#,
        )?;
        // Idempotent migration for existing databases
        let has_status: bool = conn
            .prepare("PRAGMA table_info(tools)")?
            .query_map([], |row| row.get::<_, String>(1))?
            .filter_map(|r| r.ok())
            .any(|col| col == "install_status");
        if !has_status {
            conn.execute(
                "ALTER TABLE tools ADD COLUMN install_status TEXT NOT NULL DEFAULT 'installed'",
                [],
            )?;
        }
        Ok(())
    }

    pub fn insert_tool(&self, input: NewToolInput) -> Result<i64> {
        let now = Utc::now().to_rfc3339();
        let mut conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let tx = conn.transaction()?;

        tx.execute(
            r#"
            INSERT INTO tools (
                raw_install_cmd, detected_name,
                detected_cli_cmd, detected_gui_cmd,
                detected_uninstall_cmd, detected_update_cmd,
                detected_version_cmd, detected_update_source,
                installed_version, created_at, updated_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10)
            "#,
            params![
                input.raw_install_cmd,
                input.detected_name,
                input.detected_cli_cmd,
                input.detected_gui_cmd,
                input.detected_uninstall_cmd,
                input.detected_update_cmd,
                input.detected_version_cmd,
                input.detected_update_source,
                input.installed_version,
                now
            ],
        )?;
        let tool_id = tx.last_insert_rowid();

        for art in input.artifacts {
            tx.execute(
                r#"
                INSERT OR IGNORE INTO tracked_paths (
                    tool_id, path, category, entry_kind, size_bytes,
                    source, is_executable, requires_root, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, 'auto', ?6, ?7, ?8)
                "#,
                params![
                    tool_id,
                    art.path,
                    art.category.as_str(),
                    art.entry_kind.as_str(),
                    art.size_bytes as i64,
                    art.is_executable as i64,
                    art.requires_root as i64,
                    now
                ],
            )?;
        }

        for diff in input.shell_diffs {
            let lines_json = serde_json::to_string(&diff.added_lines)?;
            tx.execute(
                r#"
                INSERT INTO shell_modifications (
                    tool_id, shell_file, added_lines_json, before_sha256, after_sha256, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                "#,
                params![
                    tool_id,
                    diff.shell_file,
                    lines_json,
                    diff.before_sha256,
                    diff.after_sha256,
                    now
                ],
            )?;
        }

        tx.commit()?;
        Ok(tool_id)
    }

    pub fn merge_update_artifacts(
        &self,
        tool_id: i64,
        artifacts: Vec<DiscoveredArtifact>,
        shell_diffs: Vec<PendingShellDiff>,
        new_installed_version: Option<String>,
    ) -> Result<()> {
        let now = Utc::now().to_rfc3339();
        let mut conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let tx = conn.transaction()?;

        for art in artifacts {
            tx.execute(
                r#"
                INSERT INTO tracked_paths (
                    tool_id, path, category, entry_kind, size_bytes,
                    source, is_executable, requires_root, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, 'auto', ?6, ?7, ?8)
                ON CONFLICT(tool_id, path) DO UPDATE SET
                    size_bytes = excluded.size_bytes,
                    is_executable = excluded.is_executable
                "#,
                params![
                    tool_id,
                    art.path,
                    art.category.as_str(),
                    art.entry_kind.as_str(),
                    art.size_bytes as i64,
                    art.is_executable as i64,
                    art.requires_root as i64,
                    now
                ],
            )?;
        }

        for diff in shell_diffs {
            let lines_json = serde_json::to_string(&diff.added_lines)?;
            tx.execute(
                r#"
                INSERT INTO shell_modifications (
                    tool_id, shell_file, added_lines_json, before_sha256, after_sha256, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                "#,
                params![
                    tool_id,
                    diff.shell_file,
                    lines_json,
                    diff.before_sha256,
                    diff.after_sha256,
                    now
                ],
            )?;
        }

        if let Some(ver) = new_installed_version {
            tx.execute(
                "UPDATE tools SET installed_version = ?1, updated_at = ?2 WHERE id = ?3",
                params![ver, now, tool_id],
            )?;
        } else {
            tx.execute(
                "UPDATE tools SET updated_at = ?1 WHERE id = ?2",
                params![now, tool_id],
            )?;
        }

        tx.commit()?;
        Ok(())
    }

    pub fn record_install_run(
        &self,
        tool_id: Option<i64>,
        raw_cmd: &str,
        script_sha256: Option<&str>,
        exit_code: Option<i32>,
        started_at: &str,
        finished_at: Option<&str>,
    ) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute(
            r#"
            INSERT INTO install_runs (tool_id, raw_cmd, script_sha256, exit_code, started_at, finished_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            "#,
            params![tool_id, raw_cmd, script_sha256, exit_code, started_at, finished_at],
        )?;
        Ok(())
    }

    pub fn list_tools(&self) -> Result<Vec<ToolRecord>> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let mut stmt = conn.prepare(
            r#"
            SELECT
                t.id, t.raw_install_cmd,
                t.detected_name, t.custom_name,
                t.detected_cli_cmd, t.custom_cli_cmd,
                t.detected_gui_cmd, t.custom_gui_cmd,
                t.detected_uninstall_cmd, t.custom_uninstall_cmd,
                t.detected_update_cmd, t.custom_update_cmd,
                t.detected_version_cmd, t.custom_version_cmd,
                t.detected_update_source, t.custom_update_source,
                t.installed_version, t.latest_version, t.last_checked_at,
                t.created_at, t.updated_at,
                COALESCE((SELECT SUM(size_bytes) FROM tracked_paths tp WHERE tp.tool_id = t.id), 0) AS total_size,
                (SELECT COUNT(*) FROM tracked_paths tp WHERE tp.tool_id = t.id) AS path_count,
                t.install_status
            FROM tools t
            ORDER BY t.updated_at DESC, t.id DESC
            "#,
        )?;

        let rows = stmt.query_map([], row_to_tool_record)?;
        let mut tools = Vec::new();
        for row in rows {
            tools.push(row?);
        }
        Ok(tools)
    }

    pub fn get_tool(&self, tool_id: i64) -> Result<ToolRecord> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.query_row(
            r#"
            SELECT
                t.id, t.raw_install_cmd,
                t.detected_name, t.custom_name,
                t.detected_cli_cmd, t.custom_cli_cmd,
                t.detected_gui_cmd, t.custom_gui_cmd,
                t.detected_uninstall_cmd, t.custom_uninstall_cmd,
                t.detected_update_cmd, t.custom_update_cmd,
                t.detected_version_cmd, t.custom_version_cmd,
                t.detected_update_source, t.custom_update_source,
                t.installed_version, t.latest_version, t.last_checked_at,
                t.created_at, t.updated_at,
                COALESCE((SELECT SUM(size_bytes) FROM tracked_paths tp WHERE tp.tool_id = t.id), 0) AS total_size,
                (SELECT COUNT(*) FROM tracked_paths tp WHERE tp.tool_id = t.id) AS path_count,
                t.install_status
            FROM tools t
            WHERE t.id = ?1
            "#,
            params![tool_id],
            row_to_tool_record,
        )
        .optional()?
        .ok_or_else(|| anyhow!("tool {tool_id} not found"))
    }

    pub fn get_tool_details(&self, tool_id: i64) -> Result<ToolDetails> {
        let tool = self.get_tool(tool_id)?;
        let paths = self.list_tracked_paths(tool_id)?;
        let shell_modifications = self.list_shell_modifications(tool_id)?;
        Ok(ToolDetails {
            tool,
            paths,
            shell_modifications,
        })
    }

    pub fn list_tracked_paths(&self, tool_id: i64) -> Result<Vec<TrackedPath>> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let mut stmt = conn.prepare(
            r#"
            SELECT id, tool_id, path, category, entry_kind, size_bytes,
                   source, is_executable, requires_root, created_at
            FROM tracked_paths
            WHERE tool_id = ?1
            ORDER BY category ASC, path ASC
            "#,
        )?;
        let rows = stmt.query_map(params![tool_id], |row| {
            let path_str: String = row.get(2)?;
            let exists_on_disk = fs::symlink_metadata(&path_str).is_ok();
            let category_s: String = row.get(3)?;
            let kind_s: String = row.get(4)?;
            let source_s: String = row.get(6)?;
            Ok(TrackedPath {
                id: row.get(0)?,
                tool_id: row.get(1)?,
                path: path_str,
                category: PathCategory::from_str(&category_s),
                entry_kind: EntryKind::from_str(&kind_s),
                size_bytes: row.get::<_, i64>(5)?.max(0) as u64,
                source: TrackSource::from_str(&source_s),
                is_executable: row.get::<_, i64>(7)? != 0,
                requires_root: row.get::<_, i64>(8)? != 0,
                exists_on_disk,
                created_at: row.get(9)?,
            })
        })?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r?);
        }
        Ok(out)
    }

    pub fn list_shell_modifications(&self, tool_id: i64) -> Result<Vec<ShellModification>> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let mut stmt = conn.prepare(
            r#"
            SELECT id, tool_id, shell_file, added_lines_json, before_sha256, after_sha256, created_at
            FROM shell_modifications
            WHERE tool_id = ?1
            ORDER BY id ASC
            "#,
        )?;
        let rows = stmt.query_map(params![tool_id], |row| {
            let json_str: String = row.get(3)?;
            let added_lines: Vec<String> = serde_json::from_str(&json_str).unwrap_or_default();
            Ok(ShellModification {
                id: row.get(0)?,
                tool_id: row.get(1)?,
                shell_file: row.get(2)?,
                added_lines,
                before_sha256: row.get(4)?,
                after_sha256: row.get(5)?,
                created_at: row.get(6)?,
            })
        })?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r?);
        }
        Ok(out)
    }

    pub fn add_manual_path(&self, tool_id: i64, raw_path: &str, category_override: Option<PathCategory>) -> Result<TrackedPath> {
        let expanded = expand_tilde(raw_path.trim());
        let p = Path::new(&expanded);
        let meta = fs::symlink_metadata(p).ok();
        let entry_kind = match &meta {
            Some(m) if m.file_type().is_symlink() => EntryKind::Symlink,
            Some(m) if m.is_dir() => EntryKind::Dir,
            _ => EntryKind::File,
        };
        let size_bytes = match &meta {
            Some(m) if m.is_file() => m.len(),
            Some(m) if m.is_dir() => dir_size_bytes(p),
            _ => 0,
        };
        let is_executable = meta
            .as_ref()
            .map(|m| m.is_file() && (m.permissions().mode() & 0o111 != 0))
            .unwrap_or(false);
        let category = category_override.unwrap_or_else(|| categorize_path(&expanded, is_executable));
        let requires_root = path_requires_root(&expanded);
        let now = Utc::now().to_rfc3339();

        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute(
            r#"
            INSERT INTO tracked_paths (
                tool_id, path, category, entry_kind, size_bytes,
                source, is_executable, requires_root, created_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, 'manual', ?6, ?7, ?8)
            ON CONFLICT(tool_id, path) DO UPDATE SET
                category = excluded.category,
                entry_kind = excluded.entry_kind,
                size_bytes = excluded.size_bytes,
                is_executable = excluded.is_executable,
                requires_root = excluded.requires_root
            "#,
            params![
                tool_id,
                expanded,
                category.as_str(),
                entry_kind.as_str(),
                size_bytes as i64,
                is_executable as i64,
                requires_root as i64,
                now
            ],
        )?;
        let id = conn.last_insert_rowid();
        Ok(TrackedPath {
            id,
            tool_id,
            path: expanded,
            category,
            entry_kind,
            size_bytes,
            source: TrackSource::Manual,
            is_executable,
            requires_root,
            exists_on_disk: meta.is_some(),
            created_at: now,
        })
    }

    /// Removes a path from tracking only; never deletes files on disk.
    pub fn untrack_path(&self, tool_id: i64, path_id: i64) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute(
            "DELETE FROM tracked_paths WHERE id = ?1 AND tool_id = ?2",
            params![path_id, tool_id],
        )?;
        Ok(())
    }

    pub fn update_tool_fields(&self, tool_id: i64, patch: ToolEditPatch) -> Result<ToolRecord> {
        let now = Utc::now().to_rfc3339();
        {
            let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
            if let Some(name_opt) = patch.name {
                conn.execute(
                    "UPDATE tools SET custom_name = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(name_opt), now, tool_id],
                )?;
            }
            if let Some(v) = patch.cli_cmd {
                conn.execute(
                    "UPDATE tools SET custom_cli_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            if let Some(v) = patch.gui_cmd {
                conn.execute(
                    "UPDATE tools SET custom_gui_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            if let Some(v) = patch.uninstall_cmd {
                conn.execute(
                    "UPDATE tools SET custom_uninstall_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            if let Some(v) = patch.update_cmd {
                conn.execute(
                    "UPDATE tools SET custom_update_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            if let Some(v) = patch.version_cmd {
                conn.execute(
                    "UPDATE tools SET custom_version_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            if let Some(v) = patch.update_source {
                conn.execute(
                    "UPDATE tools SET custom_update_source = ?1, updated_at = ?2 WHERE id = ?3",
                    params![clean_opt(v), now, tool_id],
                )?;
            }
            // Only modify raw_install_cmd when user explicitly supplies it
            if let Some(raw_cmd) = patch.raw_install_cmd {
                conn.execute(
                    "UPDATE tools SET raw_install_cmd = ?1, updated_at = ?2 WHERE id = ?3",
                    params![raw_cmd, now, tool_id],
                )?;
            }
        }
        self.get_tool(tool_id)
    }

    pub fn reset_field(&self, tool_id: i64, field: ResettableField) -> Result<ToolRecord> {
        let col = match field {
            ResettableField::Name => "custom_name",
            ResettableField::CliCmd => "custom_cli_cmd",
            ResettableField::GuiCmd => "custom_gui_cmd",
            ResettableField::UninstallCmd => "custom_uninstall_cmd",
            ResettableField::UpdateCmd => "custom_update_cmd",
            ResettableField::VersionCmd => "custom_version_cmd",
            ResettableField::UpdateSource => "custom_update_source",
        };
        let now = Utc::now().to_rfc3339();
        {
            let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
            let sql = format!("UPDATE tools SET {col} = NULL, updated_at = ?1 WHERE id = ?2");
            conn.execute(&sql, params![now, tool_id])?;
        }
        self.get_tool(tool_id)
    }

    pub fn set_installed_version(&self, tool_id: i64, version: Option<String>) -> Result<()> {
        let now = Utc::now().to_rfc3339();
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute(
            "UPDATE tools SET installed_version = ?1, updated_at = ?2 WHERE id = ?3",
            params![version, now, tool_id],
        )?;
        Ok(())
    }

    pub fn set_latest_version(&self, tool_id: i64, latest: Option<String>) -> Result<()> {
        let now = Utc::now().to_rfc3339();
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute(
            "UPDATE tools SET latest_version = ?1, last_checked_at = ?2, updated_at = ?2 WHERE id = ?3",
            params![latest, now, tool_id],
        )?;
        Ok(())
    }

    pub fn delete_tool_record(&self, tool_id: i64) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        conn.execute("DELETE FROM tools WHERE id = ?1", params![tool_id])?;
        Ok(())
    }

    /// Recomputes on-disk sizes for all tracked paths of a tool.
    pub fn refresh_sizes(&self, tool_id: i64) -> Result<()> {
        let paths = self.list_tracked_paths(tool_id)?;
        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        for item in paths {
            let p = Path::new(&item.path);
            let new_size = match fs::symlink_metadata(p) {
                Ok(m) if m.is_file() => m.len(),
                Ok(m) if m.is_dir() && crate::tracker::is_package_subtree_root(&item.path) => {
                    dir_size_bytes(p)
                }
                _ => 0,
            };
            conn.execute(
                "UPDATE tracked_paths SET size_bytes = ?1 WHERE id = ?2",
                params![new_size as i64, item.id],
            )?;
        }
        Ok(())
    }

    /// Cleans noisy browser/DE paths and nested package subfiles from `tracked_paths` and re-runs binary/version inference
    /// for a tool without modifying `raw_install_cmd` or any user `custom_*` overrides.
    pub fn redetect_tool_metadata(&self, tool_id: i64) -> Result<ToolDetails> {
        let details = self.get_tool_details(tool_id)?;
        let raw_cmd = details.tool.raw_install_cmd.clone();
        let script_url = crate::installer::extract_first_url(&raw_cmd);

        let mut kept_artifacts: Vec<DiscoveredArtifact> = Vec::new();
        {
            let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
            for tp in &details.paths {
                if tp.source == TrackSource::Auto
                    && (crate::tracker::is_noise_path(&tp.path, &[])
                        || crate::tracker::is_inside_package_subtree(&tp.path))
                {
                    conn.execute("DELETE FROM tracked_paths WHERE id = ?1", params![tp.id])?;
                    continue;
                }
                kept_artifacts.push(DiscoveredArtifact {
                    path: tp.path.clone(),
                    category: tp.category,
                    entry_kind: tp.entry_kind,
                    size_bytes: tp.size_bytes,
                    is_executable: tp.is_executable,
                    requires_root: tp.requires_root,
                });
            }
        }

        let before_len = kept_artifacts.len();
        crate::tracker::supplement_existing_binaries(
            &mut kept_artifacts,
            &raw_cmd,
            script_url.as_deref(),
        );
        let now = Utc::now().to_rfc3339();
        if kept_artifacts.len() > before_len {
            let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
            for art in &kept_artifacts[before_len..] {
                conn.execute(
                    r#"
                    INSERT OR IGNORE INTO tracked_paths (
                        tool_id, path, category, entry_kind, size_bytes,
                        source, is_executable, requires_root, created_at
                    ) VALUES (?1, ?2, ?3, ?4, ?5, 'auto', ?6, ?7, ?8)
                    "#,
                    params![
                        tool_id,
                        art.path,
                        art.category.as_str(),
                        art.entry_kind.as_str(),
                        art.size_bytes as i64,
                        art.is_executable as i64,
                        art.requires_root as i64,
                        now
                    ],
                )?;
            }
        }

        let meta = crate::tracker::infer_tool_metadata(
            &raw_cmd,
            script_url.as_deref(),
            None,
            &kept_artifacts,
        );
        let effective_vcmd = details
            .tool
            .version_cmd
            .custom
            .clone()
            .or_else(|| meta.version_cmd.clone());
        let detected_ver = effective_vcmd
            .as_deref()
            .and_then(|v| crate::runner::detect_version_from_command(v).ok().flatten());

        {
            let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
            conn.execute(
                r#"
                UPDATE tools SET
                    detected_name = ?1,
                    detected_cli_cmd = ?2,
                    detected_gui_cmd = ?3,
                    detected_uninstall_cmd = ?4,
                    detected_update_cmd = COALESCE(?5, detected_update_cmd),
                    detected_version_cmd = ?6,
                    detected_update_source = COALESCE(?7, detected_update_source),
                    installed_version = COALESCE(?8, installed_version),
                    latest_version = CASE
                        WHEN latest_version = '127.0.0' OR latest_version = '0.0.0' THEN NULL
                        ELSE latest_version
                    END,
                    updated_at = ?9
                WHERE id = ?10
                "#,
                params![
                    meta.name,
                    meta.cli_cmd,
                    meta.gui_cmd,
                    meta.uninstall_cmd,
                    meta.update_cmd,
                    meta.version_cmd,
                    meta.update_source,
                    detected_ver,
                    now,
                    tool_id
                ],
            )?;
        }

        self.get_tool_details(tool_id)
    }

    /// Upgrades a `pending_install` restored tool to `installed` after PTY install finishes.
    pub fn complete_pending_install(&self, tool_id: i64, input: NewToolInput) -> Result<()> {
        let now = Utc::now().to_rfc3339();
        let mut conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        let tx = conn.transaction()?;

        tx.execute(
            r#"
            UPDATE tools SET
                detected_name = ?1,
                detected_cli_cmd = ?2,
                detected_gui_cmd = ?3,
                detected_uninstall_cmd = ?4,
                detected_update_cmd = COALESCE(?5, detected_update_cmd),
                detected_version_cmd = ?6,
                detected_update_source = COALESCE(?7, detected_update_source),
                installed_version = ?8,
                install_status = 'installed',
                updated_at = ?9
            WHERE id = ?10
            "#,
            params![
                input.detected_name,
                input.detected_cli_cmd,
                input.detected_gui_cmd,
                input.detected_uninstall_cmd,
                input.detected_update_cmd,
                input.detected_version_cmd,
                input.detected_update_source,
                input.installed_version,
                now,
                tool_id
            ],
        )?;

        for art in input.artifacts {
            tx.execute(
                r#"
                INSERT OR IGNORE INTO tracked_paths (
                    tool_id, path, category, entry_kind, size_bytes,
                    source, is_executable, requires_root, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, 'auto', ?6, ?7, ?8)
                "#,
                params![
                    tool_id,
                    art.path,
                    art.category.as_str(),
                    art.entry_kind.as_str(),
                    art.size_bytes as i64,
                    art.is_executable as i64,
                    art.requires_root as i64,
                    now
                ],
            )?;
        }

        for diff in input.shell_diffs {
            let lines_json = serde_json::to_string(&diff.added_lines)?;
            tx.execute(
                r#"
                INSERT INTO shell_modifications (
                    tool_id, shell_file, added_lines_json, before_sha256, after_sha256, created_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                "#,
                params![
                    tool_id,
                    diff.shell_file,
                    lines_json,
                    diff.before_sha256,
                    diff.after_sha256,
                    now
                ],
            )?;
        }

        tx.commit()?;
        Ok(())
    }

    /// Exports only portable tool commands & configuration to a JSON backup file.
    pub fn export_backup(&self, out_path: &Path) -> Result<BackupExportResult> {
        let tools = self.list_tools()?;
        let entries: Vec<ToolBackupEntry> = tools
            .iter()
            .map(|t| ToolBackupEntry {
                raw_install_cmd: t.raw_install_cmd.clone(),
                name: BackupEditableField {
                    detected: t.name.detected.clone(),
                    custom: t.name.custom.clone(),
                },
                cli_cmd: BackupEditableField {
                    detected: t.cli_cmd.detected.clone(),
                    custom: t.cli_cmd.custom.clone(),
                },
                gui_cmd: BackupEditableField {
                    detected: t.gui_cmd.detected.clone(),
                    custom: t.gui_cmd.custom.clone(),
                },
                uninstall_cmd: BackupEditableField {
                    detected: t.uninstall_cmd.detected.clone(),
                    custom: t.uninstall_cmd.custom.clone(),
                },
                update_cmd: BackupEditableField {
                    detected: t.update_cmd.detected.clone(),
                    custom: t.update_cmd.custom.clone(),
                },
                version_cmd: BackupEditableField {
                    detected: t.version_cmd.detected.clone(),
                    custom: t.version_cmd.custom.clone(),
                },
                update_source: BackupEditableField {
                    detected: t.update_source.detected.clone(),
                    custom: t.update_source.custom.clone(),
                },
            })
            .collect();

        let backup = MisbarBackupFile {
            format_version: 1,
            app_version: "1.0.0".to_string(),
            exported_at: Utc::now().to_rfc3339(),
            tools: entries,
        };
        if let Some(parent) = out_path.parent() {
            fs::create_dir_all(parent)?;
        }
        let json = serde_json::to_string_pretty(&backup)?;
        fs::write(out_path, json)?;

        Ok(BackupExportResult {
            path: out_path.to_string_lossy().to_string(),
            tools_count: backup.tools.len(),
        })
    }

    /// Imports tool commands from a JSON backup file as `pending_install` items.
    pub fn import_backup(&self, in_path: &Path) -> Result<BackupImportResult> {
        let text = fs::read_to_string(in_path)
            .with_context(|| format!("failed reading backup file {}", in_path.display()))?;
        let backup: MisbarBackupFile = serde_json::from_str(&text)
            .with_context(|| "invalid Misbar backup JSON format")?;

        let existing_cmds: std::collections::HashSet<String> = self
            .list_tools()?
            .into_iter()
            .map(|t| t.raw_install_cmd)
            .collect();

        let now = Utc::now().to_rfc3339();
        let mut imported_count = 0usize;
        let mut skipped_count = 0usize;

        let conn = self.conn.lock().map_err(|_| anyhow!("db mutex poisoned"))?;
        for entry in backup.tools {
            if entry.raw_install_cmd.trim().is_empty()
                || existing_cmds.contains(&entry.raw_install_cmd)
            {
                skipped_count += 1;
                continue;
            }
            let det_name = entry
                .name
                .detected
                .unwrap_or_else(|| "restored-tool".to_string());
            conn.execute(
                r#"
                INSERT INTO tools (
                    raw_install_cmd,
                    detected_name, custom_name,
                    detected_cli_cmd, custom_cli_cmd,
                    detected_gui_cmd, custom_gui_cmd,
                    detected_uninstall_cmd, custom_uninstall_cmd,
                    detected_update_cmd, custom_update_cmd,
                    detected_version_cmd, custom_version_cmd,
                    detected_update_source, custom_update_source,
                    installed_version, install_status, created_at, updated_at
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, NULL, 'pending_install', ?16, ?16)
                "#,
                params![
                    entry.raw_install_cmd,
                    det_name,
                    entry.name.custom,
                    entry.cli_cmd.detected,
                    entry.cli_cmd.custom,
                    entry.gui_cmd.detected,
                    entry.gui_cmd.custom,
                    entry.uninstall_cmd.detected,
                    entry.uninstall_cmd.custom,
                    entry.update_cmd.detected,
                    entry.update_cmd.custom,
                    entry.version_cmd.detected,
                    entry.version_cmd.custom,
                    entry.update_source.detected,
                    entry.update_source.custom,
                    now
                ],
            )?;
            imported_count += 1;
        }

        Ok(BackupImportResult {
            imported_count,
            skipped_count,
        })
    }
}

fn clean_opt(opt: Option<String>) -> Option<String> {
    opt.and_then(|s| {
        let t = s.trim();
        if t.is_empty() {
            None
        } else {
            Some(s)
        }
    })
}

fn row_to_tool_record(row: &rusqlite::Row<'_>) -> rusqlite::Result<ToolRecord> {
    let installed_version: Option<String> = row.get(16)?;
    let latest_version: Option<String> = row.get(17)?;
    let install_status: String = row.get(23)?;
    let update_available = install_status == "installed"
        && is_newer_version(installed_version.as_deref(), latest_version.as_deref());

    Ok(ToolRecord {
        id: row.get(0)?,
        raw_install_cmd: row.get(1)?,
        name: EditableField::from_pair(Some(row.get(2)?), row.get(3)?),
        cli_cmd: EditableField::from_pair(row.get(4)?, row.get(5)?),
        gui_cmd: EditableField::from_pair(row.get(6)?, row.get(7)?),
        uninstall_cmd: EditableField::from_pair(row.get(8)?, row.get(9)?),
        update_cmd: EditableField::from_pair(row.get(10)?, row.get(11)?),
        version_cmd: EditableField::from_pair(row.get(12)?, row.get(13)?),
        update_source: EditableField::from_pair(row.get(14)?, row.get(15)?),
        installed_version,
        latest_version,
        update_available,
        install_status,
        last_checked_at: row.get(18)?,
        created_at: row.get(19)?,
        updated_at: row.get(20)?,
        total_size_bytes: row.get::<_, i64>(21)?.max(0) as u64,
        tracked_paths_count: row.get::<_, i64>(22)?.max(0) as usize,
    })
}

pub fn is_newer_version(installed: Option<&str>, latest: Option<&str>) -> bool {
    let (Some(inst), Some(lat)) = (installed, latest) else {
        return false;
    };
    let norm = |s: &str| s.trim().trim_start_matches(['v', 'V']).to_string();
    let a = norm(inst);
    let b = norm(lat);
    if a.is_empty() || b.is_empty() || a == b {
        return false;
    }
    let parse_parts = |s: &str| -> Vec<u64> {
        s.split(|c: char| !c.is_ascii_digit())
            .filter(|p| !p.is_empty())
            .filter_map(|p| p.parse::<u64>().ok())
            .collect()
    };
    let pa = parse_parts(&a);
    let pb = parse_parts(&b);
    if !pa.is_empty() && !pb.is_empty() {
        let len = pa.len().max(pb.len());
        for i in 0..len {
            let va = *pa.get(i).unwrap_or(&0);
            let vb = *pb.get(i).unwrap_or(&0);
            if vb > va {
                return true;
            }
            if vb < va {
                return false;
            }
        }
        return false;
    }
    a != b
}

pub fn expand_tilde(path: &str) -> String {
    if let Some(rest) = path.strip_prefix("~/")
        && let Ok(home) = std::env::var("HOME")
    {
        return format!("{home}/{rest}");
    }
    path.to_string()
}

pub fn categorize_path(path: &str, is_executable: bool) -> PathCategory {
    if path.ends_with(".desktop") {
        return PathCategory::Desktop;
    }
    if path.contains("/.cache/") || path.starts_with("/var/cache/") {
        return PathCategory::Cache;
    }
    if path.contains("/.config/") || path.starts_with("/etc/") {
        return PathCategory::Config;
    }
    if is_executable
        || path.contains("/bin/")
        || path.contains("/sbin/")
        || path.contains("/.cargo/bin/")
    {
        return PathCategory::Binary;
    }
    if path.contains("/.local/share/") || path.contains("/usr/share/") || path.contains("/usr/local/share/") {
        return PathCategory::Data;
    }
    PathCategory::Other
}

pub fn path_requires_root(path: &str) -> bool {
    if let Ok(home) = std::env::var("HOME")
        && path.starts_with(&home)
    {
        return false;
    }
    path.starts_with("/usr/")
        || path.starts_with("/opt/")
        || path.starts_with("/etc/")
        || path.starts_with("/var/")
}

pub fn dir_size_bytes(path: &Path) -> u64 {
    let mut total = 0u64;
    let Ok(entries) = fs::read_dir(path) else {
        return 0;
    };
    for entry in entries.flatten() {
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if meta.is_file() {
            total = total.saturating_add(meta.len());
        } else if meta.is_dir() {
            total = total.saturating_add(dir_size_bytes(&entry.path()));
        }
    }
    total
}
