use std::path::Path;
use std::process::{Command, Stdio};

use anyhow::{Context, Result, anyhow};
use regex::Regex;

use crate::db::{Database, expand_tilde};
use crate::models::{CommandTestResult, PathCategory, TrackedPath};

/// Verifies that an auto-detected command targets a path actually tracked for the tool.
/// Custom user-edited commands are permitted ONLY on explicit user click (`is_custom == true`).
pub fn verify_command_is_registered(
    command: &str,
    tracked_paths: &[TrackedPath],
    is_custom: bool,
) -> Result<()> {
    if is_custom {
        return Ok(());
    }
    let tokens: Vec<&str> = command.split_whitespace().collect();
    let Some(first) = tokens.first() else {
        return Err(anyhow!("empty command"));
    };

    // Special case: `gtk-launch <name>.desktop`
    if (*first == "gtk-launch" || *first == "gio")
        && let Some(arg) = tokens.last()
    {
        let desktop_registered = tracked_paths.iter().any(|tp| {
            tp.category == PathCategory::Desktop
                && (tp.path == *arg
                    || Path::new(&tp.path)
                        .file_name()
                        .and_then(|n| n.to_str())
                        .map(|n| n == *arg)
                        .unwrap_or(false))
        });
        if desktop_registered {
            return Ok(());
        }
        return Err(anyhow!(
            "refused unregistered desktop entry in command: {command}"
        ));
    }

    // Special case: `uv --directory <tracked_dir> run <tracked_script> [args...]`
    // or `uv --directory <tracked_dir> run python -c "print(__import__('<pkg>').VERSION)"`
    if Path::new(first).file_name().and_then(|n| n.to_str()) == Some("uv")
        && tokens.len() >= 5
        && tokens[1] == "--directory"
        && tokens[3] == "run"
        && !command.contains("&&")
        && !command.contains("||")
        && !command.contains(';')
        && !command.contains('|')
        && !command.contains("`")
        && !command.contains("$(")
    {
        let dir_expanded = expand_tilde(tokens[2]);
        let dir_tracked = path_is_tracked(&dir_expanded, tracked_paths);
        if tokens[4] == "python"
            && tokens.get(5) == Some(&"-c")
            && tokens.len() == 7
            && let Some(expr) = Some(tokens[6].trim_matches('"'))
            && let Some(rest) = expr.strip_prefix("print(__import__('")
            && let Some((pkg, attr)) = rest.split_once("').")
            && matches!(attr, "VERSION)" | "__version__)")
            && !pkg.is_empty()
            && pkg.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        {
            let init_path = Path::new(&dir_expanded).join(pkg).join("__init__.py");
            if dir_tracked && path_is_tracked(&init_path.to_string_lossy(), tracked_paths) {
                return Ok(());
            }
        }
        let script_path = Path::new(&dir_expanded).join(tokens[4]);
        let script_tracked = path_is_tracked(&script_path.to_string_lossy(), tracked_paths);
        if dir_tracked && script_tracked {
            return Ok(());
        }
        return Err(anyhow!(
            "refused unregistered uv project script in command: {command}"
        ));
    }

    if path_is_tracked(&expand_tilde(first), tracked_paths)
        || path_is_tracked(first, tracked_paths)
    {
        Ok(())
    } else {
        Err(anyhow!(
            "refused to execute unregistered binary '{first}' (not in tool's tracked paths)"
        ))
    }
}

fn path_is_tracked(candidate: &str, tracked_paths: &[TrackedPath]) -> bool {
    let target_canon = std::fs::canonicalize(candidate).ok();
    tracked_paths.iter().any(|tp| {
        if tp.path == candidate {
            return true;
        }
        if let Some(ref tc) = target_canon
            && let Ok(tp_canon) = std::fs::canonicalize(&tp.path)
        {
            return &tp_canon == tc;
        }
        false
    })
}

