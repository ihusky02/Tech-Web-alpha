#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Installs Tech-Web (harbour-tech-web) locally on a Sailfish OS device or remotely over SSH,
# copying QML/Python/engine assets, icons, desktop entries, and the TechApps Settings plugin.
#
# Usage:
#   Directly on phone:  devel-su sh install.sh   (or simply: sh install.sh)
#   From PC over SSH:   sh install.sh defaultuser@192.168.2.15
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_NAME="harbour-tech-web"

# === Remote SSH Deployment ===
# Streams the repository archive to the Sailfish OS device over a multiplexed SSH socket
# and executes this script locally as root or via devel-su.
if [ $# -ge 1 ] && [ "$1" != "--local" ]; then
    REMOTE="$1"
    case "$REMOTE" in
        *@*) ;;
        *)   REMOTE="defaultuser@${REMOTE}" ;;
    esac

    REMOTE_USER="${REMOTE%@*}"
    CTRL_SOCK="/tmp/${APP_NAME}-ssh-$$.sock"
    SSH_OPTS="-o ControlMaster=auto -o ControlPersist=60 -o ControlPath=${CTRL_SOCK}"

    cleanup_ssh() {
        ssh -o ControlPath="${CTRL_SOCK}" -O exit "$REMOTE" >/dev/null 2>&1 || true
        rm -f "${CTRL_SOCK}" 2>/dev/null || true
    }
    trap cleanup_ssh EXIT INT TERM

    echo "[1/3] Uploading Tech-Web to ${REMOTE}..."
    tar -cf - --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' --exclude='.DS_Store' -C "${APP_DIR}" . \
        | ssh ${SSH_OPTS} "$REMOTE" "rm -rf /tmp/${APP_NAME}-install && mkdir -p /tmp/${APP_NAME}-install && tar -xf - -C /tmp/${APP_NAME}-install"

    echo "[2/3] Running installer on device..."
    if [ "$REMOTE_USER" = "root" ]; then
        ssh ${SSH_OPTS} "$REMOTE" "sh /tmp/${APP_NAME}-install/install.sh --local"
    else
        echo "      (Enter your Sailfish OS Developer Mode password when prompted by devel-su)"
        ssh -t ${SSH_OPTS} "$REMOTE" "devel-su sh /tmp/${APP_NAME}-install/install.sh --local"
    fi

    echo "[3/3] Cleaning up temporary files..."
    ssh ${SSH_OPTS} "$REMOTE" "rm -rf /tmp/${APP_NAME}-install" >/dev/null 2>&1 || true
    exit 0
fi

# === Privilege Elevation ===
# Re-executes the local installation via devel-su when launched as a regular Sailfish user.
if [ "$(id -u)" -ne 0 ]; then
    if command -v devel-su >/dev/null 2>&1; then
        echo "Elevating with devel-su (enter your Sailfish OS Developer Mode password)..."
        exec devel-su sh "$0" --local
    fi
    echo "ERROR: Please run as root (devel-su sh install.sh)" >&2
    exit 1
fi

# === System Files, Launcher Symlink & Icons ===
# Copies QML, Python, engine scripts, desktop entries, and hicolor icons into /usr/share.
echo "Installing Tech-Web into /usr/share/${APP_NAME}..."
mkdir -p \
    "/usr/share/${APP_NAME}/qml/pages" \
    "/usr/share/${APP_NAME}/qml/cover" \
    "/usr/share/${APP_NAME}/python" \
    "/usr/share/${APP_NAME}/engine" \
    /usr/share/applications

cp -a "${APP_DIR}/qml/"* "/usr/share/${APP_NAME}/qml/"
cp -a "${APP_DIR}/python/"* "/usr/share/${APP_NAME}/python/"
cp -a "${APP_DIR}/engine/"* "/usr/share/${APP_NAME}/engine/"
cp -a "${APP_DIR}/VERSION" "/usr/share/${APP_NAME}/VERSION"
if [ -f "${APP_DIR}/uninstall.sh" ]; then
    cp -a "${APP_DIR}/uninstall.sh" "/usr/share/${APP_NAME}/uninstall.sh"
fi
cp -a "${APP_DIR}/${APP_NAME}.desktop" "/usr/share/applications/${APP_NAME}.desktop"
if [ -f "${APP_DIR}/${APP_NAME}-view.desktop" ]; then
    cp -a "${APP_DIR}/${APP_NAME}-view.desktop" "/usr/share/applications/${APP_NAME}-view.desktop"
    chmod 0644 "/usr/share/applications/${APP_NAME}-view.desktop"
fi
if [ -x /opt/qt5/bin/qmlscene ]; then
    ln -sf /opt/qt5/bin/qmlscene "/usr/bin/${APP_NAME}-view"
else
    echo "NOTE: /opt/qt5/bin/qmlscene not found. On official Sailfish OS devices (Jolla C2, Xperia 10 II-V, XA2), install opt-qt5-qtwayland and opt-qt5-qtdeclarative-tools from SailfishOS:Chum."
fi

for sz in 86 108 128 172; do
    if [ -f "${APP_DIR}/icons/${APP_NAME}-${sz}.png" ]; then
        mkdir -p "/usr/share/icons/hicolor/${sz}x${sz}/apps"
        cp -a "${APP_DIR}/icons/${APP_NAME}-${sz}.png" \
              "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
        chmod 0644 "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
    fi
done

# === Permissions, Dependencies, TechApps Hub & Cache Refresh ===
# Normalizes file modes/ownership, ensures Sailfish QML runtime packages, registers the Settings
# plugin, refreshes desktop caches, and clears any stale user-runtime override.
find "/usr/share/${APP_NAME}" -type d -exec chmod 0755 {} +
find "/usr/share/${APP_NAME}" -type f -exec chmod 0644 {} +
chmod 0755 "/usr/share/${APP_NAME}/engine/"*.sh
[ -f "/usr/share/${APP_NAME}/uninstall.sh" ] && chmod 0755 "/usr/share/${APP_NAME}/uninstall.sh"
chown -R root:root "/usr/share/${APP_NAME}"
chmod 0644 "/usr/share/applications/${APP_NAME}.desktop"
chown root:root "/usr/share/applications/${APP_NAME}.desktop"

# Ensure Sailfish QML launcher & PyOtherSide exist
if ! command -v sailfish-qml >/dev/null 2>&1; then
    pkcon -y install libsailfishapp-launcher pyotherside-qml-plugin-python3-qt5 2>/dev/null \
        || zypper --non-interactive install libsailfishapp-launcher pyotherside-qml-plugin-python3-qt5 || true
fi

# Install/update shared Sailfish OS Settings > System > TechApps hub and register Tech-Web plugin
if [ -f "${APP_DIR}/techapps-settings/install-techapps-hub.sh" ]; then
    sh "${APP_DIR}/techapps-settings/install-techapps-hub.sh" "${APP_DIR}/techapps-settings"
fi

# Refresh desktop & icon caches
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

# Clear older user-runtime override if installing a newer system version
DEF_USER="defaultuser"
[ -d /home/defaultuser ] || DEF_USER="nemo"
USER_RT="/home/${DEF_USER}/.local/share/${APP_NAME}/runtime"
if [ -d "$USER_RT" ]; then
    rm -rf "$USER_RT"
fi

echo "Done! Launch Tech-Web from the Sailfish OS App Grid."
