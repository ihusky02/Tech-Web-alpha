#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks for and applies Debian security (DSA/DLA) updates to Tech-Web's isolated Chromium
# rootfs in-place without touching user profiles, bookmarks, or passwords.
#
# Usage:
#   techweb-engine-update.sh --check   # query installed vs candidate Chromium package version
#   techweb-engine-update.sh           # apply in-place security upgrade to Chromium & runtime libs
set -eu

PATH="/usr/sbin:/sbin:${PATH}"
export PATH

UNSHARE_EXTRA=""
if unshare -U -r --map-auto true >/dev/null 2>&1; then
    UNSHARE_EXTRA="--map-auto"
fi

DATA_DIR="${HOME}/.local/share/harbour-tech-web"
ENGINE_DIR="${DATA_DIR}/engine"
ROOTFS="${ENGINE_DIR}/rootfs"
TARGET_SUITE="trixie"
MODE="upgrade"
if [ "${1:-}" = "--check" ]; then
    MODE="check"
fi

stage() {
    echo "STAGE:$1:$2"
}

if [ ! -x "${ROOTFS}/usr/bin/chromium" ]; then
    echo "ERROR: Chromium engine rootfs is not installed." >&2
    exit 2
fi

# Detect current Debian suite inside rootfs
CUR_SUITE="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/, "", $2); print $2; exit}' "${ROOTFS}/etc/os-release" 2>/dev/null || true)"
[ -n "$CUR_SUITE" ] || CUR_SUITE="bookworm"
NEEDS_MIGRATION="false"
if [ "$CUR_SUITE" != "$TARGET_SUITE" ]; then
    NEEDS_MIGRATION="true"
fi

# Refresh host DNS before apt network operations
rm -f "${ROOTFS}/etc/resolv.conf" 2>/dev/null || true
cp -L /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" 2>/dev/null || printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > "${ROOTFS}/etc/resolv.conf"

# Ensure the active suite's debian-security source is enabled
if ! grep -rqs "${CUR_SUITE}-security" "${ROOTFS}/etc/apt/sources.list" "${ROOTFS}/etc/apt/sources.list.d" 2>/dev/null; then
    mkdir -p "${ROOTFS}/etc/apt/sources.list.d"
    printf 'deb http://security.debian.org/debian-security %s-security main\n' "${CUR_SUITE}" > "${ROOTFS}/etc/apt/sources.list.d/techweb-security.list"
fi

if [ "$MODE" = "check" ]; then
    stage "checking" "Checking Debian ${CUR_SUITE}-security for Chromium updates..."
    OUT="$(unshare -U -r ${UNSHARE_EXTRA} -m /bin/sh -c "
        set -e
        PATH=/usr/sbin:/sbin:/usr/bin:/bin
        mount --rbind /proc '${ROOTFS}/proc' 2>/dev/null || mount -t proc proc '${ROOTFS}/proc' || true
        mount --rbind /dev '${ROOTFS}/dev' 2>/dev/null || true
        chroot '${ROOTFS}' /usr/bin/env -i \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            DEBIAN_FRONTEND=noninteractive \
            LANG=C.UTF-8 \
            /bin/sh -c '
                apt-get update -qq >/dev/null 2>&1
                POLICY=\$(apt-cache policy chromium 2>/dev/null || true)
                INST=\$(printf \"%s\\n\" \"\${POLICY}\" | awk \"/Installed:/ {print \\\$2; exit}\")
                CAND=\$(printf \"%s\\n\" \"\${POLICY}\" | awk \"/Candidate:/ {print \\\$2; exit}\")
                echo \"INSTALLED_PKG=\${INST}\"
                echo \"CANDIDATE_PKG=\${CAND}\"
                if [ -n \"\${INST}\" ] && [ -n \"\${CAND}\" ] && [ \"\${CAND}\" != \"(none)\" ] && dpkg --compare-versions \"\${CAND}\" gt \"\${INST}\" 2>/dev/null; then
                    echo \"UPDATE_AVAILABLE=true\"
                else
                    echo \"UPDATE_AVAILABLE=false\"
                fi
                rm -rf /var/lib/apt/lists/*
            '
    ")"
    printf '%s\n' "$OUT"
    echo "SUITE=${CUR_SUITE}"
    echo "TARGET_SUITE=${TARGET_SUITE}"
    echo "NEEDS_MIGRATION=${NEEDS_MIGRATION}"
    exit 0
fi

stage "updating_lists" "Refreshing Debian ${CUR_SUITE}-security package index..."
stage "upgrading_chromium" "Installing latest Chromium & security libraries (${CUR_SUITE})..."

unshare -U -r ${UNSHARE_EXTRA} -m /bin/sh -c "
set -e
PATH=/usr/sbin:/sbin:/usr/bin:/bin
mount --rbind /proc '${ROOTFS}/proc' 2>/dev/null || mount -t proc proc '${ROOTFS}/proc' || true
mount --rbind /sys '${ROOTFS}/sys' 2>/dev/null || true
mount --rbind /dev '${ROOTFS}/dev' 2>/dev/null || true
chroot '${ROOTFS}' /usr/bin/env -i \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    /bin/sh -c '
        apt-get update && \
        apt-get install --only-upgrade -y --no-install-recommends \
            chromium \
            chromium-l10n \
            ca-certificates \
            libegl1 \
            libegl-mesa0 \
            libgl1-mesa-dri \
            libgles2 \
            libwayland-client0 \
            libwayland-egl1 \
            libwayland-cursor0 \
            libxkbcommon0 \
            libpulse0 && \
        apt-get clean && \
        rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
    '
"

stage "verifying" "Verifying updated Chromium engine version..."
CHROMIUM_VER="$(unshare -U -r ${UNSHARE_EXTRA} chroot "${ROOTFS}" /usr/bin/chromium --version 2>/dev/null || echo 'Chromium')"
CHROMIUM_PKG="$(unshare -U -r ${UNSHARE_EXTRA} chroot "${ROOTFS}" dpkg-query -W -f='${Version}' chromium 2>/dev/null || true)"

echo "${CHROMIUM_VER}" > "${ENGINE_DIR}/ENGINE_VERSION"
echo "${CUR_SUITE}" > "${ENGINE_DIR}/ENGINE_SUITE"
[ -n "${CHROMIUM_PKG}" ] && echo "${CHROMIUM_PKG}" > "${ENGINE_DIR}/ENGINE_PKG_VERSION"
date -u +%Y-%m-%dT%H:%M:%SZ > "${ENGINE_DIR}/ENGINE_UPDATED_AT" 2>/dev/null || true
stage "ready" "Updated to ${CHROMIUM_VER}"
