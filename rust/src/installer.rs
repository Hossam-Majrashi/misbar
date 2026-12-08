use std::collections::HashMap;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::thread;

use anyhow::{Context, Result, anyhow};
use chrono::Utc;
use portable_pty::{CommandBuilder, MasterPty, PtySize, native_pty_system};
use regex::Regex;

use crate::db::{Database, NewToolInput};
use crate::models::{
    DiscoveredArtifact, EntryKind, PendingShellDiff, PtySessionSnapshot, ScriptPreview,
    ShellModification,
};
use crate::runner::{detect_version_from_command, verify_command_is_registered};
use crate::tracker::{
    FilesystemSnapshot, LiveInotifyTracker, infer_tool_metadata, parse_npm_package_name,
    sha256_hex, supplement_existing_binaries,
};
use crate::uninstaller::revert_shell_modification;

pub struct PtySession {
    pub id: String,
    pub running: bool,
    pub cancelled: bool,
    pub cleaned_paths_count: usize,
    pub exit_code: Option<i32>,
    pub output_chunks: Vec<String>,
    pub discovered_paths: Vec<DiscoveredArtifact>,
    pub shell_diffs: Vec<PendingShellDiff>,
    pub tool_id: Option<i64>,
    pub error: Option<String>,
    recent_tail: String,
    process_id: Option<u32>,
    writer: Option<Box<dyn Write + Send>>,
    master: Option<Box<dyn MasterPty + Send>>,
}

#[derive(Clone)]
pub struct PtyManager {
    sessions: Arc<Mutex<HashMap<String, Arc<Mutex<PtySession>>>>>,
    runtime_dir: PathBuf,
    excluded_prefixes: Vec<String>,
}

impl PtyManager {
    pub fn new(runtime_dir: PathBuf, excluded_prefixes: Vec<String>) -> Self {
        let _ = fs::create_dir_all(&runtime_dir);
        Self {
            sessions: Arc::new(Mutex::new(HashMap::new())),
            runtime_dir,
            excluded_prefixes,
        }
    }

    pub async fn preview_install_command(&self, raw_install_cmd: &str) -> Result<ScriptPreview> {
        let trimmed = raw_install_cmd.trim();
        if trimmed.is_empty() {
            return Err(anyhow!("install command cannot be empty"));
        }

        // 1. Check npm / npx commands first
        if let Some(pkg) = parse_npm_package_name(trimmed) {
            return self.preview_npm_command(trimmed, &pkg).await;
        }

        // 2. Check curl | sh / wget | bash patterns
        let Some(parsed) = parse_curl_pipe_command(trimmed) else {
            let uses_sudo = contains_privilege_escalation(trimmed);
            let touches_shell_rc = detect_shell_rc_mentions(trimmed);
            return Ok(ScriptPreview {
                raw_install_cmd: raw_install_cmd.to_string(),
                previewable: false,
                preview_is_metadata_only: false,
                package_kind: "shell".to_string(),
                script_url: extract_first_url(trimmed),
                interpreter: None,
                interpreter_args: Vec::new(),
                script_content: None,
                script_sha256: None,
                uses_sudo,
                touches_shell_rc,
                warning: Some(
                    "أمر مركّب لا يطابق نمط curl|sh أو npm/npx البسيط؛ ستشغّله الطرفية مباشرة بعد تأكيدك."
                        .to_string(),
                ),
            });
        };

        let body = fetch_script_text(&parsed.url).await?;
        let sha = sha256_hex(body.as_bytes());
        let uses_sudo = contains_privilege_escalation(&body) || contains_privilege_escalation(trimmed);
        let touches_shell_rc = detect_shell_rc_mentions(&body);

        Ok(ScriptPreview {
            raw_install_cmd: raw_install_cmd.to_string(),
            previewable: true,
            preview_is_metadata_only: false,
            package_kind: "curl".to_string(),
            script_url: Some(parsed.url),
            interpreter: Some(parsed.interpreter),
            interpreter_args: parsed.args,
            script_content: Some(body),
            script_sha256: Some(sha),
            uses_sudo,
            touches_shell_rc,
            warning: None,
        })
    }

