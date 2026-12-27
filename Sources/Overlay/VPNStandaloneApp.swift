#if STANDALONE_VPN
import AppKit
import Combine
import SwiftUI
import UserNotifications

enum VPNStandaloneMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = VPNStandaloneAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

final class VPNStandaloneAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var vpnService: VPNService!
    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        vpnService = VPNService()
        setupMainMenu()
        setupStatusBarItem()
        observeVPNStatus()
        VPNConfigWindowController.show(vpnService: vpnService)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !DockActivationManager.shared.bringOpenWindowsToFront() {
            VPNConfigWindowController.show(vpnService: vpnService)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the Dock & Menu Bar so active VPN tunnels stay controllable
        return false
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Open VPN Window", action: #selector(openMainWindow), keyEquivalent: "o"))
        let checkUpdatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "u")
        checkUpdatesItem.target = self
        appMenu.addItem(checkUpdatesItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Hide v2v", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Quit v2v", action: #selector(quitApp), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
        NSApplication.shared.windowsMenu = windowMenu
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func observeVPNStatus() {
        vpnService.$liveStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusIcon()
            }
            .store(in: &cancellables)

        vpnService.$isKillSwitchActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusIcon()
            }
            .store(in: &cancellables)

        vpnService.$killSwitchBlockedEvent
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { event in
                Self.postKillSwitchNotification(domain: event.domain)
            }
            .store(in: &cancellables)

        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private static func postKillSwitchNotification(domain: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "v2v Kill Switch Blocked"
        content.body = "\(domain) was blocked because VPN is disconnected."
        content.sound = .default
        let req = UNNotificationRequest(identifier: "v2v-ks-\(domain)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let st = vpnService.liveStatus
        let symbolName: String
        let tint: NSColor
        if st.connected && st.secondaryConnected {
            symbolName = "lock.shield.fill"
            tint = .systemPurple
        } else if st.connected {
            symbolName = "lock.shield.fill"
            tint = .systemGreen
        } else if vpnService.isKillSwitchActive {
            symbolName = "exclamationmark.shield.fill"
            tint = .systemRed
        } else {
            symbolName = "lock.open.fill"
            tint = .labelColor
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "v2v")?
            .withSymbolConfiguration(cfg)
        if st.connected || vpnService.isKillSwitchActive {
            img?.isTemplate = false
            button.contentTintColor = tint
        } else {
            img?.isTemplate = true
            button.contentTintColor = nil
        }
        button.image = img
        button.toolTip = st.connected
            ? (st.secondaryConnected ? "v2v · V1: \(st.providerLabel) · V2: \(st.secondaryLabel)" : "v2v · Connected: \(st.providerLabel)")
            : (vpnService.isKillSwitchActive ? "v2v (Kill Switch ARMED)" : "v2v (Disconnected)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let st = vpnService.liveStatus

        // Header status
        let statusTitle: String
        if st.connected && st.secondaryConnected {
            statusTitle = "● \(st.providerLabel) + V2: \(st.secondaryLabel)"
        } else if st.connected {
            statusTitle = "● Connected: \(st.providerLabel)"
        } else {
            statusTitle = "○ Disconnected"
        }
        let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        if st.connected && !st.iface.isEmpty {
            let detail = NSMenuItem(title: "   Interface: \(st.iface) · \(vpnService.store.mode.shortTitle)", action: nil, keyEquivalent: "")
            detail.isEnabled = false
            menu.addItem(detail)
        }

        menu.addItem(NSMenuItem.separator())

        // Primary Connect / Disconnect
        if st.connected {
            let disc = NSMenuItem(title: "Disconnect VPN", action: #selector(disconnectVPN), keyEquivalent: "")
            disc.target = self
            menu.addItem(disc)
            if st.secondaryConnected {
                let disc2 = NSMenuItem(title: "Disconnect VPN 2 (\(st.secondaryLabel))", action: #selector(disconnectVPN2), keyEquivalent: "")
                disc2.target = self
                menu.addItem(disc2)
            }
        } else if let selected = vpnService.selectedServer {
            let conn = NSMenuItem(title: "Connect \(selected.displayName)", action: #selector(connectSelected), keyEquivalent: "")
            conn.target = self
            menu.addItem(conn)
        }

        // Route Mode submenu (VPN 1 only)
        let modeMenu = NSMenu()
        for m in VPNRouteMode.allCases {
            let item = NSMenuItem(title: m.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.representedObject = m.rawValue
            item.state = (vpnService.store.mode == m) ? .on : .off
            item.target = self
            modeMenu.addItem(item)
        }
        let modeParent = NSMenuItem(title: "VPN 1 Mode", action: nil, keyEquivalent: "")
        modeParent.submenu = modeMenu
        menu.addItem(modeParent)

        // Servers quick switch submenu
        if !vpnService.allServers.isEmpty {
            let serversMenu = NSMenu()
            for srv in vpnService.allServers {
                let isPrimary = st.connected && st.activeServerID == srv.id
                let isSecondary = st.secondaryConnected && st.secondaryServerID == srv.id
                var label = srv.displayName
                if isPrimary { label += " (V1)" }
                if isSecondary { label += " (V2)" }
                if let ms = vpnService.pings[srv.id], ms >= 0 {
                    label += "  · \(ms)ms"
                }
                let item = NSMenuItem(title: label, action: #selector(connectServerItem(_:)), keyEquivalent: "")
                item.representedObject = srv.id
                item.state = (isPrimary || isSecondary) ? .on : .off
                item.target = self
                serversMenu.addItem(item)
            }
            let serversParent = NSMenuItem(title: "Servers", action: nil, keyEquivalent: "")
            serversParent.submenu = serversMenu
            menu.addItem(serversParent)
        }

        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(title: "Open VPN Window", action: #selector(openMainWindow), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "Refresh Rules & Ping", action: #selector(refreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let resetItem = NSMenuItem(title: "Kill VPN & Reset Network", action: #selector(killAndReset), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "u")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit v2v", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openMainWindow() {
        VPNConfigWindowController.show(vpnService: vpnService)
    }

    @objc private func checkForUpdates() {
        VPNConfigWindowController.show(vpnService: vpnService)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(name: Notification.Name("v2v.openUpdatesSettings"), object: nil)
        }
    }

    @objc private func connectSelected() {
        guard let srv = vpnService.selectedServer else { return }
        vpnService.connectServer(srv)
    }

    @objc private func connectServerItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let srv = vpnService.allServers.first(where: { $0.id == id }) else { return }
        vpnService.connectServer(srv)
    }

    @objc private func disconnectVPN() {
        vpnService.disconnectActive()
    }

    @objc private func disconnectVPN2() {
        vpnService.disconnectSecondary()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = VPNRouteMode(rawValue: raw) else { return }
        vpnService.setMode(mode)
    }

    @objc private func refreshAll() {
        vpnService.refresh()
        vpnService.pingAllServers()
    }

    @objc private func killAndReset() {
        vpnService.killAndResetNetworkConfig()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
#endif
