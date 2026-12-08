use std::collections::HashSet;
use std::fs;
use tempfile::TempDir;

use misbar_core::db::{Database, NewToolInput, is_newer_version};
use misbar_core::installer::parse_curl_pipe_command;
use misbar_core::models::{
    DiscoveredArtifact, EntryKind, PathCategory, PendingShellDiff, ResettableField, ToolEditPatch,
};
use misbar_core::runner::{extract_version_string, verify_command_is_registered};
use misbar_core::tracker::diff_added_lines;
use misbar_core::uninstaller::{
    build_uninstall_plan, dir_has_unregistered_entries, execute_uninstall, revert_shell_modification,
};

#[test]
fn test_raw_install_cmd_preserved_and_field_reset() {
    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();

    let raw_cmd = "curl -LsSf https://llama.app/install.sh | sh";
    let tool_id = db
        .insert_tool(NewToolInput {
            raw_install_cmd: raw_cmd.to_string(),
            detected_name: "llama".to_string(),
            detected_cli_cmd: Some("/usr/local/bin/llama".to_string()),
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: Some("/usr/local/bin/llama --version".to_string()),
            detected_update_source: Some("https://api.github.com/repos/ex/llama/releases/latest".to_string()),
            installed_version: Some("1.4.0".to_string()),
            artifacts: vec![],
            shell_diffs: vec![],
        })
        .unwrap();

    // Update custom name and cli_cmd
    let updated = db
        .update_tool_fields(
            tool_id,
            ToolEditPatch {
                name: Some(Some("llama-custom".to_string())),
                cli_cmd: Some(Some("/usr/local/bin/llama --verbose".to_string())),
                gui_cmd: None,
                uninstall_cmd: None,
                update_cmd: None,
                version_cmd: None,
                update_source: None,
                raw_install_cmd: None,
            },
        )
        .unwrap();

    assert_eq!(updated.raw_install_cmd, raw_cmd);
    assert_eq!(updated.name.effective.as_deref(), Some("llama-custom"));
    assert!(updated.name.is_custom);
    assert_eq!(
        updated.cli_cmd.effective.as_deref(),
        Some("/usr/local/bin/llama --verbose")
    );

    // Reset name back to auto-detected value
    let reset = db.reset_field(tool_id, ResettableField::Name).unwrap();
    assert_eq!(reset.name.effective.as_deref(), Some("llama"));
    assert!(!reset.name.is_custom);
    assert_eq!(reset.raw_install_cmd, raw_cmd);
}

#[test]
fn test_strict_execution_policy_blocks_unregistered_binary() {
    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();

    let bin_path = tmp.path().join("mytool");
    fs::write(&bin_path, "#!/bin/sh\necho ok\n").unwrap();

    let tool_id = db
        .insert_tool(NewToolInput {
            raw_install_cmd: "curl -sS https://ex.com/i.sh | sh".to_string(),
            detected_name: "mytool".to_string(),
            detected_cli_cmd: Some(bin_path.to_string_lossy().to_string()),
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: None,
            detected_update_source: None,
            installed_version: None,
            artifacts: vec![DiscoveredArtifact {
                path: bin_path.to_string_lossy().to_string(),
                category: PathCategory::Binary,
                entry_kind: EntryKind::File,
                size_bytes: 19,
                is_executable: true,
                requires_root: false,
            }],
            shell_diffs: vec![],
        })
        .unwrap();

    let details = db.get_tool_details(tool_id).unwrap();

    // Registered binary passes
    assert!(verify_command_is_registered(
        &bin_path.to_string_lossy(),
        &details.paths,
        false
    )
    .is_ok());

    // Arbitrary unregistered binary is blocked unless explicitly customized by user
    assert!(verify_command_is_registered("/bin/rm -rf /tmp/x", &details.paths, false).is_err());
    assert!(verify_command_is_registered("/usr/bin/env", &details.paths, true).is_ok());
}

