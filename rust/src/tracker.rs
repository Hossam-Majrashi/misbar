use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use regex::Regex;
use sha2::{Digest, Sha256};

use crate::db::{categorize_path, dir_size_bytes, path_requires_root};
use crate::models::{DiscoveredArtifact, EntryKind, PathCategory, PendingShellDiff};

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileFingerprint {
    kind: EntryKind,
    size: u64,
    mtime_nanos: u128,
    is_exec: bool,
}

#[derive(Debug, Clone)]
struct ShellFileSnapshot {
    path: String,
    lines: Vec<String>,
    sha256: String,
}

pub struct FilesystemSnapshot {
    entries: BTreeMap<String, FileFingerprint>,
    home_top_dirs: BTreeSet<String>,
    shell_files: Vec<ShellFileSnapshot>,
    excluded_prefixes: Vec<String>,
}

const NOISE_SUBSTRINGS: &[&str] = &[
    "/.cache/mozilla/",
    "/.cache/google-chrome/",
    "/.cache/chromium/",
    "/.cache/BraveSoftware/",
    "/.cache/atyaf/",
    "/.cache/mesa_shader_cache",
    "/.cache/fontconfig",
    "/.cache/thumbnails",
    "/.cache/gstreamer-",
    "/.cache/uv/",
    "/.cache/pip/",
    "/.cache/yarn/",
    "/.cache/pnpm/",
    "/.npm/_cacache/",
    "/.npm/_logs/",
    "/.npm/_locks/",
    "/.config/BraveSoftware/",
    "/.config/mozilla/",
    "/.config/google-chrome/",
    "/.config/chromium/",
    "/.config/Code/",
    "/.config/Antigravity/",
    "/.config/pulse/",
    "/.config/dconf/",
    "/.local/state/",
    "/.local/share/atyaf/",
    "/.local/share/gvfs-metadata/",
    "/.local/share/recently-used.xbel",
    "/.local/share/Trash/",
    "/__pycache__/",
    "/.git/",
    "/.xsession-errors",
    "/.ICEauthority",
    "/.Xauthority",
];

const HOME_TOP_IGNORE: &[&str] = &[
    "Desktop",
    "Documents",
    "Downloads",
    "Music",
    "Pictures",
    "Public",
    "Templates",
    "Videos",
    "StudioProjects",
    ".git",
    ".gemini",
    ".ssh",
    ".gnupg",
    ".mozilla",
    ".thunderbird",
];

pub fn shell_rc_candidates() -> Vec<PathBuf> {
    let Ok(home) = std::env::var("HOME") else {
        return Vec::new();
    };
    let h = PathBuf::from(home);
    vec![
        h.join(".bashrc"),
        h.join(".bash_profile"),
        h.join(".profile"),
        h.join(".zshrc"),
        h.join(".zprofile"),
        h.join(".config/fish/config.fish"),
    ]
}

fn resolve_npm_global_prefix() -> Option<PathBuf> {
    static NPM_PREFIX: Mutex<Option<PathBuf>> = Mutex::new(None);
    if let Ok(guard) = NPM_PREFIX.lock()
        && let Some(ref cached) = *guard
    {
        return Some(cached.clone());
    }
    let out = std::process::Command::new("npm")
        .args(["prefix", "-g"])
        .env("PATH", crate::installer::enriched_pty_path())
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let p = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if p.is_empty() {
        return None;
    }
    let pb = PathBuf::from(p);
    if let Ok(mut guard) = NPM_PREFIX.lock() {
        *guard = Some(pb.clone());
    }
    Some(pb)
}

pub fn default_scan_roots() -> Vec<PathBuf> {
    let mut roots = Vec::new();
    if let Ok(home) = std::env::var("HOME") {
        let h = PathBuf::from(home);
        roots.push(h.join(".local"));
        roots.push(h.join("bin"));
        roots.push(h.join(".cargo/bin"));
        roots.push(h.join(".npm-global"));
        roots.push(h.join(".npm/_npx"));
        roots.push(h.join(".local/share/npm"));
        roots.push(h.join(".local/share/pnpm"));
        roots.push(h.join(".config"));
        roots.push(h.join(".cache"));
        roots.push(h.join(".agents"));
    }
    if let Some(pb) = resolve_npm_global_prefix()
        && !roots.contains(&pb)
    {
        roots.push(pb);
    }
    roots.push(PathBuf::from("/usr/local/bin"));
    roots.push(PathBuf::from("/usr/local/share"));
    roots.push(PathBuf::from("/usr/local/lib"));
    roots.push(PathBuf::from("/opt"));
    roots.push(PathBuf::from("/usr/share/applications"));
    roots
}

