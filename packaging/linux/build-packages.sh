#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ARCH_DIR="${ROOT_DIR}/packaging/arch"
DIST_DIR="${ROOT_DIR}/packaging/dist"
STAGE_DIR="${DIST_DIR}/.stage"

export PATH="${HOME}/.local/bin:${HOME}/flutter/bin:${PATH}"

# Read defaults from PKGBUILD so versions stay in sync
VERSION="$(sed -n 's/^pkgver=//p' "${ARCH_DIR}/PKGBUILD" | head -n1)"
REL="$(sed -n 's/^pkgrel=//p' "${ARCH_DIR}/PKGBUILD" | head -n1)"
MAINTAINER="Hossam Hassan Majrashi <Hossam.Majrashi@gmail.com>"
HOMEPAGE="https://hossam-majrashi.github.io/Works/"
SUMMARY="Linux curl/npm/git tool tracker, interactive PTY installer, updater, and safe uninstaller"

NO_BUILD=0
FORMATS="all"

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Build local Linux release packages for Misbar into packaging/dist/.

Options:
  --formats <list>   Comma-separated formats: all, arch, deb, rpm, appimage, tar (default: all)
  --no-build         Reuse existing release binaries in rust/target/release and build/linux/x64/release/bundle
  --version <ver>    Override package version (default: ${VERSION})
  --rel <num>        Override package release/iteration (default: ${REL})
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --formats)
      FORMATS="${2:-}"
      shift 2
      ;;
    --no-build)
      NO_BUILD=1
      shift
      ;;
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --rel)
      REL="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

want_format() {
  local target="$1"
  [[ ",${FORMATS}," == *",all,"* || ",${FORMATS}," == *",${target},"* ]]
}

find_flutter() {
  if command -v flutter >/dev/null 2>&1; then
    command -v flutter
  elif [[ -x "${HOME}/flutter/bin/flutter" ]]; then
    printf '%s\n' "${HOME}/flutter/bin/flutter"
  else
    echo "Error: flutter binary not found in PATH or ~/flutter/bin" >&2
    exit 1
  fi
}

build_binaries() {
  echo "==> Building Rust daemon (release)..."
  env -u CFLAGS -u CXXFLAGS -u LDFLAGS -u LTOFLAGS \
    cargo build --release --manifest-path "${ROOT_DIR}/rust/Cargo.toml"

  echo "==> Building Flutter Linux bundle (release)..."
  local flutter_bin
  flutter_bin="$(find_flutter)"
  pushd "${ROOT_DIR}" >/dev/null
  "${flutter_bin}" pub get
  "${flutter_bin}" build linux --release
  popd >/dev/null
}

prepare_rootfs() {
  local rootfs="${STAGE_DIR}/rootfs"
  rm -rf "${rootfs}"
  mkdir -p "${rootfs}/opt/misbar" \
           "${rootfs}/usr/bin" \
           "${rootfs}/usr/share/applications" \
           "${rootfs}/usr/lib/systemd/user" \
           "${rootfs}/usr/share/icons/hicolor/scalable/apps"

  cp -a "${ROOT_DIR}/build/linux/x64/release/bundle/." "${rootfs}/opt/misbar/"

  cat > "${rootfs}/usr/bin/misbar" <<'EOF'
#!/bin/sh
exec /opt/misbar/misbar "$@"
EOF
  chmod 0755 "${rootfs}/usr/bin/misbar"
  install -Dm0755 "${ROOT_DIR}/rust/target/release/misbar-daemon" "${rootfs}/usr/bin/misbar-daemon"

  install -Dm0644 "${ARCH_DIR}/misbar.desktop" "${rootfs}/usr/share/applications/misbar.desktop"
  install -Dm0644 "${ARCH_DIR}/misbar-daemon.service" "${rootfs}/usr/lib/systemd/user/misbar-daemon.service"

  install -Dm0644 "${ROOT_DIR}/assets/icons/misbar.svg" \
    "${rootfs}/usr/share/icons/hicolor/scalable/apps/misbar.svg"
  for sz in 16 24 32 48 64 128 256 512; do
    install -Dm0644 "${ROOT_DIR}/assets/icons/misbar_${sz}.png" \
      "${rootfs}/usr/share/icons/hicolor/${sz}x${sz}/apps/misbar.png"
  done
}

