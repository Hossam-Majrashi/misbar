use std::sync::Arc;

use anyhow::{Result, anyhow};
use notify_rust::Notification;
use regex::Regex;
use serde_json::Value;
use tokio::sync::Semaphore;
use tokio::task::JoinSet;

use crate::db::{Database, is_newer_version};
use crate::installer::PtyManager;
use crate::models::{ToolRecord, ToolUpdateInfo, UpdateCheckReport};
use crate::runner::extract_version_string;

const MAX_CONCURRENT_CHECKS: usize = 4;

pub fn is_shell_script_url(url: &str) -> bool {
    let base = url.split(['?', '#']).next().unwrap_or(url);
    base.trim().to_ascii_lowercase().ends_with(".sh")
}

enum ToolCheckOutcome {
    Found {
        tool: ToolRecord,
        latest: String,
    },
    NoVersionSource(String),
    Error(String),
}

/// Checks all installed tools over the network ONLY (max 4 concurrent, 15s timeout each).
/// Never executes any local tool binary in the background.
pub async fn check_all_updates(db: &Database, notify_desktop: bool) -> Result<UpdateCheckReport> {
    let tools = db.list_tools()?;
    let client = reqwest::Client::builder()
        .user_agent("misbar/0.1")
        .timeout(std::time::Duration::from_secs(15))
        .build()?;

    let mut report = UpdateCheckReport {
        checked_tools: 0,
        updates_found: Vec::new(),
        no_version_source_tools: Vec::new(),
        errors: Vec::new(),
    };

    let semaphore = Arc::new(Semaphore::new(MAX_CONCURRENT_CHECKS));
    let mut join_set = JoinSet::new();
    let mut outcomes: Vec<(usize, ToolCheckOutcome)> = Vec::new();

    for (idx, tool) in tools.into_iter().enumerate() {
        if tool.install_status != "installed" {
            continue;
        }
        let name = tool
            .name
            .effective
            .clone()
            .unwrap_or_else(|| format!("tool-{}", tool.id));
        let Some(source) = tool.update_source.effective.clone() else {
            outcomes.push((idx, ToolCheckOutcome::NoVersionSource(name)));
            continue;
        };
        if is_shell_script_url(&source) {
            outcomes.push((idx, ToolCheckOutcome::NoVersionSource(name)));
            continue;
        }

        let client = client.clone();
        let sem = Arc::clone(&semaphore);
        join_set.spawn(async move {
            let Ok(_permit) = sem.acquire_owned().await else {
                return (idx, ToolCheckOutcome::Error(format!("{name}: check cancelled")));
            };
            let outcome = match fetch_latest_version(&client, &source).await {
                Ok(Some(latest)) => ToolCheckOutcome::Found { tool, latest },
                Ok(None) => ToolCheckOutcome::NoVersionSource(name),
                Err(e) => ToolCheckOutcome::Error(format!("{name}: {e}")),
            };
            (idx, outcome)
        });
    }

    while let Some(joined) = join_set.join_next().await {
        match joined {
            Ok(item) => outcomes.push(item),
            Err(e) => report.errors.push(format!("task failed: {e}")),
        }
    }

    outcomes.sort_by_key(|(idx, _)| *idx);

    for (_, outcome) in outcomes {
        match outcome {
            ToolCheckOutcome::Found { tool, latest } => {
                report.checked_tools += 1;
                let _ = db.set_latest_version(tool.id, Some(latest.clone()));
                if is_newer_version(tool.installed_version.as_deref(), Some(&latest)) {
                    let name = tool
                        .name
                        .effective
                        .clone()
                        .unwrap_or_else(|| format!("tool-{}", tool.id));
                    let info = ToolUpdateInfo {
                        tool_id: tool.id,
                        tool_name: name,
                        installed_version: tool.installed_version.clone(),
                        latest_version: latest,
                    };
                    if notify_desktop {
                        send_update_notification(&info);
                    }
                    report.updates_found.push(info);
                }
            }
            ToolCheckOutcome::NoVersionSource(name) => {
                report.no_version_source_tools.push(name);
            }
            ToolCheckOutcome::Error(msg) => {
                report.errors.push(msg);
            }
        }
    }

    Ok(report)
}

pub async fn check_single_tool_update(
    db: &Database,
    tool_id: i64,
    notify_desktop: bool,
) -> Result<Option<ToolUpdateInfo>> {
    let tool = db.get_tool(tool_id)?;
    let Some(source) = tool.update_source.effective.clone() else {
        return Ok(None);
    };
    let client = reqwest::Client::builder()
        .user_agent("misbar/0.1")
        .timeout(std::time::Duration::from_secs(15))
        .build()?;

    let Some(latest) = fetch_latest_version(&client, &source).await? else {
        return Ok(None);
    };
    db.set_latest_version(tool_id, Some(latest.clone()))?;
    if is_newer_version(tool.installed_version.as_deref(), Some(&latest)) {
        let info = ToolUpdateInfo {
            tool_id,
            tool_name: tool.name.effective.unwrap_or_else(|| tool_id.to_string()),
            installed_version: tool.installed_version,
            latest_version: latest,
        };
        if notify_desktop {
            send_update_notification(&info);
        }
        return Ok(Some(info));
    }
    Ok(None)
}

