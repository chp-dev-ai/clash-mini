import AppKit

@MainActor
final class StatusMenuPanel: NSPanel {
    private let anchor: NSPoint
    private let screenFrame: NSRect
    private weak var anchorView: NSView?
    private var menuPath: [NSMenu]
    private var didDismiss: (() -> Void)?
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var optionButtons: [ActionButton] = []

    init(menu: NSMenu, anchor: NSPoint, screen: NSScreen, anchorView: NSView? = nil,
         didDismiss: @escaping () -> Void) {
        self.anchor = anchor
        self.anchorView = anchorView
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
        if let window = anchorView?.window { window.addChildWindow(self, ordered: .above) }
        orderFrontRegardless()
        makeKey()
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) {
            [weak self] _ in self?.dismiss()
        }
        if anchorView != nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
                guard let self, event.window !== self else { return event }
                let clickedAnchor = anchorView.map {
                    event.window === $0.window && $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
                } ?? false
                dismiss()
                return clickedAnchor ? nil : event
            }
        }
    }

    func dismiss() {
        guard let didDismiss else { return }
        self.didDismiss = nil
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        parent?.removeChildWindow(self)
        orderOut(nil)
        didDismiss()
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func keyDown(with event: NSEvent) {
        guard anchorView != nil, !optionButtons.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let focused = optionButtons.firstIndex { $0 === firstResponder }
        switch event.charactersIgnoringModifiers {
        case String(UnicodeScalar(NSUpArrowFunctionKey)!):
            focusOption(at: max(0, (focused ?? optionButtons.count) - 1))
        case String(UnicodeScalar(NSDownArrowFunctionKey)!):
            focusOption(at: min(optionButtons.count - 1, (focused ?? -1) + 1))
        case "\r", "\u{3}":
            if let focused { optionButtons[focused].performClick(nil) }
        default:
            super.keyDown(with: event)
        }
    }

    private func focusOption(at index: Int) {
        let option = optionButtons[index]
        makeFirstResponder(option)
        option.scrollToVisible(option.bounds)
    }

    private func render() {
        guard let menu = menuPath.last else { return }
        optionButtons.removeAll()
        var selectedOption: Int?
        var preferredWidth = max(216, anchorView?.bounds.width ?? 0)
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
                if anchorView != nil {
                    preferredWidth = max(preferredWidth, button.intrinsicContentSize.width + 12)
                    if button.isEnabled {
                        if item.state == .on { selectedOption = optionButtons.count }
                        optionButtons.append(button)
                    }
                }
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
        let width = min(preferredWidth, screenFrame.width)
        let top = min(anchor.y, screenFrame.maxY)
        let desiredHeight = stack.fittingSize.height
        let above = top + (anchorView?.bounds.height ?? 0)
        let roomBelow = max(1, top - screenFrame.minY)
        let roomAbove = screenFrame.maxY - above
        let opensAbove = anchorView != nil && desiredHeight > roomBelow && roomAbove > roomBelow
        let availableHeight = opensAbove ? roomAbove : roomBelow
        let height = min(availableHeight, desiredHeight)
        let x = min(max(anchor.x, screenFrame.minX), screenFrame.maxX - width)
        scroll.hasVerticalScroller = desiredHeight > height
        contentView = surface
        setFrame(NSRect(x: x, y: opensAbove ? above : top - height, width: width, height: height), display: true)
        surface.layoutSubtreeIfNeeded()
        scroll.alignDocument()
        if let index = selectedOption ?? optionButtons.indices.first { focusOption(at: index) }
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
            let target = item.target
            dismiss()
            NSApp.sendAction(action, to: target, from: item)
        }
    }
}