#[test]
fn test_safe_uninstall_preserves_unregistered_files_and_reverts_shell_only() {
    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();

    let shared_dir = tmp.path().join("shared_bin");
    fs::create_dir_all(&shared_dir).unwrap();
    let tool_bin = shared_dir.join("llama");
    let unrelated_file = shared_dir.join("other_user_tool");
    fs::write(&tool_bin, b"binary").unwrap();
    fs::write(&unrelated_file, b"keep-me").unwrap();

    let tool_only_dir = tmp.path().join("llama_config");
    fs::create_dir_all(&tool_only_dir).unwrap();
    let cfg_file = tool_only_dir.join("config.toml");
    fs::write(&cfg_file, b"k=v").unwrap();

    let bashrc = tmp.path().join(".bashrc");
    fs::write(
        &bashrc,
        "export EDITOR=nvim\nexport PATH=\"$HOME/.local/bin:$PATH\"\n# user comment\n",
    )
    .unwrap();

    let tool_id = db
        .insert_tool(NewToolInput {
            raw_install_cmd: "curl -LsSf https://llama.app/install.sh | sh".to_string(),
            detected_name: "llama".to_string(),
            detected_cli_cmd: Some(tool_bin.to_string_lossy().to_string()),
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: None,
            detected_update_source: None,
            installed_version: None,
            artifacts: vec![
                DiscoveredArtifact {
                    path: shared_dir.to_string_lossy().to_string(),
                    category: PathCategory::Binary,
                    entry_kind: EntryKind::Dir,
                    size_bytes: 0,
                    is_executable: false,
                    requires_root: false,
                },
                DiscoveredArtifact {
                    path: tool_bin.to_string_lossy().to_string(),
                    category: PathCategory::Binary,
                    entry_kind: EntryKind::File,
                    size_bytes: 6,
                    is_executable: true,
                    requires_root: false,
                },
                DiscoveredArtifact {
                    path: tool_only_dir.to_string_lossy().to_string(),
                    category: PathCategory::Config,
                    entry_kind: EntryKind::Dir,
                    size_bytes: 0,
                    is_executable: false,
                    requires_root: false,
                },
                DiscoveredArtifact {
                    path: cfg_file.to_string_lossy().to_string(),
                    category: PathCategory::Config,
                    entry_kind: EntryKind::File,
                    size_bytes: 3,
                    is_executable: false,
                    requires_root: false,
                },
            ],
            shell_diffs: vec![PendingShellDiff {
                shell_file: bashrc.to_string_lossy().to_string(),
                added_lines: vec!["export PATH=\"$HOME/.local/bin:$PATH\"".to_string()],
                before_sha256: "a".to_string(),
                after_sha256: "b".to_string(),
            }],
        })
        .unwrap();

    // Plan must flag shared_dir as NOT deleted because it has an unregistered file
    let plan = build_uninstall_plan(&db, tool_id).unwrap();
    let shared_plan = plan
        .items
        .iter()
        .find(|i| i.path == shared_dir.to_string_lossy())
        .unwrap();
    assert!(!shared_plan.will_delete);

    // Execute full uninstall
    let report = execute_uninstall(&db, tool_id, false, None, false).unwrap();
    assert!(!tool_bin.exists());
    assert!(!cfg_file.exists());
    assert!(!tool_only_dir.exists());
    // Unrelated file AND shared dir must survive
    assert!(unrelated_file.exists());
    assert!(shared_dir.exists());
    assert!(report.deleted_paths.contains(&tool_bin.to_string_lossy().to_string()));

    // .bashrc should have ONLY the added line removed, preserving user's lines
    let bashrc_after = fs::read_to_string(&bashrc).unwrap();
    assert_eq!(bashrc_after, "export EDITOR=nvim\n# user comment\n");
}

#[test]
fn test_diff_added_lines_and_revert_shell() {
    let before = vec!["export A=1".to_string(), "alias ll='ls -la'".to_string()];
    let after = vec![
        "export A=1".to_string(),
        "alias ll='ls -la'".to_string(),
        "# Added by uv".to_string(),
        "export PATH=\"$HOME/.local/bin:$PATH\"".to_string(),
    ];
    let added = diff_added_lines(&before, &after);
    assert_eq!(added.len(), 2);

    let tmp = TempDir::new().unwrap();
    let rc = tmp.path().join(".zshrc");
    fs::write(
        &rc,
        "export A=1\n# Added by uv\nexport PATH=\"$HOME/.local/bin:$PATH\"\nexport USER_VAR=42\n",
    )
    .unwrap();

    let changed = revert_shell_modification(&misbar_core::models::ShellModification {
        id: 1,
        tool_id: 1,
        shell_file: rc.to_string_lossy().to_string(),
        added_lines: added,
        before_sha256: String::new(),
        after_sha256: String::new(),
        created_at: String::new(),
    })
    .unwrap();
    assert!(changed);
    assert_eq!(
        fs::read_to_string(&rc).unwrap(),
        "export A=1\nexport USER_VAR=42\n"
    );
}

