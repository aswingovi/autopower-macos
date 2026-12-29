<p align="left">
  <img src="Assets/AppIcon.png" width="76" height="76" alt="AutoPower App Icon" />
</p>

# AutoPower for macOS

*by Stillform Tools*

A lightweight, native Swift menu-bar app for Apple Silicon Macs that automatically switches macOS between **Normal Power Mode** and **Low Power Mode** on battery based on sustained **CPU usage**—with zero keyboard/mouse input monitoring or Accessibility permissions required.

## Features

- **CPU-Only Power Automation**:
  - Lightweight Mach `host_statistics(HOST_CPU_LOAD_INFO)` sampler running every 5s **only while enabled, awake, and on battery** (automatically paused on AC power and during sleep).
  - Enters **Low Power Mode** when rolling 5s CPU usage stays at or below your configurable threshold (`5%`–`89%`, strictly `< 90%`, default **`60%`** heuristic, quick presets `15/25/40/60/75/85%` + custom input) for your chosen **Sustain** duration (`10s`–`5m`).
  - Stays in Low Power Mode until rolling 5s CPU usage stays at or above your configurable **Wake-above threshold** (default `low + 15%`, capped at `95%`) for at least **5 seconds**, followed by a configurable **Cooldown** (`5s`–`60s`) to prevent flapping.
  - No `CGEventTap`, no Input Monitoring permission, and no sub-second input-driven cancellations.
- **Deterministic Rule Engine & Overrides**:
  - **Per-App Power Overrides**: Configure running apps or custom bundle IDs as `Requires Normal`, `Strict Low Power`, or `Auto` (persisted in `UserDefaults`).
  - **Full-Screen / Maximized Window Rule**: Automatically select `Normal`, `Low Power`, or `Ignore` when the frontmost window is full-screen or maximized (gracefully ignored if Accessibility permission is not granted).
  - **Low-Battery Floor & Snooze**: Optional Low-Battery Floor (`10%–30%`) to enforce Low Power Mode when battery is low, plus quick **Snooze** presets (`15m`, `30m`, `1h`) and a **Last Decision** reason readout.
  - **Strict Precedence**: `Manual Override > App Rules (Requires Normal wins if both types are active) > Full-Screen Rule > Low-Battery Floor > Rolling 5s CPU Trigger`.
- **Auto-Dismissing Floating Mode-Change Alert (`NSPanel`)**:
  - Non-blocking floating HUD (never steals focus, includes `×` close button) displaying **"Low Power Mode Enabled"** or **"Low Power Mode Disabled — Normal Mode"** with the trigger reason.
  - Default **10s** auto-dismiss with configurable presets (`10s`, `30s`, `1m`, `5m`, `10m`) or disable toggle; replaces in place without stacking and runs independently of `UNUserNotificationCenter`.
- **Serialized & Coalesced `pmset` Execution**:
  - Runs `sudo -n /usr/bin/pmset -b lowpowermode <0|1>` on a single serial `DispatchQueue`, coalescing rapid state flips and enforcing a 4-second minimum spacing guard.
- **Daily & Lifetime Battery & CO₂ Savings Estimator**:
  - Tracks cumulative time spent strictly in **AutoPower-triggered** Low Power Mode per local calendar day (resets cleanly at local midnight; excludes manual/OS Low Power Mode and sleep) alongside **Lifetime** cumulative totals that survive midnight rollovers.
  - Displays clearly labelled rough/fun estimates for **Today's Wh, battery-% equivalent, and gCO₂ saved** plus **Lifetime Wh, CO₂ (g/kg), and fun equivalents**, with configurable assumed ΔWatts, pack Wh (auto-detected from `IOKit` where available), and regional grid emission factor.
- **Native macOS Notifications**: Optional `UNUserNotificationCenter` banners (default ON) explaining CPU-driven transitions, failing gracefully if denied in System Settings.
- **Modern Native SwiftUI Popover**: Compact vibrancy-enabled `NSPopover` anchored to `NSStatusItem` showing live rolling 5s CPU usage, Today + Lifetime savings, CPU trigger controls, manual Normal/Low Power override, Start at Login (`SMAppService.mainApp`), and diagnostics.
- **Safe Power & Sleep Lifecycle**: Uses event-driven `IOKit.ps` and `NSWorkspace` notifications. Restores Normal Power Mode on AC connect, disable, or quit *only* if AutoPower enabled Low Power Mode (respects manual Low Power Mode).

## Security & One-Time Authorization

macOS requires root privileges to run `pmset -b lowpowermode <0|1>`. To avoid repeated password prompts and avoid running a persistent root daemon, AutoPower uses a minimal, `visudo`-validated drop-in file at `/etc/sudoers.d/autopower`:

```sudoers
<username> ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 0, /usr/bin/pmset -b lowpowermode 1
```

- Permits **only those two exact literal commands** (no wildcards, no other `pmset` flags).
- Authorize once via `./Scripts/install.sh` or directly from the popover (**Authorize Power Control (One-Time)…**), and revoke anytime from **Diagnostics → Revoke Power Control Authorization…** or `./Scripts/uninstall.sh`.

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

To build the `.app` bundle without installing:

```bash
./Scripts/bundle_app.sh
```

## Savings Estimator Methodology & Disclaimer

All savings figures are **rough estimates** intended for directional feedback, not hardware power measurements:

- **Tracked Duration (`t_hours`)**: Only awake battery time spent in **AutoPower-triggered** Low Power Mode (daily resets at local midnight; lifetime persists across restarts and rollovers; excludes sleep and manual/OS Low Power Mode).
- **Energy Saved (`Wh`)**: `t_hours × assumedDeltaWatts` (default `2.5 W`, configurable `0.5–8.0 W`).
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

This cleanly quits AutoPower (restoring Normal Power Mode if AutoPower enabled Low Power Mode), removes `/etc/sudoers.d/autopower`, removes `/Applications/AutoPower.app`, and deletes preferences and diagnostic logs.

## License

MIT License — see [LICENSE](LICENSE).
