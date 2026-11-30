import Foundation
import AppKit
import Combine
import CoreText
import SwiftTerm

// MARK: - Color Palettes (10 Curated Modern Themes)

struct TerminalTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let background: NSColor
    let foreground: NSColor
    let cursor: NSColor
    let ansi16: [SwiftTerm.Color]

    static func hex(_ value: UInt32) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    static func stColor(_ value: UInt32) -> SwiftTerm.Color {
        let r = UInt16((value >> 16) & 0xFF) * 257
        let g = UInt16((value >> 8) & 0xFF) * 257
        let b = UInt16(value & 0xFF) * 257
        return SwiftTerm.Color(red: r, green: g, blue: b)
    }

    static let allThemes: [TerminalTheme] = [
        TerminalTheme(
            id: "obsidian",
            name: "Obsidian Glass",
            background: hex(0x0B0E14),
            foreground: hex(0xE6EDF3),
            cursor: hex(0x38BDF8),
            ansi16: [
                stColor(0x1E222A), stColor(0xFF5F6D), stColor(0x34D399), stColor(0xFBBF24),
                stColor(0x38BDF8), stColor(0xC084FC), stColor(0x22D3EE), stColor(0xCBD5E1),
                stColor(0x475569), stColor(0xFB7185), stColor(0x4ADE80), stColor(0xFDE047),
                stColor(0x60A5FA), stColor(0xD8B4FE), stColor(0x67E8F9), stColor(0xF8FAFC)
            ]
        ),
        TerminalTheme(
            id: "tokyonight",
            name: "Tokyo Night",
            background: hex(0x1A1B26),
            foreground: hex(0xC0CAF5),
            cursor: hex(0x7AA2F7),
            ansi16: [
                stColor(0x15161E), stColor(0xF7768E), stColor(0x9ECE6A), stColor(0xE0AF68),
                stColor(0x7AA2F7), stColor(0xBB9AF7), stColor(0x7DCFFF), stColor(0xA9B1D6),
                stColor(0x414868), stColor(0xF7768E), stColor(0x9ECE6A), stColor(0xE0AF68),
                stColor(0x7AA2F7), stColor(0xBB9AF7), stColor(0x7DCFFF), stColor(0xC0CAF5)
            ]
        ),
        TerminalTheme(
            id: "catppuccin",
            name: "Catppuccin Mocha",
            background: hex(0x1E1E2E),
            foreground: hex(0xCDD6F4),
            cursor: hex(0xF5E0DC),
            ansi16: [
                stColor(0x45475A), stColor(0xF38BA8), stColor(0xA6E3A1), stColor(0xF9E2AF),
                stColor(0x89B4FA), stColor(0xF5C2E7), stColor(0x94E2D5), stColor(0xBAC2DE),
                stColor(0x585B70), stColor(0xF38BA8), stColor(0xA6E3A1), stColor(0xF9E2AF),
                stColor(0x89B4FA), stColor(0xF5C2E7), stColor(0x94E2D5), stColor(0xA6ADC8)
            ]
        ),
        TerminalTheme(
            id: "dracula",
            name: "Dracula",
            background: hex(0x191A21),
            foreground: hex(0xF8F8F2),
            cursor: hex(0xFF79C6),
            ansi16: [
                stColor(0x21222C), stColor(0xFF5555), stColor(0x50FA7B), stColor(0xF1FA8C),
                stColor(0xBD93F9), stColor(0xFF79C6), stColor(0x8BE9FD), stColor(0xF8F8F2),
                stColor(0x6272A4), stColor(0xFF6E6E), stColor(0x69FF94), stColor(0xFFFFA5),
                stColor(0xD6ACFF), stColor(0xFF92DF), stColor(0xA4FFFF), stColor(0xFFFFFF)
            ]
        ),
        TerminalTheme(
            id: "nord",
            name: "Nord",
            background: hex(0x242933),
            foreground: hex(0xECEFF4),
            cursor: hex(0x88C0D0),
            ansi16: [
                stColor(0x3B4252), stColor(0xBF616A), stColor(0xA3BE8C), stColor(0xEBCB8B),
                stColor(0x81A1C1), stColor(0xB48EAD), stColor(0x88C0D0), stColor(0xE5E9F0),
                stColor(0x4C566A), stColor(0xBF616A), stColor(0xA3BE8C), stColor(0xEBCB8B),
                stColor(0x81A1C1), stColor(0xB48EAD), stColor(0x8FBCBB), stColor(0xECEFF4)
            ]
        ),
        TerminalTheme(
            id: "gruvbox",
            name: "Gruvbox Dark",
            background: hex(0x1D2021),
            foreground: hex(0xEBDBB2),
            cursor: hex(0xFE8019),
            ansi16: [
                stColor(0x282828), stColor(0xCC241D), stColor(0x98971A), stColor(0xD79921),
                stColor(0x458588), stColor(0xB16286), stColor(0x689D6A), stColor(0xA89984),
                stColor(0x928374), stColor(0xFB4934), stColor(0xB8BB26), stColor(0xFABD2F),
                stColor(0x83A598), stColor(0xD3869B), stColor(0x8EC07C), stColor(0xEBDBB2)
            ]
        ),
        TerminalTheme(
            id: "onedark",
            name: "One Dark Pro",
            background: hex(0x1E222A),
            foreground: hex(0xABB2BF),
            cursor: hex(0x61AFEF),
            ansi16: [
                stColor(0x282C34), stColor(0xE06C75), stColor(0x98C379), stColor(0xE5C07B),
                stColor(0x61AFEF), stColor(0xC678DD), stColor(0x56B6C2), stColor(0xABB2BF),
                stColor(0x5C6370), stColor(0xE06C75), stColor(0x98C379), stColor(0xE5C07B),
                stColor(0x61AFEF), stColor(0xC678DD), stColor(0x56B6C2), stColor(0xFFFFFF)
            ]
        ),
        TerminalTheme(
            id: "rosepine",
            name: "Rosé Pine",
            background: hex(0x191724),
            foreground: hex(0xE0DEF4),
            cursor: hex(0xEBBCBA),
            ansi16: [
                stColor(0x26233A), stColor(0xEB6F92), stColor(0x31748F), stColor(0xF6C177),
                stColor(0x9CCFD8), stColor(0xC4A7E7), stColor(0xEBBCBA), stColor(0xE0DEF4),
                stColor(0x6E6A86), stColor(0xEB6F92), stColor(0x31748F), stColor(0xF6C177),
                stColor(0x9CCFD8), stColor(0xC4A7E7), stColor(0xEBBCBA), stColor(0xE0DEF4)
            ]
        ),
        TerminalTheme(
            id: "solarized",
            name: "Solarized Dark",
            background: hex(0x002B36),
            foreground: hex(0x839496),
            cursor: hex(0x2AA198),
            ansi16: [
                stColor(0x073642), stColor(0xDC322F), stColor(0x859900), stColor(0xB58900),
                stColor(0x268BD2), stColor(0xD33682), stColor(0x2AA198), stColor(0xEEE8D5),
                stColor(0x002B36), stColor(0xCB4B16), stColor(0x586E75), stColor(0x657B83),
                stColor(0x839496), stColor(0x6C71C4), stColor(0x93A1A1), stColor(0xFDF6E3)
            ]
        ),
        TerminalTheme(
            id: "cyberpunk",
            name: "Cyberpunk Neon",
            background: hex(0x090B10),
            foreground: hex(0x00FFCC),
            cursor: hex(0xFF007F),
            ansi16: [
                stColor(0x121521), stColor(0xFF0055), stColor(0x00FF9C), stColor(0xFFE600),
                stColor(0x00B8FF), stColor(0xD600FF), stColor(0x00FFF9), stColor(0xD7E5F0),
                stColor(0x3B4261), stColor(0xFF4D88), stColor(0x4DFFBE), stColor(0xFFF04D),
                stColor(0x4DCDFF), stColor(0xE34DFF), stColor(0x66FFFC), stColor(0xFFFFFF)
            ]
        )
    ]

    static func named(_ id: String) -> TerminalTheme {
        allThemes.first(where: { $0.id == id }) ?? allThemes[0]
    }
}