#[test]
fn test_dir_has_unregistered_entries_helper() {
    let tmp = TempDir::new().unwrap();
    let f1 = tmp.path().join("registered");
    let f2 = tmp.path().join("unregistered");
    fs::write(&f1, b"1").unwrap();
    fs::write(&f2, b"2").unwrap();

    let s1 = f1.to_string_lossy().to_string();
    let mut set = HashSet::new();
    set.insert(s1.as_str());
    assert!(dir_has_unregistered_entries(tmp.path(), &set));
}

#[test]
fn test_curl_parser_and_version_helpers() {
    let parsed = parse_curl_pipe_command("curl -LsSf https://llama.app/install.sh | sh -s -- --yes")
        .expect("should parse");
    assert_eq!(parsed.url, "https://llama.app/install.sh");
    assert_eq!(parsed.interpreter, "sh");
    assert_eq!(parsed.args, vec!["--yes"]);

    assert!(parse_curl_pipe_command("curl https://x.sh | sh && rm -rf /tmp/foo").is_none());
    assert_eq!(
        extract_version_string("llama version v1.4.2 (build 99)").as_deref(),
        Some("1.4.2")
    );
    assert!(is_newer_version(Some("1.4.2"), Some("v1.5.0")));
    assert!(!is_newer_version(Some("1.5.0"), Some("1.5.0")));
}

#[tokio::test]
async fn test_pty_interactive_input_and_rpc_dispatch() {
    use std::sync::Arc;
    use std::time::Duration;
    use tokio::sync::Notify;
    use serde_json::json;
    use misbar_core::installer::PtyManager;
    use misbar_core::rpc::{AppContext, dispatch};
    use misbar_core::tracker::sha256_hex;
    use misbar_core::tray::TrayHandle;

    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();
    let pty = PtyManager::new(tmp.path().join("rt"), vec![tmp.path().to_string_lossy().to_string()]);
    let ctx = AppContext {
        db: db.clone(),
        pty: pty.clone(),
        tray: Arc::new(TrayHandle::disabled()),
        socket_path: tmp.path().join("misbar.sock").to_string_lossy().to_string(),
        poll_interval_secs: 3600,
        shutdown: Arc::new(Notify::new()),
    };

    // 1. Test interactive PTY input with verified script
    let script = "#!/bin/sh\nprintf 'Confirm? '\nread -r ans\necho \"GOT:$ans\"\n";
    let sha = sha256_hex(script.as_bytes());
    let sid = pty
        .start_install_session(
            db.clone(),
            "curl -s https://example.com/i.sh | sh".to_string(),
            Some(script.to_string()),
            Some(sha),
            Some("https://example.com/i.sh".to_string()),
            Some("sh".to_string()),
            vec![],
            None,
        )
        .unwrap();

    tokio::time::sleep(Duration::from_millis(150)).await;
    pty.send_input(&sid, "yes-misbar\n").unwrap();

    let mut full_out = String::new();
    let mut exit_code = None;
    let mut tool_id = None;
    for _ in 0..150 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        let snap = pty.poll_session(&sid, true).unwrap();
        for c in snap.output_chunks {
            full_out.push_str(&c);
        }
        if !snap.running {
            exit_code = snap.exit_code;
            tool_id = snap.tool_id;
            break;
        }
    }
    assert_eq!(exit_code, Some(0));
    assert!(full_out.contains("GOT:yes-misbar"), "output was: {full_out}");
    let tid = tool_id.expect("tool should be saved in SQLite");

    // 2. Test JSON-RPC dispatch against that tool
    let status = dispatch(&ctx, "daemon.status", json!({})).await.unwrap();
    assert_eq!(status["tools_count"], 1);

    let extra_file = tmp.path().join("extra.conf");
    fs::write(&extra_file, b"x=1").unwrap();
    let added = dispatch(
        &ctx,
        "tools.add_manual_path",
        json!({"tool_id": tid, "path": extra_file.to_string_lossy()}),
    )
    .await
    .unwrap();
    let path_id = added["id"].as_i64().unwrap();

    // Untracking removes DB record without deleting disk file
    dispatch(
        &ctx,
        "tools.untrack_path",
        json!({"tool_id": tid, "path_id": path_id}),
    )
    .await
    .unwrap();
    assert!(extra_file.exists());
}