pub fn is_noise_path(path: &str, extra_excludes: &[String]) -> bool {
    for prefix in extra_excludes {
        if path.starts_with(prefix) {
            return true;
        }
    }
    for sub in NOISE_SUBSTRINGS {
        if path.contains(sub) {
            return true;
        }
    }
    false
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())
}

fn fingerprint_path(path: &Path) -> Option<FileFingerprint> {
    let meta = fs::symlink_metadata(path).ok()?;
    let kind = if meta.file_type().is_symlink() {
        EntryKind::Symlink
    } else if meta.is_dir() {
        EntryKind::Dir
    } else {
        EntryKind::File
    };
    let size = if kind == EntryKind::File { meta.len() } else { 0 };
    let mtime_nanos = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let is_exec = match kind {
        EntryKind::File => meta.permissions().mode() & 0o111 != 0,
        EntryKind::Symlink => fs::metadata(path)
            .map(|m| m.is_file() && (m.permissions().mode() & 0o111 != 0))
            .unwrap_or(false),
        EntryKind::Dir => false,
    };
    Some(FileFingerprint {
        kind,
        size,
        mtime_nanos,
        is_exec,
    })
}

/// Returns true if `path` is a self-contained package/venv root directory
/// (e.g. `.../node_modules/omniroute`, `.../node_modules/@scope/pkg`, `.../.venv`, `.../.npm/_npx/<hash>`).
pub fn is_package_subtree_root(path: &str) -> bool {
    let p = path.trim_end_matches('/');
    if let Some((_, after)) = p.rsplit_once("/node_modules/") {
        if after.is_empty() {
            return false;
        }
        let parts: Vec<&str> = after.split('/').collect();
        if parts[0].starts_with('@') {
            return parts.len() == 2;
        }
        return parts.len() == 1;
    }
    if let Some((_, after)) = p.rsplit_once("/.npm/_npx/") {
        return !after.is_empty() && !after.contains('/');
    }
    let name = Path::new(p)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("");
    matches!(name, ".venv" | "venv" | ".git")
}

/// Returns true if `path` lies strictly *inside* a self-contained package/venv root.
pub fn is_inside_package_subtree(path: &str) -> bool {
    let mut cur = Path::new(path);
    while let Some(parent) = cur.parent() {
        let p_str = parent.to_string_lossy();
        if is_package_subtree_root(&p_str) {
            return true;
        }
        cur = parent;
    }
    false
}

fn scan_dir_recursive(
    dir: &Path,
    depth: usize,
    max_depth: usize,
    excluded_prefixes: &[String],
    out: &mut BTreeMap<String, FileFingerprint>,
) {
    if depth > max_depth {
        return;
    }
    let dir_str = dir.to_string_lossy().to_string();
    if is_noise_path(&dir_str, excluded_prefixes) {
        return;
    }
    let Ok(rd) = fs::read_dir(dir) else {
        return;
    };
    for entry in rd.flatten() {
        let p = entry.path();
        let p_str = p.to_string_lossy().to_string();
        if is_noise_path(&p_str, excluded_prefixes) {
            continue;
        }
        if let Some(fp) = fingerprint_path(&p) {
            let is_dir = fp.kind == EntryKind::Dir;
            let stop_here = is_dir && is_package_subtree_root(&p_str);
            out.insert(p_str, fp);
            if is_dir && !stop_here {
                scan_dir_recursive(&p, depth + 1, max_depth, excluded_prefixes, out);
            }
        }
    }
}

fn snapshot_shell_files() -> Vec<ShellFileSnapshot> {
    let mut out = Vec::new();
    for path in shell_rc_candidates() {
        if let Ok(bytes) = fs::read(&path) {
            let text = String::from_utf8_lossy(&bytes);
            let lines = text.lines().map(|l| l.to_string()).collect();
            out.push(ShellFileSnapshot {
                path: path.to_string_lossy().to_string(),
                lines,
                sha256: sha256_hex(&bytes),
            });
        } else {
            out.push(ShellFileSnapshot {
                path: path.to_string_lossy().to_string(),
                lines: Vec::new(),
                sha256: String::new(),
            });
        }
    }
    out
}

