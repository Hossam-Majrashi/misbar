use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};

use anyhow::Result;

use crate::db::Database;
use crate::models::{
    EntryKind, ShellModification, TrackedPath, UninstallPlan, UninstallPlanItem, UninstallReport,
};
use crate::runner::verify_command_is_registered;
use crate::tracker::is_package_subtree_root;

pub fn build_uninstall_plan(db: &Database, tool_id: i64) -> Result<UninstallPlan> {
    let details = db.get_tool_details(tool_id)?;
    let tracked_set: HashSet<&str> = details.paths.iter().map(|p| p.path.as_str()).collect();

    let mut items = Vec::with_capacity(details.paths.len());
    let mut requires_root_confirmation = false;

    for tp in &details.paths {
        let p = Path::new(&tp.path);
        let exists = fs::symlink_metadata(p).is_ok();
        if !exists {
            items.push(UninstallPlanItem {
                path_id: tp.id,
                path: tp.path.clone(),
                entry_kind: tp.entry_kind,
                size_bytes: tp.size_bytes,
                requires_root: tp.requires_root,
                will_delete: false,
                skip_reason: Some("غير موجود على القرص".to_string()),
            });
            continue;
        }

        if tp.entry_kind == EntryKind::Dir
            && !is_package_subtree_root(&tp.path)
            && dir_has_unregistered_entries(p, &tracked_set)
        {
            items.push(UninstallPlanItem {
                path_id: tp.id,
                path: tp.path.clone(),
                entry_kind: tp.entry_kind,
                size_bytes: tp.size_bytes,
                requires_root: tp.requires_root,
                will_delete: false,
                skip_reason: Some("يحتوي ملفات غير مسجّلة — لن يُحذف".to_string()),
            });
            continue;
        }

        if tp.requires_root {
            requires_root_confirmation = true;
        }

        items.push(UninstallPlanItem {
            path_id: tp.id,
            path: tp.path.clone(),
            entry_kind: tp.entry_kind,
            size_bytes: tp.size_bytes,
            requires_root: tp.requires_root,
            will_delete: true,
            skip_reason: None,
        });
    }

    Ok(UninstallPlan {
        tool_id,
        tool_name: details
            .tool
            .name
            .effective
            .unwrap_or_else(|| "tool".to_string()),
        tool_uninstall_cmd: details.tool.uninstall_cmd.effective,
        items,
        shell_modifications: details.shell_modifications,
        requires_root_confirmation,
    })
}

