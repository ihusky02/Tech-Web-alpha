#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cleanly uninstalls Tech-Web (harbour-tech-web) locally or over SSH, removing system files,
# the TechApps Settings plugin, and optionally per-user profiles, vault, and Chromium engine.
#
# By default, performs a COMPLETE clean uninstall: removes both system files
# (/usr/share, launcher binary, desktop entries, icons, TechApps Settings plugin)
# AND all per-user Tech-Web profiles, bookmarks, encrypted password vault,
# Parental Control DB, generated WebApp shortcuts, Chromium engine, Widevine CDM,
# config, and cache.
#
# Note: Tech-Music and Tech-Tok share Tech-Web's Chromium engine directory.
# Use --keep-data if you want to remove only Tech-Web system files while keeping
# profiles and the shared Chromium engine intact.
#
# Usage:
#   Directly on phone (complete clean uninstall):
#     devel-su sh uninstall.sh
#     devel-su sh /usr/share/harbour-tech-web/uninstall.sh
#
#   Keep profiles, bookmarks & Chromium engine:
#     devel-su sh uninstall.sh --keep-data
#
#   From PC over SSH:
#     sh uninstall.sh defaultuser@192.168.2.15
#     sh uninstall.sh defaultuser@192.168.2.15 --keep-data
set -eu

APP_NAME="harbour-tech-web"
APP_TITLE="Tech-Web"
LOCAL_MODE=0
KEEP_DATA=0
REMOTE=""

# === CLI Argument Parsing ===
# Parses remote SSH targets and flags controlling local mode and user-data retention.
for arg in "$@"; do
    case "$arg" in
        --local)      LOCAL_MODE=1 ;;
        --keep-data)  KEEP_DATA=1 ;;
        --purge|-y|--yes) ;;
        -h|--help)
            sed -n '3,26p' "$0"
            exit 0
            ;;
        *)
            if [ -z "$REMOTE" ]; then
                REMOTE="$arg"
            else
                echo "Unknown argument: $arg" >&2
                exit 1
            fi
            ;;
    esac
done

# === Remote SSH Uninstallation ===
# Uploads this script to the target device and executes it remotely under root or devel-su.
if [ "$LOCAL_MODE" -eq 0 ] && [ -n "$REMOTE" ]; then
    case "$REMOTE" in
        *@*) ;;
        *)   REMOTE="defaultuser@${REMOTE}" ;;
    esac
    REMOTE_USER="${REMOTE%@*}"
    EXTRA="--local"
    [ "$KEEP_DATA" -eq 1 ] && EXTRA="$EXTRA --keep-data"

    echo "[1/3] Uploading ${APP_TITLE} uninstaller to ${REMOTE}..."
    ssh "$REMOTE" "cat > /tmp/${APP_NAME}-uninstall.sh && chmod 0755 /tmp/${APP_NAME}-uninstall.sh" < "$0"

    echo "[2/3] Running uninstaller on device..."
    if [ "$REMOTE_USER" = "root" ]; then
        ssh "$REMOTE" "sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    else
        echo "      (Enter your Sailfish OS Developer Mode password when prompted by devel-su)"
        ssh -t "$REMOTE" "devel-su sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    fi

    echo "[3/3] Cleaning up temporary files..."
    ssh "$REMOTE" "rm -f /tmp/${APP_NAME}-uninstall.sh" >/dev/null 2>&1 || true
    exit 0
fi

# === Privilege Elevation & Safe Self-Removal ===
# Elevates via devel-su when needed and copies the script to /tmp if invoked from /usr/share.
if [ "$(id -u)" -ne 0 ]; then
    if command -v devel-su >/dev/null 2>&1; then
        echo "Elevating with devel-su (enter your Sailfish OS Developer Mode password)..."
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec devel-su sh "$0" --local --keep-data
        else
            exec devel-su sh "$0" --local
        fi
    fi
    echo "ERROR: Please run as root (devel-su sh uninstall.sh)" >&2
    exit 1
fi