impl FilesystemSnapshot {
    pub fn capture(excluded_prefixes: Vec<String>) -> Self {
        let mut entries = BTreeMap::new();
        for root in default_scan_roots() {
            if root.exists() {
                let r_str = root.to_string_lossy().to_string();
                if let Some(fp) = fingerprint_path(&root) {
                    entries.insert(r_str.clone(), fp);
                }
                let depth_limit = if r_str.ends_with("/.cache") || r_str.ends_with("/.config") {
                    2
                } else {
                    4
                };
                scan_dir_recursive(&root, 0, depth_limit, &excluded_prefixes, &mut entries);
            }
        }

        let mut home_top_dirs = BTreeSet::new();
        if let Ok(home) = std::env::var("HOME")
            && let Ok(rd) = fs::read_dir(&home)
        {
            for entry in rd.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if HOME_TOP_IGNORE.contains(&name.as_str()) {
                    continue;
                }
                let p = entry.path();
                let p_str = p.to_string_lossy().to_string();
                if is_noise_path(&p_str, &excluded_prefixes) {
                    continue;
                }
                home_top_dirs.insert(p_str.clone());
                if let Some(fp) = fingerprint_path(&p) {
                    entries.insert(p_str, fp);
                }
            }
        }

        Self {
            entries,
            home_top_dirs,
            shell_files: snapshot_shell_files(),
            excluded_prefixes,
        }
    }

    pub fn diff_with_after(
        &self,
        inotify_paths: &[String],
    ) -> (Vec<DiscoveredArtifact>, Vec<PendingShellDiff>) {
        let after = Self::capture(self.excluded_prefixes.clone());
        let mut extra_entries = BTreeMap::new();

        // Recursively inspect any brand-new top-level directory created in $HOME
        for dir in after.home_top_dirs.difference(&self.home_top_dirs) {
            let p = Path::new(dir);
            if p.is_dir() {
                scan_dir_recursive(p, 0, 5, &self.excluded_prefixes, &mut extra_entries);
            }
        }

        let mut candidates: BTreeSet<String> = BTreeSet::new();
        for (path, fp) in after.entries.iter().chain(extra_entries.iter()) {
            match self.entries.get(path) {
                None => {
                    candidates.insert(path.clone());
                }
                Some(old_fp) if old_fp != fp && fp.kind != EntryKind::Dir => {
                    candidates.insert(path.clone());
                }
                _ => {}
            }
        }

        // Merge inotify-observed paths that still exist on disk and are not noise or inside package subtrees
        for p in inotify_paths {
            if !is_noise_path(p, &self.excluded_prefixes)
                && !is_inside_package_subtree(p)
                && fs::symlink_metadata(p).is_ok()
            {
                candidates.insert(p.clone());
            }
        }

        // Exclude shell RC files from regular tracked_paths (tracked separately in shell_modifications)
        let shell_set: BTreeSet<String> = shell_rc_candidates()
            .into_iter()
            .map(|p| p.to_string_lossy().to_string())
            .collect();

        let mut artifacts = Vec::new();
        for path_str in candidates {
            if shell_set.contains(&path_str) || is_inside_package_subtree(&path_str) {
                continue;
            }
            let p = Path::new(&path_str);
            let Some(fp) = fingerprint_path(p) else {
                continue;
            };
            let size_bytes = if fp.kind == EntryKind::Dir {
                if is_package_subtree_root(&path_str) {
                    dir_size_bytes(p)
                } else {
                    0
                }
            } else {
                fp.size
            };
            let category = categorize_path(&path_str, fp.is_exec);
            artifacts.push(DiscoveredArtifact {
                path: path_str.clone(),
                category,
                entry_kind: fp.kind,
                size_bytes,
                is_executable: fp.is_exec,
                requires_root: path_requires_root(&path_str),
            });
        }

        let shell_diffs = compute_shell_diffs(&self.shell_files, &after.shell_files);
        (artifacts, shell_diffs)
    }
}

