use std::sync::Arc;

use anyhow::{Result, anyhow};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::Notify;

use crate::db::Database;
use crate::installer::PtyManager;
use crate::models::{DaemonStatus, PathCategory, ResettableField, ToolEditPatch};
use crate::runner::{
    launch_external_terminal, launch_gui, refresh_tool_version, test_command_preview,
};
use crate::tray::TrayHandle;
use crate::uninstaller::{build_uninstall_plan, execute_uninstall};
use crate::updater::{check_all_updates, check_single_tool_update, start_tool_update};

#[derive(Clone)]
pub struct AppContext {
    pub db: Database,
    pub pty: PtyManager,
    pub tray: Arc<TrayHandle>,
    pub socket_path: String,
    pub poll_interval_secs: u64,
    pub shutdown: Arc<Notify>,
}

#[derive(Debug, Deserialize)]
struct RpcRequest {
    id: Option<Value>,
    method: String,
    #[serde(default)]
    params: Value,
}

#[derive(Debug, Serialize)]
struct RpcResponse {
    id: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

pub async fn serve_unix_socket(ctx: AppContext) -> Result<()> {
    let sock_path = std::path::Path::new(&ctx.socket_path);
    if let Some(parent) = sock_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if sock_path.exists() {
        let _ = std::fs::remove_file(sock_path);
    }

    let listener = UnixListener::bind(sock_path)?;
    loop {
        tokio::select! {
            _ = ctx.shutdown.notified() => break,
            accept_res = listener.accept() => {
                match accept_res {
                    Ok((stream, _)) => {
                        let c = ctx.clone();
                        tokio::spawn(async move {
                            let _ = handle_client(stream, c).await;
                        });
                    }
                    Err(e) => {
                        eprintln!("[misbar-daemon] accept error: {e}");
                    }
                }
            }
        }
    }
    let _ = std::fs::remove_file(sock_path);
    Ok(())
}

async fn handle_client(stream: UnixStream, ctx: AppContext) -> Result<()> {
    let (reader, mut writer) = stream.into_split();
    let mut lines = BufReader::new(reader).lines();

    while let Some(line) = lines.next_line().await? {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let resp = match serde_json::from_str::<RpcRequest>(trimmed) {
            Ok(req) => {
                let id = req.id.unwrap_or(Value::Null);
                match dispatch(&ctx, &req.method, req.params).await {
                    Ok(val) => RpcResponse {
                        id,
                        result: Some(val),
                        error: None,
                    },
                    Err(err) => RpcResponse {
                        id,
                        result: None,
                        error: Some(err.to_string()),
                    },
                }
            }
            Err(e) => RpcResponse {
                id: Value::Null,
                result: None,
                error: Some(format!("invalid JSON-RPC request: {e}")),
            },
        };
        let encoded = serde_json::to_string(&resp)?;
        writer.write_all(encoded.as_bytes()).await?;
        writer.write_all(b"\n").await?;
        writer.flush().await?;
    }
    Ok(())
}

pub async fn dispatch(ctx: &AppContext, method: &str, params: Value) -> Result<Value> {
    match method {
        "daemon.status" => {
            let tools = ctx.db.list_tools()?;
            let updates_available_count = tools.iter().filter(|t| t.update_available).count();
            ctx.tray.set_updates_count(updates_available_count);
            Ok(serde_json::to_value(DaemonStatus {
                running: true,
                tray_active: ctx.tray.is_active(),
                db_path: ctx.db.db_path().to_string(),
                socket_path: ctx.socket_path.clone(),
                tools_count: tools.len(),
                updates_available_count,
                poll_interval_secs: ctx.poll_interval_secs,
            })?)
        }
        "daemon.shutdown" => {
            ctx.shutdown.notify_waiters();
            Ok(json!({ "ok": true }))
        }
        "tools.list" => Ok(serde_json::to_value(ctx.db.list_tools()?)?),
        "tools.get_details" => {
            let tool_id = req_i64(&params, "tool_id")?;
            Ok(serde_json::to_value(ctx.db.get_tool_details(tool_id)?)?)
        }
        "tools.refresh_sizes" => {
            let tool_id = req_i64(&params, "tool_id")?;
            ctx.db.refresh_sizes(tool_id)?;
            Ok(serde_json::to_value(ctx.db.get_tool_details(tool_id)?)?)
        }
        "tools.redetect" => {
            let tool_id = req_i64(&params, "tool_id")?;
            Ok(serde_json::to_value(ctx.db.redetect_tool_metadata(tool_id)?)?)
        }
        "tools.update_fields" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let patch: ToolEditPatch = serde_json::from_value(
                params
                    .get("patch")
                    .cloned()
                    .ok_or_else(|| anyhow!("missing patch"))?,
            )?;
            Ok(serde_json::to_value(ctx.db.update_tool_fields(tool_id, patch)?)?)
        }
        "tools.reset_field" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let field: ResettableField = serde_json::from_value(
                params
                    .get("field")
                    .cloned()
                    .ok_or_else(|| anyhow!("missing field"))?,
            )?;
            Ok(serde_json::to_value(ctx.db.reset_field(tool_id, field)?)?)
        }
        "tools.add_manual_path" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let path = req_str(&params, "path")?;
            let cat: Option<PathCategory> = params
                .get("category")
                .and_then(|v| serde_json::from_value(v.clone()).ok());
            Ok(serde_json::to_value(
                ctx.db.add_manual_path(tool_id, &path, cat)?,
            )?)
        }
        "tools.untrack_path" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let path_id = req_i64(&params, "path_id")?;
            ctx.db.untrack_path(tool_id, path_id)?;
            Ok(json!({ "ok": true }))
        }
        "install.preview" => {
            let raw = req_str(&params, "raw_install_cmd")?;
            let preview = ctx.pty.preview_install_command(&raw).await?;
            Ok(serde_json::to_value(preview)?)
        }
        "install.start" => {
            let raw = req_str(&params, "raw_install_cmd")?;
            let metadata_only = params
                .get("preview_is_metadata_only")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let verified_script = if metadata_only {
                None
            } else {
                opt_str(&params, "verified_script")
            };
            let expected_sha256 = if metadata_only {
                None
            } else {
                opt_str(&params, "expected_sha256")
            };
            let script_url = opt_str(&params, "script_url");
            let interpreter = opt_str(&params, "interpreter");
            let interpreter_args: Vec<String> = params
                .get("interpreter_args")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let pending_tool_id = params.get("pending_tool_id").and_then(|v| v.as_i64());
            let sid = ctx.pty.start_install_session(
                ctx.db.clone(),
                raw,
                verified_script,
                expected_sha256,
                script_url,
                interpreter,
                interpreter_args,
                pending_tool_id,
            )?;
            Ok(json!({ "session_id": sid }))
        }
        "pty.send_input" => {
            let sid = req_str(&params, "session_id")?;
            let data = req_str(&params, "data")?;
            ctx.pty.send_input(&sid, &data)?;
            Ok(json!({ "ok": true }))
        }
        "pty.resize" => {
            let sid = req_str(&params, "session_id")?;
            let rows = req_i64(&params, "rows")?.clamp(10, 120) as u16;
            let cols = req_i64(&params, "cols")?.clamp(40, 300) as u16;
            ctx.pty.resize_session(&sid, rows, cols)?;
            Ok(json!({ "ok": true }))
        }
        "pty.poll" => {
            let sid = req_str(&params, "session_id")?;
            let drain = params.get("drain").and_then(|v| v.as_bool()).unwrap_or(true);
            Ok(serde_json::to_value(ctx.pty.poll_session(&sid, drain)?)?)
        }
        "pty.stop" => {
            let sid = req_str(&params, "session_id")?;
            ctx.pty.stop_session(&sid)?;
            Ok(json!({ "ok": true }))
        }
        "run.cli_pty" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let sid = ctx.pty.start_tool_cli_pty(&ctx.db, tool_id)?;
            Ok(json!({ "session_id": sid }))
        }
        "run.cli_external" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let term = launch_external_terminal(&ctx.db, tool_id)?;
            Ok(json!({ "terminal": term }))
        }
        "run.gui" => {
            let tool_id = req_i64(&params, "tool_id")?;
            launch_gui(&ctx.db, tool_id)?;
            Ok(json!({ "ok": true }))
        }
        "run.version_check" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let ver = refresh_tool_version(&ctx.db, tool_id)?;
            Ok(json!({ "version": ver }))
        }
        "run.test_command" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let command = req_str(&params, "command")?;
            let is_custom = params
                .get("is_custom")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let res = test_command_preview(&ctx.db, tool_id, &command, is_custom)?;
            Ok(serde_json::to_value(res)?)
        }
        "uninstall.plan" => {
            let tool_id = req_i64(&params, "tool_id")?;
            Ok(serde_json::to_value(build_uninstall_plan(&ctx.db, tool_id)?)?)
        }
        "uninstall.execute" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let run_uninstaller = params
                .get("run_tool_uninstaller")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let approve_root = params
                .get("approve_root_prompt")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let selected: Option<Vec<i64>> = params
                .get("selected_path_ids")
                .and_then(|v| serde_json::from_value(v.clone()).ok());
            let rep = execute_uninstall(&ctx.db, tool_id, run_uninstaller, selected, approve_root)?;
            Ok(serde_json::to_value(rep)?)
        }
        "updates.check_all" => {
            let notify = params.get("notify").and_then(|v| v.as_bool()).unwrap_or(true);
            ctx.tray.set_checking_updates(true);
            let res = check_all_updates(&ctx.db, notify).await;
            ctx.tray.set_checking_updates(false);
            let rep = res?;
            let total_updates = ctx
                .db
                .list_tools()
                .map(|tools| tools.iter().filter(|t| t.update_available).count())
                .unwrap_or(rep.updates_found.len());
            ctx.tray.set_updates_count(total_updates);
            Ok(serde_json::to_value(rep)?)
        }
        "updates.check_one" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let notify = params.get("notify").and_then(|v| v.as_bool()).unwrap_or(false);
            let info = check_single_tool_update(&ctx.db, tool_id, notify).await?;
            Ok(serde_json::to_value(info)?)
        }
        "updates.start" => {
            let tool_id = req_i64(&params, "tool_id")?;
            let sid = start_tool_update(&ctx.db, &ctx.pty, tool_id).await?;
            Ok(json!({ "session_id": sid }))
        }
        "backup.export" => {
            let path_str = opt_str(&params, "path").unwrap_or_else(|| {
                let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
                let date = chrono::Utc::now().format("%Y-%m-%d");
                format!("{home}/misbar-backup-{date}.json")
            });
            let expanded = crate::db::expand_tilde(&path_str);
            let res = ctx.db.export_backup(std::path::Path::new(&expanded))?;
            Ok(serde_json::to_value(res)?)
        }
        "backup.import" => {
            let path_str = req_str(&params, "path")?;
            let expanded = crate::db::expand_tilde(&path_str);
            let res = ctx.db.import_backup(std::path::Path::new(&expanded))?;
            Ok(serde_json::to_value(res)?)
        }
        _ => Err(anyhow!("unknown RPC method: {method}")),
    }
}

fn req_i64(params: &Value, key: &str) -> Result<i64> {
    params
        .get(key)
        .and_then(|v| v.as_i64())
        .ok_or_else(|| anyhow!("missing or invalid integer param '{key}'"))
}

fn req_str(params: &Value, key: &str) -> Result<String> {
    params
        .get(key)
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .ok_or_else(|| anyhow!("missing or invalid string param '{key}'"))
}

fn opt_str(params: &Value, key: &str) -> Option<String> {
    params.get(key).and_then(|v| v.as_str()).map(str::to_string)
}