#[test]
fn test_binary_scoring_prefers_path_bin_over_cuda_probe_and_filters_browser_noise() {
    use misbar_core::tracker::{infer_tool_metadata, is_noise_path};

    assert!(is_noise_path(
        "/home/hossam/.config/BraveSoftware/Brave-Browser/Default/Cookies",
        &[]
    ));
    assert!(is_noise_path(
        "/home/hossam/.config/mozilla/firefox/profile/data.sqlite",
        &[]
    ));
    assert!(is_noise_path(
        "/home/hossam/.local/share/atyaf/logs/language_server.log",
        &[]
    ));

    let artifacts = vec![
        DiscoveredArtifact {
            path: "/home/hossam/.llama-app/cuda-probe".to_string(),
            category: PathCategory::Binary,
            entry_kind: EntryKind::File,
            size_bytes: 1000,
            is_executable: true,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: "/home/hossam/.llama-app/llama".to_string(),
            category: PathCategory::Binary,
            entry_kind: EntryKind::File,
            size_bytes: 5000,
            is_executable: true,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: "/home/hossam/.local/bin/llama".to_string(),
            category: PathCategory::Binary,
            entry_kind: EntryKind::File,
            size_bytes: 5000,
            is_executable: true,
            requires_root: false,
        },
    ];

    let meta = infer_tool_metadata(
        "curl -LsSf https://llama.app/install.sh | sh",
        Some("https://llama.app/install.sh"),
        None,
        &artifacts,
    );
    assert_eq!(meta.name, "llama");
    assert_eq!(
        meta.cli_cmd.as_deref(),
        Some("/home/hossam/.local/bin/llama")
    );
    assert_eq!(
        meta.version_cmd.as_deref(),
        Some("/home/hossam/.local/bin/llama --version")
    );
}

#[test]
fn test_npm_and_npx_parsing_and_metadata() {
    use misbar_core::tracker::{infer_tool_metadata, parse_npm_package_name};

    assert_eq!(
        parse_npm_package_name("npm install -g @biomejs/biome@1.9.4").as_deref(),
        Some("@biomejs/biome")
    );
    assert_eq!(
        parse_npm_package_name("npx -y prettier --version").as_deref(),
        Some("prettier")
    );

    let artifacts = vec![DiscoveredArtifact {
        path: "/home/hossam/.npm-global/bin/biome".to_string(),
        category: PathCategory::Binary,
        entry_kind: EntryKind::Symlink,
        size_bytes: 0,
        is_executable: true,
        requires_root: false,
    }];
    let meta = infer_tool_metadata(
        "npm install -g @biomejs/biome",
        None,
        None,
        &artifacts,
    );
    assert_eq!(meta.name, "biome");
    assert_eq!(
        meta.update_cmd.as_deref(),
        Some("npm install -g @biomejs/biome@latest")
    );
    assert_eq!(
        meta.update_source.as_deref(),
        Some("https://registry.npmjs.org/@biomejs/biome/latest")
    );
}

