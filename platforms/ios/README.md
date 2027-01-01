# v2v for iOS (Native SwiftUI + `NEPacketTunnelProvider` + `libbox`)

This target builds on **demand** using the latest macOS `v2v` version — it is **never** compiled or versioned on routine macOS releases.

## Best Stack
- **UI**: Native SwiftUI (shares the dark frosted aesthetic of macOS `v2v`)
- **Shared Swift Logic**: Reuses `Sources/Overlay/Services/VPNModels.swift` and `Sources/Overlay/Services/VPNURIParser.swift` directly (pure `Foundation` + `SwiftUI`, zero AppKit dependency for models & `buildGroupSingBoxConfig`!)
- **Tunnel Engine**: `Libbox.xcframework` (`sing-box` Go mobile library) inside a `NEPacketTunnelProvider` Network Extension

## Apple Requirements
- Paid **Apple Developer Account (\$99/year)** with the **Network Extensions (`packet-tunnel-provider`)** capability enabled for both the app and extension Bundle IDs.
- Keep `sing-box` rule sets lean to stay comfortably inside iOS's **15–50 MB NetworkExtension memory limit**.
- Note: **OpenConnect / FortiClient** is desktop-first; iOS supports all `sing-box` protocols (**VLESS, VMess, Trojan, Shadowsocks, SSH, Hysteria2, SOCKS5, HTTP**) plus **Routing Groups** and **multi-VPN `detour` chaining**.

## Building on Demand
Trigger **`Build v2v iOS (On-Demand)`** in GitHub Actions (`workflow_dispatch`) or push a tag matching `v2v-ios-v*`.