// MARK: - Split Axis & Command Snippets

enum TerminalSplitAxis: String, Codable, CaseIterable {
    case horizontal // Side-by-side (Left | Right)
    case vertical   // Top / Bottom
}

struct TerminalSnippet: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var command: String
    var icon: String = "terminal"

    static let defaults: [TerminalSnippet] = [
        TerminalSnippet(id: "nvim", title: "nvim", command: "nvim .", icon: "chevron.left.forwardslash.chevron.right"),
        TerminalSnippet(id: "lazygit", title: "lazygit", command: "lazygit", icon: "arrow.triangle.branch"),
        TerminalSnippet(id: "git-status", title: "git status", command: "git status -sb", icon: "checkmark.circle"),
        TerminalSnippet(id: "top", title: "htop / top", command: "command -v btop >/dev/null && btop || (command -v htop >/dev/null && htop || top)", icon: "waveform.path.ecg"),
        TerminalSnippet(id: "ports", title: "ports", command: "lsof -iTCP -sTCP:LISTEN -P -n", icon: "network"),
        TerminalSnippet(id: "ip", title: "my ip", command: "curl -s ifconfig.me && echo", icon: "globe")
    ]
}

// MARK: - Preferences

struct TerminalPreferences: Codable, Equatable {
    var themeID: String = "obsidian"
    var fontName: String = "SF Mono"
    var fontSize: Double = 13.0
    var tuiAppFontName: String = "Same as Primary" // Specific font for nvim / vim / htop / lazygit
    var nerdFallbackFontName: String = "Hack Nerd Font Mono"
    var opacity: Double = 0.88
    var panelWidth: Double = 720
    var panelHeight: Double = 380
    var isDockedUnderNotch: Bool = true
    var alwaysOnTopFullScreen: Bool = true
    var singleScreenOnly: Bool = false
    var customX: Double? = nil
    var customY: Double? = nil
    var cursorShape: String = "block"           // "block", "underline", "bar"
    var cursorBlink: Bool = true
    var cursorColorHex: String = "theme"        // "theme" or hex like "#FFFFFF"
    var lineSpacing: Double = 1.0               // 1.0 ... 1.4
    var bellStyle: String = "visual"            // "none", "visual", "sound", "soundAndVisual"
    var optionAsMeta: Bool = true
    var allowMouseReporting: Bool = true
    var copyOnSelect: Bool = false
    var padding: Double = 8.0                   // 4 ... 18
    var showStatusBar: Bool = true
    var showSnippetsBar: Bool = true
    var shellPath: String = "auto"              // "auto" ($SHELL), "/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish", or custom
    var startupCommand: String = ""
    var snippets: [TerminalSnippet] = TerminalSnippet.defaults

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeID = try c.decodeIfPresent(String.self, forKey: .themeID) ?? "obsidian"
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? "SF Mono"
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 13.0
        tuiAppFontName = try c.decodeIfPresent(String.self, forKey: .tuiAppFontName) ?? "Same as Primary"
        nerdFallbackFontName = try c.decodeIfPresent(String.self, forKey: .nerdFallbackFontName) ?? "Hack Nerd Font Mono"
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.88
        panelWidth = try c.decodeIfPresent(Double.self, forKey: .panelWidth) ?? 720
        panelHeight = try c.decodeIfPresent(Double.self, forKey: .panelHeight) ?? 380
        isDockedUnderNotch = try c.decodeIfPresent(Bool.self, forKey: .isDockedUnderNotch) ?? true
        alwaysOnTopFullScreen = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTopFullScreen) ?? true
        singleScreenOnly = try c.decodeIfPresent(Bool.self, forKey: .singleScreenOnly) ?? false
        customX = try c.decodeIfPresent(Double.self, forKey: .customX)
        customY = try c.decodeIfPresent(Double.self, forKey: .customY)
        cursorShape = try c.decodeIfPresent(String.self, forKey: .cursorShape) ?? "block"
        cursorBlink = try c.decodeIfPresent(Bool.self, forKey: .cursorBlink) ?? true
        cursorColorHex = try c.decodeIfPresent(String.self, forKey: .cursorColorHex) ?? "theme"
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 1.0
        bellStyle = try c.decodeIfPresent(String.self, forKey: .bellStyle) ?? "visual"
        optionAsMeta = try c.decodeIfPresent(Bool.self, forKey: .optionAsMeta) ?? true
        allowMouseReporting = try c.decodeIfPresent(Bool.self, forKey: .allowMouseReporting) ?? true
        copyOnSelect = try c.decodeIfPresent(Bool.self, forKey: .copyOnSelect) ?? false
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? 8.0
        showStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showStatusBar) ?? true
        showSnippetsBar = try c.decodeIfPresent(Bool.self, forKey: .showSnippetsBar) ?? true
        shellPath = try c.decodeIfPresent(String.self, forKey: .shellPath) ?? "auto"
        startupCommand = try c.decodeIfPresent(String.self, forKey: .startupCommand) ?? ""
        snippets = try c.decodeIfPresent([TerminalSnippet].self, forKey: .snippets) ?? TerminalSnippet.defaults
    }
}