    async fn preview_npm_command(&self, raw_cmd: &str, pkg: &str) -> Result<ScriptPreview> {
        let is_npx = raw_cmd.trim_start().starts_with("npx");
        let kind = if is_npx { "npx" } else { "npm" };
        let registry_url = format!("https://registry.npmjs.org/{pkg}/latest");
        let client = reqwest::Client::builder()
            .user_agent("misbar/0.1")
            .timeout(std::time::Duration::from_secs(12))
            .build()?;

        let mut summary_lines = vec![
            format!("# Misbar {kind} Package Preview"),
            format!("Command : {raw_cmd}"),
            format!("Package : {pkg}"),
            format!("Registry: {registry_url}"),
        ];

        let mut sha = None;
        let mut warning = None;
        match probe_npm_prefix_global() {
            Ok(prefix) => summary_lines.push(format!("Prefix  : {prefix}")),
            Err(diag) => {
                summary_lines.push(format!("Prefix  : unavailable ({diag})"));
                warning = Some(format_npm_preflight_warning(&diag));
            }
        }

        match client.get(&registry_url).send().await {
            Ok(resp) if resp.status().is_success() => {
                if let Ok(json) = resp.json::<serde_json::Value>().await {
                    let ver = json.get("version").and_then(|v| v.as_str()).unwrap_or("?");
                    let desc = json.get("description").and_then(|v| v.as_str()).unwrap_or("");
                    let license = json.get("license").and_then(|v| v.as_str()).unwrap_or("-");
                    summary_lines.push(format!("Version : {ver}"));
                    summary_lines.push(format!("License : {license}"));
                    if !desc.is_empty() {
                        summary_lines.push(format!("Summary : {desc}"));
                    }
                    if let Some(bins) = json.get("bin") {
                        summary_lines.push(format!("Bins    : {bins}"));
                    }
                    if let Some(scripts) = json.get("scripts").and_then(|v| v.as_object()) {
                        let lifecycle: Vec<String> = ["preinstall", "install", "postinstall", "prepare"]
                            .iter()
                            .filter_map(|k| {
                                scripts
                                    .get(*k)
                                    .and_then(|v| v.as_str())
                                    .map(|cmd| format!("{k}: {cmd}"))
                            })
                            .collect();
                        if !lifecycle.is_empty() {
                            warning = merge_warnings(
                                warning,
                                Some(
                                    "الحزمة تحتوي سكربتات تثبيت (lifecycle) ستُنفَّذ أثناء التثبيت داخل PTY."
                                        .to_string(),
                                ),
                            );
                            summary_lines.push(format!("Scripts : {}", lifecycle.join(" | ")));
                        }
                    }
                    sha = Some(sha256_hex(summary_lines.join("\n").as_bytes()));
                }
            }
            _ => {
                warning = merge_warnings(
                    warning,
                    Some(
                        "تعذر جلب بيانات الحزمة من registry.npmjs.org؛ ستُنفَّذ مباشرة عبر الطرفية بعد تأكيدك."
                            .to_string(),
                    ),
                );
            }
        }

        Ok(ScriptPreview {
            raw_install_cmd: raw_cmd.to_string(),
            previewable: true,
            preview_is_metadata_only: true,
            package_kind: kind.to_string(),
            script_url: Some(registry_url),
            interpreter: None,
            interpreter_args: Vec::new(),
            script_content: Some(summary_lines.join("\n")),
            script_sha256: sha,
            uses_sudo: contains_privilege_escalation(raw_cmd),
            touches_shell_rc: Vec::new(),
            warning,
        })
    }

