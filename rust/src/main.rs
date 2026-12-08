use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::Duration;

use anyhow::Result;
use tokio::sync::{Notify, mpsc};

use misbar_core::db::Database;
use misbar_core::installer::PtyManager;
use misbar_core::rpc::{AppContext, serve_unix_socket};
use misbar_core::tray::{TrayCommand, TrayHandle};
use misbar_core::updater::{
    check_all_updates, send_check_error_notification, send_check_summary_notification,
};

fn resolve_ui_binary(configured: Option<&str>) -> Option<PathBuf> {
    if let Some(bin) = configured {
        let p = PathBuf::from(bin);
        if p.is_file() || !bin.contains('/') {
            return Some(p);
        }
    }
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        let sibling = dir.join("misbar");
        if sibling.is_file() {
            return Some(sibling);
        }
    }
    for candidate in ["/usr/bin/misbar", "/opt/misbar/misbar"] {
        let p = PathBuf::from(candidate);
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn default_data_dir() -> PathBuf {
    if let Ok(xdg) = std::env::var("XDG_DATA_HOME")
        && !xdg.is_empty()
    {
        return PathBuf::from(xdg).join("misbar");
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
    PathBuf::from(home).join(".local/share/misbar")
}

fn default_socket_path() -> PathBuf {
    if let Ok(rt) = std::env::var("XDG_RUNTIME_DIR")
        && !rt.is_empty()
    {
        return PathBuf::from(rt).join("misbar.sock");
    }
    let uid = unsafe { libc::geteuid() };
    PathBuf::from(format!("/tmp/misbar-{uid}.sock"))
}

#[tokio::main]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let mut db_path = default_data_dir().join("misbar.db");
    let mut socket_path = default_socket_path();
    let mut enable_tray = true;
    let mut poll_interval_secs = 6 * 3600;
    let mut ui_binary: Option<String> = None;
    let mut repair_db_only = false;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--db" if i + 1 < args.len() => {
                db_path = PathBuf::from(&args[i + 1]);
                i += 2;
            }
            "--socket" if i + 1 < args.len() => {
                socket_path = PathBuf::from(&args[i + 1]);
                i += 2;
            }
            "--poll-secs" if i + 1 < args.len() => {
                poll_interval_secs = args[i + 1].parse().unwrap_or(poll_interval_secs);
                i += 2;
            }
            "--ui-bin" if i + 1 < args.len() => {
                ui_binary = Some(args[i + 1].clone());
                i += 2;
            }
            "--no-tray" => {
                enable_tray = false;
                i += 1;
            }
            "--repair-db" => {
                repair_db_only = true;
                i += 1;
            }
            _ => {
                i += 1;
            }
        }
    }

    let data_dir = db_path
        .parent()
        .map(PathBuf::from)
        .unwrap_or_else(default_data_dir);
    let runtime_dir = data_dir.join("runtime");
    let db = Database::open(&db_path)?;

    if repair_db_only {
        for t in db.list_tools()? {
            let updated = db.redetect_tool_metadata(t.id)?;
            println!(
                "tool #{}: name={:?} cli={:?} version={:?} paths={}",
                updated.tool.id,
                updated.tool.name.effective,
                updated.tool.cli_cmd.effective,
                updated.tool.installed_version,
                updated.paths.len()
            );
        }
        return Ok(());
    }

    let excluded_prefixes = vec![data_dir.to_string_lossy().to_string()];
    let pty = PtyManager::new(runtime_dir, excluded_prefixes);
    let shutdown = Arc::new(Notify::new());

    let (tray_tx, mut tray_rx) = mpsc::unbounded_channel::<TrayCommand>();
    let tray = Arc::new(if enable_tray {
        TrayHandle::start(tray_tx)
    } else {
        TrayHandle::disabled()
    });

    if let Ok(tools) = db.list_tools() {
        let count = tools.iter().filter(|t| t.update_available).count();
        tray.set_updates_count(count);
    }

    // Background periodic update checker (network-only)
    let bg_db = db.clone();
    let bg_tray = Arc::clone(&tray);
    let bg_shutdown = Arc::clone(&shutdown);
    tokio::spawn(async move {
        let mut ticker = tokio::time::interval(Duration::from_secs(poll_interval_secs.max(60)));
        ticker.tick().await; // skip immediate tick at startup
        loop {
            tokio::select! {
                _ = bg_shutdown.notified() => break,
                _ = ticker.tick() => {
                    if let Ok(rep) = check_all_updates(&bg_db, true).await {
                        bg_tray.set_updates_count(rep.updates_found.len());
                    }
                }
            }
        }
    });

    // Handle tray menu events
    let tray_db = db.clone();
    let tray_ref = Arc::clone(&tray);
    let tray_shutdown = Arc::clone(&shutdown);
    tokio::spawn(async move {
        while let Some(cmd) = tray_rx.recv().await {
            match cmd {
                TrayCommand::CheckUpdatesNow => {
                    tray_ref.set_checking_updates(true);
                    let res = check_all_updates(&tray_db, false).await;
                    tray_ref.set_checking_updates(false);
                    match res {
                        Ok(rep) => {
                            let total_updates = tray_db
                                .list_tools()
                                .map(|tools| tools.iter().filter(|t| t.update_available).count())
                                .unwrap_or(rep.updates_found.len());
                            tray_ref.set_updates_count(total_updates);
                            send_check_summary_notification(&rep);
                        }
                        Err(e) => {
                            send_check_error_notification(&e.to_string());
                        }
                    }
                }
                TrayCommand::OpenUi => {
                    if let Some(bin) = resolve_ui_binary(ui_binary.as_deref())
                        && let Ok(mut child) = Command::new(bin)
                            .stdin(Stdio::null())
                            .stdout(Stdio::null())
                            .stderr(Stdio::null())
                            .spawn()
                    {
                        std::thread::spawn(move || {
                            let _ = child.wait();
                        });
                    }
                }
                TrayCommand::Quit => {
                    tray_shutdown.notify_waiters();
                    break;
                }
            }
        }
    });

    let ctx = AppContext {
        db,
        pty,
        tray,
        socket_path: socket_path.to_string_lossy().to_string(),
        poll_interval_secs,
        shutdown,
    };

    serve_unix_socket(ctx).await
}