build_arch() {
  command -v makepkg >/dev/null 2>&1 || { echo "Error: makepkg not found" >&2; exit 1; }
  local pkg_file="${ARCH_DIR}/misbar-${VERSION}-${REL}-x86_64.pkg.tar.zst"
  if [[ "${NO_BUILD}" -eq 1 && -f "${pkg_file}" ]]; then
    echo "==> Reusing existing Arch package: $(basename "${pkg_file}")"
  else
    echo "==> Building Arch Linux package (.pkg.tar.zst)..."
    pushd "${ARCH_DIR}" >/dev/null
    makepkg -f --noconfirm
    popd >/dev/null
  fi
  cp -f "${pkg_file}" "${DIST_DIR}/"
}

build_deb() {
  command -v dpkg-deb >/dev/null 2>&1 || { echo "Error: dpkg-deb not found" >&2; exit 1; }
  echo "==> Building Debian/Ubuntu package (.deb)..."
  local deb_stage="${STAGE_DIR}/deb"
  local out_deb="${DIST_DIR}/misbar_${VERSION}-${REL}_amd64.deb"
  rm -rf "${deb_stage}"
  cp -a "${STAGE_DIR}/rootfs" "${deb_stage}"
  mkdir -p "${deb_stage}/DEBIAN"

  local installed_kb
  installed_kb="$(du -sk "${STAGE_DIR}/rootfs" | awk '{print $1}')"

  cat > "${deb_stage}/DEBIAN/control" <<EOF
Package: misbar
Version: ${VERSION}-${REL}
Section: utils
Priority: optional
Architecture: amd64
Installed-Size: ${installed_kb}
Maintainer: ${MAINTAINER}
Homepage: ${HOMEPAGE}
Depends: libgtk-3-0t64 | libgtk-3-0, libsqlite3-0, curl, libnotify4, xdg-utils, hicolor-icon-theme
Recommends: npm, git
Description: ${SUMMARY}
 Misbar is a Linux desktop application powered by a Flutter UI and a Rust
 background daemon (misbar-daemon) to inspect curl/npm/npx/git install
 scripts, run installations inside an interactive PTY terminal, track
 installed files and shell RC edits, monitor updates, and cleanly uninstall.
EOF

  cat > "${deb_stage}/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
EOF
  chmod 0755 "${deb_stage}/DEBIAN/postinst"

  cat > "${deb_stage}/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
EOF
  chmod 0755 "${deb_stage}/DEBIAN/postrm"

  dpkg-deb --build --root-owner-group "${deb_stage}" "${out_deb}" >/dev/null
}