fn compute_shell_diffs(before: &[ShellFileSnapshot], after: &[ShellFileSnapshot]) -> Vec<PendingShellDiff> {
    let mut before_map: HashMap<&str, &ShellFileSnapshot> = HashMap::new();
    for b in before {
        before_map.insert(&b.path, b);
    }
    let mut diffs = Vec::new();
    for a in after {
        let Some(b) = before_map.get(a.path.as_str()) else {
            continue;
        };
        if b.sha256 == a.sha256 || a.sha256.is_empty() {
            continue;
        }
        let added = diff_added_lines(&b.lines, &a.lines);
        if !added.is_empty() {
            diffs.push(PendingShellDiff {
                shell_file: a.path.clone(),
                added_lines: added,
                before_sha256: b.sha256.clone(),
                after_sha256: a.sha256.clone(),
            });
        }
    }
    diffs
}

/// Computes newly added non-empty lines while preserving order and frequency.
pub fn diff_added_lines(before: &[String], after: &[String]) -> Vec<String> {
    let mut remaining: HashMap<&str, usize> = HashMap::new();
    for line in before {
        *remaining.entry(line.as_str()).or_insert(0) += 1;
    }
    let mut added = Vec::new();
    for line in after {
        if let Some(count) = remaining.get_mut(line.as_str())
            && *count > 0
        {
            *count -= 1;
            continue;
        }
        if !line.trim().is_empty() {
            added.push(line.clone());
        }
    }
    added
}

struct ObservedBuffer {
    seen: HashSet<String>,
    ordered: Vec<String>,
}

pub struct LiveInotifyTracker {
    _watcher: Option<RecommendedWatcher>,
    observed: Arc<Mutex<ObservedBuffer>>,
}

impl LiveInotifyTracker {
    pub fn start(excluded_prefixes: Vec<String>) -> Self {
        let observed = Arc::new(Mutex::new(ObservedBuffer {
            seen: HashSet::new(),
            ordered: Vec::new(),
        }));
        let observed_cb = Arc::clone(&observed);
        let excludes = excluded_prefixes;

        let watcher_res = notify::recommended_watcher(move |res: notify::Result<Event>| {
            let Ok(ev) = res else {
                return;
            };
            match ev.kind {
                EventKind::Create(_) | EventKind::Modify(_) => {
                    for p in ev.paths {
                        let s = p.to_string_lossy().to_string();
                        if !is_noise_path(&s, &excludes)
                            && !is_inside_package_subtree(&s)
                            && let Ok(mut guard) = observed_cb.lock()
                            && guard.seen.insert(s.clone())
                        {
                            guard.ordered.push(s);
                        }
                    }
                }
                _ => {}
            }
        });

        let mut watcher = match watcher_res {
            Ok(w) => Some(w),
            Err(_) => None,
        };

        if let Some(w) = watcher.as_mut() {
            // Watch high-signal bin/desktop/package directories lightly so massive caches never flood inotify
            let mut recursive_dirs = vec![
                PathBuf::from("/usr/local/bin"),
                PathBuf::from("/usr/local/share/applications"),
                PathBuf::from("/usr/share/applications"),
            ];
            let mut non_recursive_dirs = vec![
                PathBuf::from("/opt"),
                PathBuf::from("/usr/local/lib"),
            ];

            if let Ok(home) = std::env::var("HOME") {
                let h = PathBuf::from(home);
                recursive_dirs.push(h.join(".local/bin"));
                recursive_dirs.push(h.join("bin"));
                recursive_dirs.push(h.join(".cargo/bin"));
                recursive_dirs.push(h.join(".npm-global/bin"));
                recursive_dirs.push(h.join(".local/share/applications"));

                non_recursive_dirs.push(h.clone());
                non_recursive_dirs.push(h.join(".local/share"));
                non_recursive_dirs.push(h.join(".config"));
                non_recursive_dirs.push(h.join(".npm-global/lib/node_modules"));
                non_recursive_dirs.push(h.join(".npm/_npx"));
            }

            for d in recursive_dirs {
                if d.exists() {
                    let _ = w.watch(&d, RecursiveMode::Recursive);
                }
            }
            for d in non_recursive_dirs {
                if d.exists() {
                    let _ = w.watch(&d, RecursiveMode::NonRecursive);
                }
            }
        }

        Self {
            _watcher: watcher,
            observed,
        }
    }

    pub fn snapshot_observed(&self) -> Vec<String> {
        self.observed
            .lock()
            .map(|g| g.ordered.clone())
            .unwrap_or_default()
    }

