#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Bootstraps an isolated Debian 13 (trixie) Chromium Ozone-Wayland rootfs in user storage
# (~/.local/share/harbour-tech-web/engine/rootfs) using unprivileged Linux user namespaces.
set -euo pipefail

# === Architecture Detection & Bootstrap Paths ===
# Resolves host CPU architecture, LinuxContainers mirror URL, and staging directories.
PATH="/usr/sbin:/sbin:${PATH}"
export PATH

UNSHARE_EXTRA=""
if unshare -U -r --map-auto true >/dev/null 2>&1; then
    UNSHARE_EXTRA="--map-auto"
fi

DATA_DIR="${HOME}/.local/share/harbour-tech-web"
ENGINE_DIR="${DATA_DIR}/engine"
ROOTFS="${ENGINE_DIR}/rootfs"
TMP_DIR="${ENGINE_DIR}/.bootstrap_tmp"
ARCH="$(uname -m)"

case "$ARCH" in
    aarch64|arm64) DEB_ARCH="arm64" ;;
    armv7l|armhf)  DEB_ARCH="armhf" ;;
    x86_64)        DEB_ARCH="amd64" ;;
    *)
        echo "ERROR: Unsupported architecture: ${ARCH}" >&2
        exit 1
        ;;
esac

# Official LinuxContainers minimal Debian 13 (trixie — current Debian Stable) rootfs image
DEBIAN_SUITE="trixie"
IMG_BASE="https://images.linuxcontainers.org/images/debian/${DEBIAN_SUITE}/${DEB_ARCH}/default"

stage() {
    echo "STAGE:$1:$2"
}

# === Debian Rootfs Download, SHA-256 Verification & Extraction ===
# Fetches the latest bookworm rootfs tarball, validates its SHA-256 digest against SHA256SUMS,
# extracts it inside an unprivileged user namespace, and configures minimal apt/DNS settings.
if [ -x "${ROOTFS}/usr/bin/chromium" ] && [ "${1:-}" != "--force" ]; then
    stage "ready" "Chromium engine is already installed"
    exit 0
fi

mkdir -p "$ENGINE_DIR" "$TMP_DIR"
unshare -U -r ${UNSHARE_EXTRA} rm -rf "${ROOTFS}.new" 2>/dev/null || rm -rf "${ROOTFS}.new"
mkdir -p "${ROOTFS}.new"

stage "downloading" "Downloading minimal Debian ${DEBIAN_SUITE} (${DEB_ARCH}) runtime..."

LATEST_DIR="$(curl -fsSL --retry 3 --connect-timeout 20 "${IMG_BASE}/" | grep -oE '[0-9]{8}_[0-9]{2}:[0-9]{2}/' | sort | tail -n 1 || true)"
if [ -z "$LATEST_DIR" ]; then
    echo "ERROR: Could not locate Debian ${DEBIAN_SUITE} ${DEB_ARCH} base image." >&2
    exit 1
fi
TARBALL="${TMP_DIR}/debian-rootfs.tar.xz"
SUMS_FILE="${TMP_DIR}/SHA256SUMS"
curl -fsSL --retry 3 --connect-timeout 20 -o "$TARBALL" "${IMG_BASE}/${LATEST_DIR}rootfs.tar.xz"
curl -fsSL --retry 3 --connect-timeout 20 -o "$SUMS_FILE" "${IMG_BASE}/${LATEST_DIR}SHA256SUMS"

stage "verifying_rootfs" "Verifying Debian rootfs SHA-256 checksum..."
EXPECTED_SHA256="$(awk '$2 == "rootfs.tar.xz" || $2 == "*rootfs.tar.xz" {print $1; exit}' "$SUMS_FILE")"
if ! printf '%s' "$EXPECTED_SHA256" | grep -qE '^[0-9a-fA-F]{64}$'; then
    echo "ERROR: Could not parse valid SHA-256 checksum for rootfs.tar.xz from SHA256SUMS." >&2
    rm -f "$TARBALL"
    exit 1
fi
ACTUAL_SHA256="$(sha256sum "$TARBALL" | awk '{print $1}')"
if [ "$(printf '%s' "$EXPECTED_SHA256" | tr 'A-F' 'a-f')" != "$(printf '%s' "$ACTUAL_SHA256" | tr 'A-F' 'a-f')" ]; then
    echo "ERROR: SHA-256 mismatch for rootfs.tar.xz (expected ${EXPECTED_SHA256}, got ${ACTUAL_SHA256})." >&2
    rm -f "$TARBALL"
    exit 1
fi

stage "extracting" "Extracting base runtime into user storage..."
unshare -U -r ${UNSHARE_EXTRA} tar -xf "$TARBALL" -C "${ROOTFS}.new" --exclude='dev/*'