build_rpm() {
  command -v rpmbuild >/dev/null 2>&1 || { echo "Error: rpmbuild not found" >&2; exit 1; }
  echo "==> Building Fedora/RHEL package (.rpm)..."
  local rpm_top="${STAGE_DIR}/rpmbuild"
  local rpm_root="${rpm_top}/BUILDROOT/misbar-${VERSION}-${REL}.x86_64"
  local spec_file="${rpm_top}/SPECS/misbar.spec"
  local out_rpm="${DIST_DIR}/misbar-${VERSION}-${REL}.x86_64.rpm"

  rm -rf "${rpm_top}"
  mkdir -p "${rpm_top}/SPECS" "${rpm_top}/RPMS" "${rpm_top}/SRPMS" "${rpm_top}/SOURCES" "${rpm_top}/BUILD"
  mkdir -p "${rpm_root}"
  cp -a "${STAGE_DIR}/rootfs/." "${rpm_root}/"

  cat > "${spec_file}" <<EOF
Name:           misbar
Version:        ${VERSION}
Release:        ${REL}
Summary:        ${SUMMARY}
License:        MIT
URL:            ${HOMEPAGE}
BuildArch:      x86_64
AutoReqProv:    no
Requires:       gtk3, sqlite-libs, curl, libnotify, xdg-utils, hicolor-icon-theme

%description
Misbar is a Linux desktop application powered by a Flutter UI and a Rust
background daemon (misbar-daemon) to inspect curl/npm/npx/git install
scripts, run installations inside an interactive PTY terminal, track
installed files and shell RC edits, monitor updates, and cleanly uninstall.

%files
%defattr(-,root,root,-)
/opt/misbar
/usr/bin/misbar
/usr/bin/misbar-daemon
/usr/share/applications/misbar.desktop
/usr/lib/systemd/user/misbar-daemon.service
/usr/share/icons/hicolor/scalable/apps/misbar.svg
/usr/share/icons/hicolor/16x16/apps/misbar.png
/usr/share/icons/hicolor/24x24/apps/misbar.png
/usr/share/icons/hicolor/32x32/apps/misbar.png
/usr/share/icons/hicolor/48x48/apps/misbar.png
/usr/share/icons/hicolor/64x64/apps/misbar.png
/usr/share/icons/hicolor/128x128/apps/misbar.png
/usr/share/icons/hicolor/256x256/apps/misbar.png
/usr/share/icons/hicolor/512x512/apps/misbar.png
EOF

  rpmbuild -bb \
    --define "_topdir ${rpm_top}" \
    --define "_dbpath ${rpm_top}/rpmdb" \
    --define "_binary_payload w6.zstdio" \
    --buildroot "${rpm_root}" \
    "${spec_file}" >/dev/null

  local built_rpm
  built_rpm="$(find "${rpm_top}/RPMS" -name '*.rpm' -print -quit)"
  if [[ -z "${built_rpm}" ]]; then
    echo "Error: RPM build produced no output" >&2
    exit 1
  fi
  cp -f "${built_rpm}" "${out_rpm}"
}

build_appimage() {
  command -v appimagetool >/dev/null 2>&1 || { echo "Error: appimagetool not found" >&2; exit 1; }
  echo "==> Building AppImage (.AppImage)..."
  local appdir="${STAGE_DIR}/Misbar.AppDir"
  local out_ai="${DIST_DIR}/Misbar-${VERSION}-x86_64.AppImage"
  rm -rf "${appdir}"
  mkdir -p "${appdir}/usr/lib/misbar" \
           "${appdir}/usr/bin" \
           "${appdir}/usr/share/applications" \
           "${appdir}/usr/share/icons/hicolor/scalable/apps"

  cp -a "${ROOT_DIR}/build/linux/x64/release/bundle/." "${appdir}/usr/lib/misbar/"
  install -Dm0755 "${ROOT_DIR}/rust/target/release/misbar-daemon" "${appdir}/usr/lib/misbar/misbar-daemon"
  ln -sf ../lib/misbar/misbar-daemon "${appdir}/usr/bin/misbar-daemon"

  cat > "${appdir}/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export PATH="${HERE}/usr/lib/misbar:${HERE}/usr/bin:${PATH}"
export LD_LIBRARY_PATH="${HERE}/usr/lib/misbar/lib:${LD_LIBRARY_PATH:-}"
exec "${HERE}/usr/lib/misbar/misbar" "$@"
EOF
  chmod 0755 "${appdir}/AppRun"

  sed -e 's|^Exec=.*|Exec=misbar %u|' -e 's|^TryExec=.*|TryExec=misbar|' \
    "${ARCH_DIR}/misbar.desktop" > "${appdir}/misbar.desktop"
  cp -f "${appdir}/misbar.desktop" "${appdir}/usr/share/applications/misbar.desktop"

  cp -f "${ROOT_DIR}/assets/icons/misbar_256.png" "${appdir}/misbar.png"
  ln -sf misbar.png "${appdir}/.DirIcon"
  install -Dm0644 "${ROOT_DIR}/assets/icons/misbar.svg" \
    "${appdir}/usr/share/icons/hicolor/scalable/apps/misbar.svg"
  for sz in 16 24 32 48 64 128 256 512; do
    install -Dm0644 "${ROOT_DIR}/assets/icons/misbar_${sz}.png" \
      "${appdir}/usr/share/icons/hicolor/${sz}x${sz}/apps/misbar.png"
  done

  local cache_dir="${HOME}/.cache/misbar/appimage"
  local runtime_file="${cache_dir}/runtime-x86_64"
  mkdir -p "${cache_dir}"
  if [[ ! -s "${runtime_file}" ]]; then
    echo "==> Fetching AppImage type2 runtime..."
    curl -fsSL "https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64" -o "${runtime_file}"
    chmod 0755 "${runtime_file}"
  fi

  APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 appimagetool --no-appstream --runtime-file "${runtime_file}" "${appdir}" "${out_ai}" >/dev/null
  chmod 0755 "${out_ai}"
}