// MARK: - Persistent Terminal Tab Session (Supports Optional Split Pane)

final class TerminalTabSession: NSObject, Identifiable, ObservableObject, LocalProcessTerminalViewDelegate {
    let id = UUID()
    let index: Int
    @Published var title: String
    @Published var customTitle: String? = nil
    @Published var currentDirectory: String
    @Published var gitBranch: String? = nil
    @Published var gitDirty: Bool = false
    @Published var cols: Int = 80
    @Published var rows: Int = 24
    @Published var isRunning: Bool = true
    @Published var isTUIAppActive: Bool = false

    // Split Pane Support
    @Published var splitPane: TerminalTabSession? = nil
    @Published var splitAxis: TerminalSplitAxis = .horizontal
    @Published var isSplitPaneFocused: Bool = false
    @Published var splitRatio: Double = 0.5

    let terminalView: LocalProcessTerminalView
    private weak var service: TerminalService?

    var displayTitle: String {
        if let custom = customTitle, !custom.isEmpty {
            return custom
        }
        return title
    }

    var shortDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if currentDirectory == home { return "~" }
        if currentDirectory.hasPrefix(home + "/") {
            return "~" + currentDirectory.dropFirst(home.count)
        }
        return currentDirectory
    }

    var focusedSession: TerminalTabSession {
        if isSplitPaneFocused, let split = splitPane {
            return split
        }
        return self
    }

    @MainActor
    init(index: Int, service: TerminalService, startDirectory: String? = nil, runStartupCommand: Bool = true) {
        self.index = index
        let resolvedShell = service.resolvedShellExecutable()
        let shellName = URL(fileURLWithPath: resolvedShell).lastPathComponent
        self.title = "\(shellName) \(index)"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let initialDir = (startDirectory != nil && FileManager.default.fileExists(atPath: startDirectory!)) ? startDirectory! : home
        self.currentDirectory = initialDir
        self.service = service
        self.terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        super.init()

        terminalView.processDelegate = self
        terminalView.optionAsMetaKey = service.prefs.optionAsMeta
        terminalView.allowMouseReporting = service.prefs.allowMouseReporting
        terminalView.customBlockGlyphs = true

        service.applyAppearance(to: self)
        launchShell(runStartupCommand: runStartupCommand)
        refreshGitStatus()
    }

    @MainActor
    func launchShell(runStartupCommand: Bool = true) {
        let shell = service?.resolvedShellExecutable() ?? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        let shellName = URL(fileURLWithPath: shell).lastPathComponent
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "NotchPulse"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        // Ensure Homebrew paths are available inside GUI-launched shells
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !existingPath.contains("/opt/homebrew/bin") {
            env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + existingPath
        }
        let envStrings = env.map { "\($0.key)=\($0.value)" }

        isRunning = true
        title = "\(shellName) \(index)"
        terminalView.startProcess(
            executable: shell,
            args: ["-l"],
            environment: envStrings,
            execName: "-\(shellName)",
            currentDirectory: currentDirectory
        )

        if runStartupCommand,
           let cmd = service?.prefs.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines),
           !cmd.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.sendCommand(cmd)
            }
        }
    }

    @MainActor
    func restartShell() {
        terminalView.terminate()
        terminalView.feed(text: "\u{1B}[2J\u{1B}[H")
        launchShell(runStartupCommand: false)
    }

    func terminateProcess() {
        isRunning = false
        splitPane?.terminateProcess()
        terminalView.terminate()
    }

    @MainActor
    func sendCommand(_ command: String, execute: Bool = true) {
        let payload = execute ? (command + "\n") : command
        let bytes = Array(payload.utf8)
        terminalView.send(data: bytes[...])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.probeWorkingDirectoryAndGit()
        }
    }

    @MainActor
    func sendControlByte(_ byte: UInt8) {
        let bytes: [UInt8] = [byte]
        terminalView.send(data: bytes[...])
    }

    @MainActor
    func clearBuffer() {
        // Clear scrollback + screen, then send Ctrl+L to redraw prompt
        terminalView.feed(text: "\u{1B}[2J\u{1B}[3J\u{1B}[H")
        sendControlByte(0x0C)
    }

    @MainActor
    func copyAllVisibleText() {
        terminalView.selectAll(nil)
        terminalView.copy(self)
    }

    // MARK: - Split Management

    @MainActor
    func openSplit(axis: TerminalSplitAxis) {
        guard let service else { return }
        splitAxis = axis
        if splitPane == nil {
            let child = TerminalTabSession(
                index: index,
                service: service,
                startDirectory: currentDirectory,
                runStartupCommand: false
            )
            splitPane = child
        }
        isSplitPaneFocused = true
    }

    @MainActor
    func closeSplit() {
        splitPane?.terminateProcess()
        splitPane = nil
        isSplitPaneFocused = false
    }

    // MARK: - Working Directory & Git Branch Probe

    func probeWorkingDirectoryAndGit() {
        let pid = terminalView.process?.shellPid ?? 0
        let fallbackDir = currentDirectory
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var detectedDir = fallbackDir
            if pid > 0, let lsofDir = Self.readProcessCwd(pid: pid), !lsofDir.isEmpty {
                detectedDir = lsofDir
            }
            let gitInfo = Self.readGitStatus(in: detectedDir)
            DispatchQueue.main.async {
                if self.currentDirectory != detectedDir {
                    self.currentDirectory = detectedDir
                }
                self.gitBranch = gitInfo.branch
                self.gitDirty = gitInfo.dirty
            }
        }
    }

    func refreshGitStatus() {
        let dir = currentDirectory
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let gitInfo = Self.readGitStatus(in: dir)
            DispatchQueue.main.async {
                self?.gitBranch = gitInfo.branch
                self?.gitDirty = gitInfo.dirty
            }
        }
    }

    nonisolated private static func readProcessCwd(pid: pid_t) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let out = String(data: data, encoding: .utf8) else { return nil }
            for line in out.split(separator: "\n") where line.hasPrefix("n/") {
                return String(line.dropFirst())
            }
        } catch {
            return nil
        }
        return nil
    }

    nonisolated private static func readGitStatus(in directory: String) -> (branch: String?, dirty: Bool) {
        guard FileManager.default.fileExists(atPath: directory) else { return (nil, false) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", directory, "status", "--porcelain", "-b"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return (nil, false) }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let out = String(data: data, encoding: .utf8) else { return (nil, false) }
            let lines = out.split(separator: "\n", omittingEmptySubsequences: true)
            guard let first = lines.first, first.hasPrefix("## ") else { return (nil, false) }
            var branchPart = String(first.dropFirst(3))
            if let dotRange = branchPart.range(of: "...") {
                branchPart = String(branchPart[..<dotRange.lowerBound])
            } else if let spaceIdx = branchPart.firstIndex(of: " ") {
                branchPart = String(branchPart[..<spaceIdx])
            }
            let dirty = lines.count > 1
            return (branchPart, dirty)
        } catch {
            return (nil, false)
        }
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        DispatchQueue.main.async {
            self.cols = newCols
            self.rows = newRows
        }
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        DispatchQueue.main.async {
            self.title = clean
            let lower = clean.lowercased()
            let tuiKeywords = ["nvim", "vim", "vi ", "htop", "btop", "lazygit", "tmux", "ranger", "yazi", "less", "man ", "k9s", "claude"]
            let nowTUI = tuiKeywords.contains(where: { lower.contains($0) })
            if self.isTUIAppActive != nowTUI {
                self.isTUIAppActive = nowTUI
                self.service?.applyFont(to: self)
            }
            self.probeWorkingDirectoryAndGit()
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let dir = directory, !dir.isEmpty else { return }
        var cleaned = dir
        if let url = URL(string: dir), url.scheme == "file" {
            cleaned = url.path
        } else {
            cleaned = dir.replacingOccurrences(of: "file://", with: "").removingPercentEncoding ?? dir
        }
        DispatchQueue.main.async {
            if FileManager.default.fileExists(atPath: cleaned) {
                self.currentDirectory = cleaned
                self.refreshGitStatus()
            }
        }
    }

    func selectionFinished(source: TerminalView) {
        guard service?.prefs.copyOnSelect == true else { return }
        source.copy(self)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            self.isRunning = false
            self.title = "\(self.title) (exited)"
        }
    }
}