# If invoked from inside /usr/share/${APP_NAME}, re-exec from /tmp so self-removal is clean
case "$0" in
    /usr/share/${APP_NAME}/*)
        TMP_SELF="/tmp/${APP_NAME}-uninstall-$$.sh"
        cp -f "$0" "$TMP_SELF"
        chmod 0755 "$TMP_SELF"
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec sh "$TMP_SELF" --local --keep-data
        else
            exec sh "$TMP_SELF" --local
        fi
        ;;
    /tmp/${APP_NAME}-uninstall-*.sh)
        trap 'rm -f "$0"' EXIT INT TERM
        ;;
esac

# === Process Shutdown & File Cleanup ===
# Terminates active Tech-Web processes, deletes system assets/plugins/sockets, and purges user data unless --keep-data is set.
DEF_USER="defaultuser"
[ -d /home/defaultuser ] || DEF_USER="nemo"
DEF_HOME="/home/${DEF_USER}"
DEF_UID="$(id -u "$DEF_USER" 2>/dev/null || echo 100000)"

echo "Uninstalling ${APP_TITLE} (${APP_NAME})..."

# 1. Stop any running Tech-Web processes
pkill -f "harbour-tech-web" 2>/dev/null || true
pkill -f "techweb-entry" 2>/dev/null || true
pkill -f "techweb-launch" 2>/dev/null || true
pkill -f "techweb-control-bridge" 2>/dev/null || true
sleep 0.4

# 2. Remove system application files, launcher symlink, desktop entries, and icons
rm -rf "/usr/share/${APP_NAME}"
rm -f \
    "/usr/bin/${APP_NAME}-view" \
    "/usr/share/applications/${APP_NAME}.desktop" \
    "/usr/share/applications/${APP_NAME}-view.desktop"

for sz in 86 108 128 172; do
    rm -f "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
done

# 3. Remove Tech-Web plugin from TechApps Settings Hub
APPS_D="/usr/share/techapps-settings/apps.d"
rm -f \
    "${APPS_D}/20-tech-web.json" \
    "${APPS_D}/TechWebSettingsPage.qml" \
    "${APPS_D}/TechWebAuditPage.qml" \
    "${APPS_D}/techweb_settings_helper.py" \
    "${APPS_D}/__pycache__/techweb_settings_helper"*.pyc

# Remove shared TechApps Settings Hub ONLY if no other TechApps plugins remain
if [ -d "${APPS_D}" ] && ! ls "${APPS_D}"/*.json >/dev/null 2>&1; then
    echo "No other TechApps plugins remaining — removing shared TechApps Settings Hub..."
    rm -rf /usr/share/techapps-settings
    rm -f /usr/share/jolla-settings/entries/techapps.json
    for d in icons-monochrome z1.0/icons-monochrome z1.25/icons-monochrome z1.5/icons-monochrome z1.75/icons-monochrome z2.0/icons-monochrome z2.5/icons-monochrome; do
        rm -f "/usr/share/themes/sailfish-default/silica/${d}/icon-m-techapps.png"
    done
fi

# 4. Clean stale Wayland runtime sockets
rm -f "/run/user/${DEF_UID}/wayland-techweb"* 2>/dev/null || true

# 5. Remove all per-user data, WebApp shortcuts, engine, vault, config, and cache (unless --keep-data)
if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Purging all per-user ${APP_TITLE} data, profiles, vault, WebApp shortcuts, Chromium engine, and cache..."
    rm -f "${DEF_HOME}/.local/share/applications/techweb-app-"*.desktop 2>/dev/null || true
    rm -rf \
        "${DEF_HOME}/.local/share/${APP_NAME}" \
        "${DEF_HOME}/.local/share/org.techweb" \
        "${DEF_HOME}/.config/${APP_NAME}" \
        "${DEF_HOME}/.config/org.techweb" \
        "${DEF_HOME}/.cache/${APP_NAME}" \
        "${DEF_HOME}/.cache/org.techweb"
    update-desktop-database "${DEF_HOME}/.local/share/applications" >/dev/null 2>&1 || true
else
    echo "Preserving per-user data, profiles, and Chromium engine (--keep-data)."
fi

# 6. Refresh Sailfish OS desktop & icon caches
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Done! ${APP_TITLE} and all of its user data/profiles/engine/cache have been completely removed."
else
    echo "Done! ${APP_TITLE} system files removed (user data & Chromium engine preserved)."
fi
