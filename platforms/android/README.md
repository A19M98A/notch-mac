# v2v for Android (Native Kotlin + Jetpack Compose + `libbox`)

This target builds on **demand** using the latest macOS `v2v` version — it is **never** compiled or versioned on routine macOS releases.

## Best Stack
- **UI**: Kotlin + Jetpack Compose (matching macOS `v2v` dark frosted design)
- **Tunnel Engine**: `libbox` (official `sing-box` Go mobile `.aar`) inside Android's `VpnService` (zero root required)
- **Shared Store Schema**: Identical JSON format to macOS `~/.config/overlay-vpn/store.json` (`VPNRoutingGroup`, `VPNUpstream`, `defaultRouteGroupID`, conflict detection)

## Feature Parity
- All `sing-box` protocols: **VLESS, VMess, Trojan, Shadowsocks, SSH, Hysteria2, SOCKS5, HTTP**
- **Multi-VPN simultaneous connections & `detour` chaining**
- **Routing Groups** + **Global Default Network** + `last-connected` tie-breaking
- *(OpenConnect / FortiClient on Android requires an optional NDK `libopenconnect` build.)*

## Building on Demand
Trigger the **`Build v2v Android (On-Demand)`** workflow in GitHub Actions (`workflow_dispatch`) or push a tag matching `v2v-android-v*`.
