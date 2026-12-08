<div align="center">
  <img src="assets/icons/misbar.svg" alt="Misbar Icon" width="84" height="84" />
  <h1>Misbar</h1>
  <p dir="rtl">
    <strong>مدير أدوات سطر الأوامر على لينكس لتتبّع أدوات curl وnpm وnpx وgit، ومعاينة سكربتات التثبيت، وتحديثها وإزالتها بأمان.</strong>
  </p>
  <p>
    <strong>Linux CLI tool manager to inspect, install via interactive PTY, track files, check updates, and cleanly uninstall curl, npm, npx, and git tools.</strong>
  </p>
  <br />
  <img src="assets/1.png" alt="Misbar Dashboard" width="760" />
  <br /><br />
  <img src="assets/2.png" alt="Misbar Install Wizard" width="760" />
</div>

---

<div dir="rtl">

## العربية

### نبذة عن المشروع

**مسبار (Misbar)** تطبيق سطح مكتب لنظام **لينكس** مبني بواجهة **Flutter** ونواة خلفية بلغة **Rust** (`misbar-daemon`) تتواصلان عبر **Unix Domain Socket** وقاعدة بيانات **SQLite** محلية. يساعدك التطبيق على معاينة أوامر التثبيت قبل تنفيذها، تشغيلها داخل طرفية تفاعلية مدمجة (`PTY`)، تتبّع كل ما ينشئه المثبّت من ملفات وتعديلات على ملفات الصدفة (`Shell RC`)، مراقبة التحديثات في الخلفية، وإزالة الأدوات بشكل نظيف وآمن.

### الوظائف الأساسية

- **معاينة التثبيت قبل التنفيذ (Script & Package Preview):** جلب محتوى سكربتات `curl | sh` وحساب بصمة `SHA-256` وكشف استخدام `sudo` أو تعديل ملفات الصدفة، بالإضافة إلى جلب بيانات حزم `npm` و`npx` من سجل npm قبل بدء التثبيت.
- **طرفية تفاعلية مدمجة (Interactive PTY):** تنفيذ أوامر التثبيت والتحديث داخل جلسة `PTY` تفاعلية في الواجهة مع دعم الإدخال المباشر وإلغاء العملية وتنظيف الملفات الجزئية.
- **تتبّع الملفات وتعديلات الصدفة (Filesystem & Shell RC Tracking):** رصد الملفات والمجلدات والأدوات التنفيذية المُنشأة عبر `inotify` ومقارنة اللقطات، وحساب الحجم الإجمالي لكل أداة، وتسجيل التعديلات التي طرأت على ملفات الصدفة لاستعادتها لاحقاً.
- **فحص التحديثات وإشعارات سطح المكتب (Background Update Watcher):** خدمة خلفية (`misbar-daemon`) تفحص التحديثات عبر الشبكة بشكل متزامن وآمن دون تشغيل الأدوات محلياً، مع إشعارات سطح المكتب وأيقونة شريط النظام (`System Tray`).
- **إزالة آمنة ومنظمة (Safe Uninstaller):** بناء خطة إزالة مسبقة تتجنب حذف أي مجلد يحتوي على ملفات غير مسجّلة، مع تنفيذ أمر الإزالة وإرجاع تعديلات الصدفة المسجّلة.
- **تخصيص خصائص الأداة:** تعديل أو إعادة ضبط الحقول المكتشفة تلقائياً مثل الاسم، أمر الطرفية (`CLI`)، أمر الواجهة (`GUI`)، أمر التحديث، أمر الإصدار، ومصدر التحديث.
- **النسخ الاحتياطي والاستعادة (Backup & Restore):** تصدير أوامر وخصائص الأدوات إلى ملف `JSON` واستيرادها على أي جهاز جديد بوضع «بانتظار التثبيت».
- **مظهر مزدوج (Dual Themes):** التبديل بين الوضع الليلي (`Dark`) والوضع النهاري الهادئ (`Soft Day`).

### المعمارية والتقنيات

- **الواجهة الأمامية:** Flutter (Linux Desktop GTK3) مع دعم `RTL` الكامل للغة العربية.
- **النواة والخدمة الخلفية:** Rust (`tokio`، `rusqlite`، `portable-pty`، `notify`، `reqwest`، `ksni`، `notify-rust`).
- **الاتصال والتخزين:** بروتوكول JSON-RPC عبر `Unix Domain Socket` وقاعدة بيانات `SQLite` محلية في `~/.local/share/misbar/misbar.db`.

### التطوير والبناء

```bash
# اختبار وبناء النواة الخلفية (Rust)
cargo test --manifest-path rust/Cargo.toml
cargo build --release --manifest-path rust/Cargo.toml

# تثبيت حزم Flutter وتشغيل الاختبارات
flutter pub get
flutter test

# بناء نسخة الإنتاج لنظام Linux
flutter build linux --release
```

### التثبيت وبناء حزم لينكس محلياً

يتضمن المشروع ملفات الحزم تحت [`packaging`](packaging) لبناء حزم التوزيعات محلياً عبر [`packaging/linux/build-packages.sh`](packaging/linux/build-packages.sh):