#[tokio::test]
async fn test_pty_stop_cleans_up_aborted_artifacts() {
    use std::time::Duration;
    use misbar_core::installer::PtyManager;
    use misbar_core::tracker::sha256_hex;

    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();

    // Put target inside $HOME/.local/share/misbar-abort-test so Snapshot tracks it
    let home = std::env::var("HOME").unwrap();
    let test_dir = std::path::PathBuf::from(&home).join(".local/share/misbar-abort-test");
    let _ = fs::remove_dir_all(&test_dir);
    let partial_file = test_dir.join("partial.bin");

    let pty = PtyManager::new(tmp.path().join("rt"), vec![tmp.path().to_string_lossy().to_string()]);
    let script = format!(
        "#!/bin/sh\nmkdir -p '{}'\necho partial > '{}'\nsleep 30\n",
        test_dir.display(),
        partial_file.display()
    );
    let sha = sha256_hex(script.as_bytes());
    let sid = pty
        .start_install_session(
            db.clone(),
            "curl -s https://example.com/abort.sh | sh".to_string(),
            Some(script),
            Some(sha),
            Some("https://example.com/abort.sh".to_string()),
            Some("sh".to_string()),
            vec![],
            None,
        )
        .unwrap();

    // Wait until partial file is created on disk
    for _ in 0..30 {
        if partial_file.exists() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert!(partial_file.exists(), "partial file should exist before cancel");

    // Stop/cancel installation
    pty.stop_session(&sid).unwrap();

    let mut snap = pty.poll_session(&sid, false).unwrap();
    for _ in 0..40 {
        if !snap.running {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
        snap = pty.poll_session(&sid, false).unwrap();
    }

    assert!(!snap.running);
    assert!(snap.cancelled);
    assert!(snap.tool_id.is_none());
    assert!(!partial_file.exists(), "partial file must be cleaned on stop");
    assert!(!test_dir.exists(), "created empty dir must be cleaned on stop");
    assert!(snap.cleaned_paths_count >= 2);
}

#[test]
fn test_extract_version_ignores_ipv4_and_backup_export_import_roundtrip() {
    use misbar_core::runner::extract_version_string;

    // Must NOT match 127.0.0.1 as version 127.0.0
    assert_eq!(
        extract_version_string("status 'The Ollama API is now available at 127.0.0.1:11434.'"),
        None
    );
    assert_eq!(
        extract_version_string("Listening on 0.0.0.0:8080\nllama version v1.2.3\n").as_deref(),
        Some("1.2.3")
    );

    let tmp1 = TempDir::new().unwrap();
    let db1 = Database::open(&tmp1.path().join("src.db")).unwrap();
    let tid = db1
        .insert_tool(NewToolInput {
            raw_install_cmd: "curl -LsSf https://llama.app/install.sh | sh".to_string(),
            detected_name: "llama".to_string(),
            detected_cli_cmd: Some("/home/hossam/.local/bin/llama".to_string()),
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: Some("/home/hossam/.local/bin/llama --version".to_string()),
            detected_update_source: None,
            installed_version: Some("1.1.0-dev".to_string()),
            artifacts: vec![],
            shell_diffs: vec![],
        })
        .unwrap();
    db1.update_tool_fields(
        tid,
        ToolEditPatch {
            name: None,
            cli_cmd: Some(Some("/home/hossam/.local/bin/llama serve".to_string())),
            gui_cmd: None,
            uninstall_cmd: None,
            update_cmd: None,
            version_cmd: None,
            update_source: None,
            raw_install_cmd: None,
        },
    )
    .unwrap();

    let backup_file = tmp1.path().join("misbar-backup.json");
    let exp = db1.export_backup(&backup_file).unwrap();
    assert_eq!(exp.tools_count, 1);

    // Restore onto a brand-new machine DB
    let tmp2 = TempDir::new().unwrap();
    let db2 = Database::open(&tmp2.path().join("new_machine.db")).unwrap();
    let imp = db2.import_backup(&backup_file).unwrap();
    assert_eq!(imp.imported_count, 1);
    assert_eq!(imp.skipped_count, 0);

    // Re-importing the same backup skips duplicate
    let imp2 = db2.import_backup(&backup_file).unwrap();
    assert_eq!(imp2.imported_count, 0);
    assert_eq!(imp2.skipped_count, 1);

    let restored = db2.list_tools().unwrap();
    assert_eq!(restored.len(), 1);
    assert_eq!(restored[0].install_status, "pending_install");
    assert_eq!(
        restored[0].raw_install_cmd,
        "curl -LsSf https://llama.app/install.sh | sh"
    );
    assert_eq!(
        restored[0].cli_cmd.custom.as_deref(),
        Some("/home/hossam/.local/bin/llama serve")
    );
    assert_eq!(restored[0].installed_version, None);
}

#[test]
fn test_package_subtree_pruning_and_safe_uninstall_and_pty_path() {
    use misbar_core::installer::enriched_pty_path;
    use misbar_core::tracker::{is_inside_package_subtree, is_package_subtree_root};

    assert!(is_package_subtree_root(
        "/home/hossam/.npm-global/lib/node_modules/omniroute"
    ));
    assert!(is_package_subtree_root(
        "/home/hossam/.npm-global/lib/node_modules/@deepseek-ai/dsh"
    ));
    assert!(!is_package_subtree_root(
        "/home/hossam/.npm-global/lib/node_modules/@deepseek-ai"
    ));
    assert!(!is_package_subtree_root(
        "/home/hossam/.npm-global/lib/node_modules"
    ));
    assert!(is_inside_package_subtree(
        "/home/hossam/.npm-global/lib/node_modules/omniroute/dist/index.js"
    ));

    let p = enriched_pty_path();
    assert!(p.contains(".local/bin"));
    assert!(p.contains(".npm-global/bin"));

    // Verify self-contained package dir is removed cleanly without affecting sibling package
    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();
    let nm_root = tmp.path().join("lib/node_modules");
    let pkg_a = nm_root.join("omniroute");
    let pkg_b = nm_root.join("otherpkg");
    fs::create_dir_all(pkg_a.join("sub")).unwrap();
    fs::create_dir_all(&pkg_b).unwrap();
    fs::write(pkg_a.join("sub/index.js"), b"console.log(1)").unwrap();
    fs::write(pkg_b.join("keep.js"), b"keep").unwrap();

    let tid = db
        .insert_tool(NewToolInput {
            raw_install_cmd: "npm install -g omniroute".to_string(),
            detected_name: "omniroute".to_string(),
            detected_cli_cmd: None,
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: None,
            detected_update_source: None,
            installed_version: Some("3.8.54".to_string()),
            artifacts: vec![DiscoveredArtifact {
                path: pkg_a.to_string_lossy().to_string(),
                category: PathCategory::Other,
                entry_kind: EntryKind::Dir,
                size_bytes: 14,
                is_executable: false,
                requires_root: false,
            }],
            shell_diffs: vec![],
        })
        .unwrap();

    let plan = build_uninstall_plan(&db, tid).unwrap();
    assert!(plan.items[0].will_delete);
    execute_uninstall(&db, tid, false, None, false).unwrap();
    assert!(!pkg_a.exists());
    assert!(pkg_b.exists());
}

#[test]
fn test_parse_curl_variants_github_repo_inference_and_uv_project_policy() {
    use misbar_core::models::{TrackSource, TrackedPath};
    use misbar_core::tracker::infer_tool_metadata;

    // 1. Strata-style two-step download-then-run command
    let strata_cmd = "curl -fsSL --connect-timeout 15 --max-time 120 https://github.com/Niko1221/Strata/releases/latest/download/install.sh -o install.sh && sh install.sh";
    let parsed_strata = parse_curl_pipe_command(strata_cmd).expect("should parse curl -o && sh");
    assert_eq!(
        parsed_strata.url,
        "https://github.com/Niko1221/Strata/releases/latest/download/install.sh"
    );
    assert_eq!(parsed_strata.interpreter, "sh");
    assert!(parsed_strata.args.is_empty());

    // 2. Hermes-style bash -s -- --non-interactive
    let hermes_cmd = "curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash -s -- --non-interactive";
    let parsed_hermes = parse_curl_pipe_command(hermes_cmd).expect("should parse bash -s --");
    assert_eq!(parsed_hermes.interpreter, "bash");
    assert_eq!(parsed_hermes.args, vec!["--non-interactive"]);

    // 3. GitHub repo inference + uv project inference (pyvideotrans style)
    let tmp = TempDir::new().unwrap();
    let proj_dir = tmp.path().join("pyvideotrans");
    fs::create_dir_all(proj_dir.join(".git")).unwrap();
    fs::create_dir_all(proj_dir.join("videotrans")).unwrap();
    fs::write(proj_dir.join("pyproject.toml"), "[project]\nname='pyVideoTrans'\n").unwrap();
    fs::write(proj_dir.join("sp.py"), "print('gui')\n").unwrap();
    fs::write(proj_dir.join("cli.py"), "import argparse\n# --version\nprint('cli')\n").unwrap();
    fs::write(proj_dir.join("videotrans/__init__.py"), "VERSION = \"v4.20\"\n").unwrap();

    let artifacts = vec![
        DiscoveredArtifact {
            path: proj_dir.to_string_lossy().to_string(),
            category: PathCategory::Data,
            entry_kind: EntryKind::Dir,
            size_bytes: 0,
            is_executable: false,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: proj_dir.join(".git").to_string_lossy().to_string(),
            category: PathCategory::Other,
            entry_kind: EntryKind::Dir,
            size_bytes: 12,
            is_executable: false,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: proj_dir.join("pyproject.toml").to_string_lossy().to_string(),
            category: PathCategory::Data,
            entry_kind: EntryKind::File,
            size_bytes: 32,
            is_executable: false,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: proj_dir.join("sp.py").to_string_lossy().to_string(),
            category: PathCategory::Data,
            entry_kind: EntryKind::File,
            size_bytes: 13,
            is_executable: false,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: proj_dir.join("cli.py").to_string_lossy().to_string(),
            category: PathCategory::Data,
            entry_kind: EntryKind::File,
            size_bytes: 13,
            is_executable: false,
            requires_root: false,
        },
        DiscoveredArtifact {
            path: proj_dir.join("videotrans/__init__.py").to_string_lossy().to_string(),
            category: PathCategory::Data,
            entry_kind: EntryKind::File,
            size_bytes: 18,
            is_executable: false,
            requires_root: false,
        },
    ];

    let detected = infer_tool_metadata(
        "git clone https://github.com/jianchang512/pyvideotrans.git ~/pyvideotrans && uv sync --directory ~/pyvideotrans",
        None,
        None,
        &artifacts,
    );
    assert_eq!(detected.name, "pyvideotrans");
    assert_eq!(
        detected.update_source.as_deref(),
        Some("https://api.github.com/repos/jianchang512/pyvideotrans/releases/latest")
    );
    assert_eq!(
        detected.gui_cmd.as_deref(),
        Some(format!("uv --directory {} run sp.py", proj_dir.to_string_lossy()).as_str())
    );
    assert_eq!(
        detected.cli_cmd.as_deref(),
        Some(format!("uv --directory {} run cli.py --help", proj_dir.to_string_lossy()).as_str())
    );
    assert_eq!(
        detected.version_cmd.as_deref(),
        Some(format!("uv --directory {} run python -c \"print(__import__('videotrans').VERSION)\"", proj_dir.to_string_lossy()).as_str())
    );

    let tracked: Vec<TrackedPath> = artifacts
        .iter()
        .enumerate()
        .map(|(i, a)| TrackedPath {
            id: i as i64 + 1,
            tool_id: 1,
            path: a.path.clone(),
            category: a.category,
            entry_kind: a.entry_kind,
            size_bytes: a.size_bytes,
            is_executable: a.is_executable,
            requires_root: a.requires_root,
            source: TrackSource::Auto,
            exists_on_disk: true,
            created_at: String::new(),
        })
        .collect();

    assert!(verify_command_is_registered(detected.gui_cmd.as_deref().unwrap(), &tracked, false).is_ok());
    assert!(verify_command_is_registered(detected.version_cmd.as_deref().unwrap(), &tracked, false).is_ok());
    assert!(verify_command_is_registered(
        &format!("uv --directory {} run sp.py && id", proj_dir.to_string_lossy()),
        &tracked,
        false
    ).is_err());
    assert!(verify_command_is_registered("uv --directory /tmp/evil run sp.py", &tracked, false).is_err());
}

#[tokio::test]
async fn test_update_check_sh_sources_and_summary_formatting() {
    use misbar_core::db::{Database, NewToolInput};
    use misbar_core::models::{ToolUpdateInfo, UpdateCheckReport};
    use misbar_core::updater::{
        check_all_updates, format_update_check_summary, is_shell_script_url,
    };

    assert!(is_shell_script_url("https://ollama.com/install.sh"));
    assert!(is_shell_script_url("https://pi.dev/install.sh?foo=bar"));
    assert!(!is_shell_script_url("https://api.github.com/repos/astral-sh/uv/releases/latest"));

    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("test.db")).unwrap();

    for (name, url) in [
        ("llama", "https://llama.app/install.sh"),
        ("pi", "https://pi.dev/install.sh"),
        ("ollama", "https://ollama.com/install.sh"),
    ] {
        db.insert_tool(NewToolInput {
            raw_install_cmd: format!("curl -fsSL {url} | sh"),
            detected_name: name.to_string(),
            detected_cli_cmd: None,
            detected_gui_cmd: None,
            detected_uninstall_cmd: None,
            detected_update_cmd: None,
            detected_version_cmd: None,
            detected_update_source: Some(url.to_string()),
            installed_version: Some("1.0.0".to_string()),
            artifacts: vec![],
            shell_diffs: vec![],
        })
        .unwrap();
    }

    let rep = check_all_updates(&db, false).await.unwrap();
    assert_eq!(rep.checked_tools, 0);
    assert!(rep.errors.is_empty());
    assert_eq!(
        rep.no_version_source_tools,
        vec!["ollama".to_string(), "pi".to_string(), "llama".to_string()]
    );

    let (title_ok, body_ok) = format_update_check_summary(&UpdateCheckReport {
        checked_tools: 6,
        updates_found: vec![],
        no_version_source_tools: vec!["llama".into(), "pi".into(), "ollama".into()],
        errors: vec![],
    });
    assert_eq!(title_ok, "جميع الأدوات محدّثة (6 أداة)");
    assert!(!body_ok.contains("لا يوجد مصدر إصدارات للفحص"));
    assert!(body_ok.is_empty());

    let (title_upd, body_upd) = format_update_check_summary(&UpdateCheckReport {
        checked_tools: 6,
        updates_found: vec![ToolUpdateInfo {
            tool_id: 1,
            tool_name: "uv".into(),
            installed_version: Some("0.13.13".into()),
            latest_version: "0.14.0".into(),
        }],
        no_version_source_tools: vec![],
        errors: vec![],
    });
    assert_eq!(title_upd, "يوجد 1 تحديث متوفر");
    assert!(body_upd.contains("uv (0.13.13 ← 0.14.0)"));

    let (title_err, body_err) = format_update_check_summary(&UpdateCheckReport {
        checked_tools: 2,
        updates_found: vec![],
        no_version_source_tools: vec![],
        errors: vec!["uv: HTTP 403".into()],
    });
    assert_eq!(title_err, "تعذّر فحص 1 أداة");
    assert!(body_err.contains("uv: HTTP 403"));
}

#[tokio::test]
async fn test_pty_resize_and_arrow_key_raw_input() {
    use std::sync::Arc;
    use std::time::Duration;
    use tokio::sync::Notify;
    use serde_json::json;
    use misbar_core::installer::PtyManager;
    use misbar_core::rpc::{AppContext, dispatch};
    use misbar_core::tracker::sha256_hex;
    use misbar_core::tray::TrayHandle;

    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();
    let pty = PtyManager::new(tmp.path().join("rt"), vec![tmp.path().to_string_lossy().to_string()]);
    let ctx = AppContext {
        db: db.clone(),
        pty: pty.clone(),
        tray: Arc::new(TrayHandle::disabled()),
        socket_path: tmp.path().join("misbar.sock").to_string_lossy().to_string(),
        poll_interval_secs: 3600,
        shutdown: Arc::new(Notify::new()),
    };

    // Put terminal in raw mode without echo, read 4 bytes (ESC [ B space), print hex
    let script = "#!/bin/sh\nstty raw -echo\ndd bs=4 count=1 2>/dev/null | od -An -tx1\nstty sane\n";
    let sha = sha256_hex(script.as_bytes());
    let sid = pty
        .start_install_session(
            db,
            "curl -s https://example.com/menu.sh | sh".to_string(),
            Some(script.to_string()),
            Some(sha),
            Some("https://example.com/menu.sh".to_string()),
            Some("sh".to_string()),
            vec![],
            None,
        )
        .unwrap();

    // Test pty.resize via JSON-RPC dispatch
    dispatch(
        &ctx,
        "pty.resize",
        json!({"session_id": sid, "rows": 40, "cols": 120}),
    )
    .await
    .unwrap();

    tokio::time::sleep(Duration::from_millis(200)).await;
    dispatch(
        &ctx,
        "pty.send_input",
        json!({"session_id": sid, "data": "\x1b[B "}),
    )
    .await
    .unwrap();

    let mut full_out = String::new();
    let mut exit_code = None;
    for _ in 0..150 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        let snap = pty.poll_session(&sid, true).unwrap();
        for c in snap.output_chunks {
            full_out.push_str(&c);
        }
        if !snap.running {
            exit_code = snap.exit_code;
            break;
        }
    }
    assert_eq!(exit_code, Some(0));
    assert!(full_out.contains("1b") && full_out.contains("5b") && full_out.contains("42") && full_out.contains("20"), "output was: {full_out}");
}

