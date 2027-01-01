# NotchPulse & v2v

[![macOS 12+](https://img.shields.io/badge/macOS-12%20Monterey%2B-black?logo=apple&logoColor=white)](#requirements)
[![Universal](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-blue)](#download--install)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%2B%20CoreAudio-orange?logo=swift&logoColor=white)](#build-from-source)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

This repository builds **two native macOS apps** from a shared Swift codebase (macOS 12+ Universal for **Apple Silicon & Intel**, zero external SPM dependencies):

- **NotchPulse** (`main` branch, `v*` releases) — A lightweight Dynamic Notch overlay combining media controls, per-app volume mixing, microphone DSP effects, live network speeds, system monitoring, notifications, timers, clipboard history, and the full VPN manager.
- **v2v** (`vpn-standalone` branch, `v2v-v*` releases) — A dedicated **standalone VPN companion app** containing *only* the full multi-VPN manager window, with its own app icon, Launch at Login option, and independent GitHub self-updater.

---

## NotchPulse Features

- **3-Stage Dynamic Notch UX**
  - **Idle Strip**: Ultra-slim (`14px`) top pill showing minimal status dots (VPN active, media playing, timer running).
  - **Hover Peek**: Immediately expands on hover to show **live download/upload speeds & session totals** (fixed-width columns, zero jitter), VPN status, timer countdown, or mini equalizer.
  - **Click / `⌥Space` Full Panel**: Smooth translucent frosted dark glass panel with customizable tabs and pin-open toggle.
- **Multi-Source Media Deck (`Media`)**
  - Simultaneously detects **Spotify**, **Apple Music**, **YouTube**, **YouTube Music**, **SoundCloud**, **Twitch**, **Telegram**, and any active audio app.
  - Switch between multiple live sources, view artwork & animated equalizer, scrub track progress, focus the exact app/tab, or mute individual sources.
- **Master & Per-App Volume Mixer (`Mixer`)**
  - Master system volume + mute alongside **independent per-app volume sliders** using macOS CoreAudio Process Taps (`macOS 14.2+`).
- **Audio Output Switcher (`Output`)**
  - One-click switching across Built-in Speakers, AirPods, Bluetooth headphones, USB DACs, HDMI, and AirPlay.
- **Mic Studio & Real-Time Voice Effects (`Mic`)**
  - Switch microphones, adjust gain/mute, watch the live VU meter, and apply native `AVAudioEngine` DSP effects (**Studio, Podcast, Radio, Deep, High, Robot, Hall Reverb, Echo, Noise Cut**).
  - Automatic routing to **BlackHole 2ch** (with automatic system default mic switching & restore when toggling FX ON/OFF) plus an independent **Headphone Monitor** toggle.
- **Notifications & Alerts (`Alerts`)**
  - Captures system and app notifications inside the Notch, with optional **Don't Show macOS System Notifications** toggle (reversible `usernoted` alert-style override without restarting `NotificationCenter` or blinking desktop widgets).
- **Quick Timer / Pomodoro (`Timer`)**
  - Built-in focus/break presets with live countdown right inside the notch.
- **Persistent Clipboard History (`Clips`)**
  - Saves up to your last **100 clips** (configurable up to 200) across app restarts and macOS reboots, with pinning and one-click re-copy.
- **Full Settings Panel (`⚙`)**
  - Show/hide individual modules, customize transparency, heights, collapse delay, hover network monitor, Launch at Login, and live **Permissions & System** health checks.

---

## VPN Manager (Included in Both NotchPulse & v2v)

- **Protocols Supported**: **VLESS, VMess, Trojan, Shadowsocks, SSH, Hysteria2, SOCKS5, HTTP** (`sing-box`), **OpenConnect**, **FortiClient SSL VPN** (`openconnect --protocol=fortinet`), and **macOS System VPNs** (`scutil --nc`).
- **Multi-VPN Simultaneous Connections**: Connect multiple VPNs at the same time (`V1`, `V2`, `V3`, …) directly over your physical system network — mixing `sing-box`, OpenConnect, and FortiClient freely.
- **VPN-over-VPN Chaining (`+ Via`)**: For any connection, choose whether it connects through your **Original System Network** or chains through another connected VPN (`detour` for `sing-box` protocols, parent-routed gateway rules for OpenConnect/FortiClient, with automatic cycle detection).
- **Unified Per-Connection Split-Tunnel Routing**:
  - Route domains, wildcards/patterns (`*.ir`, `*iust*`, `regex:...`), IP/CIDR blocks, and dynamic services (**Google & YouTube IPv4 ranges**, **Valve Steam / Dota 2 SDR relays**) to **Direct**, **Default VPN**, or any specific VPN connection.
  - Per-connection rules always take priority over default VPN bypass rules.
- **Kill Switch & Auto-Connect**:
  - Optional **Kill Switch on Disconnect** blocks selected domains/patterns/IPs while disconnected and shows a popup alert on blocked requests.
  - **Auto-Connect on Launch** (plus **Launch at Login** in `v2v`) and real end-to-end HTTP 204 health checks with optional auto-restart.
- **Server & Subscription Management**:
  - Clipboard URI & subscription import (with usage/remaining quota & expiry bar), manual server editor with saved default upstream path, real latency ping tester, JSON backup import/export, and 1-click **Kill & Reset Network Config**.

---

## Requirements

- **macOS 12 Monterey or newer** (Universal binary for both **Apple Silicon** and **Intel** Macs).
- *Optional*:
  - **macOS 14.2+** for Per-App Volume Mixing (CoreAudio Process Taps).
  - [`blackhole-2ch`](https://existential.audio/blackhole/) (`brew install blackhole-2ch`) to route Mic FX into Telegram, Discord, Zoom, or OBS.
  - [`sing-box`](https://sing-box.sagernet.org/) (`brew install sing-box`) and/or `openconnect` (`brew install openconnect`) for standalone VPN tunnels.

---

## Download & Install

Grab the latest Universal macOS 12+ release from [GitHub Releases](https://github.com/A19M98A/notch-mac/releases):

- **NotchPulse** (full Dynamic Notch app): `NotchPulse-<version>-macOS-Universal.dmg` / `.zip` (tags `v*`)
- **v2v** (standalone VPN app only): `v2v-<version>-macOS-Universal.dmg` / `.zip` (tags `v2v-v*`)

Unzip or open the DMG, move the app into `/Applications`, and because builds are ad-hoc signed, remove the quarantine attribute once:

```bash
# NotchPulse
xattr -cr /Applications/NotchPulse.app
open /Applications/NotchPulse.app

# v2v (Standalone VPN)
xattr -cr /Applications/v2v.app
open /Applications/v2v.app
```

> Both apps keep independent update streams and self-updaters (`NotchPulse` tracks `v*` releases; `v2v` tracks `v2v-v*` releases).

### Optional: Passwordless VPN Connect/Disconnect
To connect/disconnect `sing-box` or `openconnect` tunnels (including multi-VPN & chained OpenConnect/FortiClient via `overlay-vpn-core v8`) without entering your password each time, click **Install / Update Helper** in **VPN → Settings**, or run once:
```bash
./scripts/install_vpn_helper.sh
```

---

## Build from Source

### NotchPulse (`main` branch)
```bash
git clone https://github.com/A19M98A/notch-mac.git
cd notch-mac
./scripts/build_app.sh
```
Outputs `dist/NotchPulse.app`, `.dmg`, and `.zip` (Universal `arm64` + `x86_64`, macOS 12.0+).

### v2v Standalone VPN (`vpn-standalone` branch)
```bash
git clone -b vpn-standalone https://github.com/A19M98A/notch-mac.git v2v
cd v2v
./scripts/build_vpn_app.sh
```
Outputs `dist/v2v.app`, `.dmg`, and `.zip` (Universal `arm64` + `x86_64`, macOS 12.0+).

### v2v Multi-Platform (On-Demand, Inherits Latest macOS Version)
**macOS (`vpn-standalone` Swift)** is the primary version source. Other platforms are **not** built on every macOS push — trigger them on demand with `./scripts/build_v2v_platform.sh` or their GitHub Actions workflows:

| Platform | Best Stack | Location | On-Demand Tag / Trigger |
| --- | --- | --- | --- |
| **macOS** | Native Swift + SwiftUI (primary) | `Sources/` | `v2v-v*` |
| **Linux** (`amd64`/`arm64`) | Native Go (`v2v-core`) + embedded dark UI + `sing-box` | `platforms/v2v-core`, `platforms/linux` | `v2v-linux-v*` / `workflow_dispatch` |
| **Windows** (`amd64`/`arm64`) | Native Go (`v2v-core`) + embedded dark UI + `sing-box` (Wintun) | `platforms/v2v-core`, `platforms/windows` | `v2v-windows-v*` / `workflow_dispatch` |
| **Android** | Kotlin + Jetpack Compose + `libbox` (`VpnService`) | `platforms/android` | `v2v-android-v*` / `workflow_dispatch` |
| **iOS** | SwiftUI + `NEPacketTunnelProvider` + `Libbox.xcframework` | `platforms/ios` | `v2v-ios-v*` / `workflow_dispatch` |

Build Linux & Windows locally (automatically inherits the latest macOS `v2v` version from `scripts/build_vpn_app.sh`):
```bash
./scripts/build_v2v_platform.sh all-desktop   # or: linux | windows
```

---

## License

MIT License — see [LICENSE](LICENSE).