    /// Starts an interactive PTY installation session.
    /// When `verified_script` is provided, executes that exact inspected script rather than re-fetching from the network (prevents TOCTOU).
    pub fn start_install_session(
        &self,
        db: Database,
        raw_install_cmd: String,
        verified_script: Option<String>,
        expected_sha256: Option<String>,
        script_url: Option<String>,
        interpreter: Option<String>,
        interpreter_args: Vec<String>,
        update_tool_id: Option<i64>,
    ) -> Result<String> {
        let session_id = format!("pty-{}", Utc::now().timestamp_nanos_opt().unwrap_or(0));
        let started_at = Utc::now().to_rfc3339();

        // Prepare execution command (verified local copy when previewed)
        let (prog, args, temp_script_path, script_sha) = if let Some(ref script_body) = verified_script {
            let actual_sha = sha256_hex(script_body.as_bytes());
            if let Some(ref exp) = expected_sha256
                && exp != &actual_sha
            {
                return Err(anyhow!("verified script SHA256 mismatch; aborting"));
            }
            let script_path = self.runtime_dir.join(format!("{session_id}.sh"));
            {
                let mut f = OpenOptions::new()
                    .create(true)
                    .write(true)
                    .truncate(true)
                    .open(&script_path)?;
                f.write_all(script_body.as_bytes())?;
                let mut perms = f.metadata()?.permissions();
                perms.set_mode(0o700);
                fs::set_permissions(&script_path, perms)?;
            }
            let interp = interpreter.unwrap_or_else(|| "sh".to_string());
            let mut cmd_args = vec![script_path.to_string_lossy().to_string()];
            cmd_args.extend(interpreter_args);
            (interp, cmd_args, Some(script_path), Some(actual_sha))
        } else {
            (
                "sh".to_string(),
                vec!["-c".to_string(), raw_install_cmd.clone()],
                None,
                None,
            )
        };

        let before_snap = FilesystemSnapshot::capture(self.excluded_prefixes.clone());
        let inotify = LiveInotifyTracker::start(self.excluded_prefixes.clone());

        let (session_arc, reader, mut child) = self.spawn_pty_process(&session_id, &prog, &args)?;
        {
            let mut map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.insert(session_id.clone(), Arc::clone(&session_arc));
        }

        // Reader thread for live PTY output (carries incomplete trailing UTF-8 sequences across reads)
        let reader_session = Arc::clone(&session_arc);
        thread::spawn(move || {
            read_pty_loop(reader, reader_session, 16384);
        });

        // Waiter + FS diff + SQLite persistence thread
        let waiter_session = Arc::clone(&session_arc);
        thread::spawn(move || {
            let mut last_obs_len = 0usize;
            // Periodically sync recent inotify observations while process runs
            let exit_code: i32 = loop {
                match child.try_wait() {
                    Ok(Some(status)) => break status.exit_code() as i32,
                    Ok(None) => {
                        let obs = inotify.snapshot_recent(80);
                        if obs.len() != last_obs_len {
                            last_obs_len = obs.len();
                            if let Ok(mut s) = waiter_session.lock() {
                                s.discovered_paths = obs
                                    .into_iter()
                                    .filter_map(|p| artifact_from_disk(Path::new(&p)))
                                    .collect();
                            }
                        }
                        thread::sleep(std::time::Duration::from_millis(250));
                    }
                    Err(_) => break -1,
                }
            };

            // Give inotify a brief moment to flush final FS events
            thread::sleep(std::time::Duration::from_millis(150));
            let inotify_paths = inotify.snapshot_observed();
            let (mut artifacts, shell_diffs) = before_snap.diff_with_after(&inotify_paths);

            if let Some(ref tmp_path) = temp_script_path {
                let _ = fs::remove_file(tmp_path);
            }

            let finished_at = Utc::now().to_rfc3339();
            let mut saved_tool_id = update_tool_id;
            let mut err_msg: Option<String> = None;
            let mut cleaned_count = 0usize;

            let was_cancelled = waiter_session
                .lock()
                .map(|s| s.cancelled)
                .unwrap_or(false);

            if was_cancelled {
                // Clean up partial files/empty created dirs & revert any shell edits from this aborted run
                cleaned_count = cleanup_aborted_artifacts(&artifacts, &shell_diffs);
                artifacts.clear();
            } else if exit_code == 0 {
                supplement_existing_binaries(
                    &mut artifacts,
                    &raw_install_cmd,
                    script_url.as_deref(),
                );
                if let Some(existing_id) = update_tool_id {
                    let is_pending = db
                        .get_tool(existing_id)
                        .map(|t| t.install_status == "pending_install")
                        .unwrap_or(false);
                    if is_pending {
                        let meta = infer_tool_metadata(
                            &raw_install_cmd,
                            script_url.as_deref(),
                            verified_script.as_deref(),
                            &artifacts,
                        );
                        let effective_vcmd = db
                            .get_tool(existing_id)
                            .ok()
                            .and_then(|t| t.version_cmd.custom)
                            .or_else(|| meta.version_cmd.clone());
                        let installed_version = effective_vcmd
                            .as_deref()
                            .and_then(|vcmd| detect_version_from_command(vcmd).ok().flatten());
                        let input = NewToolInput {
                            raw_install_cmd: raw_install_cmd.clone(),
                            detected_name: meta.name,
                            detected_cli_cmd: meta.cli_cmd,
                            detected_gui_cmd: meta.gui_cmd,
                            detected_uninstall_cmd: meta.uninstall_cmd,
                            detected_update_cmd: meta.update_cmd,
                            detected_version_cmd: meta.version_cmd,
                            detected_update_source: meta.update_source,
                            installed_version,
                            artifacts: artifacts.clone(),
                            shell_diffs: shell_diffs.clone(),
                        };
                        if let Err(e) = db.complete_pending_install(existing_id, input) {
                            err_msg = Some(e.to_string());
                        }
                    } else {
                        let version_res = db
                            .get_tool(existing_id)
                            .ok()
                            .and_then(|t| t.version_cmd.effective)
                            .and_then(|vcmd| detect_version_from_command(&vcmd).ok().flatten());
                        if let Err(e) = db.merge_update_artifacts(
                            existing_id,
                            artifacts.clone(),
                            shell_diffs.clone(),
                            version_res,
                        ) {
                            err_msg = Some(e.to_string());
                        }
                    }
                } else {
                    let meta = infer_tool_metadata(
                        &raw_install_cmd,
                        script_url.as_deref(),
                        verified_script.as_deref(),
                        &artifacts,
                    );
                    let installed_version = meta
                        .version_cmd
                        .as_deref()
                        .and_then(|vcmd| detect_version_from_command(vcmd).ok().flatten());

                    let input = NewToolInput {
                        raw_install_cmd: raw_install_cmd.clone(),
                        detected_name: meta.name,
                        detected_cli_cmd: meta.cli_cmd,
                        detected_gui_cmd: meta.gui_cmd,
                        detected_uninstall_cmd: meta.uninstall_cmd,
                        detected_update_cmd: meta.update_cmd,
                        detected_version_cmd: meta.version_cmd,
                        detected_update_source: meta.update_source,
                        installed_version,
                        artifacts: artifacts.clone(),
                        shell_diffs: shell_diffs.clone(),
                    };
                    match db.insert_tool(input) {
                        Ok(id) => saved_tool_id = Some(id),
                        Err(e) => err_msg = Some(e.to_string()),
                    }
                }
            } else {
                // Give the PTY reader thread a moment to flush final error lines before summarizing.
                thread::sleep(std::time::Duration::from_millis(80));
                let tail = waiter_session
                    .lock()
                    .map(|s| s.recent_tail.clone())
                    .unwrap_or_default();
                err_msg = Some(format_install_failure_message(exit_code, &tail));
            }

            let _ = db.record_install_run(
                saved_tool_id,
                &raw_install_cmd,
                script_sha.as_deref(),
                Some(exit_code),
                &started_at,
                Some(&finished_at),
            );

            if let Ok(mut s) = waiter_session.lock() {
                s.running = false;
                s.cleaned_paths_count = cleaned_count;
                s.exit_code = Some(exit_code);
                s.discovered_paths = artifacts;
                s.shell_diffs = shell_diffs;
                s.tool_id = saved_tool_id;
                s.error = err_msg;
                s.process_id = None;
                s.writer = None;
                s.master = None;
            }
        });

        Ok(session_id)
    }