#[tokio::test]
async fn test_failed_install_reports_diagnostic_error_and_does_not_register_tool() {
    use std::time::Duration;
    use misbar_core::installer::{PtyManager, format_install_failure_message};

    let msg = format_install_failure_message(
        127,
        "node: error while loading shared libraries: libsimdjson.so.37: cannot open shared object file: No such file or directory\r\n",
    );
    assert!(msg.contains("Exit 127"), "msg was: {msg}");
    assert!(msg.contains("libsimdjson.so.37"), "msg was: {msg}");

    let tmp = TempDir::new().unwrap();
    let db = Database::open(&tmp.path().join("misbar.db")).unwrap();
    let pty = PtyManager::new(
        tmp.path().join("rt"),
        vec![tmp.path().to_string_lossy().to_string()],
    );

    let sid = pty
        .start_install_session(
            db.clone(),
            "definitely-missing-misbar-test-cmd".to_string(),
            None,
            None,
            None,
            None,
            vec![],
            None,
        )
        .unwrap();

    let mut snap = pty.poll_session(&sid, false).unwrap();
    for _ in 0..50 {
        tokio::time::sleep(Duration::from_millis(80)).await;
        snap = pty.poll_session(&sid, false).unwrap();
        if !snap.running {
            break;
        }
    }
    assert!(!snap.running);
    assert_eq!(snap.exit_code, Some(127));
    assert_eq!(snap.tool_id, None);
    let err = snap.error.expect("failed install should surface an error");
    assert!(err.contains("Exit 127"), "err was: {err}");
    assert!(db.list_tools().unwrap().is_empty());
}

