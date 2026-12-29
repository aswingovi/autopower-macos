#!/usr/bin/env bash
set -euo pipefail

APP_NAME="AutoPower"
BUNDLE_ID="com.autopower.app"
INSTALL_PATH="/Applications/$APP_NAME.app"
SUDOERS_PATH="/etc/sudoers.d/autopower"
PREFS_PLIST="$HOME/Library/Preferences/$BUNDLE_ID.plist"
LOGS_DIR="$HOME/Library/Logs/$APP_NAME"

echo "Uninstalling $APP_NAME..."

# 1. Gracefully quit AutoPower so it restores Normal Power Mode if it changed it
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "Stopping $APP_NAME..."
    osascript -e 'tell application "AutoPower" to quit' >/dev/null 2>&1 || true
    sleep 1
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        killall "$APP_NAME" >/dev/null 2>&1 || true
    fi
fi

# 2. If AutoPower had enabled Low Power Mode and sudoers is still present, ensure Normal Power Mode is restored
if [[ -f "$PREFS_PLIST" ]]; then
    DID_SET="$(defaults read "$BUNDLE_ID" AutoPower.didAutoPowerEnableLowPowerMode 2>/dev/null || echo 0)"
    if [[ "$DID_SET" == "1" ]]; then
        echo "Restoring Normal Power Mode before removing authorization..."
        sudo -n /usr/bin/pmset -b lowpowermode 0 >/dev/null 2>&1 || true
    fi
fi

# 3. Remove sudoers rule if installed
if [[ -f "$SUDOERS_PATH" ]]; then
    echo "Removing $SUDOERS_PATH (requires administrator password)..."
    sudo rm -f "$SUDOERS_PATH"
fi

# 4. Remove application bundle
if [[ -d "$INSTALL_PATH" ]]; then
    echo "Removing $INSTALL_PATH..."
    rm -rf "$INSTALL_PATH"
fi

# 5. Remove preferences and diagnostic logs
echo "Removing preferences and logs..."
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
rm -f "$PREFS_PLIST"
rm -rf "$LOGS_DIR"

# 6. Reset TCC Input Monitoring permission entry
echo "Resetting Input Monitoring permission entry..."
tccutil reset ListenEvent "$BUNDLE_ID" >/dev/null 2>&1 || true

echo ""
echo "$APP_NAME has been completely uninstalled."