    /// Launches a registered tool's CLI command inside an interactive internal PTY.
    /// Enforces the strict rule: refuses unregistered binaries unless explicitly customized by the user.
    pub fn start_tool_cli_pty(&self, db: &Database, tool_id: i64) -> Result<String> {
        let details = db.get_tool_details(tool_id)?;
        let cli_field = &details.tool.cli_cmd;
        let cmd = cli_field
            .effective
            .clone()
            .ok_or_else(|| anyhow!("no CLI command configured for tool"))?;

        verify_command_is_registered(&cmd, &details.paths, cli_field.is_custom)?;

        let session_id = format!("cli-{}", Utc::now().timestamp_nanos_opt().unwrap_or(0));
        let (session_arc, reader, mut child) = self.spawn_pty_process(
            &session_id,
            "sh",
            &["-c".to_string(), cmd],
        )?;
        {
            let mut s = session_arc.lock().map_err(|_| anyhow!("session poisoned"))?;
            s.tool_id = Some(tool_id);
        }
        {
            let mut map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.insert(session_id.clone(), Arc::clone(&session_arc));
        }

        let reader_session = Arc::clone(&session_arc);
        thread::spawn(move || {
            read_pty_loop(reader, reader_session, 4096);
        });

        let waiter_session = Arc::clone(&session_arc);
        thread::spawn(move || {
            let exit_code = match child.wait() {
                Ok(st) => st.exit_code() as i32,
                Err(_) => -1,
            };
            if let Ok(mut s) = waiter_session.lock() {
                s.running = false;
                s.exit_code = Some(exit_code);
                s.process_id = None;
                s.writer = None;
                s.master = None;
            }
        });

        Ok(session_id)
    }

    pub fn send_input(&self, session_id: &str, data: &str) -> Result<()> {
        let session = {
            let map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.get(session_id)
                .cloned()
                .ok_or_else(|| anyhow!("PTY session {session_id} not found"))?
        };
        let mut guard = session.lock().map_err(|_| anyhow!("session poisoned"))?;
        let writer = guard
            .writer
            .as_mut()
            .ok_or_else(|| anyhow!("PTY session is no longer writable"))?;
        writer.write_all(data.as_bytes())?;
        writer.flush()?;
        Ok(())
    }

