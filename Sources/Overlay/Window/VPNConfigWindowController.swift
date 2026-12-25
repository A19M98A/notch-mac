import AppKit
import SwiftUI

final class VPNConfigWindowController: NSWindowController {
    private static var shared: VPNConfigWindowController?

    static func show(vpnService: VPNService) {
        vpnService.refresh()
        if let existing = shared, let window = existing.window {
            DockActivationManager.shared.present(window)
            return
        }

        let controller = VPNConfigWindowController(vpnService: vpnService)
        shared = controller
        controller.showWindow(nil)
        if let window = controller.window {
            DockActivationManager.shared.present(window)
        }
    }

    private init(vpnService: VPNService) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        #if STANDALONE_VPN
        window.title = "v2v"
        #else
        window.title = "NotchPulse VPN"
        #endif
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.center()
        window.isReleasedWhenClosed = false

        let root = VPNConfigWindowView()
            .environmentObject(vpnService)

        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
