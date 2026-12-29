# AutoPower for macOS

*by Stillform Tools*

A lightweight, native Swift menu-bar app for Apple Silicon Macs that automatically switches macOS between **Normal Power Mode** and **Low Power Mode** on battery based on keyboard inactivity and/or sustained low CPU usage.

## Features

- **Event-Driven Keyboard Monitoring**: Uses a passive `.listenOnly` `CGEventTap` (`keyDown` and `flagsChanged`) that never intercepts, modifies, delays, or logs keystrokes. Typing immediately snaps back to **Normal Power Mode**.
- **Zero-Churn Inactivity Timer**: Uses a single one-shot `DispatchSourceTimer` instead of polling—near-zero CPU overhead while typing. Optional toggle to count mouse activity as active (disabled by default).
- **Customizable Low-CPU Trigger**:
  - Lightweight Mach `host_statistics(HOST_CPU_LOAD_INFO)` sampler running every 8s **only when enabled and on battery** (automatically paused on AC power and during sleep).
  - Configurable **Low-CPU threshold** (`5%`–`89%`, strictly `< 90%`, with `60%` as a practical default heuristic, quick presets `15/25/40/60/75/85%`, and custom input), separate **Wake-above CPU hysteresis threshold** (defaulting to `low + 15%`, capped at `95%`), **sustained duration** (`10s`–`5m`), **trigger policy** (`Idle Only`, `Low CPU Only`, `Either`, or `Both`), and **post-spike cooldown** (`5s`–`60s`) to prevent flapping.
- **Daily & Lifetime Battery & CO₂ Savings Estimator**:
  - Tracks cumulative time spent strictly in **AutoPower-triggered** Low Power Mode per local calendar day (resets automatically at local midnight; excludes manual/OS Low Power Mode and sleep) alongside **Lifetime** cumulative totals that survive midnight rollovers.
  - Displays clearly labelled rough/fun estimates for **Today's Wh, battery-% equivalent, and gCO₂ saved** plus **Lifetime Wh, CO₂ (g/kg), and fun equivalents** (smartphone charges & car travel meters), with configurable assumed ΔWatts, pack Wh (auto-detected from `IOKit` where available), and regional grid emission factor.
- **Native macOS Notifications**: Optional `UNUserNotificationCenter` banners (default ON) explaining why AutoPower switched modes (e.g., *"Low Power Mode enabled — CPU usage below 15% for 1m"* or *"Normal Power Mode restored — Keyboard activity detected"*), failing gracefully if permission is denied.
- **Modern Native SwiftUI Popover**: Compact vibrancy-enabled `NSPopover` anchored to `NSStatusItem` with status header, savings card, trigger controls, manual Normal/Low Power override, Start at Login (`SMAppService.mainApp`), and diagnostics.
- **Safe Power & Sleep Lifecycle**: Uses event-driven `IOKit.ps` and `NSWorkspace` notifications. Automatically restores Normal Power Mode on disable or quit *only* if AutoPower enabled Low Power Mode (respects manual Low Power Mode).

## Security & One-Time Authorization

macOS requires root privileges to run `pmset -b lowpowermode <0|1>`. To avoid repeated password prompts and avoid running a persistent root daemon, AutoPower uses a minimal, `visudo`-validated drop-in file at `/etc/sudoers.d/autopower`:

```sudoers
<username> ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 0, /usr/bin/pmset -b lowpowermode 1
```

- Permits **only those two exact literal commands** (no wildcards, no other `pmset` flags).
- Can be authorized once via `./Scripts/install.sh` or directly from the popover (**Authorize Power Control (One-Time)…**), and revoked anytime from **Diagnostics → Revoke Power Control Authorization…** or `./Scripts/uninstall.sh`.

## Requirements

- Apple Silicon Mac (`arm64`)
- macOS 13 (Ventura) or newer
- Swift 5.10+ / Xcode Command Line Tools (to build from source)

## Installation

```bash
git clone https://github.com/aswingovi/autopower-macos.git
cd autopower-macos
chmod +x Scripts/bundle_app.sh Scripts/install.sh Scripts/uninstall.sh
./Scripts/install.sh
```

`install.sh` builds a release `arm64` bundle (`dist/AutoPower.app`), installs it to `/Applications/AutoPower.app`, optionally configures `/etc/sudoers.d/autopower`, and launches AutoPower.

To build the `.app` bundle without installing:

```bash
./Scripts/bundle_app.sh
```

## Permission Setup

1. **Input Monitoring (Required for global keyboard detection)**
   - Click the AutoPower menu-bar icon → **Grant Input Monitoring Permission…** (or open **System Settings → Privacy & Security → Input Monitoring**) and enable **AutoPower**.
   - After rebuilding/reinstalling, toggle **AutoPower** off and back on in Input Monitoring if macOS invalidates the ad-hoc signature, then relaunch.
2. **One-Time Power Control Authorization**
   - If skipped during `install.sh`, click **Authorize Power Control (One-Time)…** in the popover.
3. **Start at Login (Optional)**
   - Enable **Start at Login** in the popover footer (uses `SMAppService.mainApp`).

## Savings Estimator Methodology & Disclaimer

All savings figures are **rough estimates** intended for directional feedback, not hardware power measurements:

- **Tracked Duration (`t_hours`)**: Only awake battery time spent in **AutoPower-triggered** Low Power Mode today (local midnight reset; excludes sleep and manual/OS Low Power Mode).
- **Energy Saved (`Wh`)**: `t_hours × assumedDeltaWatts` (default `2.5 W`, user-configurable from `0.5 W` to `8.0 W`). Actual savings depend on workload, display brightness, and Apple Silicon chip generation.
- **Battery-% Equivalent**: `(Wh / nominalPackWh) × 100` (auto-detected from `AppleSmartBattery` `DesignCapacity` or default `52.6 Wh`).
- **CO₂ Saved (`g`)**: `(Wh / 1000) × gridEmissionFactor` (default `708 gCO₂/kWh` India national grid average; quick presets for Global `475`, US `386`, EU `251`).

## Running Tests

```bash
swift test
```

## Complete Uninstallation

```bash
./Scripts/uninstall.sh
```

This cleanly quits AutoPower (restoring Normal Power Mode if AutoPower enabled Low Power Mode), removes `/etc/sudoers.d/autopower`, removes `/Applications/AutoPower.app`, deletes preferences (`~/Library/Preferences/com.autopower.app.plist`) and diagnostic logs (`~/Library/Logs/AutoPower`), and resets the macOS Input Monitoring TCC entry.

## License

MIT License — see [LICENSE](LICENSE).
