use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;

use ksni::TrayService;
use tokio::sync::mpsc;

#[derive(Debug, Clone)]
pub enum TrayCommand {
    CheckUpdatesNow,
    OpenUi,
    Quit,
}

pub struct MisbarTray {
    updates_count: Arc<AtomicUsize>,
    checking_updates: Arc<AtomicBool>,
    cmd_tx: mpsc::UnboundedSender<TrayCommand>,
}

impl ksni::Tray for MisbarTray {
    fn id(&self) -> String {
        "misbar".into()
    }

    fn activate(&mut self, _x: i32, _y: i32) {
        let _ = self.cmd_tx.send(TrayCommand::OpenUi);
    }

    fn icon_name(&self) -> String {
        "misbar".into()
    }

    fn icon_pixmap(&self) -> Vec<ksni::Icon> {
        tray_icon_pixmap()
    }

    fn title(&self) -> String {
        let count = self.updates_count.load(Ordering::Relaxed);
        if count > 0 {
            format!("Misbar ({count} تحديث)")
        } else {
            "Misbar — مسبار".into()
        }
    }

    fn tool_tip(&self) -> ksni::ToolTip {
        let count = self.updates_count.load(Ordering::Relaxed);
        let desc = if count > 0 {
            format!("تتوفر {count} تحديثات لأدوات curl")
        } else {
            "يراقب التحديثات في الخلفية".into()
        };
        ksni::ToolTip {
            title: "Misbar (مسبار)".into(),
            description: desc,
            icon_name: "misbar".into(),
            icon_pixmap: tray_icon_pixmap(),
        }
    }

    fn menu(&self) -> Vec<ksni::MenuItem<Self>> {
        use ksni::menu::*;
        let count = self.updates_count.load(Ordering::Relaxed);
        let checking = self.checking_updates.load(Ordering::Relaxed);
        let status_label = if count > 0 {
            format!("تحديثات متوفرة: {count}")
        } else {
            "جميع الأدوات محدّثة".to_string()
        };

        vec![
            StandardItem {
                label: status_label,
                enabled: false,
                ..Default::default()
            }
            .into(),
            MenuItem::Separator,
            StandardItem {
                label: if checking {
                    "جارٍ فحص التحديثات...".into()
                } else {
                    "فحص التحديثات الآن".into()
                },
                enabled: !checking,
                activate: Box::new(|this: &mut Self| {
                    let _ = this.cmd_tx.send(TrayCommand::CheckUpdatesNow);
                }),
                ..Default::default()
            }
            .into(),
            StandardItem {
                label: "فتح واجهة مسبار".into(),
                activate: Box::new(|this: &mut Self| {
                    let _ = this.cmd_tx.send(TrayCommand::OpenUi);
                }),
                ..Default::default()
            }
            .into(),
            MenuItem::Separator,
            StandardItem {
                label: "إيقاف المراقبة في الخلفية".into(),
                activate: Box::new(|this: &mut Self| {
                    let _ = this.cmd_tx.send(TrayCommand::Quit);
                }),
                ..Default::default()
            }
            .into(),
        ]
    }
}

pub struct TrayHandle {
    updates_count: Arc<AtomicUsize>,
    checking_updates: Arc<AtomicBool>,
    active: Arc<AtomicBool>,
    ksni_handle: Option<ksni::Handle<MisbarTray>>,
}

impl TrayHandle {
    pub fn start(cmd_tx: mpsc::UnboundedSender<TrayCommand>) -> Self {
        let updates_count = Arc::new(AtomicUsize::new(0));
        let checking_updates = Arc::new(AtomicBool::new(false));
        let active = Arc::new(AtomicBool::new(false));
        let tray = MisbarTray {
            updates_count: Arc::clone(&updates_count),
            checking_updates: Arc::clone(&checking_updates),
            cmd_tx,
        };
        let active_flag = Arc::clone(&active);
        let service = TrayService::new(tray);
        let ksni_handle = service.handle();
        std::thread::spawn(move || {
            active_flag.store(true, Ordering::Relaxed);
            if service.run().is_err() {
                active_flag.store(false, Ordering::Relaxed);
            }
        });
        Self {
            updates_count,
            checking_updates,
            active,
            ksni_handle: Some(ksni_handle),
        }
    }

    pub fn disabled() -> Self {
        Self {
            updates_count: Arc::new(AtomicUsize::new(0)),
            checking_updates: Arc::new(AtomicBool::new(false)),
            active: Arc::new(AtomicBool::new(false)),
            ksni_handle: None,
        }
    }

    pub fn set_updates_count(&self, count: usize) {
        self.updates_count.store(count, Ordering::Relaxed);
        if let Some(ref handle) = self.ksni_handle {
            handle.update(|_| {});
        }
    }

    pub fn set_checking_updates(&self, checking: bool) {
        self.checking_updates.store(checking, Ordering::Relaxed);
        if let Some(ref handle) = self.ksni_handle {
            handle.update(|_| {});
        }
    }

    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Relaxed)
    }
}

fn tray_icon_pixmap() -> Vec<ksni::Icon> {
    const ARGB_BYTES: &[u8] = include_bytes!("../../assets/icons/misbar_tray_32.argb");
    vec![ksni::Icon {
        width: 32,
        height: 32,
        data: ARGB_BYTES.to_vec(),
    }]
}