    pub fn resize_session(&self, session_id: &str, rows: u16, cols: u16) -> Result<()> {
        let session = {
            let map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.get(session_id)
                .cloned()
                .ok_or_else(|| anyhow!("PTY session {session_id} not found"))?
        };
        let guard = session.lock().map_err(|_| anyhow!("session poisoned"))?;
        if let Some(ref master) = guard.master {
            master.resize(PtySize {
                rows: rows.clamp(10, 120),
                cols: cols.clamp(40, 300),
                pixel_width: 0,
                pixel_height: 0,
            })?;
        }
        Ok(())
    }

    pub fn poll_session(&self, session_id: &str, drain_output: bool) -> Result<PtySessionSnapshot> {
        let session = {
            let map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.get(session_id)
                .cloned()
                .ok_or_else(|| anyhow!("PTY session {session_id} not found"))?
        };
        let mut guard = session.lock().map_err(|_| anyhow!("session poisoned"))?;
        let chunks = if drain_output {
            std::mem::take(&mut guard.output_chunks)
        } else {
            guard.output_chunks.clone()
        };
        Ok(PtySessionSnapshot {
            session_id: guard.id.clone(),
            running: guard.running,
            cancelled: guard.cancelled,
            cleaned_paths_count: guard.cleaned_paths_count,
            exit_code: guard.exit_code,
            output_chunks: chunks,
            discovered_paths: guard.discovered_paths.clone(),
            shell_diffs: guard.shell_diffs.clone(),
            tool_id: guard.tool_id,
            error: guard.error.clone(),
        })
    }

    pub fn stop_session(&self, session_id: &str) -> Result<()> {
        let session = {
            let map = self.sessions.lock().map_err(|_| anyhow!("sessions poisoned"))?;
            map.get(session_id)
                .cloned()
                .ok_or_else(|| anyhow!("PTY session {session_id} not found"))?
        };
        let mut guard = session.lock().map_err(|_| anyhow!("session poisoned"))?;
        guard.cancelled = true;
        if let Some(pid) = guard.process_id {
            unsafe {
                // Kill child process group first, then direct PID
                libc::kill(-(pid as i32), libc::SIGTERM);
                libc::kill(pid as i32, libc::SIGTERM);
                libc::kill(-(pid as i32), libc::SIGKILL);
                libc::kill(pid as i32, libc::SIGKILL);
            }
        }
        guard.writer = None;
        guard.master = None;
        Ok(())
    }

    fn spawn_pty_process(
        &self,
        session_id: &str,
        program: &str,
        args: &[String],
    ) -> Result<(
        Arc<Mutex<PtySession>>,
        Box<dyn Read + Send>,
        Box<dyn portable_pty::Child + Send + Sync>,
    )> {
        let pty_system = native_pty_system();
        let pair = pty_system.openpty(PtySize {
            rows: 32,
            cols: 110,
            pixel_width: 0,
            pixel_height: 0,
        })?;

        let mut cmd = CommandBuilder::new(program);
        for a in args {
            cmd.arg(a);
        }
        cmd.env("TERM", "xterm-256color");
        cmd.env("PATH", enriched_pty_path());

        let child = pair.slave.spawn_command(cmd)?;
        let child_pid = child.process_id();
        drop(pair.slave);

        let reader = pair.master.try_clone_reader()?;
        let writer = pair.master.take_writer()?;

        let session = Arc::new(Mutex::new(PtySession {
            id: session_id.to_string(),
            running: true,
            cancelled: false,
            cleaned_paths_count: 0,
            exit_code: None,
            output_chunks: Vec::new(),
            discovered_paths: Vec::new(),
            shell_diffs: Vec::new(),
            tool_id: None,
            error: None,
            recent_tail: String::new(),
            process_id: child_pid,
            writer: Some(writer),
            master: Some(pair.master),
        }));

        Ok((session, reader, child))
    }
}