// MARK: - Terminal Service (Session Manager + Fonts + Themes + Tools)

final class TerminalService: ObservableObject {
    @Published var tabs: [TerminalTabSession] = []
    @Published var activeTabID: UUID? = nil
    @Published var isWindowVisible: Bool = false
    @Published var prefs = TerminalPreferences()
    @Published var availableMonospaceFonts: [String] = []

    private let prefsURL: URL = {
        let dir = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: "\(dir)/terminal.json")
    }()

    private var tabCounter: Int = 0

    var activeTab: TerminalTabSession? {
        if let id = activeTabID, let found = tabs.first(where: { $0.id == id }) {
            return found
        }
        return tabs.first
    }

    @MainActor
    var activeFocusedPane: TerminalTabSession? {
        activeTab?.focusedSession
    }

    var currentTheme: TerminalTheme {
        TerminalTheme.named(prefs.themeID)
    }

    init() {
        let loaded = Self.loadPreferencesStatic()
        self.prefs = loaded
        self.availableMonospaceFonts = Self.discoverMonospaceFonts()

        let firstNerdFont = availableMonospaceFonts.first(where: { $0.lowercased().contains("nerd") })
        if !FileManager.default.fileExists(atPath: prefsURL.path), let nerd = firstNerdFont {
            prefs.fontName = nerd
        } else if !availableMonospaceFonts.contains(prefs.fontName), let first = availableMonospaceFonts.first {
            prefs.fontName = first
        }
        if prefs.tuiAppFontName == "Same as Primary", let nerd = firstNerdFont {
            prefs.tuiAppFontName = nerd
        }
    }

    func resolvedShellExecutable() -> String {
        let p = prefs.shellPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty || p == "auto" {
            return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        }
        if FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    @MainActor
    func ensureAtLeastOneTab() {
        if tabs.isEmpty {
            _ = createNewTab()
        }
    }

    @MainActor
    @discardableResult
    func createNewTab(directory: String? = nil) -> TerminalTabSession {
        tabCounter += 1
        let startDir = directory ?? activeFocusedPane?.currentDirectory
        let session = TerminalTabSession(index: tabCounter, service: self, startDirectory: startDir)
        tabs.append(session)
        activeTabID = session.id
        return session
    }

    @MainActor
    @discardableResult
    func duplicateTab(_ tab: TerminalTabSession) -> TerminalTabSession {
        createNewTab(directory: tab.focusedSession.currentDirectory)
    }

    @MainActor
    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        removed.terminateProcess()
        if activeTabID == id {
            if !tabs.isEmpty {
                let nextIdx = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIdx].id
            } else {
                activeTabID = nil
            }
        }
    }

    @MainActor
    func closeOtherTabs(keeping id: UUID) {
        let others = tabs.filter { $0.id != id }
        for t in others {
            t.terminateProcess()
        }
        tabs.removeAll { $0.id != id }
        activeTabID = id
    }

    @MainActor
    func selectNextTab() {
        guard tabs.count > 1, let currentID = activeTab?.id,
              let idx = tabs.firstIndex(where: { $0.id == currentID }) else { return }
        activeTabID = tabs[(idx + 1) % tabs.count].id
    }

    @MainActor
    func selectPreviousTab() {
        guard tabs.count > 1, let currentID = activeTab?.id,
              let idx = tabs.firstIndex(where: { $0.id == currentID }) else { return }
        activeTabID = tabs[(idx - 1 + tabs.count) % tabs.count].id
    }

    @MainActor
    func adjustFontSize(delta: Double) {
        updatePreferences {
            if delta == 0 {
                $0.fontSize = 13.0
            } else {
                $0.fontSize = max(10, min(24, $0.fontSize + delta))
            }
        }
    }

    // MARK: - Snippets & Directory Helpers

    @MainActor
    func addSnippet(title: String, command: String, icon: String = "terminal") {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanCmd.isEmpty else { return }
        updatePreferences {
            $0.snippets.append(TerminalSnippet(title: cleanTitle, command: cleanCmd, icon: icon))
        }
    }

    @MainActor
    func removeSnippet(_ id: String) {
        updatePreferences {
            $0.snippets.removeAll { $0.id == id }
        }
    }

    @MainActor
    func resetDefaultSnippets() {
        updatePreferences {
            $0.snippets = TerminalSnippet.defaults
        }
    }

    func openDirectoryInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func copyDirectoryPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    func openDirectoryInEditor(_ path: String, appName: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", appName, path]
        try? proc.run()
    }

    // MARK: - Appearance & Fonts

    @MainActor
    func updatePreferences(_ mutate: (inout TerminalPreferences) -> Void) {
        mutate(&prefs)
        savePreferences()
        for tab in tabs {
            applyAppearance(to: tab)
            if let split = tab.splitPane {
                applyAppearance(to: split)
            }
        }
    }

    @MainActor
    func applyAppearance(to tab: TerminalTabSession) {
        let theme = currentTheme
        let tv = tab.terminalView
        tv.installColors(theme.ansi16)
        tv.nativeForegroundColor = theme.foreground
        tv.nativeBackgroundColor = theme.background.withAlphaComponent(CGFloat(prefs.opacity))
        tv.caretColor = resolvedCursorColor(theme: theme)
        tv.feed(text: resolvedCursorStyleEscape())
        tv.lineSpacing = CGFloat(prefs.lineSpacing)
        tv.bellStyle = resolvedBellStyle()
        tv.optionAsMetaKey = prefs.optionAsMeta
        tv.allowMouseReporting = prefs.allowMouseReporting
        applyFont(to: tab)
    }

    private func resolvedCursorStyleEscape() -> String {
        switch (prefs.cursorShape, prefs.cursorBlink) {
        case ("block", false): return "\u{1B}[2 q"
        case ("underline", true): return "\u{1B}[3 q"
        case ("underline", false): return "\u{1B}[4 q"
        case ("bar", true): return "\u{1B}[5 q"
        case ("bar", false): return "\u{1B}[6 q"
        default: return "\u{1B}[1 q"
        }
    }

    private func resolvedCursorColor(theme: TerminalTheme) -> NSColor {
        if prefs.cursorColorHex == "theme" {
            return theme.cursor
        }
        let cleaned = prefs.cursorColorHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if let val = UInt32(cleaned, radix: 16) {
            return TerminalTheme.hex(val)
        }
        return theme.cursor
    }

    private func resolvedBellStyle() -> BellStyle {
        switch prefs.bellStyle {
        case "none": return .none
        case "sound": return .sound
        case "soundAndVisual": return .soundAndVisual
        default: return .visual
        }
    }

    @MainActor
    func applyFont(to tab: TerminalTabSession) {
        let chosenName: String
        if tab.isTUIAppActive && prefs.tuiAppFontName != "Same as Primary" {
            chosenName = prefs.tuiAppFontName
        } else {
            chosenName = prefs.fontName
        }
        let size = CGFloat(prefs.fontSize)
        let baseFont = resolveFont(named: chosenName, size: size)
        let fallbackName = prefs.nerdFallbackFontName
        if !fallbackName.isEmpty && fallbackName != chosenName {
            let fallbackDesc = NSFontDescriptor(fontAttributes: [.family: fallbackName])
            let cascaded = baseFont.fontDescriptor.addingAttributes([.cascadeList: [fallbackDesc]])
            if let finalFont = NSFont(descriptor: cascaded, size: size) {
                tab.terminalView.font = finalFont
                return
            }
        }
        tab.terminalView.font = baseFont
    }

    private func resolveFont(named name: String, size: CGFloat) -> NSFont {
        if name == "SF Mono" || name == ".SF NS Mono" {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        if let f = NSFont(name: name, size: size) {
            return f
        }
        let members = NSFontManager.shared.availableMembers(ofFontFamily: name) ?? []
        if let first = members.first, let psName = first[0] as? String, let f = NSFont(name: psName, size: size) {
            return f
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func discoverMonospaceFonts() -> [String] {
        var families = Set<String>()
        families.insert("SF Mono")
        let fm = NSFontManager.shared
        for family in fm.availableFontFamilies {
            let lower = family.lowercased()
            let looksMonospace = lower.contains("mono") || lower.contains("nerd") ||
                lower.contains("menlo") || lower.contains("courier") ||
                lower.contains("consolas") || lower.contains("fira") ||
                lower.contains("hack") || lower.contains("meslo") ||
                lower.contains("jetbrains") || lower.contains("cascadia") ||
                lower.contains("iosevka") || lower.contains("inconsolata") ||
                lower.contains("source code")
            if looksMonospace {
                families.insert(family)
            }
        }
        return families.sorted { a, b in
            let aNerd = a.lowercased().contains("nerd")
            let bNerd = b.lowercased().contains("nerd")
            if aNerd != bNerd { return aNerd }
            if a == "SF Mono" { return true }
            if b == "SF Mono" { return false }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    private static func loadPreferencesStatic() -> TerminalPreferences {
        let url = URL(fileURLWithPath: "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/overlay/terminal.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TerminalPreferences.self, from: data) else {
            return TerminalPreferences()
        }
        return decoded
    }

    private func savePreferences() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: prefsURL, options: .atomic)
        }
    }
}