    pub fn snapshot_recent(&self, limit: usize) -> Vec<String> {
        self.observed
            .lock()
            .map(|g| {
                let len = g.ordered.len();
                let start = len.saturating_sub(limit);
                g.ordered[start..].to_vec()
            })
            .unwrap_or_default()
    }
}

pub struct DetectedMetadata {
    pub name: String,
    pub cli_cmd: Option<String>,
    pub gui_cmd: Option<String>,
    pub uninstall_cmd: Option<String>,
    pub update_cmd: Option<String>,
    pub version_cmd: Option<String>,
    pub update_source: Option<String>,
}

/// Checks cargo-dist receipt files or standard bin directories when an installer
/// refreshed an already-existing binary whose mtime/size didn't trigger a diff.
pub fn supplement_existing_binaries(
    artifacts: &mut Vec<DiscoveredArtifact>,
    raw_install_cmd: &str,
    script_url: Option<&str>,
) {
    let has_path_bin = artifacts.iter().any(|a| {
        a.category == PathCategory::Binary
            && a.entry_kind != EntryKind::Dir
            && is_standard_bin_dir(&a.path)
            && !a.path.to_lowercase().contains("uninstall")
    });
    if has_path_bin {
        return;
    }

    let mut candidate_names: Vec<String> = Vec::new();
    let mut receipt_bins: Vec<PathBuf> = Vec::new();
    // 1. Check *-receipt.json (e.g. ~/.config/uv/uv-receipt.json)
    for art in artifacts.iter() {
        if art.path.ends_with("-receipt.json")
            && let Ok(text) = fs::read_to_string(&art.path)
            && let Ok(json) = serde_json::from_str::<serde_json::Value>(&text)
        {
            if let Some(prefix) = json.get("install_prefix").and_then(|v| v.as_str())
                && let Some(bins) = json.get("binaries").and_then(|v| v.as_array())
            {
                for b in bins.iter().filter_map(|x| x.as_str()) {
                    let full = Path::new(prefix).join(b);
                    if full.exists() {
                        receipt_bins.push(full);
                    }
                }
            }
            if let Some(name) = json
                .get("source")
                .and_then(|s| s.get("name"))
                .and_then(|v| v.as_str())
            {
                candidate_names.push(name.to_string());
            }
        }
    }
    for full in receipt_bins {
        if !artifacts.iter().any(|a| a.path == full.to_string_lossy()) {
            push_discovered_bin(artifacts, &full);
        }
    }

    if let Some(pkg) = parse_npm_package_name(raw_install_cmd) {
        candidate_names.push(short_npm_name(&pkg));
    }
    if let Some(u_name) = infer_name_from_url(script_url.unwrap_or(raw_install_cmd)) {
        candidate_names.push(u_name);
    }

    for name in candidate_names {
        for bin_dir in standard_bin_dirs() {
            let candidate = bin_dir.join(&name);
            if candidate.exists()
                && !artifacts
                    .iter()
                    .any(|a| a.path == candidate.to_string_lossy())
            {
                push_discovered_bin(artifacts, &candidate);
                return;
            }
        }
    }
}

fn push_discovered_bin(artifacts: &mut Vec<DiscoveredArtifact>, path: &Path) {
    let Ok(meta) = fs::symlink_metadata(path) else {
        return;
    };
    let entry_kind = if meta.file_type().is_symlink() {
        EntryKind::Symlink
    } else if meta.is_dir() {
        EntryKind::Dir
    } else {
        EntryKind::File
    };
    let size_bytes = if meta.is_file() { meta.len() } else { 0 };
    let is_exec = fs::metadata(path)
        .map(|m| m.is_file() && (m.permissions().mode() & 0o111 != 0))
        .unwrap_or(false);
    let path_str = path.to_string_lossy().to_string();
    artifacts.push(DiscoveredArtifact {
        path: path_str.clone(),
        category: PathCategory::Binary,
        entry_kind,
        size_bytes,
        is_executable: is_exec,
        requires_root: path_requires_root(&path_str),
    });
}

