#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AutoPower"
INSTALL_PATH="/Applications/$APP_NAME.app"
SUDOERS_PATH="/etc/sudoers.d/autopower"
CONFIGURE_SUDOERS="ask"
LAUNCH_APP="yes"

for arg in "$@"; do
    case "$arg" in
        --with-sudoers) CONFIGURE_SUDOERS="yes" ;;
        --no-sudoers) CONFIGURE_SUDOERS="no" ;;
        --no-launch) LAUNCH_APP="no" ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: $0 [--with-sudoers | --no-sudoers] [--no-launch]" >&2
            exit 1
            ;;
    esac
done

# 1. Build app bundle
"$ROOT_DIR/Scripts/bundle_app.sh"

# 2. Quit existing instance gracefully if running
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "Stopping running $APP_NAME..."
    osascript -e 'tell application "AutoPower" to quit' >/dev/null 2>&1 || true
    sleep 1
fi

# 3. Install to /Applications
echo "Installing to $INSTALL_PATH..."
rm -rf "$INSTALL_PATH"
cp -R "$ROOT_DIR/dist/$APP_NAME.app" "$INSTALL_PATH"

# 4. Optional one-time sudoers authorization (also available in-app from the menu bar)
install_sudoers() {
    local current_user
    current_user="$(id -un)"
    local tmp_file
    tmp_file="$(mktemp /tmp/autopower-sudoers.XXXXXX)"
    trap 'rm -f "$tmp_file"' RETURN

    cat > "$tmp_file" <<EOF
# AutoPower: allow passwordless toggling of battery Low Power Mode only
$current_user ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 0, /usr/bin/pmset -b lowpowermode 1
EOF

    echo "Installing validated sudoers rule at $SUDOERS_PATH (requires administrator password once)..."
    sudo chmod 0440 "$tmp_file"
    sudo chown root:wheel "$tmp_file"
    sudo /usr/sbin/visudo -cf "$tmp_file"
    sudo mkdir -p /etc/sudoers.d
    sudo mv "$tmp_file" "$SUDOERS_PATH"
    sudo chmod 0440 "$SUDOERS_PATH"
    sudo chown root:wheel "$SUDOERS_PATH"
    echo "Power control authorization installed."
}

if [[ "$CONFIGURE_SUDOERS" == "yes" ]]; then
    install_sudoers
elif [[ "$CONFIGURE_SUDOERS" == "ask" ]]; then
    read -r -p "Configure one-time passwordless pmset authorization now? [Y/n] " reply
    if [[ -z "$reply" || "$reply" =~ ^[Yy]$ ]]; then
        install_sudoers
    else
        echo "Skipped sudoers setup. You can authorize later from the AutoPower menu bar."
    fi
fi

# 5. Launch app
if [[ "$LAUNCH_APP" == "yes" ]]; then
    echo "Launching $APP_NAME..."
    open "$INSTALL_PATH"
fi

echo ""
echo "Installation complete!"
echo "Next step: Grant Input Monitoring permission if prompted:"
echo "  System Settings -> Privacy & Security -> Input Monitoring -> enable AutoPower"