- **Arch Linux** (`.pkg.tar.zst`) — عبر `makepkg`
- **Debian / Ubuntu** (`.deb`) — عبر `dpkg-deb`
- **Fedora / RHEL / openSUSE** (`.rpm`) — عبر `rpmbuild`
- **AppImage** (`.AppImage`) — عبر `appimagetool`
- **حزمة محمولة** (`.tar.gz`) — مع سكربتَي `install.sh` و`uninstall.sh`

```bash
# بناء جميع حزم لينكس محلياً داخل packaging/dist/
./packaging/linux/build-packages.sh

# أو بناء صيغ محددة فقط (مع إعادة استخدام ثنائيات الإصدار الحالية)
./packaging/linux/build-packages.sh --no-build --formats deb,rpm,appimage,tar

# أو بناء وتثبيت حزمة Arch Linux مباشرة
cd packaging/arch
makepkg -si

# تفعيل خدمة الخلفية للمستخدم
systemctl --user enable --now misbar-daemon.service
```

### المطور والترخيص

- **الاسم:** حسام حسن مجرشي
- **البريد الإلكتروني:** [Hossam.Majrashi@gmail.com](mailto:Hossam.Majrashi@gmail.com)
- **الموقع الإلكتروني:** [https://hossam-majrashi.github.io/Works/](https://hossam-majrashi.github.io/Works/)
- **الترخيص:** [رخصة MIT](LICENSE)

</div>

---

## English

### Overview

**Misbar** is a Linux desktop application powered by a **Flutter** frontend and a **Rust** background engine (`misbar-daemon`) communicating over a **Unix Domain Socket** with a local **SQLite** database. It lets you inspect install commands before execution, run installations inside a built-in interactive `PTY` terminal, track every created file and shell configuration change, monitor updates in the background, and cleanly uninstall tools.

### Features

- **Pre-Install Script & Package Preview:** Fetches `curl | sh` / `wget | bash` scripts before execution, computes `SHA-256` checksums, flags `sudo` usage and shell RC modifications, and fetches metadata for `npm` and `npx` packages from the npm registry.
- **Interactive PTY Terminal:** Runs installation and update commands in an embedded interactive pseudo-terminal (`portable-pty`) with live input support and cancellation cleanup.
- **Filesystem & Shell RC Tracking:** Monitors created binaries, files, and directories using `inotify` and filesystem snapshots, calculates disk usage per tool, and records shell RC diffs for clean rollback.
- **Background Update Watcher & System Tray:** A lightweight Rust daemon (`misbar-daemon`) periodically checks update sources over the network without executing local binaries, sends desktop notifications, and integrates with the Linux system tray (`StatusNotifierItem`).
- **Safe Uninstaller:** Generates an uninstall plan prior to deletion, skips directories containing untracked files, executes custom or detected uninstall commands, and reverts recorded shell RC edits.
- **Customizable Tool Metadata:** Override or reset auto-detected fields including display name, CLI command, GUI command, update command, version command, uninstall command, and update source.
- **JSON Backup & Restore:** Export tool definitions and install commands to JSON and import them on another machine in a pending-install state.
- **Dual Themes:** Switch between Dark mode and Soft Day mode.

### Architecture & Tech Stack

- **Frontend:** Flutter (Linux Desktop GTK3)
- **Backend & Daemon:** Rust (`tokio`, `rusqlite`, `portable-pty`, `notify`, `reqwest`, `ksni`, `notify-rust`)
- **IPC & Storage:** JSON-RPC over a Unix Domain Socket and local SQLite database at `~/.local/share/misbar/misbar.db`

### Development & Build

```bash
# Test and build the Rust daemon
cargo test --manifest-path rust/Cargo.toml
cargo build --release --manifest-path rust/Cargo.toml

# Fetch Flutter packages and run tests
flutter pub get
flutter test

# Build Linux release bundle
flutter build linux --release
```

### Linux Packaging (Local Builds)

Packaging files and scripts live under [`packaging`](packaging). You can build all Linux release packages locally into `packaging/dist/` using [`packaging/linux/build-packages.sh`](packaging/linux/build-packages.sh):

- **Arch Linux** (`.pkg.tar.zst`) via `makepkg`
- **Debian / Ubuntu** (`.deb`) via `dpkg-deb`
- **Fedora / RHEL / openSUSE** (`.rpm`) via `rpmbuild`
- **AppImage** (`.AppImage`) via `appimagetool`
- **Portable Tarball** (`.tar.gz`) with `install.sh` and `uninstall.sh`

```bash
# Build all Linux packages locally into packaging/dist/
./packaging/linux/build-packages.sh

# Or build specific formats (reusing existing release binaries)
./packaging/linux/build-packages.sh --no-build --formats deb,rpm,appimage,tar

# Or build and install the Arch Linux package directly
cd packaging/arch
makepkg -si

# Enable the background daemon for your user session
systemctl --user enable --now misbar-daemon.service
```

### Developer

- **Name:** Hossam Hassan Majrashi
- **Email:** [Hossam.Majrashi@gmail.com](mailto:Hossam.Majrashi@gmail.com)
- **Website:** [https://hossam-majrashi.github.io/Works/](https://hossam-majrashi.github.io/Works/)

### License

[MIT License](LICENSE)