fn standard_bin_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Ok(home) = std::env::var("HOME") {
        let h = PathBuf::from(home);
        dirs.push(h.join(".local/bin"));
        dirs.push(h.join("bin"));
        dirs.push(h.join(".npm-global/bin"));
        dirs.push(h.join(".local/share/pnpm"));
        dirs.push(h.join(".local/share/pnpm/bin"));
        dirs.push(h.join(".cargo/bin"));
    }
    dirs.push(PathBuf::from("/usr/local/bin"));
    dirs
}

fn is_standard_bin_dir(path: &str) -> bool {
    path.contains("/.local/bin/")
        || path.contains("/.npm-global/bin/")
        || path.contains("/.local/share/pnpm/")
        || path.contains("/.cargo/bin/")
        || path.starts_with("/usr/local/bin/")
        || path.starts_with("/usr/bin/")
        || Path::new(path)
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
            == Some("bin")
}

fn score_binary_candidate(path: &str, name_hints: &[String]) -> i32 {
    let lower = path.to_lowercase();
    let file_name = Path::new(path)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_lowercase();

    if file_name.contains("uninstall") {
        return -1000;
    }
    if file_name.ends_with(".so") || file_name.contains(".so.") || file_name.ends_with(".dylib") {
        return -800;
    }

    let mut score = 0i32;

    if is_standard_bin_dir(path) {
        score += 120;
    }
    if lower.contains("/.local/bin/") || lower.starts_with("/usr/local/bin/") || lower.contains("/.npm-global/bin/") {
        score += 40;
    }
    if lower.contains("/lib/") || lower.contains("/lib64/") {
        score -= 100;
    }
    if file_name.contains("probe")
        || file_name.contains("helper")
        || file_name.contains("cuda-probe")
        || file_name.contains("-impl")
    {
        score -= 160;
    }
    // Slight penalty for sub-utilities like `uvx` vs `uv` or `llama-server` vs `llama`
    for hint in name_hints {
        let h = hint.to_lowercase();
        if file_name == h {
            score += 150;
        } else if file_name.starts_with(&h) {
            score += 40;
        }
    }

    score
}

pub fn infer_tool_metadata(
    raw_install_cmd: &str,
    script_url: Option<&str>,
    script_content: Option<&str>,
    artifacts: &[DiscoveredArtifact],
) -> DetectedMetadata {
    let binaries: Vec<&DiscoveredArtifact> = artifacts
        .iter()
        .filter(|a| a.category == PathCategory::Binary && a.entry_kind != EntryKind::Dir)
        .collect();

    let mut hints: Vec<String> = Vec::new();
    let npm_pkg = parse_npm_package_name(raw_install_cmd);
    if let Some(ref pkg) = npm_pkg {
        hints.push(short_npm_name(pkg));
    }
    if let Some(u_name) = infer_name_from_url(script_url.unwrap_or(raw_install_cmd)) {
        hints.push(u_name);
    }

    let uninstall_bin = binaries
        .iter()
        .find(|b| b.path.to_lowercase().contains("uninstall"));

    let primary_bin = binaries
        .iter()
        .filter(|b| !b.path.to_lowercase().contains("uninstall"))
        .max_by_key(|b| score_binary_candidate(&b.path, &hints))
        .copied();

    let desktop_file = artifacts
        .iter()
        .find(|a| a.category == PathCategory::Desktop && a.path.ends_with(".desktop"));

    let gui_cmd = desktop_file.and_then(|df| {
        let p = Path::new(&df.path);
        if let Some(fname) = p.file_name().and_then(|n| n.to_str()) {
            Some(format!("gtk-launch {fname}"))
        } else {
            parse_desktop_exec(p)
        }
    });

    let name = primary_bin
        .and_then(|b| Path::new(&b.path).file_name().and_then(|n| n.to_str()).map(str::to_string))
        .or_else(|| npm_pkg.as_deref().map(short_npm_name))
        .or_else(|| {
            desktop_file.and_then(|d| {
                Path::new(&d.path)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .map(str::to_string)
            })
        })
        .or_else(|| infer_name_from_url(script_url.unwrap_or(raw_install_cmd)))
        .unwrap_or_else(|| "curl-tool".to_string());

    let uv_proj = find_uv_project_root(artifacts);
    let cli_cmd = primary_bin
        .map(|b| b.path.clone())
        .or_else(|| uv_proj.as_ref().and_then(|p| p.cli_cmd.clone()));
    let gui_cmd = gui_cmd.or_else(|| {
        if primary_bin.is_none() {
            uv_proj.as_ref().and_then(|p| p.gui_cmd.clone())
        } else {
            None
        }
    });
    let uninstall_cmd = uninstall_bin.map(|b| b.path.clone());
    let update_cmd = npm_pkg
        .as_deref()
        .map(|p| format!("npm install -g {p}@latest"))
        .or_else(|| {
            if primary_bin.is_none() {
                uv_proj.as_ref().and_then(|p| p.update_cmd.clone())
            } else {
                None
            }
        });
    let version_cmd = primary_bin
        .map(|b| format!("{} --version", b.path))
        .or_else(|| {
            if primary_bin.is_none() {
                uv_proj.as_ref().and_then(|p| p.version_cmd.clone())
            } else {
                None
            }
        });
    let update_source = if let Some(ref pkg) = npm_pkg {
        Some(format!("https://registry.npmjs.org/{pkg}/latest"))
    } else {
        infer_github_release_source(raw_install_cmd, script_url, script_content, artifacts)
    };

    DetectedMetadata {
        name,
        cli_cmd,
        gui_cmd,
        uninstall_cmd,
        update_cmd,
        version_cmd,
        update_source,
    }
}