/// Reads from a PTY master fd while buffering incomplete multi-byte UTF-8 tails
/// across read boundaries so box-drawing and Unicode prompt glyphs never corrupt.
fn read_pty_loop(
    mut reader: Box<dyn Read + Send>,
    session: Arc<Mutex<PtySession>>,
    chunk_size: usize,
) {
    let mut buf = vec![0u8; chunk_size];
    let mut pending: Vec<u8> = Vec::with_capacity(8);

    loop {
        match reader.read(&mut buf) {
            Ok(0) => {
                if !pending.is_empty() {
                    let tail = String::from_utf8_lossy(&pending).to_string();
                    if let Ok(mut s) = session.lock() {
                        append_recent_tail(&mut s.recent_tail, &tail);
                        s.output_chunks.push(tail);
                    }
                }
                break;
            }
            Ok(n) => {
                pending.extend_from_slice(&buf[..n]);
                let mut valid_up_to = pending.len();
                if let Err(err) = std::str::from_utf8(&pending)
                    && err.error_len().is_none()
                {
                    // Trailing incomplete UTF-8 sequence — keep for next read
                    valid_up_to = err.valid_up_to();
                }
                if valid_up_to > 0 {
                    let text = String::from_utf8_lossy(&pending[..valid_up_to]).to_string();
                    pending.drain(..valid_up_to);
                    if !text.is_empty()
                        && let Ok(mut s) = session.lock()
                    {
                        append_recent_tail(&mut s.recent_tail, &text);
                        s.output_chunks.push(text);
                    }
                }
            }
            Err(_) => break,
        }
    }
}

/// Removes files/symlinks and newly created empty directories left behind by a cancelled installation,
/// and reverts any shell RC lines added during the aborted run.
pub fn cleanup_aborted_artifacts(
    artifacts: &[DiscoveredArtifact],
    shell_diffs: &[PendingShellDiff],
) -> usize {
    let mut cleaned = 0usize;
    let mut sorted: Vec<&DiscoveredArtifact> = artifacts.iter().collect();
    // Files & symlinks first, then directories deepest-first
    sorted.sort_by(|a, b| {
        let a_dir = a.entry_kind == EntryKind::Dir;
        let b_dir = b.entry_kind == EntryKind::Dir;
        a_dir
            .cmp(&b_dir)
            .then_with(|| b.path.len().cmp(&a.path.len()))
    });

    for art in sorted {
        if art.requires_root {
            continue;
        }
        let p = Path::new(&art.path);
        let Ok(meta) = fs::symlink_metadata(p) else {
            continue;
        };
        if meta.is_dir() && !meta.file_type().is_symlink() {
            // Only removes if empty (never deletes pre-existing non-empty user directories)
            if fs::remove_dir(p).is_ok() {
                cleaned += 1;
            }
        } else if fs::remove_file(p).is_ok() {
            cleaned += 1;
        }
    }

    for sd in shell_diffs {
        if revert_shell_modification(&ShellModification {
            id: 0,
            tool_id: 0,
            shell_file: sd.shell_file.clone(),
            added_lines: sd.added_lines.clone(),
            before_sha256: sd.before_sha256.clone(),
            after_sha256: sd.after_sha256.clone(),
            created_at: String::new(),
        })
        .unwrap_or(false)
        {
            cleaned += 1;
        }
    }

    cleaned
}

fn artifact_from_disk(path: &Path) -> Option<DiscoveredArtifact> {
    let meta = fs::symlink_metadata(path).ok()?;
    let entry_kind = if meta.file_type().is_symlink() {
        crate::models::EntryKind::Symlink
    } else if meta.is_dir() {
        crate::models::EntryKind::Dir
    } else {
        crate::models::EntryKind::File
    };
    let size_bytes = if meta.is_file() { meta.len() } else { 0 };
    let is_executable = match entry_kind {
        EntryKind::File => meta.permissions().mode() & 0o111 != 0,
        EntryKind::Symlink => fs::metadata(path)
            .map(|m| m.is_file() && (m.permissions().mode() & 0o111 != 0))
            .unwrap_or(false),
        EntryKind::Dir => false,
    };
    let path_str = path.to_string_lossy().to_string();
    Some(DiscoveredArtifact {
        category: crate::db::categorize_path(&path_str, is_executable),
        entry_kind,
        size_bytes,
        is_executable,
        requires_root: crate::db::path_requires_root(&path_str),
        path: path_str,
    })
}

#[derive(Debug, PartialEq, Eq)]
pub struct ParsedCurlPipe {
    pub url: String,
    pub interpreter: String,
    pub args: Vec<String>,
}