pub fn execute_uninstall(
    db: &Database,
    tool_id: i64,
    run_tool_uninstaller: bool,
    selected_path_ids: Option<Vec<i64>>,
    approve_root_prompt: bool,
) -> Result<UninstallReport> {
    let details = db.get_tool_details(tool_id)?;
    let mut report = UninstallReport {
        ran_tool_uninstaller: false,
        tool_uninstaller_exit: None,
        deleted_paths: Vec::new(),
        skipped_paths: Vec::new(),
        reverted_shell_files: Vec::new(),
        errors: Vec::new(),
    };

    // 1. Run tool's own uninstaller first if requested and configured
    if run_tool_uninstaller && let Some(ref ucmd) = details.tool.uninstall_cmd.effective {
        match verify_command_is_registered(
            ucmd,
            &details.paths,
            details.tool.uninstall_cmd.is_custom,
        ) {
            Ok(()) => {
                report.ran_tool_uninstaller = true;
                match Command::new("sh")
                    .arg("-c")
                    .arg(ucmd)
                    .env("PATH", crate::installer::enriched_pty_path())
                    .stdin(Stdio::null())
                    .status()
                {
                    Ok(st) => report.tool_uninstaller_exit = st.code(),
                    Err(e) => report
                        .errors
                        .push(format!("failed running tool uninstaller: {e}")),
                }
            }
            Err(e) => report.errors.push(e.to_string()),
        }
    }

    // 2. Partition selected paths into files/symlinks first, then directories deepest-first
    let selected_set: Option<HashSet<i64>> = selected_path_ids.map(|v| v.into_iter().collect());
    let tracked_set: HashSet<&str> = details.paths.iter().map(|p| p.path.as_str()).collect();

    let mut targets: Vec<&TrackedPath> = details
        .paths
        .iter()
        .filter(|tp| selected_set.as_ref().map(|s| s.contains(&tp.id)).unwrap_or(true))
        .collect();

    // Sort: non-dirs first, then dirs sorted by descending path length (deepest first)
    targets.sort_by(|a, b| {
        let a_dir = a.entry_kind == EntryKind::Dir;
        let b_dir = b.entry_kind == EntryKind::Dir;
        a_dir
            .cmp(&b_dir)
            .then_with(|| b.path.len().cmp(&a.path.len()))
    });

    let mut root_files_to_remove: Vec<String> = Vec::new();
    let mut root_dirs_to_remove: Vec<String> = Vec::new();
    let mut root_pkg_dirs_to_remove: Vec<String> = Vec::new();

    for tp in targets {
        let p = Path::new(&tp.path);
        let Ok(meta) = fs::symlink_metadata(p) else {
            continue;
        };

        if meta.is_dir() && !meta.file_type().is_symlink() {
            let is_pkg_root = is_package_subtree_root(&tp.path);
            if !is_pkg_root && dir_has_unregistered_entries(p, &tracked_set) {
                report.skipped_paths.push((
                    tp.path.clone(),
                    "المجلد يحتوي على ملفات غير مسجّلة".to_string(),
                ));
                continue;
            }
            if tp.requires_root {
                if !approve_root_prompt {
                    report.skipped_paths.push((
                        tp.path.clone(),
                        "يتطلب صلاحيات root صريحة".to_string(),
                    ));
                    continue;
                }
                if is_pkg_root {
                    root_pkg_dirs_to_remove.push(tp.path.clone());
                } else {
                    root_dirs_to_remove.push(tp.path.clone());
                }
                continue;
            }
            let res = if is_pkg_root {
                fs::remove_dir_all(p)
            } else {
                fs::remove_dir(p)
            };
            match res {
                Ok(()) => report.deleted_paths.push(tp.path.clone()),
                Err(e) => report
                    .skipped_paths
                    .push((tp.path.clone(), format!("تعذر حذف المجلد: {e}"))),
            }
        } else {
            if tp.requires_root {
                if !approve_root_prompt {
                    report.skipped_paths.push((
                        tp.path.clone(),
                        "يتطلب صلاحيات root صريحة".to_string(),
                    ));
                    continue;
                }
                root_files_to_remove.push(tp.path.clone());
                continue;
            }
            match fs::remove_file(p) {
                Ok(()) => report.deleted_paths.push(tp.path.clone()),
                Err(e) => report
                    .errors
                    .push(format!("failed deleting {}: {e}", tp.path)),
            }
        }
    }

    // Explicit interactive root escalation via pkexec (never silent)
    if (!root_files_to_remove.is_empty()
        || !root_dirs_to_remove.is_empty()
        || !root_pkg_dirs_to_remove.is_empty())
        && approve_root_prompt
    {
        if !root_files_to_remove.is_empty() {
            let status = Command::new("pkexec")
                .arg("rm")
                .arg("-f")
                .args(&root_files_to_remove)
                .status();
            match status {
                Ok(st) if st.success() => report.deleted_paths.extend(root_files_to_remove),
                Ok(st) => report.errors.push(format!(
                    "pkexec file removal exited with code {:?}",
                    st.code()
                )),
                Err(e) => report.errors.push(format!("pkexec unavailable: {e}")),
            }
        }
        if !root_pkg_dirs_to_remove.is_empty() {
            let status = Command::new("pkexec")
                .arg("rm")
                .arg("-rf")
                .args(&root_pkg_dirs_to_remove)
                .status();
            match status {
                Ok(st) if st.success() => report.deleted_paths.extend(root_pkg_dirs_to_remove),
                Ok(st) => report.errors.push(format!(
                    "pkexec package dir removal exited with code {:?}",
                    st.code()
                )),
                Err(e) => report.errors.push(format!("pkexec unavailable: {e}")),
            }
        }
        if !root_dirs_to_remove.is_empty() {
            let status = Command::new("pkexec")
                .arg("rmdir")
                .args(&root_dirs_to_remove)
                .status();
            match status {
                Ok(st) if st.success() => report.deleted_paths.extend(root_dirs_to_remove),
                Ok(st) => report.errors.push(format!(
                    "pkexec rmdir exited with code {:?}",
                    st.code()
                )),
                Err(e) => report.errors.push(format!("pkexec unavailable: {e}")),
            }
        }
    }

    // 3. Revert ONLY the added lines in shell RC files
    for sm in &details.shell_modifications {
        match revert_shell_modification(sm) {
            Ok(true) => report.reverted_shell_files.push(sm.shell_file.clone()),
            Ok(false) => {}
            Err(e) => report
                .errors
                .push(format!("failed reverting {}: {e}", sm.shell_file)),
        }
    }

    // 4. Remove tool record from SQLite
    db.delete_tool_record(tool_id)?;

    Ok(report)
}

/// Checks recursively whether a directory contains any entry NOT present in `tracked_set`.
pub fn dir_has_unregistered_entries(dir: &Path, tracked_set: &HashSet<&str>) -> bool {
    let Ok(rd) = fs::read_dir(dir) else {
        return true;
    };
    for entry in rd.flatten() {
        let p = entry.path();
        let p_str = p.to_string_lossy();
        if !tracked_set.contains(p_str.as_ref()) {
            return true;
        }
        if p.is_dir() && !p.is_symlink() && dir_has_unregistered_entries(&p, tracked_set) {
            return true;
        }
    }
    false
}

/// Surgically removes ONLY the recorded `added_lines` from a shell RC file,
/// preserving all other user edits and surrounding content.
pub fn revert_shell_modification(sm: &ShellModification) -> Result<bool> {
    if sm.added_lines.is_empty() {
        return Ok(false);
    }
    let path = Path::new(&sm.shell_file);
    if !path.exists() {
        return Ok(false);
    }
    let content = fs::read_to_string(path)?;
    let had_trailing_newline = content.ends_with('\n');

    let mut to_remove: HashMap<&str, usize> = HashMap::new();
    for line in &sm.added_lines {
        *to_remove.entry(line.as_str()).or_insert(0) += 1;
    }

    let orig_lines: Vec<&str> = content.lines().collect();
    let mut kept_rev: Vec<&str> = Vec::with_capacity(orig_lines.len());
    let mut removed_any = false;

    // Remove from the bottom up so the most recent matching addition is removed
    for line in orig_lines.into_iter().rev() {
        if let Some(count) = to_remove.get_mut(line)
            && *count > 0
        {
            *count -= 1;
            removed_any = true;
            continue;
        }
        kept_rev.push(line);
    }

    if !removed_any {
        return Ok(false);
    }

    kept_rev.reverse();
    let mut updated = kept_rev.join("\n");
    if had_trailing_newline && !updated.is_empty() {
        updated.push('\n');
    }
    fs::write(path, updated)?;
    Ok(true)
}