struct UvProjectCommands {
    cli_cmd: Option<String>,
    gui_cmd: Option<String>,
    update_cmd: Option<String>,
    version_cmd: Option<String>,
}

fn find_uv_project_root(artifacts: &[DiscoveredArtifact]) -> Option<UvProjectCommands> {
    let pyproject = artifacts
        .iter()
        .find(|a| a.entry_kind != EntryKind::Dir && a.path.ends_with("/pyproject.toml"))?;
    let project_dir = Path::new(&pyproject.path).parent()?;
    let dir_str = project_dir.to_string_lossy();

    let sp_py = project_dir.join("sp.py");
    let cli_py = project_dir.join("cli.py");
    let git_dir = project_dir.join(".git");

    let has_sp = artifacts.iter().any(|a| Path::new(&a.path) == sp_py);
    let has_cli = artifacts.iter().any(|a| Path::new(&a.path) == cli_py);
    let has_git = artifacts.iter().any(|a| Path::new(&a.path) == git_dir);

    if !has_sp && !has_cli {
        return None;
    }

    let pkg_version_expr = artifacts.iter().find_map(|a| {
        let p = Path::new(&a.path);
        if p.file_name().and_then(|n| n.to_str()) != Some("__init__.py") {
            return None;
        }
        let pkg_dir = p.parent()?;
        if pkg_dir.parent()? != project_dir {
            return None;
        }
        let pkg = pkg_dir.file_name()?.to_str()?;
        if pkg.is_empty() || !pkg.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
            return None;
        }
        let src = fs::read_to_string(p).ok()?;
        let attr = if src.lines().any(|l| l.trim_start().starts_with("VERSION =") || l.trim_start().starts_with("VERSION=")) {
            "VERSION"
        } else if src.lines().any(|l| l.trim_start().starts_with("__version__ =") || l.trim_start().starts_with("__version__=")) {
            "__version__"
        } else {
            return None;
        };
        Some(format!(
            "uv --directory {dir_str} run python -c \"print(__import__('{pkg}').{attr})\""
        ))
    });

    let cli_supports_version = has_cli
        && fs::read_to_string(&cli_py)
            .map(|src| src.contains("--version"))
            .unwrap_or(false);

    Some(UvProjectCommands {
        cli_cmd: has_cli.then(|| format!("uv --directory {dir_str} run cli.py --help")),
        gui_cmd: has_sp.then(|| format!("uv --directory {dir_str} run sp.py")),
        update_cmd: has_git.then(|| format!("git -C {dir_str} pull --ff-only && uv sync --directory {dir_str}")),
        version_cmd: pkg_version_expr.or_else(|| {
            cli_supports_version.then(|| format!("uv --directory {dir_str} run cli.py --version"))
        }),
    })
}