/// Starts an update session inside PTY using either `custom_update_cmd` or the stored `raw_install_cmd`,
/// tracking any newly added files/paths into SQLite.
pub async fn start_tool_update(
    db: &Database,
    pty: &PtyManager,
    tool_id: i64,
) -> Result<String> {
    let tool: ToolRecord = db.get_tool(tool_id)?;
    let cmd = tool
        .update_cmd
        .effective
        .clone()
        .unwrap_or_else(|| tool.raw_install_cmd.clone());

    if cmd.trim().is_empty() {
        return Err(anyhow!("no update or install command available for tool"));
    }

    let preview = pty.preview_install_command(&cmd).await?;
    let (verified_script, expected_sha) = if preview.preview_is_metadata_only {
        (None, None)
    } else {
        (preview.script_content, preview.script_sha256)
    };
    pty.start_install_session(
        db.clone(),
        cmd,
        verified_script,
        expected_sha,
        preview.script_url,
        preview.interpreter,
        preview.interpreter_args,
        Some(tool_id),
    )
}

async fn fetch_latest_version(client: &reqwest::Client, source_url: &str) -> Result<Option<String>> {
    let api_url = normalize_github_api_url(source_url);
    let resp = client.get(&api_url).send().await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let body = resp.text().await?;
    if let Ok(json) = serde_json::from_str::<Value>(&body) {
        if let Some(tag) = json.get("tag_name").and_then(|v| v.as_str()) {
            return Ok(Some(tag.trim_start_matches(['v', 'V']).to_string()));
        }
        if let Some(ver) = json.get("version").and_then(|v| v.as_str()) {
            return Ok(Some(ver.trim_start_matches(['v', 'V']).to_string()));
        }
    }

    // Never regex-scrape arbitrary numbers (like 127.0.0.1) out of shell install scripts
    let trimmed = body.trim_start();
    if source_url.ends_with(".sh")
        || trimmed.starts_with("#!")
        || trimmed.contains("set -e")
        || trimmed.contains("curl ")
    {
        return Ok(None);
    }

    // Only accept plain short version strings (e.g. a `/latest` version endpoint)
    if body.lines().count() <= 3 {
        return Ok(extract_version_string(&body));
    }
    Ok(None)
}

pub fn normalize_github_api_url(url: &str) -> String {
    if url.contains("api.github.com/repos/") {
        return url.to_string();
    }
    if let Ok(re) = Regex::new(r"^https?://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)")
        && let Some(caps) = re.captures(url)
    {
        let owner = &caps[1];
        let repo = caps[2].trim_end_matches(".git");
        return format!("https://api.github.com/repos/{owner}/{repo}/releases/latest");
    }
    url.to_string()
}

fn send_update_notification(info: &ToolUpdateInfo) {
    let curr = info.installed_version.as_deref().unwrap_or("غير معروف");
    let body = format!(
        "الإصدار الحالي: {curr} ← الجديد: {}\nافتح مسبار لتشغيل التحديث.",
        info.latest_version
    );
    let _ = Notification::new()
        .summary(&format!("تحديث جديد متاح: {}", info.tool_name))
        .body(&body)
        .appname("Misbar")
        .show();
}

pub fn format_update_check_summary(report: &UpdateCheckReport) -> (String, String) {
    let short_errors = |errors: &[String]| -> String {
        if errors.len() <= 2 {
            errors.join("؛ ")
        } else {
            format!("{} (+{} أخرى)", errors[..2].join("؛ "), errors.len() - 2)
        }
    };

    let mut body_lines: Vec<String> = Vec::new();
    let title = if !report.updates_found.is_empty() {
        let updates_list = report
            .updates_found
            .iter()
            .map(|u| {
                let curr = u.installed_version.as_deref().unwrap_or("؟");
                format!("{} ({curr} ← {})", u.tool_name, u.latest_version)
            })
            .collect::<Vec<_>>()
            .join("، ");
        body_lines.push(updates_list);
        if !report.errors.is_empty() {
            body_lines.push(format!(
                "تعذّر فحص {} أداة: {}",
                report.errors.len(),
                short_errors(&report.errors)
            ));
        }
        format!("يوجد {} تحديث متوفر", report.updates_found.len())
    } else if !report.errors.is_empty() {
        body_lines.push(short_errors(&report.errors));
        format!("تعذّر فحص {} أداة", report.errors.len())
    } else {
        format!("جميع الأدوات محدّثة ({} أداة)", report.checked_tools)
    };

    (title, body_lines.join("\n"))
}

pub fn send_check_summary_notification(report: &UpdateCheckReport) {
    let (title, body) = format_update_check_summary(report);
    let mut notif = Notification::new();
    notif.summary(&title).appname("Misbar");
    if !body.is_empty() {
        notif.body(&body);
    }
    let _ = notif.show();
}

pub fn send_check_error_notification(err: &str) {
    let _ = Notification::new()
        .summary("تعذّر فحص 1 أداة")
        .body(err)
        .appname("Misbar")
        .show();
}
