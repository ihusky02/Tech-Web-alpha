#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Idempotent, version-safe installer for the shared Sailfish OS Settings -> TechApps hub
# and per-app drop-in plugin files in /usr/share/techapps-settings/apps.d/.
#
# Usage (as root):
#   sh install-techapps-hub.sh /path/to/techapps-settings
set -eu

# === Target Directories & Root Check ===
# Resolves source/destination paths and verifies root privileges before writing system files.
HUB_SRC="${1:-$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)}"
DEST_DIR="/usr/share/techapps-settings"
APPS_D="${DEST_DIR}/apps.d"
ENTRIES_DIR="/usr/share/jolla-settings/entries"
SILICA_THEME="/usr/share/themes/sailfish-default/silica"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: install-techapps-hub.sh must be run as root." >&2
    exit 1
fi

mkdir -p "${DEST_DIR}/icons" "${APPS_D}" "${ENTRIES_DIR}"

# === Semantic Version Guard & Hub Installation ===
# Compares bundled vs. installed HUB_VERSION so older app packages never downgrade a newer hub,
# then copies shared QML/Python assets and monochrome Silica theme icons across all zoom levels.
# Compare semantic versions (returns 0 if $1 >= $2, else 1)
ver_ge() {
    python3 - "$1" "$2" << 'PY'
import re, sys
def parse(s):
    nums = [int(x) for x in re.findall(r"[0-9]+", str(s))]
    while len(nums) < 3:
        nums.append(0)
    return tuple(nums[:4])
sys.exit(0 if parse(sys.argv[1]) >= parse(sys.argv[2]) else 1)
PY
}

SRC_VER="1.0.0"
[ -f "${HUB_SRC}/HUB_VERSION" ] && SRC_VER="$(tr -d ' \r\n' < "${HUB_SRC}/HUB_VERSION")"
DST_VER="0.0.0"
[ -f "${DEST_DIR}/HUB_VERSION" ] && DST_VER="$(tr -d ' \r\n' < "${DEST_DIR}/HUB_VERSION")"

# Install or upgrade shared TechApps core hub ONLY when not yet present or SRC_VER >= DST_VER
# (guarantees an older app package never downgrades a newer TechApps hub!)
if [ ! -f "${DEST_DIR}/TechAppsSettings.qml" ] || [ ! -f "${ENTRIES_DIR}/techapps.json" ] || ver_ge "${SRC_VER}" "${DST_VER}"; then
    echo "Installing/updating TechApps Settings Hub (v${SRC_VER})..."
    cp -a "${HUB_SRC}/HUB_VERSION" "${DEST_DIR}/HUB_VERSION"
    cp -a "${HUB_SRC}/TechAppsSettings.qml" "${DEST_DIR}/TechAppsSettings.qml"
    cp -a "${HUB_SRC}/techapps_backend.py" "${DEST_DIR}/techapps_backend.py"
    cp -a "${HUB_SRC}/techapps.json" "${ENTRIES_DIR}/techapps.json"
    if [ -d "${HUB_SRC}/icons" ]; then
        cp -a "${HUB_SRC}/icons/"* "${DEST_DIR}/icons/"
    fi

    # Clean up pre-modular legacy flat pages if upgrading from v0.2.0 prototype
    rm -f "${DEST_DIR}/TechMusicSettingsPage.qml" \
          "${DEST_DIR}/TechWebSettingsPage.qml" \
          "${DEST_DIR}/TechCalendarSettingsPage.qml" 2>/dev/null || true

    # Install Sailfish Silica monochrome theme icons (image://theme/icon-m-techapps)
    install_theme_icon() {
        src_sz="$1"
        dest_icon_dir="$2"
        src_png="${HUB_SRC}/icons/icon-m-techapps-${src_sz}.png"
        if [ -f "$src_png" ]; then
            mkdir -p "$dest_icon_dir"
            cp -a "$src_png" "${dest_icon_dir}/icon-m-techapps.png"
            chmod 0644 "${dest_icon_dir}/icon-m-techapps.png"
            chown root:root "${dest_icon_dir}/icon-m-techapps.png"
        fi
    }
    install_theme_icon 64  "${SILICA_THEME}/icons-monochrome"
    install_theme_icon 64  "${SILICA_THEME}/z1.0/icons-monochrome"
    install_theme_icon 80  "${SILICA_THEME}/z1.25/icons-monochrome"
    install_theme_icon 96  "${SILICA_THEME}/z1.5/icons-monochrome"
    install_theme_icon 112 "${SILICA_THEME}/z1.75/icons-monochrome"
    install_theme_icon 128 "${SILICA_THEME}/z2.0/icons-monochrome"
    install_theme_icon 160 "${SILICA_THEME}/z2.5/icons-monochrome"

    chmod 0644 "${ENTRIES_DIR}/techapps.json"
    chown root:root "${ENTRIES_DIR}/techapps.json"
else
    echo "Keeping newer installed TechApps Settings Hub (v${DST_VER} > bundled v${SRC_VER})."
fi

# === App Plugin Registration & Permissions ===
# Copies this application's drop-in manifest, QML page, and helper into apps.d/ and normalizes modes.
# Register THIS app's drop-in plugin into /usr/share/techapps-settings/apps.d/
if [ -d "${HUB_SRC}/plugin" ]; then
    echo "Registering app plugin into ${APPS_D}..."
    cp -a "${HUB_SRC}/plugin/"* "${APPS_D}/"
fi

find "${DEST_DIR}" -type d -exec chmod 0755 {} +
find "${DEST_DIR}" -type f -exec chmod 0644 {} +
chown -R root:root "${DEST_DIR}"