/// Parses common `curl ... <URL> | sh [args]`, `wget ... <URL> | bash [args]`,
/// or `curl ... <URL> -o file && sh file [args]` installer commands.
pub fn parse_curl_pipe_command(raw: &str) -> Option<ParsedCurlPipe> {
    let trimmed = raw.trim();
    if trimmed.contains("||") || trimmed.contains(';') || trimmed.contains('\n') {
        return None;
    }

    // Two-step download-then-execute form: `curl ... <URL> -o script.sh && sh script.sh [args]`
    if trimmed.contains("&&") {
        let chains: Vec<&str> = trimmed.split("&&").map(str::trim).collect();
        if chains.len() != 2 || trimmed.contains('|') {
            return None;
        }
        let left = chains[0];
        let right = chains[1];
        if !(left.starts_with("curl ") || left.starts_with("wget ")) {
            return None;
        }
        let url = extract_first_url(left)?;
        let out_file = extract_output_filename(left)?;
        let mut right_tokens = right.split_whitespace();
        let interp_raw = right_tokens.next()?;
        let interp_base = Path::new(interp_raw).file_name()?.to_str()?;
        if !matches!(interp_base, "sh" | "bash" | "zsh" | "dash" | "env") {
            return None;
        }
        let mut interpreter = interp_raw.to_string();
        let mut rest: Vec<String> = right_tokens.map(str::to_string).collect();
        if interp_base == "env" && !rest.is_empty() {
            interpreter = rest.remove(0);
        }
        let script_arg = rest.first()?.trim_start_matches("./");
        let target_clean = out_file.trim_start_matches("./");
        if script_arg != target_clean {
            return None;
        }
        rest.remove(0);
        return Some(ParsedCurlPipe {
            url,
            interpreter,
            args: rest,
        });
    }

    let parts: Vec<&str> = trimmed.split('|').collect();
    if parts.len() != 2 {
        return None;
    }
    let left = parts[0].trim();
    let right = parts[1].trim();
    if !(left.starts_with("curl ") || left.starts_with("wget ")) {
        return None;
    }
    let url = extract_first_url(left)?;
    let mut right_tokens = right.split_whitespace();
    let interp_raw = right_tokens.next()?;
    let interp_base = Path::new(interp_raw).file_name()?.to_str()?;
    if !matches!(interp_base, "sh" | "bash" | "zsh" | "dash" | "env") {
        return None;
    }
    let mut interpreter = interp_raw.to_string();
    let mut args: Vec<String> = right_tokens.map(str::to_string).collect();
    if interp_base == "env" && !args.is_empty() {
        interpreter = args.remove(0);
    }
    // Strip `-s` and a leading `--` sentinel when passing a local script path instead of stdin
    if args.first().map(|s| s.as_str()) == Some("-s") {
        args.remove(0);
    }
    if args.first().map(|s| s.as_str()) == Some("--") {
        args.remove(0);
    }
    Some(ParsedCurlPipe {
        url,
        interpreter,
        args,
    })
}

fn extract_output_filename(cmd: &str) -> Option<String> {
    let tokens: Vec<&str> = cmd.split_whitespace().collect();
    let mut i = 0;
    while i < tokens.len() {
        let tok = tokens[i];
        if matches!(tok, "-o" | "-O" | "--output" | "--output-document") {
            return tokens
                .get(i + 1)
                .map(|s| s.trim_matches(|c| c == '"' || c == '\'').to_string());
        }
        if let Some(rest) = tok.strip_prefix("--output=") {
            return Some(rest.trim_matches(|c| c == '"' || c == '\'').to_string());
        }
        i += 1;
    }
    None
}