build_tar() {
  echo "==> Building portable tarball (.tar.gz)..."
  local tar_name="misbar-${VERSION}-linux-x86_64"
  local tar_stage="${STAGE_DIR}/${tar_name}"
  local out_tar="${DIST_DIR}/${tar_name}.tar.gz"

  rm -rf "${tar_stage}"
  mkdir -p "${tar_stage}/share/applications" \
           "${tar_stage}/share/systemd/user" \
           "${tar_stage}/share/icons/hicolor/scalable/apps"

  cp -a "${ROOT_DIR}/build/linux/x64/release/bundle/." "${tar_stage}/"
  install -Dm0755 "${ROOT_DIR}/rust/target/release/misbar-daemon" "${tar_stage}/misbar-daemon"
  install -Dm0644 "${ARCH_DIR}/misbar.desktop" "${tar_stage}/share/applications/misbar.desktop"
  install -Dm0644 "${ARCH_DIR}/misbar-daemon.service" "${tar_stage}/share/systemd/user/misbar-daemon.service"
  install -Dm0644 "${ROOT_DIR}/LICENSE" "${tar_stage}/LICENSE"

  install -Dm0644 "${ROOT_DIR}/assets/icons/misbar.svg" \
    "${tar_stage}/share/icons/hicolor/scalable/apps/misbar.svg"
  for sz in 16 24 32 48 64 128 256 512; do
    install -Dm0644 "${ROOT_DIR}/assets/icons/misbar_${sz}.png" \
      "${tar_stage}/share/icons/hicolor/${sz}x${sz}/apps/misbar.png"
  done

  cat > "${tar_stage}/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="/usr"
OPT_DIR="/opt/misbar"
SYSTEMD_DIR="/usr/lib/systemd/user"
USER_MODE=0

if [[ "${1:-}" == "--user" ]]; then
  USER_MODE=1
  PREFIX="${HOME}/.local"
  OPT_DIR="${HOME}/.local/opt/misbar"
  SYSTEMD_DIR="${HOME}/.config/systemd/user"
fi

if [[ "${USER_MODE}" -eq 0 && "${EUID}" -ne 0 ]]; then
  echo "Run with sudo or pass --user to install for the current user only." >&2
  exit 1
fi

mkdir -p "${OPT_DIR}" "${PREFIX}/bin" "${PREFIX}/share/applications" "${SYSTEMD_DIR}" \
         "${PREFIX}/share/icons/hicolor/scalable/apps"

cp -a "${DIR}/misbar" "${DIR}/data" "${DIR}/lib" "${OPT_DIR}/"
install -Dm0755 "${DIR}/misbar-daemon" "${PREFIX}/bin/misbar-daemon"

cat > "${PREFIX}/bin/misbar" <<WRAP
#!/bin/sh
exec "${OPT_DIR}/misbar" "\$@"
WRAP
chmod 0755 "${PREFIX}/bin/misbar"

sed -e "s|/usr/bin/misbar|${PREFIX}/bin/misbar|g" \
  "${DIR}/share/applications/misbar.desktop" > "${PREFIX}/share/applications/misbar.desktop"
chmod 0644 "${PREFIX}/share/applications/misbar.desktop"

sed -e "s|/usr/bin/misbar-daemon|${PREFIX}/bin/misbar-daemon|g" \
    -e "s|/usr/bin/misbar|${PREFIX}/bin/misbar|g" \
  "${DIR}/share/systemd/user/misbar-daemon.service" > "${SYSTEMD_DIR}/misbar-daemon.service"
chmod 0644 "${SYSTEMD_DIR}/misbar-daemon.service"

install -Dm0644 "${DIR}/share/icons/hicolor/scalable/apps/misbar.svg" \
  "${PREFIX}/share/icons/hicolor/scalable/apps/misbar.svg"
for sz in 16 24 32 48 64 128 256 512; do
  install -Dm0644 "${DIR}/share/icons/hicolor/${sz}x${sz}/apps/misbar.png" \
    "${PREFIX}/share/icons/hicolor/${sz}x${sz}/apps/misbar.png"
done

command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q "${PREFIX}/share/applications" || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f "${PREFIX}/share/icons/hicolor" || true

echo "Installed Misbar to ${OPT_DIR} and ${PREFIX}/bin"
EOF
  chmod 0755 "${tar_stage}/install.sh"

  cat > "${tar_stage}/uninstall.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

PREFIX="/usr"
OPT_DIR="/opt/misbar"
SYSTEMD_DIR="/usr/lib/systemd/user"
if [[ "${1:-}" == "--user" ]]; then
  PREFIX="${HOME}/.local"
  OPT_DIR="${HOME}/.local/opt/misbar"
  SYSTEMD_DIR="${HOME}/.config/systemd/user"
fi

rm -rf "${OPT_DIR}" \
       "${PREFIX}/bin/misbar" \
       "${PREFIX}/bin/misbar-daemon" \
       "${PREFIX}/share/applications/misbar.desktop" \
       "${SYSTEMD_DIR}/misbar-daemon.service" \
       "${PREFIX}/share/icons/hicolor/scalable/apps/misbar.svg"
for sz in 16 24 32 48 64 128 256 512; do
  rm -f "${PREFIX}/share/icons/hicolor/${sz}x${sz}/apps/misbar.png"
done
echo "Removed Misbar from ${OPT_DIR} and ${PREFIX}/bin"
EOF
  chmod 0755 "${tar_stage}/uninstall.sh"

  tar -C "${STAGE_DIR}" -czf "${out_tar}" "${tar_name}"
}

mkdir -p "${DIST_DIR}" "${STAGE_DIR}"

if [[ "${NO_BUILD}" -eq 0 ]]; then
  build_binaries
fi

if [[ ! -x "${ROOT_DIR}/build/linux/x64/release/bundle/misbar" || ! -x "${ROOT_DIR}/rust/target/release/misbar-daemon" ]]; then
  echo "Error: release binaries missing. Run without --no-build first." >&2
  exit 1
fi

prepare_rootfs

want_format arch     && build_arch
want_format deb      && build_deb
want_format rpm      && build_rpm
want_format appimage && build_appimage
want_format tar      && build_tar

rm -rf "${STAGE_DIR}"

echo "==> Generating SHA256SUMS..."
pushd "${DIST_DIR}" >/dev/null
rm -f SHA256SUMS
sha256sum -- *.pkg.tar.zst *.deb *.rpm *.AppImage *.tar.gz 2>/dev/null > SHA256SUMS || true
popd >/dev/null

echo "==> Done! Packages in ${DIST_DIR}:"
ls -lh "${DIST_DIR}"