# Copy DNS resolver & basic /etc files from host Sailfish OS (remove broken systemd symlink first)
mkdir -p "${ROOTFS}.new/etc" "${ROOTFS}.new/dev" "${ROOTFS}.new/proc" "${ROOTFS}.new/sys" "${ROOTFS}.new/tmp" "${ROOTFS}.new/run"
chmod 1777 "${ROOTFS}.new/tmp" 2>/dev/null || true
rm -f "${ROOTFS}.new/etc/resolv.conf"
cp -L /etc/resolv.conf "${ROOTFS}.new/etc/resolv.conf" 2>/dev/null || printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > "${ROOTFS}.new/etc/resolv.conf"

# Configure apt to keep disk footprint minimal, enable debian-security, and work cleanly inside unprivileged userns
cat > "${ROOTFS}.new/etc/apt/apt.conf.d/99techweb-minimal" << 'EOF'
APT::Install-Recommends "0";
APT::Install-Suggests "0";
APT::Sandbox::User "root";
Acquire::Languages "none";
EOF

# Ensure Debian security suite (${DEBIAN_SUITE}-security) is always present for timely DSA fixes
if ! grep -rqs "${DEBIAN_SUITE}-security" "${ROOTFS}.new/etc/apt/sources.list" "${ROOTFS}.new/etc/apt/sources.list.d" 2>/dev/null; then
    mkdir -p "${ROOTFS}.new/etc/apt/sources.list.d"
    printf 'deb http://security.debian.org/debian-security %s-security main\n' "${DEBIAN_SUITE}" > "${ROOTFS}.new/etc/apt/sources.list.d/techweb-security.list"
fi

# === Chromium Package Installation & Atomic Activation ===
# Installs Chromium, Mesa GLES/EGL, Wayland, PulseAudio, and Noto fonts inside the chroot,
# verifies the binary version, and atomically swaps the new rootfs into place.
stage "installing_chromium" "Installing Chromium Ozone-Wayland, Mesa GLES/EGL, audio & fonts..."

unshare -U -r ${UNSHARE_EXTRA} -m /bin/sh -c "
set -e
PATH=/usr/sbin:/sbin:/usr/bin:/bin
mount --rbind /proc '${ROOTFS}.new/proc' 2>/dev/null || mount -t proc proc '${ROOTFS}.new/proc' || true
mount --rbind /sys '${ROOTFS}.new/sys' 2>/dev/null || true
mount --rbind /dev '${ROOTFS}.new/dev' 2>/dev/null || true
chroot '${ROOTFS}.new' /usr/bin/env -i \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    /bin/sh -c '
        apt-get update && \
        apt-get install -y --no-install-recommends \
            chromium \
            chromium-l10n \
            libegl1 \
            libegl-mesa0 \
            libgl1-mesa-dri \
            libgles2 \
            libwayland-client0 \
            libwayland-egl1 \
            libwayland-cursor0 \
            libxkbcommon0 \
            libpulse0 \
            ca-certificates \
            fonts-noto-core \
            fonts-noto-color-emoji && \
        apt-get clean && \
        rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
    '
"

if [ ! -x "${ROOTFS}.new/usr/bin/chromium" ]; then
    echo "ERROR: Chromium binary missing after installation." >&2
    exit 1
fi

stage "verifying" "Verifying Chromium engine version..."
CHROMIUM_VER="$(unshare -U -r ${UNSHARE_EXTRA} chroot "${ROOTFS}.new" /usr/bin/chromium --version 2>/dev/null || echo 'Chromium')"
CHROMIUM_PKG="$(unshare -U -r ${UNSHARE_EXTRA} chroot "${ROOTFS}.new" dpkg-query -W -f='${Version}' chromium 2>/dev/null || true)"

unshare -U -r ${UNSHARE_EXTRA} rm -rf "${ROOTFS}.old" 2>/dev/null || rm -rf "${ROOTFS}.old"
if [ -d "$ROOTFS" ]; then
    mv "$ROOTFS" "${ROOTFS}.old"
fi
mv "${ROOTFS}.new" "$ROOTFS"
unshare -U -r ${UNSHARE_EXTRA} rm -rf "${ROOTFS}.old" "$TMP_DIR" 2>/dev/null || rm -rf "${ROOTFS}.old" "$TMP_DIR"

echo "${CHROMIUM_VER}" > "${ENGINE_DIR}/ENGINE_VERSION"
echo "${DEBIAN_SUITE}" > "${ENGINE_DIR}/ENGINE_SUITE"
[ -n "${CHROMIUM_PKG}" ] && echo "${CHROMIUM_PKG}" > "${ENGINE_DIR}/ENGINE_PKG_VERSION"
date -u +%Y-%m-%dT%H:%M:%SZ > "${ENGINE_DIR}/ENGINE_UPDATED_AT" 2>/dev/null || true
stage "ready" "Installed ${CHROMIUM_VER} (Debian ${DEBIAN_SUITE})"