pub fn extract_first_url(text: &str) -> Option<String> {
    let re = Regex::new(r#"https?://[^\s'"`]+"#).ok()?;
    re.find(text).map(|m| m.as_str().to_string())
}

pub fn contains_privilege_escalation(text: &str) -> bool {
    let Ok(re) = Regex::new(r"(?m)(?:^|\s)(sudo|pkexec|doas)(?:\s|$)") else {
        return false;
    };
    text.lines().any(|line| {
        let trimmed = line.trim_start();
        !trimmed.starts_with('#') && re.is_match(trimmed)
    })
}

async fn fetch_script_text(url: &str) -> Result<String> {
    let client = reqwest::Client::builder()
        .user_agent("curl/8.7.1")
        .timeout(std::time::Duration::from_secs(15))
        .build()?;
    let reqwest_err = match client.get(url).send().await {
        Ok(resp) if resp.status().is_success() => {
            return resp.text().await.context("failed reading script response body");
        }
        Ok(resp) => anyhow!("script download failed with HTTP {}", resp.status()),
        Err(e) => anyhow!("reqwest failed ({e:#})"),
    };

    // Fallback to system curl when Cloudflare/IPv6/Happy-Eyeballs quirks reject rustls/reqwest
    if let Ok(out) = tokio::process::Command::new("curl")
        .args(["-fsSL", "--max-time", "20", url])
        .output()
        .await
        && out.status.success()
    {
        return Ok(String::from_utf8_lossy(&out.stdout).to_string());
    }

    Err(anyhow!("failed to fetch script from {url}: {reqwest_err}"))
}

pub fn detect_shell_rc_mentions(text: &str) -> Vec<String> {
    let candidates = [
        ".bashrc",
        ".bash_profile",
        ".profile",
        ".zshrc",
        ".zprofile",
        "config.fish",
    ];
    candidates
        .iter()
        .filter(|c| text.contains(*c))
        .map(|s| (*s).to_string())
        .collect()
}

pub fn enriched_pty_path() -> String {
    let mut parts: Vec<String> = Vec::new();
    if let Ok(home) = std::env::var("HOME") {
        for sub in [
            ".local/bin",
            "bin",
            ".cargo/bin",
            ".npm-global/bin",
            ".local/share/pnpm",
            ".local/share/pnpm/bin",
            ".bun/bin",
        ] {
            parts.push(format!("{home}/{sub}"));
        }
    }
    if let Ok(curr) = std::env::var("PATH") {
        for seg in curr.split(':').filter(|s| !s.is_empty()) {
            let s = seg.to_string();
            if !parts.contains(&s) {
                parts.push(s);
            }
        }
    }
    parts.join(":")
}

fn append_recent_tail(buf: &mut String, text: &str) {
    const MAX_TAIL_BYTES: usize = 4096;
    buf.push_str(text);
    if buf.len() > MAX_TAIL_BYTES {
        let mut start = buf.len() - MAX_TAIL_BYTES;
        while !buf.is_char_boundary(start) {
            start += 1;
        }
        buf.drain(..start);
    }
}

fn probe_npm_prefix_global() -> std::result::Result<String, String> {
    let out = std::process::Command::new("npm")
        .args(["prefix", "-g"])
        .env("PATH", enriched_pty_path())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() {
        let prefix = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if prefix.is_empty() {
            return Err("empty npm prefix output".to_string());
        }
        return Ok(prefix);
    }
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let detail = stderr
        .lines()
        .chain(stdout.lines())
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("npm exited with error");
    let code = out.status.code().unwrap_or(-1);
    Err(format!("exit {code}: {detail}"))
}

fn format_npm_preflight_warning(diag: &str) -> String {
    if diag.contains("cannot open shared object file") || diag.contains("libsimdjson") {
        return format!(
            "تعذر تشغيل npm محلياً بسبب نقص مكتبة نظام مشتركة في Node/npm ({diag}). سيؤدي تشغيل التثبيت إلى فشل فوري حتى يتم إصلاح حزمة nodejs/المكتبة على النظام."
        );
    }
    format!(
        "تعذر تشغيل npm محلياً ({diag}). تحقق من تثبيت Node.js و npm في مسار النظام قبل المتابعة."
    )
}

fn merge_warnings(first: Option<String>, second: Option<String>) -> Option<String> {
    match (first, second) {
        (Some(a), Some(b)) => Some(format!("{a}\n{b}")),
        (Some(a), None) => Some(a),
        (None, Some(b)) => Some(b),
        (None, None) => None,
    }
}

pub fn format_install_failure_message(exit_code: i32, pty_tail: &str) -> String {
    let last_line = pty_tail
        .lines()
        .map(|l| l.trim_matches(|c: char| c == '\r' || c.is_whitespace()))
        .rfind(|l| !l.is_empty())
        .unwrap_or("");

    if pty_tail.contains("cannot open shared object file") {
        return format!(
            "فشل التثبيت (Exit {exit_code}): تعذر تشغيل بيئة الأمر بسبب نقص مكتبة نظام مشتركة ({last_line}). لم تُسجَّل الأداة في قاعدة البيانات."
        );
    }
    if exit_code == 127 {
        if last_line.is_empty() {
            return "فشل التثبيت (Exit 127): الأمر أو بيئة التشغيل غير متوفرة أو تعذر تحميلها. لم تُسجَّل الأداة في قاعدة البيانات.".to_string();
        }
        return format!(
            "فشل التثبيت (Exit 127): تعذر تشغيل الأمر أو بيئته ({last_line}). لم تُسجَّل الأداة في قاعدة البيانات."
        );
    }
    if last_line.is_empty() {
        return format!(
            "فشل التثبيت (رمز الخروج {exit_code}) — لم تُسجَّل الأداة في قاعدة البيانات."
        );
    }
    format!(
        "فشل التثبيت (رمز الخروج {exit_code}): {last_line} — لم تُسجَّل الأداة في قاعدة البيانات."
    )
}