/// Runs a tool's version command and extracts the reported version string.
pub fn detect_version_from_command(version_cmd: &str) -> Result<Option<String>> {
    let out = Command::new("sh")
        .arg("-c")
        .arg(version_cmd)
        .env("PATH", crate::installer::enriched_pty_path())
        .stdin(Stdio::null())
        .output()
        .with_context(|| format!("failed to execute version command: {version_cmd}"))?;

    let combined = format!(
        "{}\n{}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    Ok(extract_version_string(&combined))
}

pub fn extract_version_string(output: &str) -> Option<String> {
    let ipv4_re = Regex::new(r"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b").ok()?;
    let ver_re = Regex::new(r"(?i)\bv?(\d+\.\d+(?:\.\d+)?(?:-[A-Za-z0-9.]+)?)\b").ok()?;
    for line in output.lines() {
        let cleaned = ipv4_re.replace_all(line, " ");
        if let Some(caps) = ver_re.captures(&cleaned) {
            return Some(caps.get(1)?.as_str().to_string());
        }
    }
    None
}

/// Checks the tool's installed version using ONLY its registered (or user-edited) version command, on explicit user action.
pub fn refresh_tool_version(db: &Database, tool_id: i64) -> Result<Option<String>> {
    let details = db.get_tool_details(tool_id)?;
    let vfield = &details.tool.version_cmd;
    let Some(cmd) = vfield.effective.as_deref() else {
        return Ok(None);
    };
    verify_command_is_registered(cmd, &details.paths, vfield.is_custom)?;
    let version = detect_version_from_command(cmd)?;
    db.set_installed_version(tool_id, version.clone())?;
    Ok(version)
}

/// Executes a test run for the edit-form "Test" button (CLI or Version command) without saving.
pub fn test_command_preview(
    db: &Database,
    tool_id: i64,
    command: &str,
    is_custom_value: bool,
) -> Result<CommandTestResult> {
    let details = db.get_tool_details(tool_id)?;
    verify_command_is_registered(command, &details.paths, is_custom_value)?;

    let out = Command::new("sh")
        .arg("-c")
        .arg(command)
        .env("PATH", crate::installer::enriched_pty_path())
        .stdin(Stdio::null())
        .output()
        .with_context(|| format!("failed to test command: {command}"))?;

    Ok(CommandTestResult {
        command: command.to_string(),
        exit_code: out.status.code().unwrap_or(-1),
        stdout: String::from_utf8_lossy(&out.stdout).to_string(),
        stderr: String::from_utf8_lossy(&out.stderr).to_string(),
        success: out.status.success(),
    })
}

/// Launches the tool's CLI in an external Linux terminal emulator.
pub fn launch_external_terminal(db: &Database, tool_id: i64) -> Result<String> {
    let details = db.get_tool_details(tool_id)?;
    let cli = &details.tool.cli_cmd;
    let cmd = cli
        .effective
        .as_deref()
        .ok_or_else(|| anyhow!("no CLI command configured"))?;
    verify_command_is_registered(cmd, &details.paths, cli.is_custom)?;

    let wrapped = format!("{cmd}; echo ''; echo '[Misbar] Press Enter to close...'; read _");
    let candidates: &[(&str, &[&str])] = &[
        ("x-terminal-emulator", &["-e", "sh", "-c"]),
        ("gnome-terminal", &["--", "sh", "-c"]),
        ("konsole", &["-e", "sh", "-c"]),
        ("xfce4-terminal", &["-e"]),
        ("alacritty", &["-e", "sh", "-c"]),
        ("kitty", &["sh", "-c"]),
        ("xterm", &["-e", "sh", "-c"]),
    ];

    for (term, prefix) in candidates {
        if command_exists(term) {
            let mut proc_cmd = Command::new(term);
            for p in *prefix {
                proc_cmd.arg(p);
            }
            proc_cmd.arg(&wrapped);
            proc_cmd
                .env("PATH", crate::installer::enriched_pty_path())
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .with_context(|| format!("failed to launch {term}"))?;
            return Ok((*term).to_string());
        }
    }
    Err(anyhow!(
        "no supported external terminal found (tried x-terminal-emulator, gnome-terminal, konsole, xfce4-terminal, alacritty, kitty, xterm)"
    ))
}

/// Launches the tool's GUI via its registered `.desktop` file or user-edited GUI command.
pub fn launch_gui(db: &Database, tool_id: i64) -> Result<()> {
    let details = db.get_tool_details(tool_id)?;
    let gui = &details.tool.gui_cmd;
    let cmd = gui
        .effective
        .as_deref()
        .ok_or_else(|| anyhow!("no GUI command or .desktop file configured"))?;
    verify_command_is_registered(cmd, &details.paths, gui.is_custom)?;

    Command::new("sh")
        .arg("-c")
        .arg(cmd)
        .env("PATH", crate::installer::enriched_pty_path())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .with_context(|| format!("failed to launch GUI command: {cmd}"))?;
    Ok(())
}

fn command_exists(bin: &str) -> bool {
    let path_var = crate::installer::enriched_pty_path();
    path_var
        .split(':')
        .any(|dir| Path::new(dir).join(bin).is_file())
}
