import AppKit

@MainActor
final class StatusMenuPanel: NSPanel {
    private let anchor: NSPoint
    private let screenFrame: NSRect
    private var menuPath: [NSMenu]
    private var didDismiss: (() -> Void)?
    private var outsideClickMonitor: Any?

    init(menu: NSMenu, anchor: NSPoint, screen: NSScreen, didDismiss: @escaping () -> Void) {
        self.anchor = anchor
        screenFrame = screen.visibleFrame
        menuPath = [menu]
        self.didDismiss = didDismiss
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
        level = .popUpMenu
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var canBecomeKey: Bool { true }

    func present() {
        render()
        orderFrontRegardless()
        makeKey()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in self?.dismiss()
        }
    }

    func dismiss() {
        guard let didDismiss else { return }
        self.didDismiss = nil
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        orderOut(nil)
        didDismiss()
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    private func render() {
        guard let menu = menuPath.last else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if menuPath.count > 1 {
            let back = ActionButton(T("Back")) { [weak self] in
                self?.menuPath.removeLast()
                self?.render()
            }
            back.styleAsMenuItem()
            back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
            back.imagePosition = .imageLeading
            append(back, height: 27, to: stack)
        }
        for item in menu.items where !item.isHidden {
            if item.isSeparatorItem {
                let separator = NSBox()
                separator.boxType = .separator
                append(separator, height: 5, to: stack)
            } else if let readout = item.view {
                readout.removeFromSuperview()
                append(readout, height: 22, to: stack)
            } else {
                let title = item.title + (item.hasSubmenu ? "  ›" : "")
                let button = ActionButton(title) { [weak self] in self?.select(item) }
                button.styleAsMenuItem()
                button.isEnabled = item.isEnabled
                button.setAccessibilityLabel(item.title)
                button.setAccessibilityValue(item.state == .on)
                button.image = item.state == .on
                    ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
                    : NSImage(size: NSSize(width: 12, height: 12))
                button.imagePosition = .imageLeading
                append(button, height: 27, to: stack)
            }
        }

        let surface = NSVisualEffectView()
        surface.material = .menu
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.masksToBounds = true
        let scroll = ListScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.list = stack
        let document = FlippedDocumentView()
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(scroll)
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: surface.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        let width = min(216, screenFrame.width)
        let top = min(anchor.y, screenFrame.maxY)
        let availableHeight = max(1, top - screenFrame.minY)
        let desiredHeight = stack.fittingSize.height
        let height = min(availableHeight, desiredHeight)
        let x = min(max(anchor.x, screenFrame.minX), screenFrame.maxX - width)
        scroll.hasVerticalScroller = desiredHeight > height
        contentView = surface
        setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        surface.layoutSubtreeIfNeeded()
        scroll.alignDocument()
    }

    private func append(_ view: NSView, height: CGFloat, to stack: NSStackView) {
        let row = NSView()
        stack.addArrangedSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
            row.heightAnchor.constraint(equalToConstant: height),
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
    }

    private func select(_ item: NSMenuItem) {
        if let submenu = item.submenu {
            submenu.delegate?.menuNeedsUpdate?(submenu)
            menuPath.append(submenu)
            render()
        } else if let action = item.action {
            dismiss()
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}
