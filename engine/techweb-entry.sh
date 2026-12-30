#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Single-window Sailfish OS entrypoint for Tech-Web; opens the Silica onboarding/settings UI
# when first-run setup or engine installation is required, otherwise launches the active profile.
set -eu

# === First-Run & Profile Inspection ===
# Reads parental_policy.json and settings.json to determine active profile and onboarding status.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
DATA_DIR="${HOME}/.local/share/harbour-tech-web"
ROOTFS="${DATA_DIR}/engine/rootfs"
LOG_FILE="${DATA_DIR}/engine_last.log"

mkdir -p "$DATA_DIR"

# Inspect parental policy & search engine setup: require first-run wizard if not completed yet
eval "$(python3 - "$DATA_DIR" << 'PY' 2>/dev/null || printf 'SETUP_DONE=false\nACTIVE_PROFILE=default\nSEARCH_CONFIGURED=false\n'
import json, os, shlex, sys
data_dir = sys.argv[1]
pol_path = os.path.join(data_dir, "parental_policy.json")
set_path = os.path.join(data_dir, "settings.json")
setup_done = False
prof = "default"
if os.path.isfile(pol_path):
    try:
        data = json.load(open(pol_path, "r", encoding="utf-8"))
        setup_done = bool(data.get("setupCompleted", False))
        if data.get("activeProfile") == "child":
            prof = "child"
    except Exception:
        setup_done = False
search_configured = False
if os.path.isfile(set_path):
    try:
        sdata = json.load(open(set_path, "r", encoding="utf-8"))
        if isinstance(sdata, dict):
            search_configured = bool(sdata.get("searchEngineConfigured", False)) or bool(sdata.get("searchEngine"))
    except Exception:
        search_configured = False
print(f"SETUP_DONE={'true' if setup_done else 'false'}")
print(f"ACTIVE_PROFILE={shlex.quote(prof)}")
print(f"SEARCH_CONFIGURED={'true' if search_configured else 'false'}")
PY
)"

# === Silica UI vs. Direct Engine Dispatch ===
# Routes --settings/--updates or incomplete setups to sailfish-qml, otherwise execs techweb-launch.sh.
NEED_FIRST_RUN="false"
if [ "$SETUP_DONE" != "true" ]; then
    NEED_FIRST_RUN="true"
elif [ "$ACTIVE_PROFILE" != "child" ] && [ "$SEARCH_CONFIGURED" != "true" ]; then
    NEED_FIRST_RUN="true"
fi

if [ "${1:-}" = "--settings" ] || [ "${1:-}" = "--updates" ] || [ ! -x "${ROOTFS}/usr/bin/chromium" ] || [ "$NEED_FIRST_RUN" = "true" ]; then
    if [ "${1:-}" = "--updates" ]; then
        printf "updates\n" > "${DATA_DIR}/.start_page" 2>/dev/null || true
    fi
    exec sailfish-qml harbour-tech-web
fi

LAUNCHER="${SCRIPT_DIR}/techweb-launch.sh"
if [ -f "${DATA_DIR}/runtime/engine/techweb-launch.sh" ]; then
    chmod 0755 "${DATA_DIR}/runtime/engine/techweb-launch.sh" 2>/dev/null || true
    LAUNCHER="${DATA_DIR}/runtime/engine/techweb-launch.sh"
fi

URL="${1:-}"
if [ -n "$URL" ]; then
    exec sh "$LAUNCHER" --profile "$ACTIVE_PROFILE" --url "$URL" >>"$LOG_FILE" 2>&1
else
    exec sh "$LAUNCHER" --profile "$ACTIVE_PROFILE" >>"$LOG_FILE" 2>&1
fi
