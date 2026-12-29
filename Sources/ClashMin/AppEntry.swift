import AppKit
import CoreServices
import Darwin

let appDisplayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Clash Mini"

private final class StatusGroupMenu: NSMenu {
    let group: String

    init(group: String) {
        self.group = group
        super.init(title: group)
        autoenablesItems = false
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
}

@MainActor
private final class StatusReadoutContent: NSView {
    var hoverChanged: ((Bool) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hoverChanged?(false)
    }

    override func mouseEntered(with event: NSEvent) { hoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged?(false) }
}

@MainActor
private final class StatusReadout: NSMenuItem {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var hoverVersion: String?
    private var isHovered = false

    init(symbol: String, tint: NSColor, tracksHover: Bool = false) {
        super.init(title: "", action: nil, keyEquivalent: "")
        isEnabled = tracksHover

        let content = StatusReadoutContent()
        if tracksHover {
            content.hoverChanged = { [weak self] hovering in
                guard let self else { return }
                isHovered = hovering
                updateLabel()
            }
            content.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                   owner: content, userInfo: nil))
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        label.font = .menuFont(ofSize: 0)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 11),
            row.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -11),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        view = content
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    func setText(_ text: String) {
        guard title != text else { return }
        title = text
        updateLabel()
    }

    func setTint(_ tint: NSColor) {
        icon.contentTintColor = tint
    }

    func setHoverVersion(_ version: String?) {
        hoverVersion = version
        label.setAccessibilityHelp(version)
        updateLabel()
    }

    private func updateLabel() {
        if isHovered, let hoverVersion {
            label.stringValue = hoverVersion
        } else {
            label.stringValue = title
        }
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum StatusIndicator { case stopped, starting, idle, proxy, tun }

    private var controller: MainWindow?
    private var windowState = MainWindow.State()
    private var model: AppModel?
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var statusPanel: StatusMenuPanel?
    private weak var uploadItem: StatusReadout?
    private weak var downloadItem: StatusReadout?
    private weak var coreItem: StatusReadout?
    private var statusMenuOpen = false
    private var displayedUploadRate: Int64?
    private var displayedDownloadRate: Int64?
    private var displayedIndicator: StatusIndicator?
    private lazy var statusIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))
    private var lock: Int32 = -1
    private var startedAtLogin = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let loginLaunch = (event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem)
            || UserDefaults.standard.bool(forKey: "clashMinSilentLaunch")
        startedAtLogin = loginLaunch
        NSApp.setActivationPolicy(loginLaunch ? .accessory : .regular)
        updateMenu()
        do {
            let environment = ProcessInfo.processInfo.environment
            let folder = environment["CLASH_MIN_DATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("clash-min", isDirectory: true)
            try ConfigurationStore(directory: folder).prepare()
            lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                throw AppError(T("Clash Mini is already running."))
            }
            let bundledCore = Bundle.main.resourceURL!.appendingPathComponent("mihomo")
            let managedCore = folder.appendingPathComponent("mihomo")
            let core = environment["CLASH_MIN_MIHOMO"].map { URL(fileURLWithPath: $0) }
                ?? Self.preferredCoreExecutable(managed: managedCore, bundled: bundledCore)
            if let initial = UserDefaults.standard.string(forKey: "clashMinInitialPage").flatMap(Page.init(rawValue:)) {
                windowState.initialPage = initial
            }
            let model = try AppModel(folder: folder, executable: core)
            self.model = model
            model.update = { [weak self] change in
                guard let self else { return }
                switch change {
                case .state:
                    self.syncStatusMenu()
                    self.updateStatusDisplay(refreshIcon: true)
                case .traffic:
                    self.updateStatusDisplay(refreshIcon: false)
                default:
                    break
                }
                self.controller?.onModelUpdate(change)
            }
            syncStatusMenu()
            if !loginLaunch { showMainWindow() }
            model.perform(T("Starting Mihomo…")) { try await model.start() }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private static func preferredCoreExecutable(managed: URL, bundled: URL) -> URL {
        guard FileManager.default.isExecutableFile(atPath: managed.path) else { return bundled }
        guard let managedVersion = readVersionComponents(at: managed),
              let bundledVersion = readVersionComponents(at: bundled) else {
            return managed
        }
        return bundledVersion.lexicographicallyPrecedes(managedVersion) ? managed : bundled
    }

    private static func readVersionComponents(at binary: URL) -> [Int]? {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-v"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for token in text.split(whereSeparator: \.isWhitespace) {
            let value = String(token)
            if value.range(of: "^v[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil {
                return value.dropFirst().split(separator: ".").compactMap { Int($0) }
            }
        }
        return nil
    }

    private func updateMenu() {
        let menu = NSMenu()
        let item = NSMenuItem(title: appDisplayName, action: nil, keyEquivalent: "")
        let applicationMenu = NSMenu(title: appDisplayName)
        let settings = applicationMenu.addItem(withTitle: T("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: T("Quit Clash Mini"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = applicationMenu
        menu.addItem(item)
        let editItem = NSMenuItem(title: T("Edit"), action: nil, keyEquivalent: "")
        let edit = NSMenu()
        for (name, method, key) in [
            (T("Undo"), "undo:", "z"), (T("Cut"), "cut:", "x"),
            (T("Copy"), "copy:", "c"), (T("Paste"), "paste:", "v"),
            (T("Select All"), "selectAll:", "a")
        ] { edit.addItem(withTitle: name, action: NSSelectorFromString(method), keyEquivalent: key) }
        editItem.submenu = edit
        menu.addItem(editItem)
        let windowItem = NSMenuItem(title: T("Window"), action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: T("Window"))
        let miniMode = windowMenu.addItem(withTitle: T("Toggle Mini Mode"), action: #selector(toggleMiniMode), keyEquivalent: "M")
        miniMode.target = self
        windowMenu.addItem(withTitle: T("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
    }

    private func syncStatusMenu() {
        guard let model else { return }
        if model.settings.showStatusMenu != false {
            if statusItem == nil { installStatusMenu() }
        } else if let item = statusItem {
            statusPanel?.dismiss()
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusMenuOpen = false
            model.setStatusMenuOpen(false)
            displayedIndicator = nil
        }
    }

    private func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu.autoenablesItems = false
        item.button?.target = self
        item.button?.action = #selector(openStatusMenu(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
        updateStatusDisplay(refreshIcon: true)
    }

    @objc private func openStatusMenu(_ button: NSStatusBarButton) {
        if let statusPanel {
            statusPanel.dismiss()
            return
        }
        guard let window = button.window,
              let screen = window.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let below = NSPoint(x: button.bounds.minX, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
        let anchor = window.convertPoint(toScreen: button.convert(below, to: nil))
        prepareStatusMenu()
        button.highlight(true)
        let panel = StatusMenuPanel(menu: statusMenu, anchor: anchor, screen: screen) { [weak self, weak button] in
            button?.highlight(false)
            guard let self else { return }
            statusPanel = nil
            statusMenuOpen = false
            model?.setStatusMenuOpen(false)
        }
        statusPanel = panel
        statusMenuOpen = true
        model?.setStatusMenuOpen(true)
        panel.present()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model, let proxyMenu = menu as? StatusGroupMenu else { return }
        let group = proxyMenu.group
        let selected = model.proxyGroups[group]?.selected
        let selectable = model.canSelectProxyNodes &&
            (model.proxyGroups[group]?.type == "Selector" || model.proxyGroups[group]?.isAutomatic == true)
        menu.items = (model.proxyGroups[group]?.members ?? []).map { node in
            let item = statusAction(node, action: #selector(selectStatusNode(_:)), enabled: selectable)
            item.state = selected == node ? .on : .off
            item.representedObject = [group, node]
            return item
        }
    }

    private func prepareStatusMenu() {
        guard let model else { return }
        let system = statusAction(T("System Proxy"), action: #selector(toggleSystemProxy), enabled: model.canToggleSystemProxy)
        system.state = model.proxyEnabled ? .on : .off
        let tunnel = statusAction(T("TUN"), action: #selector(toggleTUN), enabled: model.canToggleTUN)
        tunnel.state = model.tun ? .on : .off

        let modes = [("rule", "Rule"), ("global", "Global"), ("direct", "Direct")].map { mode, title in
            let item = statusAction(T(title), action: #selector(selectProxyMode(_:)), enabled: model.canChangeProxyMode)
            item.representedObject = mode
            item.state = model.settings.mode == mode ? .on : .off
            return item
        }
        let upload = StatusReadout(symbol: "arrow.up", tint: .systemGreen)
        uploadItem = upload
        displayedUploadRate = nil
        let download = StatusReadout(symbol: "arrow.down", tint: .systemBlue)
        downloadItem = download
        displayedDownloadRate = nil
        let core = StatusReadout(symbol: "cpu", tint: .secondaryLabelColor, tracksHover: true)
        coreItem = core
        updateStatusDisplay(refreshIcon: true, refreshItems: true)
        statusMenu.items = [statusAction(T("Show Main Window"), action: #selector(showMainWindow)), .separator()] + modes +
            [.separator(), system, tunnel, .separator(), statusProxyGroups(model), statusProfiles(model),
             .separator(), upload, download, core, .separator(),
             statusAction(T("Quit Clash Mini"), action: #selector(quitFromStatusMenu))]
    }

    private func statusProxyGroups(_ model: AppModel) -> NSMenuItem {
        let title = T("Proxy Groups Menu")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        var groups = model.proxyGroupNames
        if model.settings.mode != "direct", !groups.contains("GLOBAL"), model.proxyGroups["GLOBAL"] != nil {
            groups.append("GLOBAL")
        }
        guard model.running || model.canSelectProxyNodes, !groups.isEmpty else {
            item.isEnabled = false
            return item
        }
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        for group in groups {
            let selected = model.proxyGroups[group]?.selected ?? ""
            let child = NSMenuItem(title: selected.isEmpty ? group : "\(group) · \(selected)", action: nil, keyEquivalent: "")
            let members = StatusGroupMenu(group: group)
            members.delegate = self
            // A submenu must already contain an item for AppKit to open it.
            members.addItem(NSMenuItem(title: T("Proxy Nodes"), action: nil, keyEquivalent: ""))
            child.submenu = members
            submenu.addItem(child)
        }
        item.submenu = submenu
        return item
    }

    private func statusProfiles(_ model: AppModel) -> NSMenuItem {
        let title = T("Subscription Profiles")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        for profile in model.settings.profiles {
            let choice = statusAction(profile.name, action: #selector(selectStatusProfile(_:)), enabled: !model.busy)
            choice.representedObject = profile.id.uuidString
            choice.state = model.settings.active == profile.id ? .on : .off
            submenu.addItem(choice)
        }
        if !submenu.items.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(statusAction(T("Import Local Configuration…"), action: #selector(importStatusProfile), enabled: !model.busy))
        item.submenu = submenu
        return item
    }

    private func updateStatusDisplay(refreshIcon: Bool, refreshItems: Bool = false) {
        guard let model, let button = statusItem?.button else { return }
        if refreshIcon {
            let indicator: StatusIndicator = model.transitioning ? .starting : !model.running ? .stopped
                : model.tun ? .tun : model.proxyEnabled ? .proxy : .idle
            if displayedIndicator != indicator {
                displayedIndicator = indicator
                button.image = makeStatusIcon(indicator)
            }
            let state = switch indicator {
            case .starting: T("Restarting…")
            case .stopped: T("Stopped")
            case .idle: T("Running")
            case .proxy: T("System Proxy")
            case .tun: T("TUN")
            }
            let description = "\(appDisplayName) · \(state)"
            button.setAccessibilityLabel(description)
            button.toolTip = description
        }
        guard refreshItems || statusMenuOpen else { return }
        if refreshIcon {
            let state = model.transitioning ? T("Restarting…") : model.running ? T("Running") : T("Stopped")
            let tint: NSColor = model.transitioning ? .systemOrange : model.running ? .systemGreen : .secondaryLabelColor
            coreItem?.setText(String.localizedStringWithFormat(T("Core: %@"), state))
            coreItem?.setTint(tint)
            coreItem?.setHoverVersion(model.version.isEmpty ? nil : "Mihomo \(model.version)")
        }
        if displayedUploadRate != model.up {
            displayedUploadRate = model.up
            uploadItem?.setText(String.localizedStringWithFormat(T("Upload: %@/s"), formatStatusRate(model.up)))
        }
        if displayedDownloadRate != model.down {
            displayedDownloadRate = model.down
            downloadItem?.setText(String.localizedStringWithFormat(T("Download: %@/s"), formatStatusRate(model.down)))
        }
    }

    private func formatStatusRate(_ bytes: Int64) -> String {
        max(0, bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(AppLanguage.formattingLocale))
    }

    private func makeStatusIcon(_ indicator: StatusIndicator) -> NSImage {
        let icon = statusIcon ?? NSImage(systemSymbolName: "network", accessibilityDescription: nil)
        let color: NSColor = switch indicator {
        case .stopped, .idle: .systemGray
        case .starting: .systemOrange
        case .proxy: .systemGreen
        case .tun: .systemPurple
        }
        return NSImage(size: NSSize(width: 21, height: 21), flipped: false) { _ in
            icon?.draw(in: NSRect(x: 0, y: 0, width: 20, height: 20))
            if indicator == .tun {
                let badge = NSBezierPath()
                badge.move(to: NSPoint(x: 17, y: 1.5))
                badge.line(to: NSPoint(x: 20.5, y: 5))
                badge.line(to: NSPoint(x: 17, y: 8.5))
                badge.line(to: NSPoint(x: 13.5, y: 5))
                badge.close()
                color.setFill()
                badge.fill()
                NSColor.white.setStroke()
                badge.lineWidth = 1
                badge.stroke()
            } else {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 1, width: 8, height: 8)).fill()
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 14, y: 2, width: 6, height: 6)).fill()
            }
            return true
        }
    }

    @objc private func selectStatusNode(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? [String], selection.count == 2 else { return }
        model?.selectNode(group: selection[0], node: selection[1]) { [weak self] in
            self?.showMainWindow()
        }
    }

    @objc private func selectStatusProfile(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let id = UUID(uuidString: value),
              model?.settings.active != id else { return }
        runStatusAction { try await $0.chooseProfile(id) }
    }

    @objc private func importStatusProfile() {
        showMainWindow()
        controller?.importLocalProfileFromMenu()
    }

    private func statusAction(_ title: String, action: Selector, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        return item
    }

    @objc private func showMainWindow() {
        guard let model else { return }
        if controller == nil {
            let windowController = MainWindow(model: model, state: windowState)
            windowController.languageChanged = { [weak self] in
                self?.updateMenu()
                self?.updateStatusDisplay(refreshIcon: true)
            }
            windowController.didClose = { [weak self] state in
                self?.windowState = state
                self?.controller = nil
            }
            controller = windowController
        }
        if !startedAtLogin { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        if let window = controller?.window, window.isMiniaturized { window.deminiaturize(nil) }
        controller?.showWindow(nil)
    }

    @objc private func toggleSystemProxy() {
        runStatusAction { try await $0.setSystemProxy() }
    }

    @objc private func toggleMiniMode() {
        showMainWindow()
        guard let controller else { return }
        controller.setMiniMode(!controller.miniMode)
    }

    @objc private func toggleTUN() {
        runStatusAction { try await $0.setTUN() }
    }

    @objc private func selectProxyMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        model?.selectProxyMode(mode) { [weak self] in self?.showMainWindow() }
    }

    private func runStatusAction(_ action: @escaping @MainActor (AppModel) async throws -> Void) {
        guard let model else { return }
        model.perform(T("Working…")) { [weak self] in
            do { try await action(model) }
            catch {
                self?.showMainWindow()
                self?.controller?.setMiniMode(false, remember: false)
                throw error
            }
        }
    }

    @objc private func quitFromStatusMenu() {
        NSApp.terminate(nil)
    }

    @objc private func openSettings() {
        showMainWindow()
        controller?.openSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        do {
            try model?.shutdown()
            return .terminateNow
        } catch {
            NSAlert(error: error).runModal()
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if lock >= 0 { close(lock) }
    }
}

@main
enum ClashMinApp {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count == 4, arguments[1] == "--verify-tun-request" {
            exit(TUNSession.verifyRequest(publicKey: arguments[2], file: arguments[3]) ? 0 : 1)
        }
        if arguments.count == 5, arguments[1] == "--apply-supervisor-proxy" {
            exit(TUNSession.handleProxyRequest(publicKey: arguments[2], requestPath: arguments[3], workPath: arguments[4]) ? 0 : 1)
        }
        if arguments.count == 3, arguments[1] == "--restore-supervisor-proxy" {
            exit(TUNSession.restoreSupervisorProxy(workPath: arguments[2]) ? 0 : 1)
        }
        if arguments.count == 7, arguments[1] == "--spawn-tun-supervisor" {
            guard let pid = TUNSession.spawnSupervisor(
                stableBinary: arguments[2], workPath: arguments[3],
                leasePath: arguments[4], clientPID: arguments[5], publicKey: arguments[6]
            ) else { exit(1) }
            print(pid)
            exit(0)
        }
        let application = NSApplication.shared
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.run()
    }
}