pub fn parse_npm_package_name(raw: &str) -> Option<String> {
    let mut tokens: Vec<&str> = raw.split_whitespace().collect();
    while let Some(first) = tokens.first() {
        let base = Path::new(first).file_name().and_then(|n| n.to_str()).unwrap_or("");
        if matches!(base, "sudo" | "env") {
            tokens.remove(0);
        } else {
            break;
        }
    }
    if tokens.is_empty() {
        return None;
    }
    let bin = Path::new(tokens[0]).file_name()?.to_str()?;
    if bin == "npm" {
        let has_install = tokens.iter().any(|t| matches!(*t, "install" | "i" | "add"));
        if !has_install {
            return None;
        }
        for tok in tokens.iter().skip(1) {
            if tok.starts_with('-') || matches!(*tok, "install" | "i" | "add") {
                continue;
            }
            return Some(strip_npm_version(tok));
        }
    } else if bin == "npx" {
        for tok in tokens.iter().skip(1) {
            if tok.starts_with('-') {
                continue;
            }
            return Some(strip_npm_version(tok));
        }
    }
    None
}

fn strip_npm_version(spec: &str) -> String {
    if let Some(rest) = spec.strip_prefix('@') {
        if let Some((pkg, _ver)) = rest.split_once('@') {
            return format!("@{pkg}");
        }
        return spec.to_string();
    }
    spec.split_once('@').map(|(p, _)| p).unwrap_or(spec).to_string()
}

fn short_npm_name(pkg: &str) -> String {
    pkg.rsplit('/').next().unwrap_or(pkg).to_string()
}

fn parse_desktop_exec(path: &Path) -> Option<String> {
    let text = fs::read_to_string(path).ok()?;
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("Exec=") {
            let cleaned = rest
                .split_whitespace()
                .filter(|t| !t.starts_with('%'))
                .collect::<Vec<_>>()
                .join(" ");
            if !cleaned.is_empty() {
                return Some(cleaned);
            }
        }
    }
    None
}

fn infer_name_from_url(text: &str) -> Option<String> {
    let re = Regex::new(r"https?://([^\s/'\x22]+)(/[^\s'\x22]*)?").ok()?;
    let caps = re.captures(text)?;
    let host = caps.get(1)?.as_str();
    let path = caps.get(2).map(|m| m.as_str()).unwrap_or("");
    let segments: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();

    // GitHub / raw.githubusercontent URLs place repo at /<owner>/<repo>/...
    if matches!(host, "github.com" | "www.github.com" | "raw.githubusercontent.com")
        && segments.len() >= 2
    {
        return Some(segments[1].trim_end_matches(".git").to_string());
    }

    for seg in segments {
        let lower = seg.to_lowercase();
        if !matches!(
            lower.as_str(),
            "install" | "install.sh" | "setup" | "setup.sh" | "main" | "master" | "raw" | "releases" | "latest" | "download"
        ) {
            return Some(seg.trim_end_matches(".sh").trim_end_matches(".git").to_string());
        }
    }
    host.split('.').next().map(str::to_string)
}

fn infer_github_release_source(
    raw_install_cmd: &str,
    script_url: Option<&str>,
    script_content: Option<&str>,
    artifacts: &[DiscoveredArtifact],
) -> Option<String> {
    // Check cargo-dist receipt JSONs for GitHub owner/name first
    for art in artifacts {
        if art.path.ends_with("-receipt.json")
            && let Ok(text) = fs::read_to_string(&art.path)
            && let Ok(json) = serde_json::from_str::<serde_json::Value>(&text)
            && json.get("source").and_then(|s| s.get("release_type")).and_then(|v| v.as_str()) == Some("github")
            && let (Some(owner), Some(name)) = (
                json.get("source").and_then(|s| s.get("owner")).and_then(|v| v.as_str()),
                json.get("source").and_then(|s| s.get("name")).and_then(|v| v.as_str()),
            )
        {
            return Some(format!("https://api.github.com/repos/{owner}/{name}/releases/latest"));
        }
    }

    let gh_re = Regex::new(
        r"https?://(?:github\.com|raw\.githubusercontent\.com|api\.github\.com/repos)/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)",
    )
    .ok()?;
    for haystack in [
        Some(raw_install_cmd),
        script_url,
        script_content,
    ]
    .into_iter()
    .flatten()
    {
        if let Some(caps) = gh_re.captures(haystack) {
            let owner = caps.get(1)?.as_str();
            let repo = caps.get(2)?.as_str().trim_end_matches(".git");
            return Some(format!("https://api.github.com/repos/{owner}/{repo}/releases/latest"));
        }
    }
    script_url.map(str::to_string)
}
