import AppKit
import CoreImage.CIFilterBuiltins
import ServiceManagement
import UniformTypeIdentifiers

private enum BackgroundAppearance: String, CaseIterable {
    case automatic, dark, light

    private static let preferenceKey = "clashMinBackgroundAppearance"

    static var preference: BackgroundAppearance {
        get { UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey) }
    }

    var appearance: NSAppearance? {
        switch self {
        case .automatic: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

@MainActor private var darkColors: Bool {
    NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
}

@MainActor private func neutral(dark: CGFloat, light: CGFloat) -> NSColor {
    NSColor(white: darkColors ? dark : light, alpha: 1)
}

@MainActor private let brightGreen = NSColor(srgbRed: 0.035, green: 0.75, blue: 0.36, alpha: 1)
@MainActor private var accent: NSColor {
    darkColors ? brightGreen : NSColor(srgbRed: 0.025, green: 0.45, blue: 0.28, alpha: 1)
}
@MainActor private var panelColor: NSColor { neutral(dark: 0.102, light: 1) }
@MainActor private var background: NSColor { neutral(dark: 0.075, light: 0.956) }
@MainActor private var controlColor: NSColor { neutral(dark: 0.145, light: 0.925) }
@MainActor private var lineColor: NSColor { neutral(dark: 0.16, light: 0.86) }
@MainActor private var sidebarColor: NSColor { neutral(dark: 0.106, light: 0.945) }
@MainActor private var sidebarSelection: NSColor {
    darkColors ? NSColor(srgbRed: 36.0 / 255, green: 56.0 / 255, blue: 45.0 / 255, alpha: 1)
        : NSColor(srgbRed: 221.0 / 255, green: 241.0 / 255, blue: 229.0 / 255, alpha: 1)
}
@MainActor private var sidebarSelectionText: NSColor {
    darkColors ? NSColor(srgbRed: 157.0 / 255, green: 232.0 / 255, blue: 185.0 / 255, alpha: 1)
        : NSColor(srgbRed: 20.0 / 255, green: 86.0 / 255, blue: 59.0 / 255, alpha: 1)
}
@MainActor private var textColor: NSColor { neutral(dark: 0.94, light: 0.115) }
@MainActor private var mutedColor: NSColor { neutral(dark: 0.67, light: 0.35) }
@MainActor private var selectionTint: NSColor {
    darkColors ? NSColor(srgbRed: 0.06, green: 0.27, blue: 0.16, alpha: 1)
        : NSColor(srgbRed: 0.86, green: 0.96, blue: 0.90, alpha: 1)
}
@MainActor private var onSelectedCard: NSColor { darkColors ? .white : accent }
@MainActor private var usageUploadColor: NSColor {
    darkColors ? NSColor(srgbRed: 0.41, green: 0.74, blue: 1, alpha: 1)
        : NSColor(srgbRed: 0.13, green: 0.43, blue: 0.78, alpha: 1)
}

private enum ButtonStyle { case quiet, prominent, bare, icon, prominentIcon }
private enum CollectionAction: String { case add = "plus", remove = "minus", addDefaults = "plus.circle" }

private enum TextButtonStyle {
    static let height: CGFloat = 32
    static let radius: CGFloat = 8
    static var font: NSFont { .systemFont(ofSize: 13, weight: .semibold) }

    static func outline(in bounds: NSRect) -> NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    }

    @MainActor static func drawBezel(in bounds: NSRect, enabled: Bool, pressed: Bool, prominent: Bool = false) {
        let surface = outline(in: bounds)
        let base = prominent ? selectionTint : controlColor
        let fill = pressed && enabled ? (base.blended(withFraction: 0.16, of: textColor) ?? base) : base
        fill.withAlphaComponent(enabled ? 1 : 0.5).setFill()
        surface.fill()
        (prominent && enabled ? accent.withAlphaComponent(0.55) : lineColor).setStroke()
        surface.lineWidth = 1
        surface.stroke()
    }
}

private enum SettingsControlWidth {
    static let numeric: CGFloat = 88
    static let menu: CGFloat = 152
    static let text: CGFloat = 184
    static let extended: CGFloat = 256
}

@MainActor
enum SearchFieldStyle {
    static func apply(to field: NSSearchField, prompt: String) {
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
    }
}

private enum CornerRadius {
    static let card: CGFloat = 16
    static let row: CGFloat = 12
    static let inset: CGFloat = 10
}

final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class AppearanceTrackingView: NSView {
    var appearanceChanged: (() -> Void)?
    var layoutCompleted: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appearanceChanged?()
    }

    override func layout() {
        super.layout()
        layoutCompleted?()
    }
}

@MainActor
private final class FullScreenTitlebarSpace: NSView {
    private var press: NSEvent?

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        press = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let start = press.locationInWindow
        let current = event.locationInWindow
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        self.press = nil
        if let window, !window.styleMask.contains(.fullScreen) {
            window.performDrag(with: press)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        guard event.clickCount == 2, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        window?.toggleFullScreen(nil)
    }
}

@MainActor
private final class ProxyModeControl: NSSegmentedControl {
    var underlined = false
    var sidebarStyle = false
    private var pressedSegment: Int?
    private var track: NSRect { bounds.insetBy(dx: 0.5, dy: 0.5) }
    private var segmentArea: NSRect { track.insetBy(dx: 4, dy: 4) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: underlined || controlSize == .small ? 32 : 40)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard segmentCount > 0, bounds.width > 9, bounds.height > 9 else { return }
        if !underlined {
            let outline = sidebarStyle ? rounded(track, radius: 8) : capsule(track)
            (sidebarStyle ? controlColor : panelColor).setFill()
            outline.fill()
            lineColor.setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }

        let interior = segmentArea
        let width = interior.width / CGFloat(segmentCount)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        for index in 0..<segmentCount {
            let selected = selectedSegment == index
            let frame = NSRect(x: interior.minX + CGFloat(index) * width,
                               y: interior.minY, width: width, height: interior.height)
            if selected {
                if underlined {
                    accent.setFill()
                    let lineY = isFlipped ? frame.maxY - 1 : frame.minY
                    NSBezierPath(rect: NSRect(x: frame.minX + 8, y: lineY, width: max(0, frame.width - 16), height: 2)).fill()
                } else if sidebarStyle {
                    let segment = rounded(frame.insetBy(dx: 1, dy: 0), radius: 5)
                    panelColor.setFill()
                    segment.fill()
                    lineColor.setStroke()
                    segment.lineWidth = 1
                    segment.stroke()
                } else {
                    brightGreen.setFill()
                    capsule(frame).fill()
                }
            }
            let text = NSAttributedString(string: label(forSegment: index) ?? "", attributes: [
                .font: TextButtonStyle.font,
                .foregroundColor: selected ? (underlined || sidebarStyle ? accent : NSColor.white)
                    : mutedColor.withAlphaComponent(isEnabled(forSegment: index) ? 1 : 0.65),
                .paragraphStyle: paragraph
            ])
            let height = ceil(text.size().height)
            text.draw(in: NSRect(x: frame.minX + 4, y: floor(frame.midY - height / 2),
                                 width: max(0, frame.width - 8), height: height))
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        pressedSegment = segment(at: event)
        guard pressedSegment != nil else { return }
        window?.makeFirstResponder(self)
        focusRingType = .none
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if pressedSegment == nil { focusRingType = .default }
        return true
    }

    override func keyDown(with event: NSEvent) {
        focusRingType = .default
        let key = event.charactersIgnoringModifiers?.unicodeScalars.first?.value
        let previous = key == UInt32(NSLeftArrowFunctionKey)
        let next = key == UInt32(NSRightArrowFunctionKey)
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard modifiers.isEmpty, (previous || next), segmentCount > 1, selectedSegment >= 0 else {
            super.keyDown(with: event)
            return
        }
        let step = previous ? -1 : 1
        let destination = (selectedSegment + step + segmentCount) % segmentCount
        activateSegment(destination)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = pressedSegment
        pressedSegment = nil
        guard let segment = segment(at: event), segment == pressed else { return }
        activateSegment(segment)
    }

    private func activateSegment(_ segment: Int) {
        guard isEnabled, isEnabled(forSegment: segment), segment != selectedSegment else { return }
        selectedSegment = segment
        needsDisplay = true
        if let action { sendAction(action, to: target) }
    }

    private func segment(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let area = segmentArea
        guard isEnabled, segmentCount > 0, area.width > 0, bounds.contains(point) else { return nil }
        // Extend the first and last segment through the outer inset.
        let position = (point.x - area.minX) / area.width
        let index = min(max(Int(position * CGFloat(segmentCount)), 0), segmentCount - 1)
        return isEnabled(forSegment: index) ? index : nil
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        (sidebarStyle ? rounded(bounds, radius: 8) : capsule(bounds)).fill()
    }

    private func capsule(_ rect: NSRect) -> NSBezierPath {
        rounded(rect, radius: rect.height / 2)
    }

    private func rounded(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
}

@MainActor
final class ListScrollView: NSScrollView {
    weak var list: NSStackView?
    var inset: CGFloat = 0

    override func layout() {
        super.layout()
        alignDocument()
    }

    func alignDocument() {
        guard let documentView, let list else { return }
        let width = max(1, contentSize.width)
        if abs(documentView.frame.width - width) > 0.5 {
            documentView.setFrameSize(NSSize(width: width, height: documentView.frame.height))
        }
        documentView.layoutSubtreeIfNeeded()
        let height = max(contentSize.height, list.fittingSize.height + inset * 2)
        if abs(documentView.frame.height - height) > 0.5 {
            documentView.setFrameSize(NSSize(width: width, height: height))
        }
    }
}

@MainActor
class ActionButton: NSButton {
    static let iconSize = TextButtonStyle.height
    fileprivate var handler: () -> Void
    private var visualStyle: ButtonStyle = .quiet
    private var collectionAction: CollectionAction?
    private var squareConstraints: [NSLayoutConstraint] = []
    private var isSquare: Bool { collectionAction != nil || visualStyle == .icon || visualStyle == .prominentIcon }
    private var isProminent: Bool { visualStyle == .prominent || visualStyle == .prominentIcon }

    init(_ title: String, _ action: @escaping () -> Void) {
        handler = action
        super.init(frame: .zero)
        self.title = title
        setButtonType(.momentaryPushIn)
        target = self
        self.action = #selector(fire)
        style(.quiet)
    }

    fileprivate convenience init(_ intent: CollectionAction, description: String, action: @escaping () -> Void) {
        self.init("", action)
        setCollectionAction(intent, description: description)
    }

    convenience init(symbol: String, description: String, action: @escaping () -> Void) {
        self.init("", action)
        style(.icon)
        setSymbol(symbol)
        describeAction(description)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }

    fileprivate func describeAction(_ description: String) {
        toolTip = description
        setAccessibilityLabel(description)
    }

    fileprivate func setCollectionAction(_ intent: CollectionAction?, description: String, text: String = "") {
        collectionAction = intent
        title = text
        if let intent { setSymbol(intent.rawValue) }
        else {
            image = nil
            imagePosition = .noImage
        }
        describeAction(description)
        updateContentTint()
        updateSquareConstraints()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    fileprivate func setSymbol(_ symbol: String) {
        let source = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image = source?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) ?? source
        imagePosition = .imageOnly
    }

    fileprivate func style(_ style: ButtonStyle) {
        visualStyle = style
        isBordered = false
        bezelStyle = .push
        controlSize = .regular
        font = TextButtonStyle.font
        alignment = style == .bare ? .left : .center
        lineBreakMode = .byTruncatingTail
        updateContentTint()
        updateSquareConstraints()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func styleAsMenuItem() {
        style(.bare)
        font = .menuFont(ofSize: 0)
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        if isSquare { return NSSize(width: Self.iconSize, height: Self.iconSize) }
        switch visualStyle {
        case .bare: return NSSize(width: size.width, height: max(size.height, 23))
        default: return NSSize(width: max(60, size.width + 20), height: TextButtonStyle.height)
        }
    }

    private func updateSquareConstraints() {
        if isSquare && squareConstraints.isEmpty {
            squareConstraints = [widthAnchor.constraint(equalToConstant: Self.iconSize),
                                 heightAnchor.constraint(equalToConstant: Self.iconSize)]
            NSLayoutConstraint.activate(squareConstraints)
        } else if !isSquare && !squareConstraints.isEmpty {
            NSLayoutConstraint.deactivate(squareConstraints)
            squareConstraints.removeAll()
        }
    }

    private func updateContentTint() {
        contentTintColor = isSquare && isProminent ? accent : textColor
    }

    override func draw(_ dirtyRect: NSRect) {
        if visualStyle != .bare && !isSquare {
            TextButtonStyle.drawBezel(in: bounds, enabled: isEnabled, pressed: isHighlighted, prominent: isProminent)
        }
        super.draw(dirtyRect)
    }

    override func drawFocusRingMask() {
        if visualStyle != .bare { TextButtonStyle.outline(in: bounds).fill() }
        else { super.drawFocusRingMask() }
    }

    override var focusRingMaskBounds: NSRect { visualStyle == .bare ? super.focusRingMaskBounds : bounds }

    override var alignmentRectInsets: NSEdgeInsets { visualStyle == .bare ? super.alignmentRectInsets : NSEdgeInsets() }
}

@MainActor
private final class SelectionButton: NSPopUpButton {
    private var optionsPanel: StatusMenuPanel?

    init(label: String) {
        super.init(frame: .zero, pullsDown: false)
        controlSize = .regular
        isBordered = false
        font = TextButtonStyle.font
        setAccessibilityLabel(label)
        toolTip = label
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: TextButtonStyle.height)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { TextButtonStyle.outline(in: bounds).fill() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { optionsPanel?.dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        performClick(self)
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case " ", "\r", "\u{3}", String(UnicodeScalar(NSUpArrowFunctionKey)!), String(UnicodeScalar(NSDownArrowFunctionKey)!):
            performClick(self)
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil else { return false }
        performClick(self)
        return true
    }

    override func performClick(_ sender: Any?) {
        guard isEnabled, let window, let screen = window.screen, !itemArray.isEmpty else { return }
        if let optionsPanel {
            optionsPanel.dismiss()
            return
        }
        let options = NSMenu()
        options.autoenablesItems = false
        for item in itemArray where !item.isHidden {
            if item.isSeparatorItem {
                options.addItem(.separator())
                continue
            }
            let option = NSMenuItem(title: item.title, action: #selector(chooseOption(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = item
            option.isEnabled = item.isEnabled
            option.state = item === selectedItem ? .on : .off
            options.addItem(option)
        }
        guard options.numberOfItems > 0 else { return }
        window.makeFirstResponder(self)
        let below = NSPoint(x: bounds.minX, y: isFlipped ? bounds.maxY : bounds.minY)
        let anchor = window.convertPoint(toScreen: convert(below, to: nil))
        let panel = StatusMenuPanel(menu: options, anchor: anchor, screen: screen, anchorView: self) { [weak self] in
            self?.optionsPanel = nil
            self?.setAccessibilityExpanded(false)
            self?.needsDisplay = true
        }
        optionsPanel = panel
        setAccessibilityExpanded(true)
        needsDisplay = true
        panel.present()
    }

    @objc private func chooseOption(_ option: NSMenuItem) {
        guard let item = option.representedObject as? NSMenuItem else { return }
        select(item)
        needsDisplay = true
        if let action { sendAction(action, to: target) }
    }

    override func draw(_ dirtyRect: NSRect) {
        TextButtonStyle.drawBezel(in: bounds, enabled: isEnabled, pressed: isHighlighted || optionsPanel != nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: titleOfSelectedItem ?? "", attributes: [
            .font: TextButtonStyle.font,
            .foregroundColor: isEnabled ? textColor : mutedColor,
            .paragraphStyle: paragraph
        ])
        let height = ceil(title.size().height)
        title.draw(in: NSRect(x: 10, y: floor(bounds.midY - height / 2), width: max(0, bounds.width - 33), height: height))

        let center = NSPoint(x: bounds.maxX - 13, y: bounds.midY)
        let direction: CGFloat = isFlipped ? 1 : -1
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: center.x - 3.5, y: center.y - 1.5 * direction))
        chevron.line(to: NSPoint(x: center.x, y: center.y + 2 * direction))
        chevron.line(to: NSPoint(x: center.x + 3.5, y: center.y - 1.5 * direction))
        chevron.lineWidth = 1.4
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        mutedColor.withAlphaComponent(isEnabled ? 1 : 0.65).setStroke()
        chevron.stroke()
    }
}

@MainActor
private final class SidebarButton: ActionButton {
    static let inset: CGFloat = 8
    static let titleInset: CGFloat = 32
    private static let verticalInset: CGFloat = 8
    private static let titleLineHeight: CGFloat = 18
    private static let detailGap: CGFloat = 4
    private static let detailLineHeight: CGFloat = 14
    static let detailTitleCenter = verticalInset + titleLineHeight / 2
    private let glyph: NSImage
    private let suffix: NSImage?
    private let metadata: String?
    private var hoverArea: NSTrackingArea?
    private var hovered = false
    var trailingWidth: CGFloat = 0
    var showsSelection = true
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    var detail: String? {
        didSet {
            guard detail != oldValue else { return }
            if (detail == nil) != (oldValue == nil) { invalidateIntrinsicContentSize() }
            toolTip = detail.map { "\(title)\n\($0)" } ?? title
            needsDisplay = true
        }
    }

    init(_ title: String, glyph: NSImage, detail: String?, metadata: String?, suffix: NSImage?, action: @escaping () -> Void) {
        self.glyph = glyph
        self.detail = detail
        self.metadata = metadata
        self.suffix = suffix
        super.init(title, action)
        style(.bare)
        toolTip = detail.map { "\(title)\n\($0)" } ?? title
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let height = detail == nil ? TextButtonStyle.height
            : 2 * Self.verticalInset + Self.titleLineHeight + Self.detailGap + Self.detailLineHeight
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let highlightedSelection = selected && showsSelection
        if showsSelection && (selected || hovered || isHighlighted) {
            (highlightedSelection ? sidebarSelection : controlColor).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: TextButtonStyle.radius, yRadius: TextButtonStyle.radius).fill()
        }
        if highlightedSelection {
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: bounds.midY - 8, width: 2, height: 16),
                         xRadius: 1, yRadius: 1).fill()
        }

        let foreground = selected ? sidebarSelectionText : textColor
        let center = detail == nil ? bounds.midY : Self.detailTitleCenter
        let glyphTop = detail == nil ? center - 8 : Self.verticalInset
        drawGlyph(glyph, x: Self.inset, y: glyphTop, size: 16, color: foreground.withAlphaComponent(0.82))

        let secondaryFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        var right = bounds.maxX - Self.inset - trailingWidth
        if let suffix {
            let size: CGFloat = 10
            drawGlyph(suffix, x: right - size, y: center - size / 2, size: size, color: foreground)
            right -= size + 8
        }
        if let metadata {
            let value = NSAttributedString(string: metadata, attributes: [
                .font: secondaryFont, .foregroundColor: selected ? foreground : mutedColor
            ])
            right -= ceil(value.size().width)
            value.draw(at: NSPoint(x: right, y: floor(center - value.size().height / 2)))
            right -= 8
        }
        let width = max(0, right - Self.titleInset)
        drawLabel(title, width: width, center: center, font: TextButtonStyle.font, color: foreground)
        if let detail {
            let detailWidth = max(0, bounds.width - Self.titleInset - Self.inset)
            let center = Self.verticalInset + Self.titleLineHeight + Self.detailGap + Self.detailLineHeight / 2
            let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            drawLabel(detail, width: detailWidth, center: center, font: detailFont, color: mutedColor)
        }
    }

    private func drawGlyph(_ image: NSImage, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
        let glyph = image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image
        let scale = min(size / max(glyph.size.width, 1), size / max(glyph.size.height, 1))
        let width = glyph.size.width * scale
        let height = glyph.size.height * scale
        let frame = NSRect(x: x + (size - width) / 2, y: y + (size - height) / 2, width: width, height: height)
        glyph.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawLabel(_ text: String, width: CGFloat, center: CGFloat, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        let height = ceil(label.size().height)
        label.draw(in: NSRect(x: Self.titleInset, y: floor(center - height / 2), width: width, height: height))
    }
}

@MainActor
private final class CardSurface: NSView {
    var primaryAction: (() -> Void)?
    var contextMenuProvider: (() -> NSMenu)?
    var requiredClicks = 1
    var acceptsClicksOnContent = false
    weak var accessoryButton: NSButton?

    override var mouseDownCanMoveWindow: Bool {
        !acceptsClicksOnContent && super.mouseDownCanMoveWindow
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return acceptsClicksOnContent && hit !== accessoryButton ? self : hit
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?() ?? super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if primaryAction == nil { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let primaryAction, event.clickCount == requiredClicks,
              bounds.contains(convert(event.locationInWindow, from: nil)) else {
            super.mouseUp(with: event)
            return
        }
        primaryAction()
    }
}

private final class SidebarWaveBackground: NSView {
    private let upload = CAShapeLayer()
    private let download = CAShapeLayer()
    private let animationKey = "trafficFlow"
    private var pathWidth: CGFloat = 0
    private var rateUpdate: (upload: Int64, download: Int64, visible: Bool)?

    init(frame: NSRect, showsStaticWaves: Bool) {
        super.init(frame: frame)
        wantsLayer = true
        upload.fillColor = accent.cgColor
        download.fillColor = usageUploadColor.cgColor
        upload.opacity = showsStaticWaves ? 0.20 : 0
        download.opacity = showsStaticWaves ? 0.13 : 0
        for wave in [download, upload] {
            layer?.addSublayer(wave)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0, width != pathWidth else { return }
        pathWidth = width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        download.path = wavePath(width: width, level: 18, amplitude: 7)
        upload.path = wavePath(width: width, level: 11, amplitude: 5)
        for wave in [upload, download] {
            wave.frame = CGRect(x: 0, y: 0, width: width * 2, height: 25)
            wave.removeAnimation(forKey: animationKey)
        }
        CATransaction.commit()
        if let rateUpdate {
            update(uploadRate: rateUpdate.upload, downloadRate: rateUpdate.download, visible: rateUpdate.visible)
        }
    }

    func update(uploadRate: Int64, downloadRate: Int64, visible: Bool) {
        rateUpdate = (uploadRate, downloadRate, visible)
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        update(upload, rate: visible ? uploadRate : 0, towardRight: true, reducedMotion: reducedMotion)
        update(download, rate: visible ? downloadRate : 0, towardRight: false, reducedMotion: reducedMotion)
        CATransaction.commit()
    }

    private func update(_ wave: CAShapeLayer, rate: Int64, towardRight: Bool, reducedMotion: Bool) {
        let intensity = rate > 0 ? min(1, log10(1 + Double(rate) / 1024) / 4) : 0
        let opacity = rate > 0 ? Float(0.14 + intensity * 0.20) : 0
        if wave.opacity != opacity { wave.opacity = opacity }
        guard rate > 0, !reducedMotion, pathWidth > 0 else {
            if wave.animation(forKey: animationKey) != nil { wave.removeAnimation(forKey: animationKey) }
            return
        }
        guard wave.animation(forKey: animationKey) == nil else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = towardRight ? -pathWidth : 0
        animation.toValue = towardRight ? 0 : -pathWidth
        animation.duration = towardRight ? 4.0 : 5.0
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        wave.add(animation, forKey: animationKey)
    }

    private func wavePath(width: CGFloat, level: CGFloat, amplitude: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: level))
        // Two full periods fill the card while either animation shifts by one period.
        for halfPeriod in 0..<4 {
            let start = CGFloat(halfPeriod) * width / 2
            let crest = level + (halfPeriod.isMultiple(of: 2) ? amplitude : -amplitude)
            path.addCurve(to: CGPoint(x: start + width / 2, y: level),
                          control1: CGPoint(x: start + width / 6, y: crest),
                          control2: CGPoint(x: start + width / 3, y: crest))
        }
        path.addLine(to: CGPoint(x: width * 2, y: 0))
        path.addLine(to: .zero)
        path.closeSubpath()
        return path
    }
}

@MainActor
private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

private final class OverrideBindingDraft {
    let options: [Override]
    var ids: [UUID]

    init(options: [Override], ids: [UUID]) {
        self.options = options
        let available = Set(options.map(\.id))
        self.ids = ids.filter(available.contains)
    }
}

private final class ProfileTunnelDraft {
    var tunnels: [ProfileTunnel]
    var selection: Int?

    init(_ tunnels: [ProfileTunnel]) {
        self.tunnels = tunnels
    }
}

@MainActor
private class AppSwitch: NSSwitch {
    init(on: Bool = false) {
        super.init(frame: .zero)
        controlSize = .small
        state = on ? .on : .off
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class StatusSwitch: AppSwitch {
    private let currentValue: NSControl.StateValue
    private let handler: () -> Void

    init(on: Bool, action: @escaping () -> Void) {
        currentValue = on ? .on : .off
        handler = action
        super.init(on: on)
        target = self
        self.action = #selector(fire)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() {
        state = currentValue
        handler()
    }
}

private final class QuotaBar: NSView {
    private let fraction: Double
    private let compact: Bool
    init(_ fraction: Double, compact: Bool = false) {
        self.fraction = min(max(0, fraction), 1)
        self.compact = compact
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(T("Traffic Usage"))
        setAccessibilityValue(self.fraction)
        setAccessibilityMinValue(0)
        setAccessibilityMaxValue(1)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: compact ? 6 : 9) }
    override func draw(_ dirtyRect: NSRect) {
        (darkColors ? NSColor.white : .black).withAlphaComponent(0.14).setFill()
        let radius = bounds.height / 2
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        (compact ? brightGreen : textColor).setFill()
        let filled = NSRect(origin: .zero, size: NSSize(width: bounds.width * fraction, height: bounds.height))
        NSBezierPath(roundedRect: filled, xRadius: min(radius, filled.width / 2), yRadius: radius).fill()
    }
}

@MainActor
private final class UsageRankingList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = NSTableView()
    private var entries: [UsageBreakdown] = []
    private var updating = false
    var select: ((String?) -> Void)?

    override init() {
        super.init()
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 46
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("usage-ranking")))
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.heightAnchor.constraint(equalToConstant: 188).isActive = true
    }

    func update(_ entries: [UsageBreakdown], selected: String?) {
        updating = true
        defer { updating = false }
        self.entries = entries
        table.backgroundColor = panelColor
        table.reloadData()
        if let selected, let index = entries.firstIndex(where: { $0.name == selected }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = entries[row]
        let name = item.name.isEmpty ? T("Other") : item.name
        let label = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("usage-entry"), owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        label.identifier = NSUserInterfaceItemIdentifier("usage-entry")
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: "\(name)  ·  \(connectionBytes(item.volume.total))\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: textColor
        ])
        let detail = NSAttributedString(string: "↑ \(connectionBytes(item.volume.upload))   ↓ \(connectionBytes(item.volume.download))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: mutedColor
        ])
        let text = NSMutableAttributedString(attributedString: title)
        text.append(detail)
        label.attributedStringValue = text
        label.toolTip = label.stringValue
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let row = table.selectedRow
        select?(entries.indices.contains(row) ? entries[row].name : nil)
    }
}

@MainActor
private final class UsageChart: NSView {
    var volumes: [TrafficVolume] = [] {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let area = NSRect(x: 59, y: 8, width: bounds.width - 63, height: bounds.height - 16)
        guard !area.isEmpty, !volumes.isEmpty else { return }
        let peak = volumes.reduce(Int64(1)) { max($0, max($1.upload, $1.download)) }
        lineColor.setStroke()
        let grid = NSBezierPath()
        for step in 0...4 {
            let height = area.minY + area.height * CGFloat(step) / 4
            grid.move(to: NSPoint(x: area.minX, y: height))
            grid.line(to: NSPoint(x: area.maxX, y: height))
            let tick = step == 4 ? peak : Int64(Double(peak) * Double(step) / 4)
            let caption = NSAttributedString(string: connectionBytes(tick), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), .foregroundColor: mutedColor
            ])
            caption.draw(at: NSPoint(x: max(0, area.minX - caption.size().width - 6), y: height - caption.size().height / 2))
        }
        grid.lineWidth = 1
        grid.stroke()

        plot(volumes.map(\.download), in: area, peak: peak, color: usageUploadColor)
        plot(volumes.map(\.upload), in: area, peak: peak, color: accent)
    }

    private func plot(_ values: [Int64], in area: NSRect, peak: Int64, color: NSColor) {
        let points = values.enumerated().map { index, amount in
            NSPoint(x: area.minX + area.width * CGFloat(index) / CGFloat(max(1, values.count - 1)),
                    y: area.minY + area.height * CGFloat(Double(amount) / Double(peak)))
        }
        guard let start = points.first, let end = points.last else { return }
        let line = NSBezierPath()
        line.move(to: start)
        points.dropFirst().forEach { line.line(to: $0) }
        if let fill = line.copy() as? NSBezierPath {
            fill.line(to: NSPoint(x: end.x, y: area.minY))
            fill.line(to: NSPoint(x: start.x, y: area.minY))
            fill.close()
            color.withAlphaComponent(0.15).setFill()
            fill.fill()
        }
        color.setStroke()
        line.lineWidth = 1.5
        line.stroke()
    }
}

@MainActor
private final class LogTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSTableView()
    private(set) var rows: [LogEntry]
    private let dateFormatter = DateFormatter()
    private let bodyFont = NSFont.systemFont(ofSize: 13)
    private var heights: [UUID: CGFloat] = [:]
    private var heightWidth: CGFloat = 0

    init(_ rows: [LogEntry]) {
        self.rows = rows
        super.init()
        dateFormatter.locale = AppLanguage.formattingLocale
        dateFormatter.setLocalizedDateFormatFromTemplate("yyyyMdHHmmss")
        view.rowHeight = 64
        view.backgroundColor = background
        view.intercellSpacing = NSSize(width: 0, height: 8)
        view.headerView = nil
        view.selectionHighlightStyle = .none
        view.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("log"))
        column.minWidth = 52
        view.addTableColumn(column)
        view.dataSource = self
        view.delegate = self
    }

    func update(_ next: [LogEntry], followLatest: Bool) {
        guard !rows.elementsEqual(next, by: { $0.id == $1.id }) else { return }
        let clip = view.enclosingScrollView?.contentView
        let firstVisible = view.rows(in: view.visibleRect).location
        let top: (id: UUID?, offset: CGFloat) = if rows.indices.contains(firstVisible), let clip {
            (id: rows[firstVisible].id, offset: clip.bounds.minY - view.rect(ofRow: firstVisible).minY)
        } else {
            (id: Optional<UUID>.none, offset: CGFloat.zero)
        }

        let previous = rows
        rows = next
        if let first = next.first, let dropped = previous.firstIndex(where: { $0.id == first.id }),
           previous.count - dropped <= next.count,
           zip(previous.dropFirst(dropped), next).allSatisfy({ $0.id == $1.id }) {
            let retained = previous.count - dropped
            for row in previous.prefix(dropped) { heights[row.id] = nil }
            view.beginUpdates()
            if dropped > 0 {
                view.removeRows(at: IndexSet(integersIn: 0..<dropped), withAnimation: [])
            }
            if retained < next.count {
                view.insertRows(at: IndexSet(integersIn: retained..<next.count), withAnimation: [])
            }
            view.endUpdates()
        } else {
            heights.removeAll(keepingCapacity: true)
            view.reloadData()
        }

        if followLatest, !next.isEmpty {
            view.scrollRowToVisible(next.count - 1)
        } else if let id = top.id, let clip {
            let row = next.firstIndex { $0.id == id }
            var bounds = clip.bounds
            bounds.origin.y = row.map { view.rect(ofRow: $0).minY + top.offset } ?? 0
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            view.enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn else { return nil }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? DetailRowView ?? DetailRowView()
        cell.identifier = column.identifier
        let entry = rows[row]
        cell.update(entry, timestamp: dateFormatter.string(from: entry.time), width: column.width)
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 64 }
        let width = max(100, (tableView.enclosingScrollView?.contentSize.width ?? tableView.bounds.width) - 28)
        if width != heightWidth {
            heights.removeAll(keepingCapacity: true)
            heightWidth = width
        }
        let entry = rows[row]
        if let height = heights[entry.id] { return height }
        let height = (entry.text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: bodyFont]).height
        let result = 43 + max(15, ceil(height))
        heights[entry.id] = result
        return result
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        view.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
    }
}

@MainActor
private final class DetailRowView: NSTableCellView {
    private let primary = NSTextField(wrappingLabelWithString: "")
    private let first = NSTextField(labelWithString: "")
    private let second = NSTextField(labelWithString: "")
    private let footer: NSStackView

    override init(frame: NSRect = .zero) {
        footer = NSStackView()
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = panelColor.cgColor
        layer?.borderColor = lineColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = CornerRadius.row
        layer?.cornerCurve = .continuous
        primary.font = .systemFont(ofSize: 13)
        primary.textColor = textColor
        primary.maximumNumberOfLines = 0
        primary.lineBreakMode = .byWordWrapping
        primary.isSelectable = true
        primary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        first.font = .systemFont(ofSize: 15, weight: .bold)
        second.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        second.textColor = mutedColor
        footer.addArrangedSubview(first)
        footer.addArrangedSubview(second)
        footer.orientation = .horizontal
        footer.spacing = 8
        for view in [primary, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            footer.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            primary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            primary.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            primary.topAnchor.constraint(equalTo: footer.bottomAnchor, constant: 5),
            footer.leadingAnchor.constraint(equalTo: primary.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: primary.trailingAnchor)
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ entry: LogEntry, timestamp: String, width: CGFloat) {
        primary.preferredMaxLayoutWidth = max(100, width - 28)
        primary.stringValue = entry.text
        primary.toolTip = entry.text
        first.stringValue = entry.level.uppercased()
        second.stringValue = timestamp
        first.textColor = switch entry.level {
        case "info": accent
        case "warning": .systemOrange
        case "error": .systemRed
        case "debug": .systemBlue
        default: mutedColor
        }
    }
}

@MainActor
private final class RuleList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = NSTableView()
    private var rules: [RoutingRule] = []
    private var actionable = false
    private var lastRedraw: TimeInterval = -.infinity
    private var wasDark = false
    private let timeFormatter = RelativeDateTimeFormatter()
    var changeEnabled: ((RoutingRule.ID, Bool) -> Void)?

    override init() {
        super.init()
        table.style = .plain
        table.headerView = nil
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 70
        table.intercellSpacing = NSSize(width: 0, height: 8)
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("routing-rule")))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
    }

    func update(_ entries: [RoutingRule], actionable: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let dark = darkColors
        guard rules != entries || self.actionable != actionable || wasDark != dark || now - lastRedraw >= 10 else { return }
        let changed = !rules.elementsEqual(entries, by: { $0.id == $1.id })
        rules = entries
        self.actionable = actionable
        wasDark = dark
        lastRedraw = now
        timeFormatter.locale = AppLanguage.formattingLocale
        table.backgroundColor = background
        if changed {
            table.reloadData()
        } else {
            let visible = table.rows(in: table.visibleRect)
            guard visible.location != NSNotFound else { return }
            for row in visible.location..<min(NSMaxRange(visible), rules.count) {
                if let card = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RuleCard {
                    configure(card, with: rules[row])
                }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("rule-card")
        let card = tableView.makeView(withIdentifier: identifier, owner: self) as? RuleCard ?? RuleCard()
        card.identifier = identifier
        configure(card, with: rules[row])
        return card
    }

    private func configure(_ card: RuleCard, with rule: RoutingRule) {
        let lastHit: String
        if let date = rule.statistics?.lastHit {
            let now = Date()
            let relative = now.timeIntervalSince(date) < 60 ? T("Just Now") : timeFormatter.localizedString(for: date, relativeTo: now)
            lastHit = String.localizedStringWithFormat(T("Last hit %@"), relative)
        } else {
            lastHit = T("Never matched")
        }
        card.update(rule, lastHit: lastHit, actionable: actionable) { [weak self] enabled in
            self?.changeEnabled?(rule.id, enabled)
        }
    }
}

@MainActor
private final class RuleCard: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let type = NSTextField(labelWithString: "")
    private let policy = NSTextField(labelWithString: "")
    private let lastHit = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let rate = NSTextField(labelWithString: "")
    private let toggle = AppSwitch()
    private let statistics = NSStackView()
    private var changeEnabled: ((Bool) -> Void)?

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = CornerRadius.row
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        lastHit.font = .systemFont(ofSize: 11)
        for field in [type, policy, count, rate] {
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        }
        for field in [title, policy, lastHit] {
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        toggle.target = self
        toggle.action = #selector(toggleChanged)
        let tags = NSStackView(views: [chip(type), chip(policy)])
        tags.spacing = 6
        let description = NSStackView(views: [title, tags])
        description.orientation = .vertical
        description.alignment = .leading
        description.spacing = 5
        statistics.orientation = .horizontal
        statistics.alignment = .centerY
        statistics.spacing = 8
        [lastHit, count, chip(rate), toggle].forEach(statistics.addArrangedSubview)
        for view in [description, statistics] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            description.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            description.centerYAnchor.constraint(equalTo: centerYAnchor),
            description.trailingAnchor.constraint(lessThanOrEqualTo: statistics.leadingAnchor, constant: -14),
            statistics.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            statistics.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func chip(_ field: NSTextField) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        view.layer?.borderWidth = 1
        view.addSubview(field)
        field.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            field.topAnchor.constraint(equalTo: view.topAnchor, constant: 3),
            field.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -3)
        ])
        return view
    }

    func update(_ rule: RoutingRule, lastHit: String, actionable: Bool, changeEnabled: @escaping (Bool) -> Void) {
        layer?.backgroundColor = panelColor.cgColor
        layer?.borderColor = lineColor.cgColor
        let data = rule.statistics
        let enabled = data?.enabled ?? true
        title.stringValue = rule.title
        type.stringValue = rule.id.type
        policy.stringValue = rule.id.policy
        for field in [title, type, policy] {
            field.textColor = enabled ? textColor : mutedColor
            field.toolTip = field.stringValue
            field.superview?.layer?.borderColor = lineColor.cgColor
        }
        statistics.isHidden = data == nil
        toggle.isEnabled = actionable && data != nil
        toggle.state = enabled ? .on : .off
        toggle.setAccessibilityLabel(String.localizedStringWithFormat(T("Enable rule %lld: %@"), Int64(rule.id.index) + 1, rule.title))
        self.changeEnabled = changeEnabled
        guard let data else { return }
        self.lastHit.stringValue = lastHit
        self.lastHit.toolTip = data.lastHit?.formatted(.dateTime.year().month().day().hour().minute().second().locale(AppLanguage.formattingLocale))
        self.lastHit.textColor = mutedColor
        let number = IntegerFormatStyle<Int64>.number.locale(AppLanguage.formattingLocale)
        count.stringValue = data.hits.formatted(number) + "/" + data.total.formatted(number)
        count.toolTip = T("Matches / Evaluations")
        count.textColor = enabled ? textColor : mutedColor
        rate.stringValue = data.fraction.formatted(.percent.precision(.fractionLength(1)).locale(AppLanguage.formattingLocale))
        rate.toolTip = T("Match Rate")
        rate.textColor = enabled ? accent : mutedColor
        rate.superview?.layer?.borderColor = NSColor.clear.cgColor
        rate.superview?.layer?.backgroundColor = selectionTint.cgColor
    }

    @objc private func toggleChanged() {
        let enabled = toggle.state == .on
        toggle.state = enabled ? .off : .on
        changeEnabled?(enabled)
    }
}

@MainActor
private final class ConnectionScrollView: NSScrollView {
    var viewportDidLayout: (() -> Void)?

    override func layout() {
        super.layout()
        viewportDidLayout?()
    }
}

@MainActor
private final class ConnectionList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = ConnectionScrollView()
    private let table = NSTableView()
    private static let compactColumnWeights: [CGFloat] = [215, 120, 95, 95]
    private static let actionColumnWidth = ActionButton.iconSize
    private let icons = NSCache<NSString, NSImage>()
    private var rows: [ConnectionEntry] = []
    private var active = true
    private var compact = false
    private var actionable = true
    private let ageFormatter = RelativeDateTimeFormatter()
    var open: ((ConnectionEntry) -> Void)?
    var remove: ((String) -> Void)?

    override init() {
        super.init()
        icons.countLimit = 64
        table.style = .plain
        table.headerView = nil
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openClickedRow)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.viewportDidLayout = { [weak self] in self?.fitColumns() }
        setColumns()
    }

    func update(_ entries: [ConnectionEntry], active: Bool, compact: Bool, actionable: Bool) {
        let changedLayout = self.compact != compact
        let changedRows = !rows.elementsEqual(entries, by: { $0.id == $1.id })
        self.active = active
        self.actionable = actionable
        self.compact = compact
        ageFormatter.locale = AppLanguage.formattingLocale
        rows = entries
        table.backgroundColor = background
        if changedLayout { setColumns() }
        if changedLayout || changedRows {
            table.reloadData()
            fitColumns()
        } else {
            let range = table.rows(in: table.visibleRect)
            guard range.location != NSNotFound else { return }
            for row in range.location..<min(NSMaxRange(range), rows.count) {
                for column in table.tableColumns.indices {
                    if let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) {
                        configure(cell, row: row, column: column)
                    }
                }
            }
        }
    }

    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func setColumns() {
        for column in table.tableColumns { table.removeTableColumn(column) }
        table.rowHeight = compact ? ActionButton.iconSize : 76
        table.intercellSpacing = NSSize(width: compact ? 6 : 0, height: compact ? 1 : 8)
        table.headerView = compact ? NSTableHeaderView() : nil
        let titles = compact ? [T("Destination"), T("Proxy"), T("Uploaded"), T("Downloaded"), ""] : [""]
        for index in titles.indices {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("connection-\(index)"))
            column.title = titles[index]
            column.minWidth = Self.actionColumnWidth
            column.resizingMask = []
            if compact && index == Self.compactColumnWeights.count {
                column.maxWidth = Self.actionColumnWidth
            }
            table.addTableColumn(column)
        }
        fitColumns()
    }

    private func fitColumns() {
        let columns = table.tableColumns
        let width = scroll.contentView.bounds.width - table.intercellSpacing.width * CGFloat(columns.count)
        guard width >= Self.actionColumnWidth * CGFloat(columns.count) else { return }
        if !compact {
            if let column = columns.first, abs(column.width - width) > 0.5 { column.width = width }
            return
        }

        let weights = Self.compactColumnWeights
        let totalWeight = weights.reduce(0, +)
        let extra = width - Self.actionColumnWidth * CGFloat(columns.count)
        for (column, weight) in zip(columns, weights) {
            let fitted = Self.actionColumnWidth + extra * weight / totalWeight
            if abs(column.width - fitted) > 0.5 { column.width = fitted }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier,
              let column = tableView.tableColumns.firstIndex(where: { $0.identifier == id }) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier(compact ? "compact-\(id.rawValue)" : "connection-card")
        let view: NSView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) {
            view = reused
        } else if !compact {
            view = ConnectionCard()
        } else if column == 4 {
            view = ActionButton("") { }
        } else {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
            view = label
        }
        view.identifier = identifier
        configure(view, row: row, column: column)
        return view
    }

    private func configure(_ view: NSView, row: Int, column: Int) {
        let entry = rows[row]
        if let card = view as? ConnectionCard {
            let age = entry.start.map { start in
                let now = Date()
                return abs(start.timeIntervalSince(now)) < 60 ? T("Just Now")
                    : ageFormatter.localizedString(for: start, relativeTo: now)
            } ?? ""
            card.update(entry, image: processIcon(entry.processPath), age: age, active: active, actionable: actionable,
                        open: { [weak self] in self?.open?(entry) },
                        remove: { [weak self] in self?.remove?(entry.id) })
        } else if let field = view as? NSTextField {
            let value = [entry.title, entry.chains.first ?? "—", connectionBytes(entry.uploaded),
                         connectionBytes(entry.downloaded)][column]
            field.stringValue = value
            field.toolTip = value
            field.textColor = textColor
        } else if let button = view as? ActionButton {
            button.handler = { [weak self] in self?.remove?(entry.id) }
            styleConnectionRemoval(button, active: active, actionable: actionable)
        }
    }

    private func processIcon(_ path: String) -> NSImage? {
        guard path.hasPrefix("/") else { return nil }
        let key = path as NSString
        if let found = icons.object(forKey: key) { return found }
        let location = ConnectionEntry.appBundle(path)?.path ?? path
        guard FileManager.default.fileExists(atPath: location) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: location)
        icons.setObject(image, forKey: key)
        return image
    }

    @objc private func openClickedRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        open?(rows[table.clickedRow])
    }
}

@MainActor
private final class ConnectionCard: NSTableCellView {
    private let icon = NSImageView()
    private let destination = ActionButton("") { }
    private let dismiss = ActionButton("") { }
    private let age = NSTextField(labelWithString: "")
    private let transport = NSTextField(labelWithString: "")
    private let proxy = NSTextField(labelWithString: "")
    private let amounts = NSTextField(labelWithString: "")
    private let rates = NSTextField(labelWithString: "")
    private let footer = NSStackView()
    private var previousEntry: ConnectionEntry?
    private var previousDark: Bool?
    private var previousActive: Bool?
    private var previousLocale: Locale?

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = CornerRadius.row
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        destination.style(.bare)
        destination.alignment = .left
        destination.lineBreakMode = .byTruncatingTail
        destination.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        age.font = .systemFont(ofSize: 12)
        age.setContentCompressionResistancePriority(.required, for: .horizontal)
        dismiss.style(.icon)
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 5
        for (index, field) in [transport, proxy, amounts, rates].enumerated() {
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(index == 1 ? .defaultLow : .defaultHigh, for: .horizontal)
            let chip = NSView()
            chip.wantsLayer = true
            chip.layer?.cornerRadius = TextButtonStyle.radius - 3
            chip.layer?.borderWidth = 1
            chip.addSubview(field)
            field.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -6),
                field.topAnchor.constraint(equalTo: chip.topAnchor, constant: 3),
                field.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -3)
            ])
            footer.addArrangedSubview(chip)
        }
        for view in [icon, destination, age, dismiss, footer] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 38),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            destination.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            destination.trailingAnchor.constraint(equalTo: age.leadingAnchor, constant: -8),
            destination.centerYAnchor.constraint(equalTo: dismiss.centerYAnchor),
            age.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor, constant: -8),
            age.centerYAnchor.constraint(equalTo: dismiss.centerYAnchor),
            dismiss.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            dismiss.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            footer.leadingAnchor.constraint(equalTo: destination.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            footer.topAnchor.constraint(equalTo: dismiss.bottomAnchor, constant: 4)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ entry: ConnectionEntry, image: NSImage?, age: String, active: Bool, actionable: Bool,
                open: @escaping () -> Void, remove: @escaping () -> Void) {
        let dark = darkColors
        let locale = AppLanguage.formattingLocale
        let appearanceChanged = previousDark != dark
        let localeChanged = previousLocale != locale

        if appearanceChanged {
            layer?.backgroundColor = panelColor.cgColor
            layer?.borderColor = lineColor.cgColor
            icon.contentTintColor = mutedColor
            self.age.textColor = mutedColor
            for field in [transport, proxy, amounts, rates] {
                if field !== transport { field.textColor = field === rates ? accent : textColor }
                field.superview?.layer?.borderColor = (field === rates ? accent : lineColor).cgColor
            }
        }

        if let image {
            if icon.image !== image { icon.image = image }
        } else if icon.image == nil || previousEntry?.processPath != entry.processPath {
            icon.image = NSImage(systemSymbolName: "network", accessibilityDescription: nil)
        }

        if appearanceChanged || previousEntry?.title != entry.title {
            destination.attributedTitle = NSAttributedString(string: entry.title, attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: textColor
            ])
            destination.describeAction(entry.title)
        }
        destination.handler = open
        if self.age.stringValue != age { self.age.stringValue = age }
        dismiss.handler = remove
        styleConnectionRemoval(dismiss, active: active, actionable: actionable)

        if appearanceChanged || previousActive != active || previousEntry?.transport != entry.transport {
            let tinted = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: active ? accent : mutedColor])
            tinted.append(NSAttributedString(string: entry.transport.isEmpty ? "—" : entry.transport,
                                             attributes: [.foregroundColor: textColor]))
            transport.attributedStringValue = tinted
            transport.toolTip = tinted.string
        }
        if previousEntry == nil || previousEntry?.chains.first != entry.chains.first {
            proxy.stringValue = entry.chains.first ?? "—"
            proxy.toolTip = proxy.stringValue
        }
        if localeChanged || previousEntry?.uploaded != entry.uploaded || previousEntry?.downloaded != entry.downloaded {
            amounts.stringValue = "↑ \(connectionBytes(entry.uploaded))  ↓ \(connectionBytes(entry.downloaded))"
            amounts.toolTip = amounts.stringValue
        }
        if localeChanged || previousEntry?.uploadRate != entry.uploadRate || previousEntry?.downloadRate != entry.downloadRate {
            rates.stringValue = "↑ \(connectionBytes(entry.uploadRate))/s  ↓ \(connectionBytes(entry.downloadRate))/s"
            rates.toolTip = rates.stringValue
        }
        let hidesRates = !active || (entry.uploadRate == 0 && entry.downloadRate == 0)
        if rates.superview?.isHidden != hidesRates { rates.superview?.isHidden = hidesRates }
        previousEntry = entry
        previousDark = dark
        previousActive = active
        previousLocale = locale
    }
}

@MainActor
private func styleConnectionRemoval(_ button: ActionButton, active: Bool, actionable: Bool) {
    let title = T(active ? "Disconnect" : "Remove from History")
    if button.toolTip != title {
        button.style(.icon)
        button.setSymbol(active ? "xmark" : CollectionAction.remove.rawValue)
        button.contentTintColor = active ? .systemOrange : .systemRed
        button.describeAction(title)
    }
    if button.isEnabled != actionable { button.isEnabled = actionable }
}

private func connectionBytes(_ value: Int64) -> String {
    let locale = AppLanguage.formattingLocale
    if value < 1000 { return value.formatted(.number.locale(locale)) + " B" }
    return value.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
}

private enum ConnectionSort: String, CaseIterable {
    case time = "Start Time"
    case uploaded = "Upload Amount"
    case downloaded = "Download Amount"
    case uploadRate = "Upload Speed"
    case downloadRate = "Download Speed"

    func value(_ entry: ConnectionEntry) -> Double {
        switch self {
        case .time: return entry.start?.timeIntervalSince1970 ?? 0
        case .uploaded: return Double(entry.uploaded)
        case .downloaded: return Double(entry.downloaded)
        case .uploadRate: return Double(entry.uploadRate)
        case .downloadRate: return Double(entry.downloadRate)
        }
    }
}

private struct ConnectionRenderState: Equatable {
    let revision: Int
    let query: String
    let sort: ConnectionSort
    let ascending: Bool
    let active: Bool
    let paused: Bool
    let compact: Bool
    let busy: Bool
}

@MainActor
private final class NodeGrid: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Node { let name: String; let details: ProxyNodeDetails }
    let group: String
    let scroll = NSScrollView()
    let empty = NSTextField(labelWithString: T("No matching nodes."))
    private let table = NSTableView()
    private lazy var height = scroll.heightAnchor.constraint(equalToConstant: 0)
    private let members: [Node]
    private var nodes: [Node] = []
    private var selected: String?
    private let select: ((String) -> Void)?
    private let test: ((String) -> Void)?

    init(group: String, nodes: [Node], selected: String?, select: ((String) -> Void)?, test: ((String) -> Void)?) {
        self.group = group
        members = nodes
        self.selected = selected
        self.select = select
        self.test = test
        super.init()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = panelColor
        table.selectionHighlightStyle = .none
        table.rowHeight = 50
        table.intercellSpacing = NSSize(width: 8, height: 6)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for index in 0..<2 {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.width = 200
            column.minWidth = 60
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        height.isActive = true
        empty.font = .systemFont(ofSize: 12)
        empty.textColor = mutedColor
    }

    func filter(_ query: String) {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        nodes = keyword.isEmpty ? members : members.filter { $0.name.localizedStandardContains(keyword) }
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        height.constant = min(400, CGFloat(numberOfRows(in: table)) * rowHeight + 2)
        scroll.isHidden = nodes.isEmpty
        empty.isHidden = !nodes.isEmpty
        table.reloadData()
        scrollTo(.zero)
    }

    func scrollTo(_ origin: NSPoint) {
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func updateSelection(_ node: String?) {
        guard selected != node else { return }
        let previous = selected
        selected = node
        for index in nodes.indices {
            let name = nodes[index].name
            guard name == previous || name == node,
                  let cell = table.view(atColumn: index % 2, row: index / 2, makeIfNecessary: false) as? NodeCell else { continue }
            cell.updateSelection(name == node)
        }
    }

    func reveal(_ name: String) -> Bool {
        guard let index = nodes.firstIndex(where: { $0.name == name }) else { return false }
        table.scrollRowToVisible(index / 2)
        scroll.scrollToVisible(scroll.bounds)
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { (nodes.count + 1) / 2 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let index = row * 2 + (column?.identifier.rawValue == "1" ? 1 : 0)
        guard nodes.indices.contains(index), let identifier = column?.identifier else { return nil }
        let node = nodes[index]
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NodeCell ?? NodeCell()
        cell.identifier = identifier
        cell.configure(node, active: node.name == selected, select: select, test: test)
        return cell
    }
}

@MainActor
private final class NodeCell: NSTableCellView {
    private let surface = CardSurface()
    private var selectNode: (() -> Void)?
    private var testNode: (() -> Void)?
    private lazy var entry = ActionButton("") { [weak self] in self?.selectNode?() }
    private lazy var reading = ActionButton("") { [weak self] in self?.testNode?() }
    private let details = NSTextField(labelWithString: "")

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = TextButtonStyle.radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.borderWidth = 1
        surface.accessoryButton = reading
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        entry.style(.bare)
        entry.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reading.style(.bare)
        reading.alignment = .right
        reading.setContentCompressionResistancePriority(.required, for: .horizontal)
        details.font = .systemFont(ofSize: 11)
        details.textColor = mutedColor
        details.lineBreakMode = .byTruncatingTail
        details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [entry, details, reading] { view.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(view) }
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            entry.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            entry.topAnchor.constraint(equalTo: surface.topAnchor, constant: 2),
            entry.heightAnchor.constraint(equalToConstant: 23),
            entry.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            details.leadingAnchor.constraint(equalTo: entry.leadingAnchor),
            details.centerYAnchor.constraint(equalTo: reading.centerYAnchor),
            details.trailingAnchor.constraint(lessThanOrEqualTo: reading.leadingAnchor, constant: -8),
            reading.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            reading.topAnchor.constraint(equalTo: entry.bottomAnchor),
            reading.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -2)
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(_ node: NodeGrid.Node, active: Bool, select: ((String) -> Void)?, test: ((String) -> Void)?) {
        updateSelection(active)
        entry.title = node.name
        entry.isEnabled = select != nil
        entry.toolTip = node.name
        let protocolName = node.details.protocolName
        details.stringValue = node.details.supportsUDP ? (protocolName.isEmpty ? "UDP" : protocolName + "  ·  UDP") : protocolName

        let label: String
        let color: NSColor
        switch node.details.latency {
        case .untested: (label, color) = (T("Test"), accent)
        case .testing: (label, color) = (T("Testing…"), mutedColor)
        case let .measured(delay): (label, color) = (delay.formatted() + " ms", delay >= 500 ? .systemOrange : accent)
        case .failed: (label, color) = (T("Test Failed"), .systemRed)
        }
        reading.attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: color
        ])
        reading.setAccessibilityLabel(String.localizedStringWithFormat(T("Test %@ latency"), node.name))
        reading.setAccessibilityValue(label)
        reading.toolTip = T("Test Node Latency")
        if case .testing = node.details.latency {
            reading.isEnabled = false
        } else {
            reading.isEnabled = test != nil
        }
        selectNode = select.map { select in { select(node.name) } }
        surface.primaryAction = selectNode
        surface.acceptsClicksOnContent = selectNode != nil
        testNode = test.map { test in { test(node.name) } }
    }

    func updateSelection(_ active: Bool) {
        surface.layer?.backgroundColor = (active ? selectionTint : controlColor).cgColor
        surface.layer?.borderColor = (active ? accent : lineColor).cgColor
        entry.setAccessibilityValue(active)
    }
}

private enum SidebarGroup: CaseIterable {
    case configuration, diagnostics

    var title: String {
        switch self {
        case .configuration: return T("Configuration")
        case .diagnostics: return T("Diagnostics & Usage")
        }
    }

    var symbol: String {
        switch self {
        case .configuration: return "gearshape"
        case .diagnostics: return "network"
        }
    }

    var pages: [Page] {
        switch self {
        case .configuration: return [.resources, .overrides, .dns, .sniff]
        case .diagnostics: return [.logs, .network, .usage, .kernel]
        }
    }
}

@MainActor
private final class SettingsListDisclosure: NSStackView {
    private let toggle: ActionButton
    private let body: NSView
    private let countLabel = NSTextField(labelWithString: "")
    var willExpand: (() -> Void)?
    var willCollapse: (() -> Void)?

    var isExpanded: Bool {
        get { !body.isHidden }
        set {
            guard newValue != isExpanded else { return }
            if newValue { willExpand?() }
            else { willCollapse?() }
            body.isHidden = !newValue
            updateIndicator()
            (enclosingScrollView as? ListScrollView)?.alignDocument()
        }
    }

    init(_ title: String, body: NSView) {
        self.body = body
        toggle = ActionButton(title) {}
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6

        toggle.style(.bare)
        toggle.imagePosition = .imageLeading
        toggle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.setAccessibilityLabel(title)
        toggle.handler = { [weak self] in self?.isExpanded.toggle() }
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setAccessibilityElement(false)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [toggle, spacer, countLabel])
        header.alignment = .centerY
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        for view in [header, body] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        body.isHidden = true
        updateIndicator()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        toggle.contentTintColor = textColor
    }

    func updateCount(_ count: Int) {
        let value = count == 0 ? T("No entries") : String(
            format: T("Entries: %@"), count.formatted(.number.locale(AppLanguage.formattingLocale))
        )
        countLabel.stringValue = value
        toggle.setAccessibilityValue(value)
    }

    func focusHeader() {
        window?.makeFirstResponder(toggle)
    }

    private func updateIndicator() {
        let image = NSImage(systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
                            accessibilityDescription: nil)
        toggle.image = image?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        toggle.setAccessibilityExpanded(isExpanded)
    }
}

@MainActor
private final class InlineEntryList: NSStackView, NSTextFieldDelegate {
    private let title: String
    private let placeholders: [String]
    private let secureColumn: Int?
    private var initialValues: [[String]]?
    private let entries = NSStackView()
    private var fields: [[NSTextField]] = []
    private weak var disclosure: SettingsListDisclosure?
    private weak var form: InlineSettingsForm?

    init(_ title: String, values: [[String]], placeholders: [String], secureColumn: Int? = nil,
         defaults: [String] = []) {
        self.title = title
        self.placeholders = placeholders
        self.secureColumn = secureColumn
        initialValues = values
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        entries.orientation = .vertical
        entries.alignment = .leading
        entries.spacing = 5
        let add = ActionButton(.add, description: T("Add Entry")) { [weak self] in
            guard let self else { return }
            let row = self.append([])
            self.updateScrollRange()
            self.window?.makeFirstResponder(row.first)
            if let field = row.first { field.scrollToVisible(field.bounds) }
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [spacer, add])
        if !defaults.isEmpty {
            actions.insertArrangedSubview(ActionButton(.addDefaults, description: T("Add Default Bypass")) { [weak self] in
                self?.appendMissing(defaults)
            }, at: 1)
        }
        let body = NSStackView(views: [entries, actions])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        for view in body.arrangedSubviews { view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
        let disclosure = SettingsListDisclosure(title, body: body)
        self.disclosure = disclosure
        disclosure.willExpand = { [weak self] in self?.loadRows() }
        disclosure.willCollapse = { [weak self] in
            guard let self, fields.joined().contains(where: { $0.currentEditor() != nil }) else { return }
            self.disclosure?.focusHeader()
        }
        addArrangedSubview(disclosure)
        disclosure.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        updateCount()
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    func bind(to form: InlineSettingsForm) { self.form = form }

    func values() -> [[String]] {
        let rows = initialValues ?? fields.map { $0.map(\.stringValue) }
        return rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
            .filter { $0.contains { !$0.isEmpty } }
    }

    func strings() -> [String] { values().compactMap(\.first) }

    private func appendMissing(_ defaults: [String]) {
        let present = Set(strings())
        for value in defaults where !present.contains(value) { _ = append([value]) }
        updateCount()
        updateScrollRange()
        form?.schedule()
    }

    private func loadRows() {
        guard let initialValues else { return }
        self.initialValues = nil
        initialValues.forEach { _ = append($0) }
    }

    private func updateCount() {
        disclosure?.updateCount(values().count)
    }

    func controlTextDidChange(_ notification: Notification) {
        updateCount()
        form?.controlTextDidChange(notification)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        updateCount()
        form?.controlTextDidEndEditing(notification)
    }

    private func append(_ values: [String]) -> [NSTextField] {
        let controls = placeholders.enumerated().map { index, placeholder -> NSTextField in
            let field = index == secureColumn ? NSSecureTextField() : NSTextField()
            field.stringValue = values.indices.contains(index) ? values[index] : ""
            field.bezelStyle = .roundedBezel
            field.controlSize = .large
            field.cell?.isScrollable = true
            field.placeholderString = placeholder
            field.delegate = self
            field.setAccessibilityLabel(placeholders.count == 1 ? title : placeholder)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 75).isActive = true
            return field
        }
        let line = NSStackView(views: controls)
        line.spacing = 5
        let remove = ActionButton(.remove, description: T("Remove Entry")) { [weak self, weak line] in
            guard let self, let line, let index = self.entries.arrangedSubviews.firstIndex(of: line) else { return }
            self.fields.remove(at: index)
            self.entries.removeArrangedSubview(line)
            line.removeFromSuperview()
            self.updateCount()
            self.updateScrollRange()
            self.form?.schedule()
        }
        line.addArrangedSubview(remove)
        entries.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: entries.widthAnchor).isActive = true
        fields.append(controls)
        return controls
    }

    private func updateScrollRange() {
        (enclosingScrollView as? ListScrollView)?.alignDocument()
    }
}

@MainActor
private final class InlineSettingsForm: NSObject, NSTextFieldDelegate {
    private struct Option {
        let read: () -> Int
        let restore: (Int) -> Void
    }

    private weak var model: AppModel?
    private let feedback: NSTextField
    private let apply: () async throws -> Void
    private var edited = Set<ObjectIdentifier>()
    private var pending = false
    private var task: Task<Void, Never>?
    private var options: [Option] = []
    private var appliedOptions: [Int] = []

    init(model: AppModel, feedback: NSTextField, apply: @escaping () async throws -> Void) {
        self.model = model
        self.feedback = feedback
        self.apply = apply
    }

    func bind(_ view: NSView) {
        if let list = view as? InlineEntryList {
            list.bind(to: self)
            return
        } else if let field = view as? NSTextField, field.isEditable {
            field.delegate = self
        } else if let toggle = view as? NSSwitch {
            bind(toggle, option: Option(read: { toggle.state.rawValue }, restore: { toggle.state = NSControl.StateValue($0) }))
        } else if let segments = view as? NSSegmentedControl {
            bind(segments, option: Option(read: { segments.selectedSegment }, restore: { segments.selectedSegment = $0; segments.needsDisplay = true }))
        } else if let menu = view as? NSPopUpButton {
            bind(menu, option: Option(read: { menu.indexOfSelectedItem }, restore: { menu.selectItem(at: $0) }))
        }
        ((view as? NSStackView)?.arrangedSubviews ?? view.subviews).forEach(bind)
    }

    private func bind(_ control: NSControl, option: Option) {
        control.target = self
        control.action = #selector(controlChanged)
        options.append(option)
        appliedOptions.append(option.read())
    }

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField { edited.insert(ObjectIdentifier(field)) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              edited.remove(ObjectIdentifier(field)) != nil else { return }
        schedule()
    }

    @objc private func controlChanged() { schedule() }

    func schedule() {
        pending = true
        guard task == nil else { return }
        task = Task { [self] in
            defer { task = nil }
            try? await Task.sleep(for: .milliseconds(160))
            while pending, let model {
                if model.busy {
                    try? await Task.sleep(for: .milliseconds(150))
                    continue
                }
                pending = false
                feedback.isHidden = true
                let submitted = options.map { $0.read() }
                do {
                    try await apply()
                    appliedOptions = submitted
                }
                catch {
                    if !pending {
                        for (option, previous) in zip(options, appliedOptions) where option.read() != previous {
                            option.restore(previous)
                        }
                    }
                    feedback.stringValue = error.localizedDescription
                    feedback.textColor = .systemRed
                    feedback.isHidden = false
                }
            }
        }
    }
}

@MainActor
final class MainWindow: NSWindowController, NSSearchFieldDelegate, NSWindowDelegate {
    struct State {
        var page: Page = .proxies
        var initialPage: Page {
            get { page }
            set { page = newValue }
        }
        fileprivate var frame: NSRect?
        fileprivate var miniFrame: NSRect?
        fileprivate var miniMode: Bool?
        fileprivate var filters: [Page: String] = [:]
        fileprivate var scrollPositions: [Page: NSPoint] = [:]
        fileprivate var sidebarGroups = Set<SidebarGroup>()
        fileprivate var logLevel = LogLevelFilter.info
    }

    let model: AppModel
    var languageChanged: (() -> Void)?
    var didClose: ((State) -> Void)?
    private var page: Page = .proxies
    private let sidebar = NSStackView()
    private let content = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private weak var settingsButton: ActionButton?
    private weak var brandLabel: NSTextField?
    private weak var sidebarColumn: NSView?
    private weak var sidebarDivider: NSView?
    private weak var exitMiniButton: ActionButton?
    private weak var detailColumn: NSView?
    private var detailTrailing: NSLayoutConstraint?
    private var compactDetailWidth: NSLayoutConstraint?
    private weak var sidebarHeaderDivider: NSView?
    private weak var titlebarHeight: NSLayoutConstraint?
    private weak var headerDivider: NSView?
    private weak var languageMenu: NSPopUpButton?
    private weak var backgroundMenu: NSPopUpButton?
    private var displayedLoginItemStatus: SMAppService.Status?
    private var wasDark = false
    private let headerActions = NSStackView()
    private let secondaryToolbar = NSStackView()
    private var toolbarPage: Page?
    private var urlDrafts: [Page: String] = [:]
    private var urlField: NSTextField?
    private var urlImportButton: ActionButton?
    private var addFileButton: ActionButton?
    private var refreshSubscriptionsButton: ActionButton?
    private var gridColumns = 0
    private var trafficRates = (upload: "", download: "")
    private weak var connectionTrafficBackground: SidebarWaveBackground?
    private var sidebarUploadText: String { "↑ \(trafficRates.upload)" }
    private var sidebarDownloadText: String { "↓ \(trafficRates.download)" }
    private var sidebarTrafficText: String { "\(sidebarUploadText)   \(sidebarDownloadText)" }
    private var memoryText = "—"
    private let contentScroll = ListScrollView()
    private let sidebarScroll = ListScrollView()
    private static let fullWindowMinimum = NSSize(width: 770, height: 570)
    private static let sidebarWidth: CGFloat = 220
    private static let miniModePreference = "miniWindowMode"
    private static let sidebarInset: CGFloat = 8
    private static let sidebarProfileInset: CGFloat = 3
    private static let preferredTitlebarHeight: CGFloat = 48
    private var fullFrame: NSRect?
    private var fullMaxSize: NSSize?
    private var miniFrame: NSRect?
    private var enterMiniAfterFullScreen = false
    private(set) var miniMode = false
    private var sidebarButtons: [Page: ActionButton] = [:]
    private var sidebarCards: [Page: CardSurface] = [:]
    private weak var sidebarUploadRate: NSTextField?
    private weak var sidebarDownloadRate: NSTextField?
    private var sidebarRefreshTime: (field: NSTextField, date: Date)?
    private var profileRefreshTimes: [(field: NSTextField, date: Date)] = []
    private var displayedRefreshMinute: Int?
    private var sidebarGroupButtons: [SidebarGroup: SidebarButton] = [:]
    private var expandedSidebarGroups = Set<SidebarGroup>()
    private var scrollPositions: [Page: NSPoint] = [:]
    private var pageFilters: [Page: String] = [:]
    private var filter: String {
        get { pageFilters[page] ?? "" }
        set { pageFilters[page] = newValue.isEmpty ? nil : newValue }
    }
    private var logLevel: LogLevelFilter
    private let proxyModes = ["rule", "global", "direct"]
    private lazy var proxyModeControl: ProxyModeControl = {
        let control = ProxyModeControl(labels: [T("Rule"), T("Global"), T("Direct")], trackingMode: .selectOne,
                                       target: self, action: #selector(changeProxyMode(_:)))
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.controlSize = .small
        control.sidebarStyle = true
        return control
    }()
    private var pausedLogs: [LogEntry]?
    private var logRefresh: Task<Void, Never>?
    private var emptyTableLabel: NSTextField?
    private var ipProvider = IPInfoProvider(rawValue: UserDefaults.standard.string(forKey: "networkIPProvider") ?? "") ?? .ipSB
    private var publicIP: PublicIPInfo?
    private var ipIsHidden = true
    private var ipLoading = false
    private var ipFailure: String?
    private var ipRequest = 0
    private let topologyGraph = TopologyGraph()
    private weak var topologySummary: NSTextField?
    private weak var topologyEmpty: NSTextField?
    private var topologyPaused = false
    private var topologyRevision = -1
    private var latencyTargets: [NetworkLatencyTarget] = UserDefaults.standard.data(forKey: "latencyTargets")
        .flatMap { try? JSONDecoder().decode([NetworkLatencyTarget].self, from: $0) } ?? []
    private var networkLatencies: [URL: Int] = [:]
    private var latencyLoading = false
    private var latencyMeasured = false
    private var usageRange: UsageRange = .day
    private var usageDimension: UsageDimension = .device
    private var usageSelection: String?
    private var usageRanking: UsageRankingList?
    private weak var usageEmpty: NSTextField?
    private weak var usageTrendTitle: NSTextField?
    private weak var usageResetSelection: ActionButton?
    private var usageChart: UsageChart?
    private var usageFigures: [NSTextField] = []
    private var usageStartLabel: NSTextField?
    private var usageRevision = -1
    private var usageSlot = -1
    private var groupName: String?
    private var groupCollapsed = true
    private var nodeGrid: NodeGrid?
    private weak var proxyRefreshButton: ActionButton?
    private weak var currentProxyLabel: NSTextField?
    private var proxyGroupSummaries: [String: NSTextField] = [:]
    private var locateProxyButtons: [String: ActionButton] = [:]
    private var nodeSearchVisible = false
    private var nodeQuery = ""
    private weak var nodeSearchField: NSSearchField?
    private var logTable: LogTable?
    private var ruleList: RuleList?
    private var dialogOpen = false
    private var displayedPage: Page?
    private var inlineSettingsView: NSStackView?
    private var inlineSettingsForm: InlineSettingsForm?
    private weak var geoDataUpdateButton: ActionButton?
    private weak var geoDataAutoSwitch: NSSwitch?
    private weak var geoDataIntervalRow: NSView?
    private let connectionPane = NSView()
    private let connectionList = ConnectionList()
    private let connectionEmptyLabel = NSTextField(labelWithString: "")
    private var connectionTotalsLabel: NSTextField?
    private var connectionTabs: NSSegmentedControl?
    private var connectionPauseButton: ActionButton?
    private var connectionViewButton: ActionButton?
    private var connectionDirectionButton: ActionButton?
    private var connectionBulkButton: ActionButton?
    private var activeConnectionTab = true
    private var compactConnections = false
    private var connectionSort = ConnectionSort.time
    private var connectionAscending = false
    private var pausedConnections: ConnectionActivity?
    private var connectionRenderState: ConnectionRenderState?
    private var displayedConnections: [ConnectionEntry] = []
    private var memoryInPage: NSTextField?

    init(model: AppModel, state: State = State()) {
        self.model = model
        page = state.page
        pageFilters = state.filters
        scrollPositions = state.scrollPositions
        expandedSidebarGroups = state.sidebarGroups
        logLevel = state.logLevel
        fullFrame = state.frame
        NSApp.appearance = BackgroundAppearance.preference.appearance
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1190, height: 770),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = appDisplayName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = Self.fullWindowMinimum
        window.tabbingMode = .disallowed
        wasDark = darkColors
        if let frame = state.frame { window.setFrame(frame, display: false) }
        else { window.center() }
        build()
        window.delegate = self
        redraw()
        if state.miniMode ?? UserDefaults.standard.bool(forKey: Self.miniModePreference) {
            miniFrame = state.miniFrame
            setMiniMode(true, remember: false)
        } else {
            model.show(page)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let root = AppearanceTrackingView()
        window?.contentView = root
        root.layoutCompleted = { [weak self] in self?.alignWindowButtons() }
        root.appearanceChanged = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.refreshAppearance() }
        }
        root.wantsLayer = true
        root.layer?.backgroundColor = background.cgColor
        let sidebarRule = divider()
        sidebarHeaderDivider = sidebarRule
        let sidebarHeader = sidebarHeader()
        let left = stack([sidebarHeader, sidebarRule, sidebarScroll], spacing: 0)
        left.widthAnchor.constraint(equalToConstant: Self.sidebarWidth).isActive = true
        left.wantsLayer = true
        left.layer?.backgroundColor = sidebarColor.cgColor
        sidebarColumn = left
        let boundary = NSView()
        boundary.wantsLayer = true
        boundary.layer?.backgroundColor = lineColor.cgColor
        sidebarDivider = boundary
        headerActions.spacing = 4
        let titlebarSpace = FullScreenTitlebarSpace()
        titlebarSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let enterMini = ActionButton(T("Mini Mode")) { [weak self] in self?.setMiniMode(true) }
        enterMini.toolTip = T("Enter Mini Mode")
        enterMini.setAccessibilityLabel(T("Enter Mini Mode"))
        let rightHeader = row([heading, titlebarSpace, enterMini, headerActions])
        titlebarSpace.heightAnchor.constraint(equalTo: rightHeader.heightAnchor).isActive = true
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.textColor = textColor
        status.textColor = accent
        status.maximumNumberOfLines = 3
        let header = horizontalInset(rightHeader, leading: 8, trailing: 8)
        let height = header.heightAnchor.constraint(equalToConstant: Self.preferredTitlebarHeight)
        height.isActive = true
        titlebarHeight = height
        secondaryToolbar.orientation = .vertical
        secondaryToolbar.alignment = .leading
        secondaryToolbar.spacing = 0
        secondaryToolbar.isHidden = true
        let rule = divider()
        headerDivider = rule
        let right = stack([header, rule, secondaryToolbar, padded(status, 8), contentScroll, connectionPane], spacing: 0)
        detailColumn = right
        configureConnectionPane()
        for column in [left, boundary, right] {
            root.addSubview(column)
            column.translatesAutoresizingMaskIntoConstraints = false
            column.topAnchor.constraint(equalTo: root.topAnchor).isActive = true
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor).isActive = true
        }
        left.leadingAnchor.constraint(equalTo: root.leadingAnchor).isActive = true
        boundary.leadingAnchor.constraint(equalTo: left.trailingAnchor).isActive = true
        boundary.widthAnchor.constraint(equalToConstant: 1).isActive = true
        right.leadingAnchor.constraint(equalTo: boundary.trailingAnchor).isActive = true
        let trailing = right.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        trailing.isActive = true
        detailTrailing = trailing
        compactDetailWidth = right.widthAnchor.constraint(equalToConstant: Self.fullWindowMinimum.width - Self.sidebarWidth - 1)
        sidebarHeader.heightAnchor.constraint(equalTo: header.heightAnchor).isActive = true
        configureScroll(sidebarScroll, list: sidebar, inset: Self.sidebarInset)
        sidebar.spacing = 0
        configureScroll(contentScroll, list: content, inset: 8)
        let titlebarClearance = rightHeader.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        titlebarClearance.isActive = true
    }

    private func sidebarHeader() -> NSView {
        let name = label(appDisplayName, size: 14, weight: .bold)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        brandLabel = name
        let gear = sidebarIcon("gearshape", Page.settings.title) { [weak self] in self?.openSettings() }
        settingsButton = gear
        let exitMini = sidebarIcon("arrow.up.left.and.arrow.down.right", T("Exit Mini Mode")) { [weak self] in
            self?.setMiniMode(false)
        }
        exitMini.isHidden = true
        exitMiniButton = exitMini
        let titlebarSpace = NSView()
        titlebarSpace.widthAnchor.constraint(equalToConstant: 62).isActive = true
        let image = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        image?.isTemplate = false
        let logo = NSImageView(image: image ?? NSImage())
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityElement(false)
        logo.widthAnchor.constraint(equalToConstant: 23).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 23).isActive = true
        let flexibleSpace = spacer()
        let header = row([titlebarSpace, logo, name, flexibleSpace, gear, exitMini], spacing: 4)
        header.setCustomSpacing(0, after: flexibleSpace)
        return horizontalInset(header, leading: 8, trailing: 8)
    }

    private func alignWindowButtons() {
        guard let window, let content = window.contentView, let titlebarHeight else { return }
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton), let container = close.superview,
              container.bounds.height >= close.frame.height else {
            if titlebarHeight.constant != Self.preferredTitlebarHeight { titlebarHeight.constant = Self.preferredTitlebarHeight }
            return
        }

        let top = content.convert(NSPoint(x: 0, y: content.bounds.maxY), to: nil).y
        let safeCenters = container.convert(container.bounds.insetBy(dx: 0, dy: close.frame.height / 2), to: nil)
        let center = min(max(top - Self.preferredTitlebarHeight / 2, safeCenters.minY), safeCenters.maxY)
        let height = 2 * (top - center)
        guard height >= ActionButton.iconSize else { return }
        if abs(titlebarHeight.constant - height) > 0.5 { titlebarHeight.constant = height }

        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
            let centerInParent = parent.convert(NSPoint(x: 0, y: center), from: nil)
            let y = centerInParent.y - button.frame.height / 2
            if abs(button.frame.minY - y) > 0.5 { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
        }
    }

    private func refreshAppearance() {
        guard darkColors != wasDark else { return }
        wasDark = darkColors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window?.contentView?.layer?.backgroundColor = background.cgColor
        sidebarColumn?.layer?.backgroundColor = sidebarColor.cgColor
        sidebarDivider?.layer?.backgroundColor = lineColor.cgColor
        sidebarHeaderDivider?.layer?.backgroundColor = lineColor.cgColor
        headerDivider?.layer?.backgroundColor = lineColor.cgColor
        heading.textColor = textColor
        brandLabel?.textColor = textColor
        for case let section as CardSurface in inlineSettingsView?.arrangedSubviews ?? [] {
            section.layer?.backgroundColor = panelColor.cgColor
            section.layer?.borderColor = lineColor.cgColor
        }
        updateSidebarSelection(for: .settings)
        toolbarPage = nil
        logTable = nil
        redraw()
        CATransaction.commit()
    }

    private func configureScroll(_ scroll: ListScrollView, list: NSStackView, inset: CGFloat) {
        let area = FlippedDocumentView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.list = list
        scroll.inset = inset
        scroll.documentView = area
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        area.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: inset),
            list.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -inset),
            list.topAnchor.constraint(equalTo: area.topAnchor, constant: inset)
        ])
    }

    private func pin(_ view: NSView, _ parent: NSView, inset: CGFloat) {
        parent.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            view.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
        ])
    }

    func onModelUpdate(_ change: AppModel.Update) {
        switch change {
        case .state:
            redraw()
        case .proxySelection:
            if page == .proxies {
                updateOperationStatus()
                updateProxySelection()
            } else {
                redraw(rebuildSidebar: false)
            }
        case .proxies:
            if page == .proxies { renderPage() }
        case .traffic:
            updateSubscriptionRefreshTimes()
            updateTrafficDisplay()
            if page == .usage { updateUsage() }
        case .memory:
            if page == .kernel { updateMemoryDisplay() }
        case .logs:
            guard page == .logs, pausedLogs == nil, logRefresh == nil else { return }
            logRefresh = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                self.logRefresh = nil
                if self.pausedLogs == nil { self.updateTable() }
            }
        case .rules:
            if page == .rules { updateTable() }
        case .connections:
            updateVisibleConnectionViews()
        }
    }

    private func updateVisibleConnectionViews() {
        guard window?.occlusionState.contains(.visible) == true else { return }
        switch page {
        case .connections: updateConnectionPage()
        case .network: updateNetworkTopology()
        case .usage: updateUsage()
        default: break
        }
    }

    private func updateTrafficDisplay() {
        let up = model.up > 0 ? formattedBytes(model.up) + "/s" : "0 B/s"
        let down = model.down > 0 ? formattedBytes(model.down) + "/s" : "0 B/s"
        if trafficRates != (up, down) {
            trafficRates = (up, down)
            sidebarUploadRate?.stringValue = up
            sidebarDownloadRate?.stringValue = down
            sidebarCards[.connections]?.toolTip = sidebarTrafficText
            sidebarButtons[.connections]?.setAccessibilityHelp(sidebarTrafficText)
        }
        updateConnectionTrafficBackground()
    }

    private func updateMemoryDisplay() {
        memoryText = model.memory > 0 && model.running ? formattedBytes(model.memory, as: .memory) : "—"
        if let field = memoryInPage, field.stringValue != memoryText { field.stringValue = memoryText }
    }

    private func redraw(rebuildSidebar: Bool = true) {
        updateSubscriptionRefreshTimes()
        updateTrafficDisplay()
        if miniMode {
            if rebuildSidebar { renderSidebar() }
            return
        }
        if page == .kernel { updateMemoryDisplay() }
        heading.stringValue = page.title
        updateOperationStatus()
        let updatingGeoData = if case .updating = model.geoDataUpdate { true } else { false }
        geoDataUpdateButton?.toolTip = T(updatingGeoData ? "Updating Resource…" : "Update GeoData Now")
        geoDataUpdateButton?.isEnabled = model.running && !model.busy
        geoDataIntervalRow?.isHidden = geoDataAutoSwitch?.state != .on
        updateSecondaryToolbar()
        if rebuildSidebar { renderSidebar() }
        renderPage()
    }

    private func updateOperationStatus() {
        let message = model.statusMessage
        status.stringValue = message
        status.textColor = model.statusIsError ? .systemRed : accent
        status.superview?.isHidden = message.isEmpty
    }

    private func renderSidebar() {
        let leftOffset = sidebarScroll.contentView.bounds.origin
        let responder = window?.firstResponder
        let focusedPage = sidebarButtons.first { $0.value === responder }?.key
        let focusedGroup = sidebarGroupButtons.first { $0.value === responder }?.key
        sidebarButtons.removeAll()
        sidebarGroupButtons.removeAll()
        sidebarCards.removeAll()
        sidebarRefreshTime = nil
        let modes = proxyModeControl
        clear(sidebar, keeping: modes)
        if modes.superview == nil {
            sidebar.addArrangedSubview(modes)
            modes.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        }
        sidebar.setCustomSpacing(4, after: modes)
        let labels = [T("Rule"), T("Global"), T("Direct")]
        modes.selectedSegment = proxyModes.firstIndex(of: model.settings.mode) ?? 0
        modes.setAccessibilityLabel(T("Proxy Mode"))
        for (index, label) in labels.enumerated() {
            modes.setLabel(label, forSegment: index)
            modes.setEnabled(model.canChangeProxyMode, forSegment: index)
        }
        modes.needsDisplay = true

        sidebar.addArrangedSubview(sidebarRow(.system, enabled: model.proxyEnabled))
        let tun = sidebarRow(.tun, enabled: model.tun)
        sidebar.addArrangedSubview(tun)
        sidebar.setCustomSpacing(5, after: tun)
        let proxyRule = divider()
        sidebar.addArrangedSubview(proxyRule)
        sidebar.setCustomSpacing(4, after: proxyRule)

        let profile = sidebarProfile()
        sidebar.addArrangedSubview(profile)
        sidebar.setCustomSpacing(8, after: profile)
        let connections = sidebarConnectionCard()
        sidebar.addArrangedSubview(connections)
        connections.heightAnchor.constraint(equalTo: profile.heightAnchor).isActive = true
        sidebar.setCustomSpacing(8, after: connections)

        if !miniMode {
            sidebar.addArrangedSubview(sidebarRow(.proxies, metadata: groupNames.count.formatted()))
            let rules = sidebarRow(.rules, metadata: model.ruleCount.formatted())
            sidebar.addArrangedSubview(rules)
            sidebar.setCustomSpacing(7, after: rules)

            let utilityRule = divider()
            sidebar.addArrangedSubview(utilityRule)
            sidebar.setCustomSpacing(5, after: utilityRule)
            for group in SidebarGroup.allCases { sidebar.addArrangedSubview(sidebarDisclosure(group)) }
        }

        fillWidth(sidebar, excluding: modes)
        sidebarScroll.needsLayout = true
        sidebarScroll.alignDocument()
        let clip = sidebarScroll.contentView
        var bounds = clip.bounds
        bounds.origin = leftOffset
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        sidebarScroll.reflectScrolledClipView(clip)
        if let focusedPage, let button = sidebarButtons[focusedPage] { window?.makeFirstResponder(button) }
        if let focusedGroup, let button = sidebarGroupButtons[focusedGroup] { window?.makeFirstResponder(button) }
        if miniMode { fitMiniWindow() }
    }

    private func horizontalInset(_ view: NSView, leading: CGFloat, trailing: CGFloat = 0) -> NSView {
        let wrapper = NSView()
        wrapper.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: leading),
            view.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -trailing),
            view.topAnchor.constraint(equalTo: wrapper.topAnchor),
            view.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        return wrapper
    }

    private func sidebarDisclosure(_ group: SidebarGroup) -> NSView {
        let expanded = expandedSidebarGroups.contains(group)
        let button = SidebarButton(group.title, glyph: symbolImage(group.symbol, size: 16), detail: nil,
                                   metadata: nil, suffix: symbolImage(expanded ? "chevron.down" : "chevron.right", size: 10)) { [weak self] in
            guard let self else { return }
            if expanded { self.expandedSidebarGroups.remove(group) }
            else { self.expandedSidebarGroups.insert(group) }
            self.renderSidebar()
        }
        button.setAccessibilityExpanded(expanded)
        button.selected = !expanded && group.pages.contains(page)
        sidebarGroupButtons[group] = button
        guard expanded else { return button }
        let children = group.pages.map { page -> NSView in
            switch page {
            case .dns: return sidebarRow(page, enabled: model.settings.dns)
            case .sniff: return sidebarRow(page, enabled: model.settings.sniff)
            case .usage: return sidebarRow(page, enabled: model.usage.recording)
            case .kernel:
                let restart = sidebarIcon("arrow.clockwise", T("Restart Core")) { [weak self] in self?.restart() }
                restart.isEnabled = !model.busy
                return sidebarRow(page, metadata: model.version.isEmpty ? nil : model.version, trailing: restart)
            default: return sidebarRow(page)
            }
        }
        let edge = NSView()
        edge.wantsLayer = true
        edge.layer?.backgroundColor = lineColor.cgColor
        edge.widthAnchor.constraint(equalToConstant: 1).isActive = true
        let tree = row([edge, stack(children, spacing: 0)], spacing: 0)
        tree.alignment = .height
        return stack([button, horizontalInset(tree, leading: 16)], spacing: 0)
    }

    @objc private func changeProxyMode(_ sender: NSSegmentedControl) {
        let index = sender.selectedSegment
        sender.selectedSegment = proxyModes.firstIndex(of: model.settings.mode) ?? 0
        sender.needsDisplay = true
        guard proxyModes.indices.contains(index) else { return }
        model.selectProxyMode(proxyModes[index])
    }

    private func navigate(_ next: Page) {
        if miniMode { setMiniMode(false, remember: false) }
        guard page != next else { return }
        if inlineSettingsForm != nil { window?.makeFirstResponder(nil) }
        let previous = page
        scrollPositions[previous] = contentScroll.contentView.bounds.origin
        page = next
        logRefresh?.cancel()
        logRefresh = nil
        pausedLogs = nil
        if previous == .connections {
            pausedConnections = nil
            displayedConnections.removeAll()
            connectionList.update([], active: true, compact: compactConnections, actionable: false)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for target in [previous, next] { updateSidebarSelection(for: target) }
        redraw(rebuildSidebar: false)
        CATransaction.commit()
        model.show(next)
    }

    func openSettings() {
        showWindow(nil)
        guard window?.attachedSheet == nil else { return }
        navigate(.settings)
    }

    func setMiniMode(_ enabled: Bool, remember: Bool = true) {
        guard let window, window.attachedSheet == nil, enabled != miniMode else { return }
        if enabled, window.styleMask.contains(.fullScreen) {
            enterMiniAfterFullScreen = true
            window.toggleFullScreen(nil)
            return
        }
        window.makeFirstResponder(nil)
        if enabled {
            fullFrame = window.frame
            fullMaxSize = window.maxSize
        } else {
            miniFrame = window.frame
        }
        miniMode = enabled
        if remember { UserDefaults.standard.set(enabled, forKey: Self.miniModePreference) }
        settingsButton?.isHidden = enabled
        exitMiniButton?.isHidden = !enabled
        detailColumn?.isHidden = enabled
        sidebarDivider?.isHidden = enabled
        if enabled {
            sidebarScroll.hasVerticalScroller = false
            sidebarScroll.scrollerStyle = .overlay
            detailTrailing?.isActive = false
            compactDetailWidth?.isActive = true
            window.collectionBehavior.insert(.fullScreenNone)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            model.rulePageVisible = false
            model.show(nil, mini: true)
        } else {
            sidebarScroll.scrollerStyle = NSScroller.preferredScrollerStyle
            sidebarScroll.hasVerticalScroller = true
            if let fullMaxSize { window.maxSize = fullMaxSize }
            window.minSize = Self.fullWindowMinimum
            if let fullFrame { window.setFrame(fullFrame, display: true) }
            compactDetailWidth?.isActive = false
            detailTrailing?.isActive = true
            window.collectionBehavior.remove(.fullScreenNone)
            window.standardWindowButton(.zoomButton)?.isEnabled = true
            model.rulePageVisible = true
            model.show(page)
        }
        redraw()
    }

    private func fitMiniWindow() {
        guard let window else { return }
        let anchor = miniFrame ?? window.frame
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame
        let height = ceil(sidebar.fittingSize.height + 2 * Self.sidebarInset + (titlebarHeight?.constant ?? Self.preferredTitlebarHeight) + 1)
        let size = NSSize(width: Self.sidebarWidth, height: min(height, screen?.height ?? height))
        // A legacy scroller takes width from the trailing edge of the compact sidebar.
        sidebarScroll.hasVerticalScroller = size.height < height
        let x = screen.map { min(max(anchor.minX, $0.minX), $0.maxX - size.width) } ?? anchor.minX
        let top = screen.map { min(max(anchor.maxY, $0.minY + size.height), $0.maxY) } ?? anchor.maxY
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        miniFrame = nil
        guard window.frame != frame else { return }
        window.minSize = .zero
        window.maxSize = size
        window.minSize = size
        window.setFrame(frame, display: true)
    }

    private func updateSidebarSelection(for target: Page) {
        let selected = target == page
        if target == .settings {
            settingsButton?.contentTintColor = selected ? accent : textColor
            settingsButton?.setAccessibilityValue(selected)
            return
        }
        (sidebarButtons[target] as? SidebarButton)?.selected = selected
        sidebarButtons[target]?.setAccessibilityValue(selected)
        if let surface = sidebarCards[target] {
            let highlight = target == .profiles ? sidebarSelection : selectionTint
            surface.layer?.backgroundColor = (selected ? highlight : panelColor).cgColor
            surface.layer?.borderWidth = selected ? 0 : 1
        }
        for (group, button) in sidebarGroupButtons {
            button.selected = !expandedSidebarGroups.contains(group) && group.pages.contains(page)
        }
    }

    func run(_ action: @escaping @MainActor (AppModel) async throws -> Void) {
        model.perform(T("Working…")) { [weak self, model] in
            do { try await action(model) }
            catch {
                if self?.miniMode == true { self?.setMiniMode(false, remember: false) }
                throw error
            }
        }
    }

    private func restart() { run { try await $0.restart() } }
    private func updateCore() {
        model.perform(T("Updating Mihomo…")) { [model] in try await model.updateCore() }
    }

    private func sidebarRow(_ destination: Page, title: String? = nil, detail: String? = nil,
                            metadata: String? = nil, enabled: Bool? = nil, trailing: NSView? = nil,
                            suffix: NSImage? = nil) -> NSView {
        let label: String
        let symbol: String
        switch destination {
        case .system: (label, symbol) = (destination.title, "globe")
        case .tun: (label, symbol) = (destination.title, "macwindow")
        case .profiles: (label, symbol) = (destination.title, "doc.text")
        case .proxies: (label, symbol) = (T("Proxy Groups Sidebar"), "square.on.square")
        case .rules: (label, symbol) = (T("Rules"), "arrow.triangle.branch")
        case .connections: (label, symbol) = (destination.title, "waveform.path")
        case .resources: (label, symbol) = (destination.title, "square.3.layers.3d")
        case .overrides: (label, symbol) = (destination.title, "slider.horizontal.3")
        case .dns: (label, symbol) = (destination.title, "server.rack")
        case .sniff: (label, symbol) = (destination.title, "scope")
        case .logs: (label, symbol) = (destination.title, "book.closed")
        case .network: (label, symbol) = (T("Network Info"), "network")
        case .usage: (label, symbol) = (destination.title, "chart.pie")
        case .kernel: (label, symbol) = (T("Core Sidebar"), "cpu")
        case .settings: (label, symbol) = (destination.title, "gearshape")
        }
        let button = SidebarButton(title ?? label, glyph: symbolImage(symbol, size: 16), detail: detail,
                                   metadata: metadata, suffix: suffix) { [weak self] in self?.navigate(destination) }
        button.showsSelection = destination != .connections && destination != .profiles
        button.selected = page == destination
        button.setAccessibilityValue(button.selected)
        sidebarButtons[destination] = button
        let accessory = enabled.map { makeSwitch(destination, enabled: $0) } ?? trailing
        guard let accessory else { return button }
        let wrapper = NSView()
        pin(button, wrapper, inset: 0)
        wrapper.addSubview(accessory)
        accessory.translatesAutoresizingMaskIntoConstraints = false
        let center = detail == nil ? accessory.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
            : accessory.centerYAnchor.constraint(equalTo: wrapper.topAnchor, constant: SidebarButton.detailTitleCenter)
        NSLayoutConstraint.activate([
            accessory.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -SidebarButton.inset),
            center
        ])
        button.trailingWidth = accessory.fittingSize.width + 4
        return wrapper
    }

    private func sidebarIcon(_ symbol: String, _ title: String, _ handler: @escaping () -> Void) -> ActionButton {
        iconButton(symbol, title, handler)
    }

    private func makeSwitch(_ page: Page, enabled: Bool) -> NSView {
        let toggle = StatusSwitch(on: enabled) { [weak self] in
            self?.run { model in
                if page == .system { try await model.setSystemProxy() }
                else if page == .tun { try await model.setTUN() }
                else if page == .usage { try model.setUsageRecording(!enabled) }
                else { try await model.changeOverrideSwitch(page) }
            }
        }
        toggle.setAccessibilityLabel(page == .usage ? T("Record Usage") : page.title)
        let needsAuthorization = page == .tun && !enabled && !model.core.networkAuthorized
        if page == .system && !enabled && model.kernelProxyPort == 0 {
            toggle.toolTip = T("Enable a mixed or HTTP port to use System Proxy.")
        } else {
            toggle.toolTip = T(needsAuthorization ? "Authorize and Enable TUN" : enabled ? "Enabled" : "Disabled")
        }
        switch page {
        case .system: toggle.isEnabled = model.canToggleSystemProxy
        case .tun: toggle.isEnabled = model.canToggleTUN
        default: toggle.isEnabled = !model.busy
        }
        return toggle
    }

    private func sidebarConnectionCard() -> NSView {
        let heading = sidebarRow(.connections, suffix: symbolImage("chevron.right", size: 10))
        sidebarButtons[.connections]?.setAccessibilityHelp(sidebarTrafficText)

        let upload = label(trafficRates.upload, size: 14, weight: .semibold)
        let download = label(trafficRates.download, size: 14, weight: .semibold)
        for rate in [upload, download] {
            rate.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            rate.lineBreakMode = .byTruncatingTail
            rate.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        sidebarUploadRate = upload
        sidebarDownloadRate = download

        let columns = [("arrow.up", NSColor.systemGreen, T("Upload"), upload),
                       ("arrow.down", NSColor.systemBlue, T("Download"), download)].map { symbol, tint, title, value in
            let icon = NSImageView(image: symbolImage(symbol, size: 11))
            icon.contentTintColor = tint
            icon.setAccessibilityElement(false)
            icon.widthAnchor.constraint(equalToConstant: 12).isActive = true
            let caption = row([icon, label(title, size: 11, weight: .medium)], spacing: 3)
            return stack([caption, value], spacing: 1)
        }
        let separation = NSView()
        separation.wantsLayer = true
        separation.layer?.backgroundColor = accent.withAlphaComponent(0.3).cgColor
        separation.widthAnchor.constraint(equalToConstant: 1).isActive = true
        let rates = row([columns[0], separation, columns[1]], spacing: 8)
        rates.distribution = .fill
        rates.alignment = .height
        columns[0].widthAnchor.constraint(equalTo: columns[1].widthAnchor).isActive = true

        let spacing = NSView()
        spacing.heightAnchor.constraint(greaterThanOrEqualToConstant: 1).isActive = true
        let body = stack([heading, spacing, horizontalInset(rates, leading: 8, trailing: 8)], spacing: 0)
        body.distribution = .fill
        let surface = sidebarNavigationCard(body, destination: .connections, inset: 5)
        surface.toolTip = sidebarTrafficText
        return surface
    }

    private func updateConnectionTrafficBackground() {
        let visible = model.running && window?.occlusionState.contains(.visible) == true
        connectionTrafficBackground?.update(uploadRate: model.up, downloadRate: model.down, visible: visible)
    }

    private func sidebarProfile() -> NSView {
        let chevron = symbolImage("chevron.right", size: 10)
        guard let profile = model.settings.current else {
            let heading = sidebarRow(.profiles, title: T("Import a Profile"), suffix: chevron)
            return sidebarNavigationCard(heading, destination: .profiles, inset: Self.sidebarProfileInset)
        }
        let refresh = profile.source.map { _ in
            let button = sidebarIcon("arrow.clockwise", T("Refresh subscription")) { [model] in
                model.refreshSubscriptions(profile.id)
            }
            button.isEnabled = model.canRefreshSubscriptions
            return button
        }
        let heading = sidebarRow(.profiles, title: profile.name, trailing: refresh, suffix: refresh == nil ? chevron : nil)
        var details: [NSView] = []
        if profile.source == nil {
            details.append(secondary(T("Local file")))
        } else {
            if let usage = profile.usage {
                let used = SubscriptionUsage.formatBytes(usage.used)
                let quota = label(used + (usage.total.map { " / " + SubscriptionUsage.formatBytes($0) } ?? ""), size: 11)
                quota.toolTip = quota.stringValue
                details.append(quota)
                if let total = usage.total {
                    details.append(QuotaBar(Double(usage.used) / Double(total), compact: true))
                }
            }
            let updated = subscriptionRefreshLabel(profile.updated, compact: true)
            updated.alignment = .left
            updated.textColor = mutedColor
            sidebarRefreshTime = (updated, profile.updated)
            if let expiry = profile.usage?.expires {
                let date = subscriptionExpiryLabel(expiry)
                let fullDate = date.stringValue
                let format = Date.FormatStyle().month(.abbreviated).day().locale(AppLanguage.formattingLocale)
                date.stringValue = String.localizedStringWithFormat(T("Expires %@"), expiry.formatted(format))
                date.alignment = .right
                date.toolTip = fullDate
                date.setAccessibilityLabel(fullDate)
                updated.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                let metadata = row([updated, spacer(), date], spacing: 3)
                metadata.distribution = .fill
                details.append(metadata)
            } else {
                details.append(updated)
            }
        }
        let summary = horizontalInset(stack(details, spacing: 2), leading: SidebarButton.titleInset, trailing: SidebarButton.inset)
        let content = stack([heading, summary, NSView()], spacing: 0)
        content.distribution = .fill
        let surface = sidebarNavigationCard(content, destination: .profiles, inset: Self.sidebarProfileInset)
        surface.accessoryButton = refresh
        return surface
    }

    private func sidebarNavigationCard(_ body: NSView, destination: Page, inset: CGFloat) -> CardSurface {
        let surface = card(body, inset: inset)
        surface.layer?.cornerRadius = 8
        surface.layer?.masksToBounds = true
        let waves = SidebarWaveBackground(frame: surface.bounds, showsStaticWaves: destination == .profiles)
        waves.autoresizingMask = [.width, .height]
        surface.addSubview(waves, positioned: .below, relativeTo: body)
        if destination == .connections {
            connectionTrafficBackground = waves
            updateConnectionTrafficBackground()
        }
        surface.acceptsClicksOnContent = true
        surface.primaryAction = { [weak self] in self?.navigate(destination) }
        sidebarCards[destination] = surface
        updateSidebarSelection(for: destination)
        return surface
    }

    private var groupNames: [String] { model.proxyGroupNames }

    private func renderPage() {
        guard !miniMode else { return }
        if displayedPage == page,
           (page == .connections || (page == .logs && logTable != nil) || (page == .rules && ruleList != nil)) {
            updateTable()
            return
        }
        if dialogOpen && displayedPage == page { return }
        let previous = displayedPage == page ? contentScroll.contentView.bounds.origin : scrollPositions[page] ?? .zero
        let previousGrid = nodeGrid.map { ($0.group, $0.scroll.contentView.bounds.origin) }
        let searchSelection = (nodeSearchField?.currentEditor() as? NSTextView)?.selectedRange()
        let preservedForm = displayedPage == page ? inlineSettingsView : nil
        if preservedForm == nil {
            inlineSettingsView = nil
            inlineSettingsForm = nil
        }
        displayedPage = page
        profileRefreshTimes.removeAll()
        clear(content, keeping: preservedForm)
        nodeGrid = nil
        proxyRefreshButton = nil
        currentProxyLabel = nil
        proxyGroupSummaries.removeAll()
        locateProxyButtons.removeAll()
        nodeSearchField = nil
        logTable = nil
        ruleList = nil
        memoryInPage = nil
        emptyTableLabel = nil
        usageChart = nil
        usageFigures = []
        usageStartLabel = nil
        usageRevision = -1
        gridColumns = secondaryColumnCount
        switch page {
        case .profiles: profiles()
        case .proxies: proxyGroups()
        case .rules: rulePage()
        case .resources: resources()
        case .overrides: overrides()
        case .connections: break
        case .kernel: kernel()
        case .logs: logPage()
        case .network: networkPage()
        case .usage: usagePage()
        case .settings: appSettings()
        case .system: systemProxyPage()
        case .tun: tunnelPage()
        case .dns: dnsSettingsPage()
        case .sniff: snifferSettingsPage()
        }
        fillWidth(content, excluding: preservedForm)
        contentScroll.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        let clip = contentScroll.contentView
        var bounds = clip.bounds
        bounds.origin = previous
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        contentScroll.reflectScrolledClipView(clip)
        if let previousGrid, let nodeGrid, previousGrid.0 == nodeGrid.group { nodeGrid.scrollTo(previousGrid.1) }
        if let searchSelection, previousGrid?.0 == nodeGrid?.group,
           let nodeSearchField, window?.makeFirstResponder(nodeSearchField) == true,
           let editor = nodeSearchField.currentEditor() as? NSTextView {
            editor.setSelectedRange(searchSelection)
        }
        updateTable()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.attachedSheet == nil
    }

    func windowWillClose(_ notification: Notification) {
        logRefresh?.cancel()
        logRefresh = nil
        scrollPositions[page] = contentScroll.contentView.bounds.origin
        let state = State(page: page, frame: miniMode ? fullFrame : window?.frame,
                          miniFrame: miniMode ? window?.frame : nil, miniMode: miniMode, filters: pageFilters,
                          scrollPositions: scrollPositions, sidebarGroups: expandedSidebarGroups,
                          logLevel: logLevel)
        model.rulePageVisible = false
        model.show(nil)
        NSApp.setActivationPolicy(.accessory)
        didClose?(state)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        alignWindowButtons()
        if !miniMode, !model.rulePageVisible {
            model.rulePageVisible = true
            if page == .rules { model.show(.rules) }
        }
        if !miniMode, page == .settings, displayedLoginItemStatus != SMAppService.mainApp.status { renderPage() }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.rulePageVisible = false
        model.setWindowMinimized(true)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model.setWindowMinimized(false)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateConnectionTrafficBackground()
        updateVisibleConnectionViews()
    }

    func windowDidResize(_ notification: Notification) {
        alignWindowButtons()
        guard !miniMode, page == .profiles || page == .overrides, gridColumns != secondaryColumnCount else { return }
        renderPage()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard enterMiniAfterFullScreen else { return }
        enterMiniAfterFullScreen = false
        setMiniMode(true)
    }

    private var secondaryColumnCount: Int {
        let width = window?.contentView?.bounds.width ?? 0
        if width >= 1280 { return 4 }
        return width >= 1024 ? 3 : 2
    }

    private func updateSecondaryToolbar() {
        if page != toolbarPage {
            toolbarPage = page
            clear(headerActions)
            clear(secondaryToolbar)
            urlField = nil
            urlImportButton = nil
            addFileButton = nil
            refreshSubscriptionsButton = nil
            let isOverride = page == .overrides
            let showingConnections = page == .connections
            contentScroll.isHidden = showingConnections
            connectionPane.isHidden = !showingConnections
            connectionRenderState = nil
            connectionTotalsLabel = nil
            connectionTabs = nil
            connectionPauseButton = nil
            connectionViewButton = nil
            connectionDirectionButton = nil
            connectionBulkButton = nil
            secondaryToolbar.isHidden = page != .profiles && !isOverride && !showingConnections
            if showingConnections { buildConnectionToolbar() }
            else if !secondaryToolbar.isHidden { buildImportToolbar(isOverride: isOverride) }
            if page == .usage {
                let ranges = NSSegmentedControl(labels: UsageRange.allCases.map(\.title), trackingMode: .selectOne,
                                                target: self, action: #selector(changeUsageRange(_:)))
                ranges.segmentStyle = .rounded
                ranges.selectedSegment = usageRange.rawValue
                ranges.setAccessibilityLabel(T("Usage Period"))
                headerActions.addArrangedSubview(ranges)
            }
        }
        urlImportButton?.isEnabled = !model.busy && !importText.isEmpty
        addFileButton?.isEnabled = !model.busy
        refreshSubscriptionsButton?.isEnabled = model.canRefreshSubscriptions && model.settings.profiles.contains { $0.source != nil }
    }

    private var importText: String {
        urlField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func buildImportToolbar(isOverride: Bool) {
        let field = NSTextField()
        let placeholder = T(isOverride ? "Enter Override URL" : "Enter Subscription URL")
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.stringValue = urlDrafts[page] ?? ""
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = self
        field.target = self
        field.action = #selector(submitImportURL)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField = field

        let paste = iconButton("clipboard", T("Paste")) { [weak self, weak field] in
            guard let self, let field, let text = NSPasteboard.general.string(forType: .string) else { return }
            field.stringValue = text
            self.urlDrafts[self.page] = field.stringValue
            self.updateSecondaryToolbar()
        }
        let submit = action(T("Import")) { $0.submitImportURL() }
        submit.style(.prominent)
        submit.heightAnchor.constraint(equalToConstant: 32).isActive = true
        urlImportButton = submit

        let add = menuButton(title: T(isOverride ? "Add Override" : "Add Profile"), prominent: true, collectionAction: .add) {
            [weak self] menu in
            guard let self else { return }
            menu.addItem(ActionMenuItem(T("Import Local YAML")) { [weak self] in self?.importLocal(override: isOverride) })
            if isOverride {
                menu.addItem(ActionMenuItem(T("New YAML")) { [weak self] in
                    self?.editOverrideContents(Override(name: "", yaml: "{}\n"))
                })
            } else {
                menu.addItem(ActionMenuItem(T("Import with Subscription Options…")) { [weak self] in
                    self?.editSubscriptionInformation()
                })
            }
        }
        addFileButton = add
        secondaryToolbar.addArrangedSubview(padded(row([field, paste, submit, add]), 8))
        secondaryToolbar.addArrangedSubview(divider())
        fillWidth(secondaryToolbar)

        if isOverride {
            let bind = menuButton("link", title: T("Bind Overrides")) { [weak self] menu in
                guard let self else { return }
                for profile in self.model.settings.profiles {
                    menu.addItem(ActionMenuItem(profile.name) { [weak self] in self?.bindings(profile) })
                }
            }
            bind.isEnabled = !model.busy && !model.settings.profiles.isEmpty
            headerActions.addArrangedSubview(bind)
        }
        if !isOverride {
            let refresh = iconButton("arrow.clockwise", T("Refresh All Subscriptions")) { [weak self] in
                self?.model.refreshSubscriptions()
            }
            headerActions.addArrangedSubview(refresh)
            refreshSubscriptionsButton = refresh
        }
    }

    @objc private func submitImportURL() {
        guard !model.busy, page == .profiles || page == .overrides, !importText.isEmpty else { return }
        guard let url = URL(string: importText), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            alert(AppError(T("Enter an HTTP or HTTPS URL.")))
            return
        }
        let sourcePage = page
        let submittedDraft = urlDrafts[sourcePage]
        run { [weak self] model in
            if sourcePage == .overrides { try await model.importOverride(url, remote: true) }
            else { try await model.importProfile(url, remote: true) }
            guard let self, self.urlDrafts[sourcePage] == submittedDraft else { return }
            self.urlDrafts[sourcePage] = nil
            if self.page == sourcePage { self.urlField?.stringValue = "" }
        }
    }

    private func addCardGrid(_ cards: [NSView]) {
        for start in stride(from: 0, to: cards.count, by: gridColumns) {
            var cells = Array(cards[start..<min(start + gridColumns, cards.count)])
            cells += (cells.count..<gridColumns).map { _ in NSView() }
            let gridRow = row(cells)
            gridRow.alignment = .height
            gridRow.distribution = .fillEqually
            content.addArrangedSubview(gridRow)
        }
    }

    private func profiles() {
        if model.settings.profiles.isEmpty { empty(T("Import a local YAML file or subscription URL to get started.")); return }
        addCardGrid(model.settings.profiles.map(profileCard))
    }

    private func profileCard(_ profile: Profile) -> NSView {
        let active = profile.id == model.settings.active
        let activate = { [weak self] in
            guard !active else { return }
            self?.run { try await $0.chooseProfile(profile.id) }
        }
        let title = cardTitle(profile.name, accessibility: active
                              ? String.localizedStringWithFormat(T("%@, Active"), profile.name) : profile.name,
                              action: activate)
        var top: [NSView] = [title, spacer()]
        if profile.source != nil {
            let refresh = iconButton("arrow.clockwise", T("Refresh subscription")) { [weak self] in
                self?.model.refreshSubscriptions(profile.id)
            }
            refresh.isEnabled = model.canRefreshSubscriptions
            top.append(refresh)
        }
        let more = menuButton("ellipsis", title: T("Profile Actions")) { [weak self] menu in
            if let source = profile.source {
                menu.addItem(ActionMenuItem(T("Show QR Code")) { [weak self] in self?.showSubscriptionQR(source) })
            }
            menu.addItem(ActionMenuItem(T("Edit Information")) { [weak self] in
                if profile.source == nil { self?.renameProfile(profile) }
                else { self?.editSubscriptionInformation(profile) }
            })
            menu.addItem(ActionMenuItem(T("Edit Subscription")) { [weak self] in
                self?.editSubscriptionYAML(profile)
            })
            menu.addItem(ActionMenuItem(T("Edit Tunnels")) { [weak self] in self?.editProfileTunnels(profile) })
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(T("Delete")) { [weak self] in self?.confirmProfileRemoval(profile) })
        }
        more.isEnabled = !model.busy
        top.append(more)
        let refresh: NSTextField? = profile.source.map { _ in
            let field = subscriptionRefreshLabel(profile.updated)
            profileRefreshTimes.append((field, profile.updated))
            return field
        }
        var lower: [NSView]
        if let usage = profile.usage, let refresh {
            let used = SubscriptionUsage.formatBytes(usage.used)
            let total = usage.total.map { SubscriptionUsage.formatBytes($0) }
            let detail = label(used + (total.map { "/" + $0 } ?? ""), size: 12)
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lower = [row([detail, spacer(), refresh])]
            if let expiry = usage.expires {
                let date = subscriptionExpiryLabel(expiry)
                if active { date.textColor = onSelectedCard }
                lower.append(row([spacer(), date]))
            }
            if let total = usage.total { lower.append(QuotaBar(Double(usage.used) / Double(total))) }
        } else {
            let kind = badge(T(profile.source == nil ? "Local file" : "Remote subscription"),
                             color: active ? onSelectedCard : accent)
            lower = [row([kind, spacer()] + (refresh.map { [$0] } ?? []))]
        }
        let body = stack([row(top, spacing: 2)] + lower, spacing: 6)
        let view = card(body, active: active, navigation: true)
        view.heightAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        if !active && !model.busy { view.primaryAction = activate }
        return view
    }

    private func renameProfile(_ profile: Profile) {
        let name = nameField(profile.name)
        sheet(title: T("Rename Profile"), fields: [label(T("Name")), name], save: T("Save"),
              initialFirstResponder: name) { [model] in
            try model.renameProfile(profile.id, to: name.stringValue)
        }
    }

    private func editSubscriptionInformation(_ profile: Profile? = nil) {
        let options = profile?.subscriptionOptions ?? SubscriptionOptions()
        let source = profile?.source?.absoluteString ?? importText
        let name = networkInput(T("Name"), profile?.name ?? "", placeholder: T("Use the name from the URL"))
        let homepage = networkInput(T("Custom Homepage"), options.homepage?.absoluteString ?? "",
                                    placeholder: T("Use the subscription homepage"), width: SettingsControlWidth.extended)
        let openHomepage = iconButton("arrow.up.right.square", T("Open Subscription Homepage")) { [weak self] in
            let text = homepage.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                let url = text.isEmpty ? profile?.subscriptionHomepage : try SubscriptionOptions.url(text)
                if let url { NSWorkspace.shared.open(url) }
                else { throw AppError(T("Enter an HTTP or HTTPS URL.")) }
            } catch {
                (homepage.window as? NSPanel)?.presentError(error)
                if homepage.window == nil { self?.alert(error) }
            }
        }
        func secretField(_ title: String, _ value: String?, placeholder: String) -> NSSecureTextField {
            let field = NSSecureTextField(string: value ?? "")
            field.controlSize = .large
            field.bezelStyle = .roundedBezel
            field.placeholderString = placeholder
            field.setAccessibilityLabel(title)
            field.widthAnchor.constraint(equalToConstant: SettingsControlWidth.extended).isActive = true
            return field
        }
        let identity = secretField(T("Age Secret Key"), options.ageKey, placeholder: "AGE-SECRET-KEY-1…")
        let address = networkInput(T("Subscription URL"), source, placeholder: "https://", width: SettingsControlWidth.extended)
        let authorization = secretField(T("Authorization"), options.authorization, placeholder: T("Bearer token or authorization value"))
        let userAgent = networkInput(T("User Agent"), options.userAgent ?? "",
                                     placeholder: T("Use the default User Agent"), width: SettingsControlWidth.extended)
        let viaProxy = networkDraftSwitch(T("Update Through Proxy"), enabled: options.useProxy)
        let automatic = networkDraftSwitch(T("Automatic Updates"), enabled: options.automatic)
        let interval = networkInput(T("Update Interval (minutes)"), String(options.intervalMinutes),
                                    placeholder: "1440", width: SettingsControlWidth.numeric)
        let fixed = networkDraftSwitch(T("Fixed Update Interval"), enabled: options.fixedInterval)
        fixed.toolTip = T("Ignore the update interval supplied by the subscription.")
        let timeout = networkInput(T("Update Timeout (seconds)"), options.timeout.map(String.init) ?? "",
                                   placeholder: "20", width: SettingsControlWidth.numeric)
        let sections = [
            settingsGroup(T("Basic Information"), [
                settingRow(T("Name"), trailing: [name]),
                settingRow(T("Custom Homepage"), trailing: [openHomepage, homepage])
            ]),
            settingsGroup(T("Address and Authentication"), [
                settingRow(T("Subscription URL"), trailing: [address]),
                settingRow(T("Authorization"), trailing: [authorization]),
                settingRow(T("User Agent"), trailing: [userAgent]),
                settingRow(T("Age Secret Key"), trailing: [identity])
            ]),
            settingsGroup(T("Update Policy"), [
                settingRow(T("Update Through Proxy"), trailing: [viaProxy]),
                settingRow(T("Automatic Updates"), trailing: [automatic]),
                settingRow(T("Update Interval (minutes)"), trailing: [interval]),
                settingRow(T("Fixed Update Interval"), trailing: [fixed]),
                settingRow(T("Update Timeout (seconds)"), trailing: [timeout])
            ])
        ]
        let scroll = ListScrollView()
        let list = NSStackView(views: sections)
        configureScroll(scroll, list: list, inset: 0)
        fillWidth(list)
        scroll.heightAnchor.constraint(equalToConstant: 440).isActive = true
        sheet(title: T(profile == nil ? "Import Subscription" : "Edit Information"), fields: [scroll],
              save: T(profile == nil ? "Import" : "Save"), initialFirstResponder: profile == nil ? address : name) { [weak self, model] in
            @MainActor func value(_ field: NSTextField) -> String? {
                let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            let source = try SubscriptionOptions.url(address.stringValue)
            guard let minutes = value(interval).flatMap(Int.init), value(timeout) == nil || value(timeout).flatMap(Int.init) != nil else {
                throw AppError(T("Enter a valid update interval and a timeout from 1 to 300 seconds."))
            }
            let options = SubscriptionOptions(homepage: try value(homepage).map(SubscriptionOptions.url), ageKey: value(identity),
                                              authorization: value(authorization), userAgent: value(userAgent), useProxy: viaProxy.state == .on,
                                              automatic: automatic.state == .on, intervalMinutes: minutes,
                                              fixedInterval: fixed.state == .on, timeout: value(timeout).flatMap(Int.init))
            let title = value(name) ?? (source.lastPathComponent.isEmpty ? (source.host ?? T("Remote subscription")) : source.lastPathComponent)
            try await model.editProfile { try await model.saveSubscription(id: profile?.id, name: title, source: source, options: options) }
            if profile == nil {
                self?.urlDrafts[.profiles] = nil
                self?.urlField?.stringValue = ""
            }
        }
    }

    private func editProfileTunnels(_ profile: Profile) {
        do {
            let yaml = try Configuration.mapping(profile.yaml)
            let existing = try profile.tunnels ?? ProfileTunnel.fromYAML(yaml)
            let yamlProxies = ["proxies", "proxy-groups"].flatMap { key in
                (yaml[key] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            }
            let liveNames = profile.id == model.settings.active ? Array(model.proxyNames) : []
            let names = Set(["DIRECT"] + yamlProxies + liveNames + existing.map(\.proxy).filter { !$0.isEmpty })
            let chooser = SelectionButton(label: T("Proxy Node"))
            chooser.addItem(withTitle: T("Automatic"))
            for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                // NSMenu permits a proxy whose name also matches the localized default.
                chooser.menu?.addItem(NSMenuItem(title: name, action: nil, keyEquivalent: ""))
            }
            chooser.selectItem(at: 0)
            chooser.widthAnchor.constraint(equalToConstant: SettingsControlWidth.menu).isActive = true
            let tcp = NSButton(checkboxWithTitle: "TCP", target: nil, action: nil)
            let udp = NSButton(checkboxWithTitle: "UDP", target: nil, action: nil)
            tcp.state = .on
            let listener = networkInput(T("Listen Address"), "", placeholder: "127.0.0.1:7777")
            let target = networkInput(T("Target Address"), "", placeholder: "target.example:443")
            let message = wrappingLabel("")
            message.textColor = .systemRed
            message.isHidden = true
            let editor = ProfileTunnelDraft(existing)
            let list = NSStackView()
            let scroll = ListScrollView()
            configureScroll(scroll, list: list, inset: 0)
            scroll.heightAnchor.constraint(equalToConstant: 155).isActive = true
            let disclosure = SettingsListDisclosure(T("Current Tunnels"), body: scroll)
            let submit = ActionButton(.add, description: T("Add Tunnel")) {}
            let updateInputs: (ProfileTunnel?) -> Void = { [weak submit] tunnel in
                tcp.state = (tunnel?.networks.contains(.tcp) ?? true) ? .on : .off
                udp.state = (tunnel?.networks.contains(.udp) ?? false) ? .on : .off
                listener.stringValue = tunnel?.address ?? ""
                target.stringValue = tunnel?.target ?? ""
                let selection = chooser.itemArray.indices.dropFirst().first { chooser.item(at: $0)?.title == tunnel?.proxy }
                chooser.selectItem(at: selection ?? 0)
                if tunnel == nil {
                    submit?.setCollectionAction(.add, description: T("Add Tunnel"))
                } else {
                    submit?.setCollectionAction(nil, description: T("Update Tunnel"), text: T("Update"))
                }
                message.isHidden = true
            }
            let refresh = { [weak self, weak list, weak scroll, weak disclosure] in
                guard let self, let list, let scroll, let disclosure else { return }
                self.renderTunnelDraft(editor, list: list, scroll: scroll, disclosure: disclosure, edit: updateInputs)
            }
            submit.style(.prominent)
            submit.handler = {
                let transports: [ProfileTunnel.Transport] = [(tcp, .tcp), (udp, .udp)].compactMap { control, network in
                    control.state == .on ? network : nil
                }
                let tunnel = ProfileTunnel(networks: transports, address: listener.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                           target: target.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                           proxy: chooser.indexOfSelectedItem > 0 ? (chooser.titleOfSelectedItem ?? "") : "")
                do {
                    try tunnel.validate()
                    if let index = editor.selection { editor.tunnels[index] = tunnel }
                    else { editor.tunnels.append(tunnel) }
                    editor.selection = nil
                    updateInputs(nil)
                    refresh()
                    disclosure.isExpanded = true
                } catch {
                    message.stringValue = error.localizedDescription
                    message.isHidden = false
                }
            }
            refresh()
            let sections = [
                settingsGroup(T("Protocol and Listener"), [
                    settingRow(T("Protocol"), trailing: [tcp, udp]),
                    settingRow(T("Listen Address"), trailing: [listener])
                ]),
                settingsGroup(T("Forwarding Destination"), [
                    settingRow(T("Target Address"), trailing: [target]),
                    settingRow(T("Proxy Node"), trailing: [chooser]),
                    row([spacer(), submit]), message
                ]),
                card(disclosure, inset: 12)
            ]
            sheet(title: T("Edit Tunnels"), fields: sections, save: T("Save"),
                  initialFirstResponder: listener) { [model] in
                guard editor.selection == nil, listener.stringValue.isEmpty, target.stringValue.isEmpty else {
                    throw AppError(T("Add or update the current tunnel before saving."))
                }
                try await model.editProfile { try await model.saveProfileTunnels(editor.tunnels, id: profile.id) }
            }
        } catch { alert(error) }
    }

    private func renderTunnelDraft(_ draft: ProfileTunnelDraft, list: NSStackView, scroll: ListScrollView,
                                   disclosure: SettingsListDisclosure, edit: @escaping (ProfileTunnel?) -> Void) {
        clear(list)
        disclosure.updateCount(draft.tunnels.count)
        for (index, tunnel) in draft.tunnels.enumerated() {
            let connection = label("\(tunnel.address) → \(tunnel.target)")
            let route = tunnel.networks.map { $0.rawValue.uppercased() }.joined(separator: "/")
            let details = secondary(tunnel.proxy.isEmpty ? route : "\(route) · \(tunnel.proxy)")
            let modify = iconButton("pencil", T("Edit Tunnel")) {
                draft.selection = index
                edit(tunnel)
            }
            let remove = ActionButton(.remove, description: T("Remove Tunnel")) { [weak self, weak list, weak scroll, weak disclosure] in
                guard let self, let list, let scroll, let disclosure else { return }
                draft.tunnels.remove(at: index)
                if let selected = draft.selection {
                    if selected == index {
                        draft.selection = nil
                        edit(nil)
                    } else if selected > index {
                        draft.selection = selected - 1
                    }
                }
                self.renderTunnelDraft(draft, list: list, scroll: scroll, disclosure: disclosure, edit: edit)
            }
            list.addArrangedSubview(card(row([stack([connection, details], spacing: 2), spacer(), modify, remove]), inset: 6))
        }
        if draft.tunnels.isEmpty { list.addArrangedSubview(secondary(T("No tunnels."))) }
        fillWidth(list)
        scroll.needsLayout = true
    }

    private func confirmProfileRemoval(_ profile: Profile) {
        var message = String.localizedStringWithFormat(T("Remove %@ from Clash Mini?"), profile.name)
        if model.settings.active == profile.id {
            if let fallback = model.settings.profiles.first(where: { $0.id != profile.id }) {
                message += "\n" + String.localizedStringWithFormat(T("%@ will become the active profile."), fallback.name)
            } else {
                message += "\n" + T("Clash Mini will use its default direct routing configuration.")
            }
        }
        sheet(title: T("Remove Profile"), fields: [wrappingLabel(message)], save: T("Remove"), collectionAction: .remove) { [model] in
            try await model.removeProfile(profile.id)
        }
    }

    private func proxyGroups() {
        let refresh = iconButton("arrow.clockwise", T("Refresh")) { [weak self] in
            self?.run { await $0.refresh(.proxies, force: true) }
        }
        refresh.isEnabled = model.running && !model.busy
        proxyRefreshButton = refresh
        let names = groupNames
        guard let first = names.first else {
            content.addArrangedSubview(card(row([wrappingLabel(T("No proxy groups are available.")), spacer(), refresh])))
            return
        }
        if groupName == nil || !names.contains(groupName ?? "") {
            selectProxyGroup(first, expanded: false)
        }
        let direct = model.settings.mode == "direct"
        let selectedMode = ["rule": T("Rule"), "global": T("Global"), "direct": T("Direct")][model.settings.mode] ?? "—"
        let selectedProxy = secondary(currentProxySummary)
        selectedProxy.lineBreakMode = .byTruncatingMiddle
        selectedProxy.toolTip = selectedProxy.stringValue
        currentProxyLabel = selectedProxy
        let summary = stack([label(T("Current Proxy"), size: 14, weight: .semibold), selectedProxy], spacing: 4)
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let mode = badge(selectedMode, color: mutedColor)
        mode.setAccessibilityLabel(T("Proxy Mode"))
        let actions: [NSView] = direct ? [refresh] : [mode, refresh]
        content.addArrangedSubview(card(row([summary, spacer()] + actions)))
        content.addArrangedSubview(label(T("Select by Proxy Group"), size: 14, weight: .semibold))
        for name in names {
            guard let group = model.proxyGroups[name] else { continue }
            let expanded = groupName == name && !groupCollapsed
            let current = group.selected ?? "—"
            let type = group.type
            let nodes = group.members
            let toggle: () -> Void = { [weak self] in
                guard let self else { return }
                self.selectProxyGroup(name, expanded: !expanded)
                self.renderPage()
            }
            let disclosure = ActionButton(name, toggle)
            disclosure.style(.bare)
            disclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            disclosure.setAccessibilityExpanded(expanded)

            let search = iconButton("magnifyingglass", T("Search Nodes")) { [weak self] in
                guard let self else { return }
                let wasSearching = expanded && nodeSearchVisible
                selectProxyGroup(name)
                nodeSearchVisible = !wasSearching
                if wasSearching { nodeQuery = "" }
                renderPage()
                if let nodeSearchField { window?.makeFirstResponder(nodeSearchField) }
            }
            search.isEnabled = !nodes.isEmpty
            let locate = iconButton("scope", T("Locate Current Node")) { [weak self] in
                guard let self, let selected = model.proxyGroups[name]?.selected else { return }
                locateProxyNode(selected, in: name)
            }
            locate.isEnabled = nodes.contains(current)
            locateProxyButtons[name] = locate
            let testGroup = iconButton("speedometer", T("Test Group Latency")) { [weak self] in
                self?.selectProxyGroup(name)
                self?.model.testProxyGroup(name)
            }
            testGroup.isEnabled = model.canTestProxyGroup(name)
            let fold = iconButton(expanded ? "chevron.down" : "chevron.right",
                                  T(expanded ? "Collapse Group" : "Expand Group"), toggle)
            fold.setAccessibilityExpanded(expanded)

            let groupMeta = secondary(type + "  ·  " + current)
            groupMeta.toolTip = current
            proxyGroupSummaries[name] = groupMeta
            let nameBlock = stack([disclosure, groupMeta], spacing: 2)
            nameBlock.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            var children: [NSView] = [
                row([nameBlock, spacer(), badge(nodes.count.formatted(), color: mutedColor), search, locate, testGroup, fold], spacing: 4)
            ]
            if expanded, !nodes.isEmpty {
                children.append(divider())
                if nodeSearchVisible {
                    let field = makeSearchField(nodeQuery, prompt: T("Search Nodes"))
                    nodeSearchField = field
                    children.append(row([field, spacer()]))
                }
                let values = nodes.map {
                    NodeGrid.Node(name: $0, details: model.proxyNodeDetails($0, in: name))
                }
                let select: ((String) -> Void)? = (type == "Selector" || group.isAutomatic) && model.canSelectProxyNodes
                    ? { [weak self] node in self?.model.selectNode(group: name, node: node) } : nil
                let test: ((String) -> Void)? = model.canTestProxyNodes
                    ? { [weak self] node in self?.model.testProxyNode(node, in: name) } : nil
                let grid = NodeGrid(group: name, nodes: values, selected: group.selected, select: select, test: test)
                nodeGrid = grid
                grid.filter(nodeQuery)
                children += [grid.scroll, grid.empty]
            }
            content.addArrangedSubview(card(stack(children, spacing: 10)))
        }
    }

    private var currentProxySummary: String {
        if model.settings.mode == "direct" { return T("Direct") }
        let path = model.currentProxyPath.dropFirst()
        return path.isEmpty ? "—" : path.joined(separator: " / ")
    }

    private func updateProxySelection() {
        proxyRefreshButton?.isEnabled = model.running && !model.busy
        let title = currentProxySummary
        if let currentProxyLabel, currentProxyLabel.stringValue != title {
            currentProxyLabel.stringValue = title
            currentProxyLabel.toolTip = title
        }
        for (name, summary) in proxyGroupSummaries {
            guard let group = model.proxyGroups[name] else { continue }
            let selected = group.selected ?? "—"
            let title = group.type + "  ·  " + selected
            if summary.stringValue != title {
                summary.stringValue = title
                summary.toolTip = selected
                locateProxyButtons[name]?.isEnabled = group.members.contains(selected)
            }
        }
        if let nodeGrid {
            nodeGrid.updateSelection(model.proxyGroups[nodeGrid.group]?.selected)
        }
    }

    private func selectProxyGroup(_ group: String, expanded: Bool = true) {
        if groupName != group {
            groupName = group
            nodeSearchVisible = false
            nodeQuery = ""
        }
        groupCollapsed = !expanded
    }

    private func locateProxyNode(_ node: String, in group: String) {
        if groupName != group || groupCollapsed {
            selectProxyGroup(group)
            renderPage()
        }
        guard let nodeGrid, !nodeGrid.reveal(node) else { return }
        nodeQuery = ""
        nodeSearchField?.stringValue = ""
        nodeSearchField?.currentEditor()?.string = ""
        nodeGrid.filter("")
        window?.contentView?.layoutSubtreeIfNeeded()
        _ = nodeGrid.reveal(node)
    }

    private func rulePage() {
        content.addArrangedSubview(makeSearchField(filter, prompt: T("Filter by Keyword"), preferredWidth: nil))
        addEmptyTableState()
        let list = RuleList()
        list.changeEnabled = { [weak self] id, enabled in
            self?.run { try await $0.setRuleEnabled(id, enabled: enabled) }
        }
        content.addArrangedSubview(list.scroll)
        list.scroll.heightAnchor.constraint(equalTo: contentScroll.contentView.heightAnchor, constant: -52).isActive = true
        ruleList = list
    }

    private func resources() {
        if inlineSettingsView == nil { geoDataForm() }
        if let result = geoDataUpdateResult() { content.addArrangedSubview(card(result)) }
    }

    private func geoDataFields(_ options: GeoDataOptions) -> [(String, String)] {
        [(T("GeoIP Database"), options.geoIP), (T("GeoSite Database"), options.geoSite),
         (T("MMDB Database"), options.mmdb), (T("ASN Database"), options.asn)]
    }

    private func geoDataForm() {
        let options = model.geoDataOptions
        let fields = geoDataFields(options).map { title, value in
            (title, networkInput(title, value, placeholder: "https://", width: SettingsControlWidth.extended))
        }
        let mode = networkSegments(T("GeoData Format"), ["db", "dat"], selected: options.datMode ? 1 : 0,
                                   width: 132)
        let auto = networkDraftSwitch(T("Automatic GeoData Updates"), enabled: options.autoUpdate)
        let hours = networkInput(T("GeoData Update Interval (Hours)"), String(options.updateIntervalHours ?? 24),
                                 placeholder: "24", width: SettingsControlWidth.numeric)
        let intervalRow = settingRow(T("GeoData Update Interval (Hours)"), trailing: [hours])
        intervalRow.isHidden = !options.autoUpdate
        geoDataAutoSwitch = auto
        geoDataIntervalRow = intervalRow
        let readOptions = { () throws -> GeoDataOptions in
            var next = options
            let urls = fields.map { $0.1.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            next.geoIP = urls[0]
            next.geoSite = urls[1]
            next.mmdb = urls[2]
            next.asn = urls[3]
            next.datMode = mode.selectedSegment == 1
            next.autoUpdate = auto.state == .on
            let field = hours.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.autoUpdate || Int(field).map({ (1...8760).contains($0) }) == true else {
                throw AppError(T("Enter a GeoData update interval from 1 to 8760 hours."))
            }
            if next.autoUpdate { next.updateIntervalHours = Int(field) }
            return next
        }
        let update = iconButton("arrow.clockwise", T("Update GeoData Now")) { [weak self] in
            self?.window?.makeFirstResponder(nil)
            self?.run { try await $0.updateGeoData(using: readOptions()) }
        }
        geoDataUpdateButton = update
        let sourceRows = fields.map { settingRow($0.0, trailing: [$0.1]) }
        addInlineSettings(sections: [
            settingsGroup(T("GeoData Format"), [settingRow(T("Format"), trailing: [mode])]),
            settingsGroup(T("Download Addresses"), sourceRows),
            settingsGroup(T("Updates"), [
                settingRow(T("Automatic GeoData Updates"), trailing: [auto]),
                intervalRow,
                settingRow(T("Manual Update"), trailing: [update])
            ])
        ]) { [model] in
            let options = try readOptions()
            guard options != model.geoDataOptions else { return }
            try await model.savePageOptions { $0.geoDataOptions = options }
        }
    }

    private func geoDataUpdateResult() -> NSView? {
        switch model.geoDataUpdate {
        case .none, .updating: return nil
        case .succeeded(let date):
            let text = Date().timeIntervalSince(date) < 60 ? T("Resource updated just now.")
                : String.localizedStringWithFormat(T("Updated %@"), relativeDate(date))
            let result = secondary(text)
            result.textColor = accent
            return result
        case .failed(let error):
            let result = wrappingLabel(String.localizedStringWithFormat(T("Update failed: %@"), error))
            result.textColor = .systemRed
            return result
        }
    }

    private func overrides() {
        if model.settings.overrides.isEmpty { empty(T("There are no YAML overrides yet.")); return }
        addCardGrid(model.settings.overrides.enumerated().map { overrideCard($0.element, index: $0.offset) })
    }

    private func overrideCard(_ override: Override, index: Int) -> NSView {
        let editContents: () -> Void = { [weak self] in self?.editOverrideContents(override) }
        let title = cardTitle(override.name) { editContents() }
        let menuTitle = T("Override Actions")
        let items: (NSMenu) -> Void = { [weak self] menu in
            guard let self else { return }
            menu.addItem(ActionMenuItem(T("Rename")) { [weak self] in self?.renameOverride(override) })
            menu.addItem(ActionMenuItem(T("Edit Contents")) { editContents() })
            menu.addItem(.separator())
            let earlier = ActionMenuItem(T("Move Earlier")) { [weak self] in
                self?.run { try await $0.moveOverride(override.id, by: -1) }
            }
            earlier.isEnabled = index > 0
            menu.addItem(earlier)
            let later = ActionMenuItem(T("Move Later")) { [weak self] in
                self?.run { try await $0.moveOverride(override.id, by: 1) }
            }
            later.isEnabled = index + 1 < self.model.settings.overrides.count
            menu.addItem(later)
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(T("Remove")) { [weak self] in self?.confirmRemoval(override) })
        }
        let more = menuButton("ellipsis", title: menuTitle, items: items)
        more.isEnabled = !model.busy
        let toggle = StatusSwitch(on: override.global) { [weak self] in
            var item = override
            item.global.toggle()
            self?.run { try await $0.saveOverride(item) }
        }
        toggle.isEnabled = !model.busy
        toggle.setAccessibilityLabel(T("Global"))
        let count = model.settings.profiles.filter { $0.overrideIDs.contains(override.id) }.count
        let scope = secondary(String.localizedStringWithFormat(T("Bound Profiles · %lld"), Int64(count)))
        scope.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scope.toolTip = scope.stringValue
        let access = preferenceMenu(label: T("Apply With"),
                                    selected: (override.accessScope ?? .both).rawValue,
                                    action: #selector(changeOverrideAccess(_:)),
                                    items: OverrideAccessScope.allCases.map { ($0.rawValue, $0.title) })
        access.identifier = NSUserInterfaceItemIdentifier(override.id.uuidString)
        access.isEnabled = !model.busy
        let view = card(stack([
            row([title, spacer(), more], spacing: 2),
            row([badge("YAML", color: mutedColor), scope, spacer(), secondary(T("Global")), toggle], spacing: 6),
            row([secondary(T("Apply With")), spacer(), access], spacing: 4)
        ], spacing: 8))
        view.heightAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        if !model.busy {
            view.contextMenuProvider = {
                let menu = NSMenu(title: menuTitle)
                menu.autoenablesItems = false
                items(menu)
                return menu
            }
            view.primaryAction = { editContents() }
            view.requiredClicks = 2
        }
        return view
    }

    @objc private func changeOverrideAccess(_ sender: NSPopUpButton) {
        guard let rawID = sender.identifier?.rawValue, let id = UUID(uuidString: rawID),
              var item = model.settings.overrides.first(where: { $0.id == id }),
              let rawScope = sender.selectedItem?.representedObject as? String,
              let scope = OverrideAccessScope(rawValue: rawScope),
              scope != (item.accessScope ?? .both) else { return }
        item.accessScope = scope == .both ? nil : scope
        run { try await $0.saveOverride(item) }
    }

    private func kernel() {
        let version = label(model.version.isEmpty ? "—" : model.version, size: 14, weight: .medium)
        let release = badge(T("Official Stable"), color: accent)
        release.toolTip = T("MetaCubeX Official Stable")
        let update = action(T("Update"), context: T("Update Core")) { $0.updateCore() }
        let updateProxy = coreUpdateProxyMenu()
        let memory = label(memoryText, size: 14, weight: .medium)
        memoryInPage = memory
        let state = label(model.transitioning ? T("Restarting…") : model.running ? T("Running") : T("Stopped"), size: 14)
        state.textColor = model.running ? accent : mutedColor
        let restart = action(T("Restart"), context: T("Restart Core")) { $0.restart() }
        content.insertArrangedSubview(settingsGroup(T("Runtime Status"), [
            settingRow(T("Status"), trailing: [state, restart]),
            settingRow(T("Core Version"), trailing: [release, version, update]),
            settingRow(T("Update Proxy"), trailing: [updateProxy]),
            settingRow(T("Core Memory"), trailing: [memory])
        ]), at: 0)
        if let result = coreUpdateResult() {
            content.insertArrangedSubview(card(result), at: 1)
        }
        if inlineSettingsView == nil { kernelOptionsForm() }
    }

    private func coreUpdateProxyMenu() -> NSPopUpButton {
        let selected = model.settings.effectiveCoreUpdateProxy
        let menu = SelectionButton(label: T("Update Proxy"))
        for proxy in CoreUpdateProxy.allCases {
            menu.addItem(withTitle: proxy.title)
            menu.lastItem?.representedObject = proxy.rawValue
        }
        if let index = CoreUpdateProxy.allCases.firstIndex(of: selected) {
            menu.selectItem(at: index)
        }
        menu.widthAnchor.constraint(equalToConstant: SettingsControlWidth.menu).isActive = true
        menu.isEnabled = !model.busy
        menu.target = self
        menu.action = #selector(changeCoreUpdateProxy(_:))
        return menu
    }

    @objc private func changeCoreUpdateProxy(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let proxy = CoreUpdateProxy(rawValue: raw),
              proxy != model.settings.effectiveCoreUpdateProxy else { return }
        run { try await $0.setCoreUpdateProxy(proxy) }
    }

    private func coreUpdateResult() -> NSView? {
        switch model.coreUpdate {
        case .none, .updating: return nil
        case .upToDate(let tag):
            let result = secondary(String.localizedStringWithFormat(T("Mihomo is already up to date (%@)."), tag))
            result.textColor = mutedColor
            return result
        case .succeeded(let tag):
            let result = secondary(String.localizedStringWithFormat(T("Mihomo updated to %@."), tag))
            result.textColor = accent
            return result
        case .failed(let error):
            let result = wrappingLabel(String.localizedStringWithFormat(T("Update failed: %@"), error))
            result.textColor = .systemRed
            return result
        }
    }

    private var kernelPortTitles: [String] {
        [T("Mixed Port"), T("SOCKS Port"), T("HTTP Port"), T("Redir Port")]
    }

    private func kernelOptionsForm() {
        let options = model.kernelOptions
        let titles = kernelPortTitles
        let values = [options.mixedPort, options.socksPort, options.httpPort, options.redirPort]
        let defaults = [model.core.mixedPort, 7891, 7892, 7893]
        let fields = values.enumerated().map { index, port in
            let text = port.map { String($0 == 0 ? defaults[index] : $0) } ?? ""
            return networkInput(titles[index], text, placeholder: String(defaults[index]), width: SettingsControlWidth.numeric)
        }
        let enabled = values.enumerated().map { index, port in
            networkDraftSwitch(T("Enable") + " " + titles[index], enabled: port != 0)
        }
        let address = networkInput(T("Controller Address"), options.controlPort.map { "127.0.0.1:\($0)" } ?? "",
                                   placeholder: "127.0.0.1:\(model.core.defaultController.port)")
        let token = NSSecureTextField(string: options.accessToken ?? "")
        token.controlSize = .large
        token.bezelStyle = .roundedBezel
        token.setAccessibilityLabel(T("Access Token"))
        token.placeholderString = T("Automatically generated")
        token.widthAnchor.constraint(equalToConstant: SettingsControlWidth.extended).isActive = true
        let plain = networkInput(T("Access Token"), "", placeholder: T("Automatically generated"), width: SettingsControlWidth.extended)
        plain.isHidden = true
        let tokenFields = row([token, plain], spacing: 0)
        let reveal = iconButton("eye", T("Show Access Token")) { [model] in
            if plain.isHidden {
                plain.stringValue = token.stringValue.isEmpty ? model.core.defaultController.secret : token.stringValue
                token.isHidden = true
                plain.isHidden = false
            } else {
                token.stringValue = plain.stringValue
                plain.isHidden = true
                token.isHidden = false
            }
        }
        let generate = iconButton("arrow.clockwise", T("Generate Access Token")) { [weak self] in
            let value = Mihomo.generatedToken()
            token.stringValue = value
            plain.stringValue = value
            self?.inlineSettingsForm?.schedule()
        }
        let ipv6 = networkDraftSwitch("IPv6", enabled: options.ipv6)
        let lan = networkDraftSwitch(T("Allow LAN Connections"), enabled: options.allowLAN)
        let addresses = iconButton("network", T("Show LAN Proxy Addresses")) { [weak self] in
            self?.showLANProxyAddresses()
        }
        let allow = entryList(T("Allowed IP Ranges"), options.allowedNetworks, placeholder: "192.168.1.0/24")
        let block = entryList(T("Blocked IP Ranges"), options.blockedNetworks, placeholder: "192.168.1.5/32")
        let auth = InlineEntryList(T("LAN Proxy Authentication"),
                                   values: (options.authentication ?? []).map {
                                       $0.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                                   }, placeholders: [T("Username"), T("Password")], secureColumn: 1)
        let prefixes = (options.skipAuthPrefixes ?? []).filter { !KernelOptions.localAuthExemptions.contains($0) }
        let skipAuth = entryList(T("Skip Authentication for IP Ranges"), prefixes, placeholder: "192.168.1.0/24")
        let unified = networkDraftSwitch(T("Unified Delay"), enabled: options.unifiedDelay ?? false)
        let concurrent = networkDraftSwitch(T("TCP Concurrent Connections"), enabled: options.tcpConcurrent ?? false)
        let selected = networkDraftSwitch(T("Remember Selected Nodes"), enabled: options.storeSelected ?? true)
        let fakeIP = networkDraftSwitch(T("Persist Fake IP"), enabled: options.storeFakeIP ?? false)
        let levels = KernelOptions.LogLevel.allCases
        let log = networkMenu(T("Core Log Level"), [T("Silent"), T("Error"), T("Warning"), T("Info"), T("Debug")],
                              selected: levels.firstIndex(of: options.logLevel ?? .info) ?? 3)
        let modes = KernelOptions.ProcessMode.allCases
        let process = networkMenu(T("Process Matching"), [T("Strict"), T("Off"), T("Always")],
                                  selected: modes.firstIndex(of: options.processMode ?? .always) ?? 2)
        let portRows = titles.enumerated().map { index, title in
            let random = iconButton("shuffle", T("Choose Available Port")) { [weak self, model] in
                let reserved = Set(fields.compactMap { Int($0.stringValue) }).union([model.core.apiPort, model.core.mixedPort])
                guard let port = try? Mihomo.availablePort(excluding: reserved) else { return }
                fields[index].stringValue = String(port)
                enabled[index].state = .on
                self?.inlineSettingsForm?.schedule()
            }
            return settingRow(title, trailing: [fields[index], random, enabled[index]])
        }
        addInlineSettings(sections: [
            settingsGroup(T("Proxy Listening Ports"), portRows),
            settingsGroup(T("Controller"), [
                settingRow(T("Controller Address"), trailing: [address]),
                settingRow(T("Access Token"), trailing: [tokenFields, reveal, generate]),
                secondary(T("The controller accepts local connections only."))
            ]),
            settingsGroup(T("LAN and Authentication"), [
                settingRow("IPv6", trailing: [ipv6]),
                settingRow(T("Allow LAN Connections"), trailing: [addresses, lan]),
                allow, block, auth, skipAuth
            ]),
            settingsGroup(T("Connections and Cache"), [
                settingRow(T("Unified Delay"), trailing: [unified]),
                settingRow(T("TCP Concurrent Connections"), trailing: [concurrent]),
                settingRow(T("Remember Selected Nodes"), trailing: [selected]),
                settingRow(T("Persist Fake IP"), trailing: [fakeIP])
            ]),
            settingsGroup(T("Diagnostics"), [
                settingRow(T("Core Log Level"), trailing: [log]),
                settingRow(T("Process Matching"), trailing: [process])
            ])
        ]) { [model] in
            var next = options
            let ports: [Int?] = try zip(fields, enabled).enumerated().map { index, pair in
                guard pair.1.state == .on else { return 0 }
                let text = pair.0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty && index == 0 { return nil }
                guard let port = Int(text), (1...65535).contains(port) else {
                    throw AppError(T("Enter a valid port number."))
                }
                return port
            }
            next.mixedPort = ports[0]
            next.socksPort = ports[1] ?? 0
            next.httpPort = ports[2] ?? 0
            next.redirPort = ports[3] ?? 0
            let endpoint = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if endpoint.isEmpty { next.controlPort = nil }
            else {
                let parts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, ["127.0.0.1", "localhost"].contains(parts[0]),
                      let port = Int(parts[1]), (1...65535).contains(port) else {
                    throw AppError(T("Enter a controller address such as 127.0.0.1:9090."))
                }
                next.controlPort = port
            }
            let key = plain.isHidden ? token.stringValue : plain.stringValue
            next.accessToken = key.isEmpty || (model.kernelOptions.accessToken == nil && key == model.core.defaultController.secret) ? nil : key
            next.ipv6 = ipv6.state == .on
            next.allowLAN = lan.state == .on
            next.allowedNetworks = allow.strings()
            next.blockedNetworks = block.strings()
            next.authentication = try auth.values().map { entry in
                guard !entry[0].contains(":") else {
                    throw AppError(T("A proxy username cannot contain a colon."))
                }
                return entry.joined(separator: ":")
            }
            next.skipAuthPrefixes = skipAuth.strings()
            next.unifiedDelay = unified.state == .on
            next.tcpConcurrent = concurrent.state == .on
            next.storeSelected = selected.state == .on
            next.storeFakeIP = fakeIP.state == .on
            next.logLevel = levels[log.indexOfSelectedItem]
            next.processMode = modes[process.indexOfSelectedItem]
            try await model.savePageOptions { $0.kernelOptions = next }
        }
    }

    private func showLANProxyAddresses() {
        let network = NetworkDetails.current()
        let hosts = [network.ipv4, network.ipv6].compactMap { $0 }
        let options = model.kernelOptions
        let ports = [options.mixedPort ?? model.core.mixedPort, options.socksPort, options.httpPort]
        var fields: [NSView] = []
        for (title, port) in zip(kernelPortTitles.prefix(3), ports) where port > 0 {
            for host in hosts {
                let address = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
                let copy = iconButton("doc.on.doc", T("Copy Proxy Address")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(address, forType: .string)
                }
                fields.append(settingRow(title, trailing: [label(address), copy]))
            }
        }
        if fields.isEmpty { fields.append(wrappingLabel(T("No LAN proxy addresses are available."))) }
        if !model.running || !options.allowLAN { fields.insert(wrappingLabel(T("Enable LAN connections to use these addresses.")), at: 0) }
        sheet(title: T("LAN Proxy Addresses"), fields: fields, save: nil, operation: nil)
    }

    private func settingRow(_ title: String, trailing: [NSView]) -> NSView {
        let line = row([label(title, size: 16), spacer()] + trailing)
        line.heightAnchor.constraint(equalToConstant: TextButtonStyle.height).isActive = true
        return line
    }

    private func settingsGroup(_ title: String, _ fields: [NSView]) -> NSView {
        card(stack([label(title, size: 14, weight: .semibold), divider()] + fields, spacing: 8))
    }

    private func systemProxyPage() {
        let message = model.tun ? T("Turn off TUN before enabling System Proxy.")
            : model.kernelProxyPort == 0 ? T("Enable a mixed or HTTP port to use System Proxy.")
            : T("Turning off the proxy or quitting restores the previous settings.")
        content.insertArrangedSubview(settingsGroup(T("Runtime Status"), [
            settingRow(T(model.proxyEnabled ? "Enabled" : "Disabled"),
                       trailing: [makeSwitch(.system, enabled: model.proxyEnabled)]),
            networkValue(T("Proxy Port"), model.kernelProxyPort > 0 ? String(model.kernelProxyPort) : "—"),
            wrappingLabel(message),
            wrappingLabel(T("System Proxy and TUN share one authorization per run of Clash Mini."))
        ]), at: 0)
        if inlineSettingsView == nil { systemProxyForm() }
    }

    private func tunnelPage() {
        let message = !model.canToggleTUN && !model.busy ? T("Turn off System Proxy before enabling TUN.")
            : T("Clash Mini restores TUN on launch if it was left on. macOS administrator authorization is required.")
        var rows = [
            settingRow(T(model.tun ? "Enabled" : "Disabled"), trailing: [makeSwitch(.tun, enabled: model.tun)]),
            wrappingLabel(message)
        ]
        if !model.tun && model.settings.restoreTUNOnLaunch == true {
            let title = T("Restore TUN on Launch")
            let restore = StatusSwitch(on: true) { [weak self] in self?.run { try $0.clearTUNRestorePreference() } }
            restore.setAccessibilityLabel(title)
            restore.toolTip = T("Stop Restoring TUN")
            restore.isEnabled = !model.busy
            rows.append(settingRow(title, trailing: [restore]))
        }
        content.insertArrangedSubview(settingsGroup(T("Status and Authorization"), rows), at: 0)
        if inlineSettingsView == nil { tunnelForm() }
    }

    private func loginItemRow() -> NSView {
        let service = SMAppService.mainApp
        let status = service.status
        displayedLoginItemStatus = status
        let enabled = status == .enabled
        let toggle = StatusSwitch(on: enabled) { [weak self] in
            self?.run { _ in
                do {
                    if service.status == .enabled { try service.unregister() }
                    else if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                    else { try service.register() }
                } catch {
                    if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                    else { throw error }
                }
            }
        }
        let title = T("Launch at Login")
        toggle.setAccessibilityLabel(title)
        toggle.toolTip = T(status == .requiresApproval ? "Login Item Needs Approval" : enabled ? "Disable Login Launch" : "Enable Login Launch")
        toggle.isEnabled = !model.busy && status != .requiresApproval
        let launch = settingRow(title, trailing: [toggle])
        guard status == .requiresApproval else { return launch }
        let settings = action(T("Open"), context: T("Open Login Items")) { _ in SMAppService.openSystemSettingsLoginItems() }
        return stack([launch, settingRow(T("Login Item Needs Approval"), trailing: [settings])], spacing: 8)
    }

    private func overrideSettingsHeader(_ page: Page, enabled: Bool) {
        let controls = settingRow(T(enabled ? "Enabled" : "Disabled"), trailing: [makeSwitch(page, enabled: enabled)])
        content.insertArrangedSubview(settingsGroup(T("Status"), [controls]), at: 0)
    }

    private func dnsSettingsPage() {
        overrideSettingsHeader(.dns, enabled: model.settings.dns)
        if inlineSettingsView == nil { dnsForm() }
        if Configuration.requiresDNSProtection(model.settings) && !model.settings.dns {
            content.addArrangedSubview(card(wrappingLabel(T("The current profile provides its own DNS policy."))))
        }
    }

    private func dnsMappingTitle(_ value: DNSOptions.Mapping) -> String {
        switch value {
        case .fakeIP: return T("Fake IP")
        case .realIP: return T("Real IP")
        case .normal: return T("No Mapping")
        }
    }

    private func dnsFilterTitle(_ value: DNSOptions.Filter) -> String {
        switch value {
        case .blacklist: return T("Blacklist")
        case .whitelist: return T("Whitelist")
        case .rule: return T("Rule")
        }
    }

    private func dnsForm() {
        let options = model.dnsOptions
        let enabled = networkDraftSwitch(T("Enable DNS"), enabled: options.enabled)
        let protection = networkDraftSwitch(T("Protect Profile DNS"), enabled: options.automaticProtection)
        let mappings = DNSOptions.Mapping.allCases
        let mapping = networkMenu(T("DNS Mapping Mode"), mappings.map(dnsMappingTitle),
                                  selected: mappings.firstIndex(of: options.mapping) ?? 0)
        let range = networkInput(T("Fake IP Range"), options.range, placeholder: "198.18.0.1/16")
        let filters = DNSOptions.Filter.allCases
        let filter = networkMenu(T("Fake IP Filter Mode"), filters.map(dnsFilterTitle),
                                 selected: filters.firstIndex(of: options.filter) ?? 0)
        let domains = entryList(T("Fake IP Filter Entries"), options.domains, placeholder: "+.lan")
        let advanced = options.advanced ?? DNSOptions.Advanced()
        let ipv6 = networkDraftSwitch(T("Resolve IPv6"), enabled: advanced.ipv6)
        let rules = networkDraftSwitch(T("DNS Follows Routing Rules"), enabled: advanced.respectRules)
        let systemHosts = networkDraftSwitch(T("Use System Hosts"), enabled: advanced.useSystemHosts)
        let useHosts = networkDraftSwitch(T("Use Custom Hosts"), enabled: advanced.useHosts)
        let usePolicy = networkDraftSwitch(T("Use DNS Server Policy"), enabled: advanced.usePolicy)
        let defaults = entryList(T("Bootstrap DNS Servers"), advanced.defaultServers, placeholder: "223.5.5.5")
        let proxy = entryList(T("Proxy Node DNS Servers"), advanced.proxyServers, placeholder: "https://1.1.1.1/dns-query")
        let nameservers = entryList(T("DNS Servers"), options.nameservers, placeholder: "https://1.1.1.1/dns-query")
        let direct = entryList(T("Direct DNS Servers"), advanced.directServers, placeholder: "system")
        let fallback = entryList(T("Fallback DNS Servers"), advanced.fallbackServers, placeholder: "tls://8.8.4.4")
        let policy = mappingList(T("DNS Server Policy"), advanced.policy, valuePlaceholder: T("DNS Servers"))
        let hosts = mappingList(T("Custom Hosts"), advanced.hosts, valuePlaceholder: T("Host or IP Address"))
        let geo = networkDraftSwitch(T("Filter Fallback by GeoIP"), enabled: advanced.fallbackGeoIP)
        let country = networkInput(T("GeoIP Country Code"), advanced.fallbackCountry,
                                   placeholder: "CN", width: SettingsControlWidth.numeric)
        let networks = entryList(T("Fallback IP Ranges"), advanced.fallbackNetworks, placeholder: "240.0.0.0/4")
        let fallbackDomains = entryList(T("Fallback Domains"), advanced.fallbackDomains, placeholder: "+.example.com")
        let geoRow = settingRow(T("GeoIP Country Code"), trailing: [country])
        let fakeIPRows = [settingRow(T("Fake IP Range"), trailing: [range]),
                          settingRow(T("Fake IP Filter Mode"), trailing: [filter]), domains]
        addInlineSettings(sections: [
            settingsGroup(T("DNS Resolution Behavior"), [
                settingRow(T("Enable DNS"), trailing: [enabled]),
                settingRow(T("Protect Profile DNS"), trailing: [protection]),
                settingRow(T("Resolve IPv6"), trailing: [ipv6]),
                settingRow(T("DNS Follows Routing Rules"), trailing: [rules])
            ]),
            settingsGroup(T("Address Mapping"), [
                settingRow(T("DNS Mapping Mode"), trailing: [mapping])
            ] + fakeIPRows),
            settingsGroup(T("Resolver Servers"), [defaults, nameservers, proxy, direct]),
            settingsGroup(T("Domain Policy and Hosts"), [
                settingRow(T("Use DNS Server Policy"), trailing: [usePolicy]), policy,
                settingRow(T("Use System Hosts"), trailing: [systemHosts]),
                settingRow(T("Use Custom Hosts"), trailing: [useHosts]), hosts
            ]),
            settingsGroup(T("Fallback Resolution"), [
                fallback, settingRow(T("Filter Fallback by GeoIP"), trailing: [geo]),
                geoRow, networks, fallbackDomains
            ])
        ]) { [weak self, model] in
            guard let self else { return }
            var next = options
            next.enabled = enabled.state == .on
            next.automaticProtection = protection.state == .on
            next.mapping = mappings[mapping.indexOfSelectedItem]
            next.range = range.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            next.filter = filters[filter.indexOfSelectedItem]
            next.domains = domains.strings()
            next.nameservers = nameservers.strings()
            var detail = advanced
            detail.ipv6 = ipv6.state == .on
            detail.respectRules = rules.state == .on
            detail.useHosts = useHosts.state == .on
            detail.useSystemHosts = systemHosts.state == .on
            detail.usePolicy = usePolicy.state == .on
            detail.defaultServers = defaults.strings()
            detail.proxyServers = proxy.strings()
            detail.directServers = direct.strings()
            detail.fallbackServers = fallback.strings()
            detail.policy = try readMapping(policy)
            detail.hosts = try readMapping(hosts)
            detail.fallbackGeoIP = geo.state == .on
            detail.fallbackCountry = country.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            detail.fallbackNetworks = networks.strings()
            detail.fallbackDomains = fallbackDomains.strings()
            next.advanced = detail
            try await model.savePageOptions { $0.dnsOptions = next }
            fakeIPRows.forEach { $0.isHidden = next.mapping != .fakeIP }
        }
        fakeIPRows.forEach { $0.isHidden = options.mapping != .fakeIP }
    }

    private func entryList(_ title: String, _ values: [String], placeholder: String) -> InlineEntryList {
        InlineEntryList(title, values: values.map { [$0] }, placeholders: [placeholder])
    }

    private func mappingList(_ title: String, _ values: [String: [String]], valuePlaceholder: String) -> InlineEntryList {
        InlineEntryList(title, values: values.keys.sorted().map { [$0, (values[$0] ?? []).joined(separator: ", ")] },
                        placeholders: [T("Domain or Pattern"), valuePlaceholder])
    }

    private func readMapping(_ editor: InlineEntryList) throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for entry in editor.values() {
            let values = networkEntries(entry[1])
            guard !entry[0].isEmpty, !values.isEmpty, result[entry[0]] == nil else {
                throw AppError(T("Enter a unique domain and at least one value for each row."))
            }
            result[entry[0]] = values
        }
        return result
    }

    private func snifferSettingsPage() {
        overrideSettingsHeader(.sniff, enabled: model.settings.sniff)
        if inlineSettingsView == nil { snifferForm() }
    }

    private func snifferPortTitle(_ transport: SnifferOptions.Transport) -> String {
        String.localizedStringWithFormat(T("%@ Sniffing Ports"), transport.rawValue)
    }

    private func snifferForm() {
        let options = model.snifferOptions
        let enabled = networkDraftSwitch(T("Enable Domain Sniffing"), enabled: options.enabled)
        let destination = networkDraftSwitch(T("Override Destination"), enabled: options.overrideDestination)
        let mapping = networkDraftSwitch(T("Sniff Real IP Mappings"), enabled: options.forceDNSMapping)
        let pure = networkDraftSwitch(T("Sniff Unmapped IP Addresses"), enabled: options.parsePureIP)
        let entries = SnifferOptions.Transport.allCases.map { transport in
            let title = snifferPortTitle(transport)
            let field = networkInput(title, (options.ports[transport.rawValue] ?? []).joined(separator: ", "),
                                     placeholder: "443, 8080-8880", width: SettingsControlWidth.extended)
            return (transport, title, field)
        }
        let skipped = entryList(T("Skip Domain Sniffing"), options.skipDomains, placeholder: "+.push.apple.com")
        let forced = entryList(T("Force Domain Sniffing"), options.forceDomains, placeholder: "example.com")
        let source = entryList(T("Skip Sniffing for Source IP Ranges"), options.skipSource ?? [], placeholder: "192.168.1.0/24")
        let destinationRanges = entryList(T("Skip Sniffing for Destination IP Ranges"), options.skipDestination ?? [],
                                          placeholder: "172.16.0.0/12")
        addInlineSettings(sections: [
            settingsGroup(T("Sniffing Behavior"), [
                settingRow(T("Enable Domain Sniffing"), trailing: [enabled]),
                settingRow(T("Override Destination"), trailing: [destination]),
                settingRow(T("Sniff Real IP Mappings"), trailing: [mapping]),
                settingRow(T("Sniff Unmapped IP Addresses"), trailing: [pure])
            ]),
            settingsGroup(T("Protocols and Ports"), entries.map { settingRow($0.1, trailing: [$0.2]) }),
            settingsGroup(T("Domain Exceptions"), [skipped, forced]),
            settingsGroup(T("Excluded Networks"), [source, destinationRanges])
        ]) { [weak self, model] in
            guard let self else { return }
            var next = options
            next.enabled = enabled.state == .on
            next.overrideDestination = destination.state == .on
            next.forceDNSMapping = mapping.state == .on
            next.parsePureIP = pure.state == .on
            next.skipDomains = skipped.strings()
            next.forceDomains = forced.strings()
            next.skipSource = source.strings()
            next.skipDestination = destinationRanges.strings()
            for (transport, _, field) in entries {
                next.ports[transport.rawValue] = networkEntries(field.stringValue)
            }
            try await model.savePageOptions { $0.snifferOptions = next }
        }
    }

    private func addInlineSettings(sections: [NSView], apply: @escaping () async throws -> Void) {
        guard !model.busy else {
            empty(T("Working…"))
            return
        }
        let feedback = wrappingLabel("")
        feedback.isHidden = true
        let form = InlineSettingsForm(model: model, feedback: feedback, apply: apply)
        sections.forEach(form.bind)
        let view = stack([feedback] + sections)
        inlineSettingsView = view
        inlineSettingsForm = form
        content.addArrangedSubview(view)
    }

    private func networkValue(_ title: String, _ value: String) -> NSView {
        let field = secondary(value)
        field.toolTip = value
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return settingRow(title, trailing: [field])
    }

    private func systemProxyForm() {
        let options = model.proxyOptions
        let host = networkInput(T("Proxy Host"), options.host, placeholder: "127.0.0.1")
        let methods = SystemProxyOptions.Mode.allCases
        let method = networkSegments(T("System Proxy Method"), methods.map { $0 == .pac ? "PAC" : T("Manual") },
                                     selected: methods.firstIndex(of: options.mode) ?? 0, width: SettingsControlWidth.menu)
        let bypass = InlineEntryList(T("Proxy Bypass"), values: options.bypass.map { [$0] },
                                     placeholders: ["192.168.0.0/16"], defaults: SystemProxyOptions.defaultBypass)
        let pac = action(T("Edit"), context: T("Edit PAC Script")) { $0.editSystemPAC() }
        let bypassGroup = settingsGroup(T("Proxy Exceptions"), [bypass])
        let pacGroup = settingsGroup(T("PAC Script"), [settingRow(T("Custom Script"), trailing: [pac])])
        let visibility: (SystemProxyOptions.Mode) -> Void = { [weak bypassGroup, weak pacGroup] mode in
            bypassGroup?.isHidden = mode == .pac
            pacGroup?.isHidden = mode != .pac
        }
        visibility(options.mode)
        addInlineSettings(sections: [
            settingsGroup(T("Connection Method"), [
                settingRow(T("System Proxy Method"), trailing: [method]),
                settingRow(T("Proxy Host"), trailing: [host])
            ]),
            bypassGroup, pacGroup
        ]) { [model] in
            var next = model.proxyOptions
            next.host = host.stringValue
            next.mode = methods[method.selectedSegment]
            next.bypass = bypass.strings()
            try await model.saveSystemProxyOptions(next)
            visibility(next.mode)
        }
    }

    private func editSystemPAC() {
        do {
            let script = try model.proxyOptions.editablePAC()
            edit(title: T("Edit PAC Script"), yaml: script) { [model] _, value in
                var next = model.proxyOptions
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                next.customPAC = normalized.isEmpty ? nil : normalized
                try await model.saveSystemProxyOptions(next)
            }
        } catch { alert(error) }
    }

    private func tunnelForm() {
        let options = model.tunnelOptions
        let stacks = TunnelOptions.Stack.allCases
        let stackMenu = networkSegments(T("TUN Stack"), stacks.map(tunnelStackTitle),
                                        selected: stacks.firstIndex(of: options.stack) ?? 0, width: SettingsControlWidth.text)
        let dns = networkDraftSwitch(T("Automatically Set System DNS"), enabled: options.configuresSystemDNS)
        let device = networkInput(T("TUN Interface"), options.device, placeholder: "utun1500")
        let mtu = networkInput("MTU", String(options.mtu), placeholder: "1500", width: SettingsControlWidth.numeric)
        let intercept = networkInput(T("DNS Interception"), options.dnsHijack.joined(separator: ", "),
                                     placeholder: "any:53", width: SettingsControlWidth.extended)
        let exclude = entryList(T("Excluded Networks"), options.excludedRoutes, placeholder: "172.20.0.0/16")
        let strict = networkDraftSwitch(T("Strict Routing"), enabled: options.strictRoute)
        let route = networkDraftSwitch(T("Automatic Routing"), enabled: options.autoRoute)
        let detect = networkDraftSwitch(T("Auto-detect Outbound Interface"), enabled: options.autoDetectInterface)
        addInlineSettings(sections: [
            settingsGroup(T("Interface Settings"), [
                settingRow(T("TUN Stack"), trailing: [stackMenu]),
                settingRow(T("TUN Interface"), trailing: [device]),
                settingRow("MTU", trailing: [mtu])
            ]),
            settingsGroup(T("Routing and Exclusions"), [
                settingRow(T("Automatic Routing"), trailing: [route]),
                settingRow(T("Strict Routing"), trailing: [strict]),
                settingRow(T("Auto-detect Outbound Interface"), trailing: [detect]),
                exclude
            ]),
            settingsGroup(T("DNS"), [
                settingRow(T("Automatically Set System DNS"), trailing: [dns]),
                settingRow(T("DNS Interception"), trailing: [intercept])
            ])
        ]) { [weak self, model] in
            guard let self else { return }
            guard let size = Int(mtu.stringValue.trimmingCharacters(in: .whitespaces)) else {
                throw AppError(T("Enter an MTU from 1 to 65535."))
            }
            var next = options
            next.stack = stacks[stackMenu.selectedSegment]
            next.device = device.stringValue.trimmingCharacters(in: .whitespaces)
            next.automaticDNS = dns.state == .on
            next.strictRoute = strict.state == .on
            next.autoRoute = route.state == .on
            next.autoDetectInterface = detect.state == .on
            next.mtu = size
            next.dnsHijack = networkEntries(intercept.stringValue)
            next.excludedRoutes = exclude.strings()
            try await model.savePageOptions { $0.tunnelOptions = next }
        }
    }

    private func networkInput(_ title: String, _ value: String, placeholder: String,
                              width: CGFloat? = SettingsControlWidth.text) -> NSTextField {
        let field = NSTextField(string: value)
        field.controlSize = .large
        field.bezelStyle = .roundedBezel
        field.cell?.isScrollable = true
        field.placeholderString = placeholder
        field.setAccessibilityLabel(title)
        if let width { field.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return field
    }

    private func networkMenu(_ title: String, _ options: [String], selected: Int) -> NSPopUpButton {
        let menu = SelectionButton(label: title)
        menu.addItems(withTitles: options)
        menu.selectItem(at: selected)
        menu.widthAnchor.constraint(equalToConstant: SettingsControlWidth.menu).isActive = true
        return menu
    }

    private func networkSegments(_ title: String, _ options: [String], selected: Int, width: CGFloat) -> NSSegmentedControl {
        let control = ProxyModeControl(labels: options, trackingMode: .selectOne, target: nil, action: nil)
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.controlSize = .small
        control.selectedSegment = selected
        control.setAccessibilityLabel(title)
        control.widthAnchor.constraint(equalToConstant: width).isActive = true
        return control
    }

    private func networkDraftSwitch(_ title: String, enabled: Bool) -> NSSwitch {
        let toggle = AppSwitch(on: enabled)
        toggle.setAccessibilityLabel(title)
        return toggle
    }

    private func networkEntries(_ input: String, separators: String = ",，\n") -> [String] {
        var seen = Set<String>()
        return input.components(separatedBy: CharacterSet(charactersIn: separators))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func tunnelStackTitle(_ stack: TunnelOptions.Stack) -> String {
        switch stack {
        case .gvisor: return "gVisor"
        case .mixed: return "Mixed"
        case .system: return "System"
        case .mips: return "Mips"
        }
    }

    private func appSettings() {
        let language = preferenceMenu(label: T("Language"), selected: AppLanguage.preference.rawValue,
                                      action: #selector(changeLanguage(_:)), items: [
            (AppLanguage.system.rawValue, T("Automatic")),
            (AppLanguage.simplifiedChinese.rawValue, T("Simplified Chinese Name")),
            (AppLanguage.english.rawValue, T("English Name"))
        ])
        let appearance = preferenceMenu(label: T("Background Appearance"), selected: BackgroundAppearance.preference.rawValue,
                                        action: #selector(changeBackground(_:)), items: [
            (BackgroundAppearance.automatic.rawValue, T("Automatic")),
            (BackgroundAppearance.dark.rawValue, T("Dark")),
            (BackgroundAppearance.light.rawValue, T("Light"))
        ])
        languageMenu = language
        backgroundMenu = appearance
        let showMenu = networkDraftSwitch(T("Show Menu Bar Icon"), enabled: model.settings.showStatusMenu != false)
        showMenu.target = self
        showMenu.action = #selector(changeStatusMenu(_:))
        showMenu.isEnabled = !model.busy
        let systemDNS = networkDraftSwitch(T("Use System DNS in Direct Mode"), enabled: model.settings.useSystemDNSInDirectMode == true)
        systemDNS.target = self
        systemDNS.action = #selector(changeDirectDNS(_:))
        systemDNS.isEnabled = !model.busy
        let subscriptionUpdates = networkDraftSwitch(T("Update Subscriptions on Launch"),
                                                     enabled: model.settings.updatesSubscriptionsOnLaunch)
        subscriptionUpdates.target = self
        subscriptionUpdates.action = #selector(changeSubscriptionUpdatesOnLaunch(_:))
        subscriptionUpdates.isEnabled = !model.busy
        let frequency = preferenceMenu(label: T("Subscription Update Frequency"),
                                       selected: model.settings.subscriptionUpdateFrequency.map { String($0.rawValue) } ?? "",
                                       action: #selector(changeSubscriptionFrequency(_:)), items: [
            ("", T("Per Subscription")),
            (String(SubscriptionUpdateFrequency.hourly.rawValue), T("Every Hour")),
            (String(SubscriptionUpdateFrequency.everySixHours.rawValue), T("Every 6 Hours")),
            (String(SubscriptionUpdateFrequency.everyTwelveHours.rawValue), T("Every 12 Hours")),
            (String(SubscriptionUpdateFrequency.daily.rawValue), T("Every Day")),
            (String(SubscriptionUpdateFrequency.weekly.rawValue), T("Every Week"))
        ])
        frequency.isEnabled = !model.busy
        frequency.toolTip = T("Applies to automatic updates. Fixed intervals set per subscription take priority.")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let versionLabel = label(build.map { "\(version) (\($0))" } ?? version, size: 13)
        content.addArrangedSubview(settingsGroup(T("Appearance and Language"), [
            settingRow(T("Language"), trailing: [language]),
            settingRow(T("Background Appearance"), trailing: [appearance]),
            settingRow(T("Show Menu Bar Icon"), trailing: [showMenu])
        ]))
        content.addArrangedSubview(settingsGroup(T("Startup and Updates"), [
            loginItemRow(),
            settingRow(T("Update Subscriptions on Launch"), trailing: [subscriptionUpdates]),
            settingRow(T("Subscription Update Frequency"), trailing: [frequency])
        ]))
        content.addArrangedSubview(settingsGroup(T("Network"), [
            settingRow(T("Use System DNS in Direct Mode"), trailing: [systemDNS])
        ]))
        content.addArrangedSubview(settingsGroup(T("About"), [
            settingRow(T("Application Version"), trailing: [versionLabel])
        ]))
    }

    @objc private func changeStatusMenu(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        run { try $0.saveAppPreferences { $0.showStatusMenu = enabled } }
    }

    @objc private func changeSubscriptionUpdatesOnLaunch(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        run { try $0.saveAppPreferences { $0.updatesSubscriptionsOnLaunch = enabled } }
    }

    @objc private func changeSubscriptionFrequency(_ sender: NSPopUpButton) {
        let frequency = (sender.selectedItem?.representedObject as? String)
            .flatMap(Int.init).flatMap(SubscriptionUpdateFrequency.init(rawValue:))
        run { try $0.saveAppPreferences { $0.subscriptionUpdateFrequency = frequency } }
    }

    @objc private func changeDirectDNS(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        run { model in
            if model.settings.mode == "direct" {
                var draft = model.settings
                draft.useSystemDNSInDirectMode = enabled
                try await model.commit(draft)
            } else {
                try model.saveAppPreferences { $0.useSystemDNSInDirectMode = enabled }
            }
        }
    }

    private func preferenceMenu(label: String, selected: String, action: Selector,
                                items: [(value: String, title: String)]) -> NSPopUpButton {
        let menu = SelectionButton(label: label)
        menu.widthAnchor.constraint(equalToConstant: SettingsControlWidth.menu).isActive = true
        for item in items {
            menu.addItem(withTitle: item.title)
            menu.lastItem?.representedObject = item.value
        }
        menu.select(menu.itemArray.first { $0.representedObject as? String == selected })
        menu.target = self
        menu.action = action
        return menu
    }

    @objc private func changeLanguage(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String,
              let choice = AppLanguage(rawValue: value), choice != .preference else { return }
        AppLanguage.preference = choice
        settingsButton?.setAccessibilityLabel(Page.settings.title)
        settingsButton?.toolTip = Page.settings.title
        languageChanged?()
        redraw()
        window?.makeFirstResponder(languageMenu)
    }

    @objc private func changeBackground(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String,
              let choice = BackgroundAppearance(rawValue: value), choice != .preference else { return }
        BackgroundAppearance.preference = choice
        NSApp.appearance = choice.appearance
        refreshAppearance()
        window?.makeFirstResponder(backgroundMenu)
    }

    private func logPage() {
        let options = LogLevelFilter.allCases
        let levels = logFilterMenu(options.map(\.title),
                                   selected: options.firstIndex(of: logLevel) ?? 0, title: T("Minimum Log Level"),
                                   width: 112, action: #selector(changeLogFilter(_:)))
        let pauseTitle = pausedLogs == nil ? T("Pause Logs") : T("Resume Logs")
        weak var pauseButton: ActionButton?
        let pause = iconButton("pause.fill", pauseTitle) { [weak self] in
            guard let self, let pauseButton else { return }
            pausedLogs = pausedLogs == nil ? model.logs : nil
            updateLogPauseButton(pauseButton)
            updateTable()
        }
        pauseButton = pause
        updateLogPauseButton(pause)
        pause.isEnabled = !model.busy

        let search = makeSearchField(filter, prompt: T("Filter by Keyword"), preferredWidth: nil)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let clear = iconButton("trash", T("Clear Logs")) { [weak self] in
            guard let self else { return }
            if pausedLogs != nil { pausedLogs = [] }
            model.clearLogs()
            logRefresh?.cancel()
            logRefresh = nil
            updateTable()
        }
        clear.contentTintColor = .systemRed
        clear.isEnabled = !model.busy
        content.addArrangedSubview(row([search, levels, pause, clear]))
        addEmptyTableState()
        addLogTable(filteredLogs())
    }

    private func logFilterMenu(_ options: [String], selected: Int, title: String, width: CGFloat,
                               action: Selector) -> NSPopUpButton {
        let menu = SelectionButton(label: title)
        menu.widthAnchor.constraint(equalToConstant: width).isActive = true
        menu.addItems(withTitles: options)
        menu.selectItem(at: selected)
        menu.target = self
        menu.action = action
        return menu
    }

    private func updateLogPauseButton(_ button: ActionButton) {
        let paused = pausedLogs != nil
        let title = T(paused ? "Resume Logs" : "Pause Logs")
        button.style(paused ? .prominentIcon : .icon)
        button.setSymbol(paused ? "play.fill" : "pause.fill")
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.setAccessibilityValue(paused)
    }

    private func configureConnectionPane() {
        pin(connectionList.scroll, connectionPane, inset: 8)
        connectionList.open = { [weak self] in self?.showConnection($0) }
        connectionList.remove = { [weak self] in self?.removeConnections(ids: [$0]) }
        connectionEmptyLabel.font = .systemFont(ofSize: 13)
        connectionEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        connectionPane.addSubview(connectionEmptyLabel)
        NSLayoutConstraint.activate([
            connectionEmptyLabel.centerXAnchor.constraint(equalTo: connectionPane.centerXAnchor),
            connectionEmptyLabel.topAnchor.constraint(equalTo: connectionPane.topAnchor, constant: 28)
        ])
    }

    private func buildConnectionToolbar() {
        let totals = secondary("")
        totals.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        connectionTotalsLabel = totals
        let view = iconButton("tablecells", T("Show Connection Table")) { [weak self] in
            guard let self else { return }
            compactConnections.toggle()
            updateConnectionPage()
        }
        connectionViewButton = view
        let pause = iconButton("pause.fill", T("Pause Connections")) { [weak self] in
            guard let self else { return }
            pausedConnections = pausedConnections == nil ? model.connectionActivity : nil
            updateConnectionPage()
        }
        connectionPauseButton = pause
        let bulk = iconButton("xmark", T("Disconnect All")) { [weak self] in
            guard let self else { return }
            let filtered = !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            removeConnections(ids: filtered ? displayedConnections.map(\.id) : nil)
        }
        connectionBulkButton = bulk
        for item in [totals, view, pause, bulk] { headerActions.addArrangedSubview(item) }

        let tabs = ProxyModeControl(labels: [T("Active Connections Tab"), T("Closed")], trackingMode: .selectOne,
                                   target: self, action: #selector(changeConnectionTab(_:)))
        tabs.underlined = true
        tabs.segmentStyle = .rounded
        tabs.segmentDistribution = .fillEqually
        tabs.widthAnchor.constraint(equalToConstant: 178).isActive = true
        tabs.setAccessibilityLabel(T("Connection Status"))
        connectionTabs = tabs
        let search = makeSearchField(filter, prompt: T("Filter by Keyword"), preferredWidth: nil)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let sorts = ConnectionSort.allCases
        let sorting = logFilterMenu(sorts.map { T($0.rawValue) }, selected: sorts.firstIndex(of: connectionSort) ?? 0,
                                    title: T("Sort Connections"), width: 132, action: #selector(changeConnectionSort(_:)))
        let direction = iconButton("arrow.down", T("Descending")) { [weak self] in
            guard let self else { return }
            connectionAscending.toggle()
            connectionList.scrollToTop()
            updateConnectionPage()
        }
        connectionDirectionButton = direction
        secondaryToolbar.addArrangedSubview(padded(row([tabs, search, sorting, direction]), 8))
        secondaryToolbar.addArrangedSubview(divider())
        fillWidth(secondaryToolbar)
        updateConnectionPage()
    }

    @objc private func changeConnectionTab(_ sender: NSSegmentedControl) {
        activeConnectionTab = sender.selectedSegment == 0
        connectionList.scrollToTop()
        updateConnectionPage()
    }

    @objc private func changeConnectionSort(_ sender: NSPopUpButton) {
        guard ConnectionSort.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        connectionSort = ConnectionSort.allCases[sender.indexOfSelectedItem]
        connectionList.scrollToTop()
        updateConnectionPage()
    }

    private func updateConnectionPage() {
        let snapshot = pausedConnections ?? model.connectionActivity
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let paused = pausedConnections != nil
        let busy = model.busy || (activeConnectionTab && !model.running)
        let key = ConnectionRenderState(revision: snapshot.revision, query: query, sort: connectionSort,
                                        ascending: connectionAscending, active: activeConnectionTab,
                                        paused: paused, compact: compactConnections, busy: busy)
        guard connectionRenderState != key else { return }
        connectionRenderState = key
        let entries = activeConnectionTab ? snapshot.active : snapshot.closed
        displayedConnections = (query.isEmpty ? entries : entries.filter { $0.matches(query) }).sorted { lhs, rhs in
            let a = connectionSort.value(lhs)
            let b = connectionSort.value(rhs)
            if a == b { return lhs.id < rhs.id }
            return connectionAscending ? a < b : a > b
        }
        let totals = "↑ \(connectionBytes(snapshot.uploaded))   ↓ \(connectionBytes(snapshot.downloaded))"
        if let field = connectionTotalsLabel, field.stringValue != totals { field.stringValue = totals }
        if let tabs = connectionTabs {
            let labels = [T("Active Connections Tab") + " " + snapshot.active.count.formatted(),
                          T("Closed") + " " + snapshot.closed.count.formatted()]
            for (index, label) in labels.enumerated() where tabs.label(forSegment: index) != label {
                tabs.setLabel(label, forSegment: index)
            }
            let selected = activeConnectionTab ? 0 : 1
            if tabs.selectedSegment != selected {
                tabs.selectedSegment = selected
                tabs.needsDisplay = true
            }
        }
        updateConnectionButton(connectionViewButton, symbol: compactConnections ? "list.bullet" : "tablecells",
                               title: T(compactConnections ? "Show Connection Cards" : "Show Connection Table"))
        updateConnectionButton(connectionPauseButton, symbol: paused ? "play.fill" : "pause.fill",
                               title: T(paused ? "Resume Connections" : "Pause Connections"))
        connectionPauseButton?.setAccessibilityValue(paused)
        connectionPauseButton?.contentTintColor = paused ? accent : textColor
        updateConnectionButton(connectionDirectionButton, symbol: connectionAscending ? "arrow.up" : "arrow.down",
                               title: T(connectionAscending ? "Ascending" : "Descending"))
        let bulkTitle = activeConnectionTab
            ? T(query.isEmpty ? "Disconnect All" : "Disconnect Matching Connections")
            : T(query.isEmpty ? "Clear Closed Connections" : "Remove Matching Closed Connections")
        let bulkSymbol = activeConnectionTab ? "xmark" : query.isEmpty ? "trash" : CollectionAction.remove.rawValue
        updateConnectionButton(connectionBulkButton, symbol: bulkSymbol, title: bulkTitle)
        let actionable = !busy && !(paused && activeConnectionTab)
        connectionBulkButton?.isEnabled = actionable && !displayedConnections.isEmpty
        connectionBulkButton?.contentTintColor = activeConnectionTab ? .systemOrange : .systemRed
        let empty = query.isEmpty
            ? T(activeConnectionTab ? "No active connections." : "No closed connections.")
            : T("No matching connections.")
        connectionEmptyLabel.stringValue = empty
        connectionEmptyLabel.textColor = mutedColor
        connectionEmptyLabel.isHidden = !displayedConnections.isEmpty
        connectionList.update(displayedConnections, active: activeConnectionTab, compact: compactConnections,
                              actionable: actionable)
    }

    private func updateConnectionButton(_ button: ActionButton?, symbol: String, title: String) {
        guard let button, button.toolTip != title else { return }
        button.setSymbol(symbol)
        button.describeAction(title)
    }

    private func removeConnections(ids: [String]?) {
        if activeConnectionTab {
            guard pausedConnections == nil else { return }
            run { try await $0.disconnect(ids) }
        } else {
            let selection = ids.map(Set.init)
            pausedConnections?.clearHistory(ids: selection)
            model.clearConnectionHistory(selection)
        }
    }

    private func showConnection(_ entry: ConnectionEntry) {
        let dash = "—"
        let started = entry.start?.formatted(Date.FormatStyle(date: .abbreviated, time: .standard)
            .locale(AppLanguage.formattingLocale)) ?? dash
        let fields = [(T("Process"), entry.process), (T("Source"), entry.source), (T("Destination"), entry.destination),
                      (T("Protocol"), entry.transport), (T("Proxy"), entry.chains.joined(separator: " → ")),
                      (T("Rule"), entry.rule), (T("Start Time"), started),
                      (T("Upload Amount"), connectionBytes(entry.uploaded)),
                      (T("Download Amount"), connectionBytes(entry.downloaded))]
        sheet(title: T("Connection Details"), fields: fields.map { name, value in
            networkValue(name, value.isEmpty ? dash : value)
        }, save: nil, operation: nil)
    }

    private func addEmptyTableState() {
        let message = secondary("")
        emptyTableLabel = message
        content.addArrangedSubview(card(message))
    }

    private func networkPage() {
        publicIPCard()
        networkTopologyCard()
        networkLatencyCard()
    }

    private func publicIPCard() {
        let options = IPInfoProvider.allCases
        let providers = networkMenu(T("IP Lookup Provider"), options.map(\.title), selected: options.firstIndex(of: ipProvider) ?? 0)
        providers.target = self
        providers.action = #selector(changeIPProvider(_:))
        let refresh = iconButton("arrow.clockwise", T("Refresh Public IP")) { [weak self] in self?.loadPublicIP() }
        refresh.isEnabled = !ipLoading
        let header = row([label(T("Public IP"), size: 16, weight: .semibold), spacer(), providers, refresh])
        var fields: [NSView] = [header, divider()]
        if let info = publicIP {
            let visibility = iconButton(ipIsHidden ? "eye" : "eye.slash", T(ipIsHidden ? "Show IP Address" : "Hide IP Address")) { [weak self] in
                guard let self else { return }
                ipIsHidden.toggle()
                renderPage()
            }
            let copy = iconButton("doc.on.doc", T("Copy IP Address")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(info.address, forType: .string)
            }
            let address = label(ipIsHidden ? "••••••••" : info.address, size: 14, weight: .semibold)
            fields += [settingRow(T("IP Address"), trailing: [address, visibility, copy]),
                       networkValue(T("Country or Region"), info.country ?? "—"),
                       networkValue(T("Time Zone"), info.timeZone ?? "—"),
                       networkValue("ASN", info.asn ?? "—"),
                       networkValue(T("Organization"), info.organization ?? "—")]
        } else {
            fields.append(wrappingLabel(ipFailure ?? T(ipLoading ? "Looking Up Public IP…" : "Refresh to look up your public IP using the selected service.")))
        }
        content.addArrangedSubview(card(stack(fields, spacing: 8)))
    }

    @objc private func changeIPProvider(_ menu: NSPopUpButton) {
        let options = IPInfoProvider.allCases
        guard options.indices.contains(menu.indexOfSelectedItem) else { return }
        ipProvider = options[menu.indexOfSelectedItem]
        UserDefaults.standard.set(ipProvider.rawValue, forKey: "networkIPProvider")
        loadPublicIP()
    }

    private func loadPublicIP() {
        ipRequest += 1
        let request = ipRequest
        let provider = ipProvider
        let port = model.running ? model.kernelProxyPort : 0
        ipLoading = true
        publicIP = nil
        ipFailure = nil
        ipIsHidden = true
        renderPage()
        Task { [weak self] in
            let result: Result<PublicIPInfo, Error>
            do { result = .success(try await NetworkDiagnostics.publicIP(provider, proxyPort: port)) }
            catch { result = .failure(error) }
            guard let self, request == ipRequest else { return }
            ipLoading = false
            switch result {
            case .success(let info): publicIP = info
            case .failure(let error): ipFailure = error.localizedDescription
            }
            if page == .network { renderPage() }
        }
    }

    private func networkTopologyCard() {
        let summary = secondary("")
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        topologySummary = summary
        let pause = iconButton(topologyPaused ? "play.fill" : "pause.fill", T(topologyPaused ? "Resume Topology" : "Pause Topology")) { [weak self] in
            guard let self else { return }
            topologyPaused.toggle()
            renderPage()
        }
        let empty = secondary(T("No active connections."))
        topologyEmpty = empty
        let legend = row(TopologyNode.Kind.allCases.map { kind in
            let item = secondary(kind.title)
            item.textColor = TopologyGraph.color(for: kind)
            return item
        } + [spacer()], spacing: 14)
        let header = row([label(T("Network Topology"), size: 16, weight: .semibold), spacer(), summary, pause])
        content.addArrangedSubview(card(stack([header, legend, divider(), empty, topologyGraph.scroll], spacing: 8)))
        updateNetworkTopology()
    }

    private func updateNetworkTopology() {
        guard page == .network, topologySummary != nil else { return }
        let activity = model.connectionActivity
        if !topologyPaused && topologyRevision != activity.revision {
            topologySnapshot = NetworkTopology(activity.active)
            topologyRevision = activity.revision
            topologyGraph.update(topologySnapshot)
        }
        let counts = topologySnapshot.counts
        topologySummary?.stringValue = String.localizedStringWithFormat(T("%lld clients · %lld rules · %lld groups · %lld nodes · %@"),
                                                                         Int64(counts[3]), Int64(counts[2]), Int64(counts[0]), Int64(counts[1]),
                                                                         formattedBytes(topologySnapshot.traffic.total))
        topologyEmpty?.isHidden = !topologySnapshot.roots.isEmpty
        topologyGraph.scroll.isHidden = topologySnapshot.roots.isEmpty
    }

    private var topologySnapshot = NetworkTopology([])

    private var allLatencyTargets: [NetworkLatencyTarget] {
        let customURLs = Set(latencyTargets.map(\.comparisonURL))
        return NetworkLatencyTarget.defaults.filter { !customURLs.contains($0.comparisonURL) } + latencyTargets
    }

    private func networkLatencyCard() {
        let targets = allLatencyTargets
        let add = ActionButton(.add, description: T("Add Latency Target")) { [weak self] in self?.addLatencyTarget() }
        let refresh = iconButton("arrow.clockwise", T("Test Network Latency")) { [weak self] in self?.measureNetworkLatency() }
        refresh.isEnabled = !latencyLoading
        add.isEnabled = !latencyLoading
        let times = targets.compactMap { networkLatencies[$0.url] }
        let average = times.isEmpty ? nil : times.reduce(0, +) / times.count
        let summary = average.map { String.localizedStringWithFormat(T("Average %@"), "\($0) ms") }
            ?? (latencyLoading ? T("Testing…") : "")
        var fields: [NSView] = [row([label(T("Network Latency"), size: 16, weight: .semibold), spacer(), secondary(summary), add, refresh]), divider()]
        for target in targets {
            let milliseconds = networkLatencies[target.url]
            let readout = secondary(milliseconds.map { "\($0) ms" } ?? (latencyMeasured && !latencyLoading ? T("Test Failed") : "—"))
            if let milliseconds { readout.textColor = milliseconds < 100 ? accent : milliseconds < 300 ? .systemOrange : .systemRed }
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = false
            bar.controlSize = .small
            bar.maxValue = Double(times.max() ?? 1)
            bar.doubleValue = Double(milliseconds ?? 0)
            bar.setAccessibilityLabel(target.name)
            let name = label(target.name, size: 13)
            name.lineBreakMode = .byTruncatingTail
            name.widthAnchor.constraint(equalToConstant: 110).isActive = true
            var cells: [NSView] = [name, bar, readout]
            if latencyTargets.contains(target) {
                cells.append(ActionButton(.remove, description: T("Remove Latency Target")) { [weak self] in
                    guard let self else { return }
                    latencyTargets.removeAll { $0 == target }
                    persistLatencyTargets()
                    renderPage()
                })
            }
            fields.append(row(cells))
        }
        content.addArrangedSubview(card(stack(fields, spacing: 8)))
    }

    private func measureNetworkLatency() {
        guard !latencyLoading else { return }
        latencyLoading = true
        let targets = allLatencyTargets
        let port = model.running ? model.kernelProxyPort : 0
        networkLatencies.removeAll()
        renderPage()
        Task { [weak self] in
            let result = await NetworkDiagnostics.measure(targets, proxyPort: port)
            guard let self else { return }
            networkLatencies = result
            latencyLoading = false
            latencyMeasured = true
            if page == .network { renderPage() }
        }
    }

    private func addLatencyTarget() {
        let title = T("Add Latency Target")
        let name = nameField("")
        name.placeholderString = T("Name")
        let address = networkInput(T("URL"), "", placeholder: "https://example.com", width: nil)
        sheet(title: title, fields: [name, address], save: T("Add"), initialFirstResponder: address, collectionAction: .add) { [weak self] in
            guard let self else { return }
            let target = try NetworkLatencyTarget.custom(name: name.stringValue, address: address.stringValue)
            if !allLatencyTargets.contains(where: { $0.comparisonURL == target.comparisonURL }) {
                latencyTargets.append(target)
                persistLatencyTargets()
            }
        }
    }

    private func persistLatencyTargets() {
        UserDefaults.standard.set(try? JSONEncoder().encode(latencyTargets), forKey: "latencyTargets")
    }

    private func usagePage() {
        let clear = iconButton("trash", T("Clear Usage History")) { [weak self] in self?.confirmClearUsage() }
        clear.isEnabled = !model.busy

        let titles = [T("Sessions"), T("Uploaded"), T("Downloaded"), T("Total Usage")]
        usageFigures = titles.map { _ in label("", size: 21, weight: .bold) }
        usageFigures.first?.toolTip = T("Sessions observed by Clash Mini")
        let summary = row(zip(titles, usageFigures).map { title, figure in
            card(stack([secondary(title), figure], spacing: 6))
        })
        summary.distribution = .fillEqually
        content.addArrangedSubview(summary)
        let dimensions = UsageDimension.allCases
        let tabs = networkSegments(T("Usage Breakdown"), dimensions.map(\.title),
                                   selected: dimensions.firstIndex(of: usageDimension) ?? 0, width: 266)
        tabs.target = self
        tabs.action = #selector(changeUsageDimension(_:))
        content.addArrangedSubview(row([tabs, spacer(), secondary(T(model.usage.recording ? "Recording Usage" : "Usage Recording Paused")), clear]))

        let ranking = UsageRankingList()
        ranking.select = { [weak self] name in
            guard let self else { return }
            usageSelection = name
            usageRevision = -1
            updateUsage()
        }
        usageRanking = ranking
        let empty = wrappingLabel(T("No breakdown data for this period."))
        empty.textColor = mutedColor
        usageEmpty = empty
        let breakdown = card(stack([label(usageDimension.title, size: 15, weight: .semibold), divider(), empty, ranking.scroll], spacing: 8))
        let width = breakdown.widthAnchor.constraint(equalToConstant: 250)
        width.priority = .defaultHigh
        width.isActive = true
        breakdown.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true

        let chart = UsageChart()
        chart.setAccessibilityElement(true)
        chart.setAccessibilityRole(.image)
        chart.setAccessibilityLabel(T("Traffic Trend"))
        chart.heightAnchor.constraint(equalToConstant: 162).isActive = true
        usageChart = chart
        let uploaded = secondary(T("Uploaded"))
        uploaded.textColor = accent
        let downloaded = secondary(T("Downloaded"))
        downloaded.textColor = usageUploadColor
        let start = secondary("")
        usageStartLabel = start
        let title = label(T("Traffic Trend"), size: 15, weight: .semibold)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        usageTrendTitle = title
        let reset = iconButton("xmark.circle", T("Show All Traffic")) { [weak self] in
            guard let self else { return }
            usageSelection = nil
            usageRevision = -1
            updateUsage()
        }
        usageResetSelection = reset
        let trend = card(stack([
            row([title, reset, spacer(), uploaded, downloaded]),
            chart, row([start, spacer(), secondary(T("Now"))])
        ], spacing: 8))
        let charts = row([breakdown, trend], spacing: 10)
        charts.alignment = .top
        content.addArrangedSubview(charts)
        updateUsage()
    }

    @objc private func changeUsageDimension(_ sender: NSSegmentedControl) {
        let dimensions = UsageDimension.allCases
        guard dimensions.indices.contains(sender.selectedSegment) else { return }
        usageDimension = dimensions[sender.selectedSegment]
        usageSelection = nil
        renderPage()
    }

    @objc private func changeUsageRange(_ sender: NSSegmentedControl) {
        guard let range = UsageRange(rawValue: sender.selectedSegment) else { return }
        usageRange = range
        usageRevision = -1
        updateUsage()
    }

    private func updateUsage() {
        let now = Date()
        let slot = Int(now.timeIntervalSince1970) / 300
        guard usageRevision != model.usage.revision || slot != usageSlot else { return }
        usageRevision = model.usage.revision
        usageSlot = slot
        let summary = model.usage.summary(usageRange, at: now, dimension: usageDimension, selected: usageSelection)
        let total = summary.total
        let numbers = [summary.sessions.formatted(.number.locale(AppLanguage.formattingLocale))] +
            [total.upload, total.download, total.total].map { formattedBytes($0) }
        for (figure, value) in zip(usageFigures, numbers) {
            figure.stringValue = value
        }
        usageStartLabel?.stringValue = usageRange == .hour
            ? summary.start.formatted(date: .omitted, time: .shortened)
            : summary.start.formatted(date: .abbreviated, time: usageRange == .day ? .shortened : .omitted)
        if let usageSelection, !summary.breakdown.contains(where: { $0.name == usageSelection }) {
            self.usageSelection = nil
        }
        usageRanking?.update(summary.breakdown, selected: usageSelection)
        usageRanking?.scroll.isHidden = summary.breakdown.isEmpty
        usageEmpty?.isHidden = !summary.breakdown.isEmpty
        usageTrendTitle?.stringValue = usageSelection.map { $0.isEmpty ? T("Other") : $0 } ?? T("Traffic Trend")
        usageResetSelection?.isHidden = usageSelection == nil
        let volumes = usageSelection != nil ? summary.selectedBuckets ?? summary.buckets : summary.buckets
        usageChart?.volumes = volumes
        let chartTotals = volumes.reduce(into: TrafficVolume()) { $0.add($1) }
        usageChart?.setAccessibilityValue([T("Uploaded"), formattedBytes(chartTotals.upload),
                                          T("Downloaded"), formattedBytes(chartTotals.download)].joined(separator: " · "))
    }

    private func confirmClearUsage() {
        guard let window, !model.busy else { return }
        let confirmation = NSAlert()
        confirmation.messageText = T("Clear Usage History?")
        confirmation.informativeText = T("Saved sessions, traffic totals and breakdowns will be cleared.")
        confirmation.addButton(withTitle: T("Cancel"))
        let clear = confirmation.addButton(withTitle: T("Clear"))
        clear.hasDestructiveAction = true
        clear.setAccessibilityLabel(T("Clear Usage History"))
        confirmation.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.run { try $0.usage.clear() } }
        }
    }

    private func searchToolbar(_ actions: [NSView] = []) -> NSStackView {
        row([makeSearchField(filter, prompt: T("Filter by Keyword")), spacer()] + actions)
    }

    private func makeSearchField(_ value: String, prompt: String, preferredWidth: CGFloat? = 260) -> NSSearchField {
        let field = NSSearchField()
        SearchFieldStyle.apply(to: field, prompt: prompt)
        field.stringValue = value
        field.delegate = self
        field.target = self
        field.action = #selector(updateSearch(_:))

        if let preferredWidth {
            let width = field.widthAnchor.constraint(equalToConstant: preferredWidth)
            width.priority = .defaultHigh
            width.isActive = true
        }
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 128).isActive = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField, field === urlField {
            urlDrafts[page] = field.stringValue
            updateSecondaryToolbar()
            return
        }
        guard let field = notification.object as? NSSearchField else { return }
        updateSearch(field)
    }

    @objc private func updateSearch(_ field: NSSearchField) {
        if field === nodeSearchField {
            guard nodeQuery != field.stringValue else { return }
            nodeQuery = field.stringValue
            nodeGrid?.filter(nodeQuery)
            contentScroll.needsLayout = true
            return
        }
        guard filter != field.stringValue else { return }
        filter = field.stringValue
        updateTable()
    }

    @objc private func changeLogFilter(_ sender: NSPopUpButton) {
        let levels = LogLevelFilter.allCases
        guard levels.indices.contains(sender.indexOfSelectedItem) else { return }
        logLevel = levels[sender.indexOfSelectedItem]
        updateTable()
    }

    private func updateTable() {
        switch page {
        case .rules:
            let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            let entries = query.isEmpty ? model.rules : model.rules.filter { $0.matches(query) }
            let empty = entries.isEmpty
            let message = T(query.isEmpty ? "No active rules." : "No matching rules.")
            if emptyTableLabel?.stringValue != message { emptyTableLabel?.stringValue = message }
            if emptyTableLabel?.superview?.isHidden != !empty { emptyTableLabel?.superview?.isHidden = !empty }
            ruleList?.update(entries, actionable: model.running && !model.busy)
            if ruleList?.scroll.isHidden != empty { ruleList?.scroll.isHidden = empty }
            return
        case .logs:
            updateLogTable()
        case .connections:
            updateConnectionPage()
        default:
            break
        }
    }

    private func updateLogTable() {
        guard let logTable else { return }
        let rows = filteredLogs()
        let scroll = logTable.view.enclosingScrollView
        let followLatest = pausedLogs == nil && (logTable.rows.isEmpty ||
            (scroll?.contentView.bounds.maxY ?? 0) >= logTable.view.bounds.maxY - 12)
        let message = T("No matching logs.")
        if emptyTableLabel?.stringValue != message { emptyTableLabel?.stringValue = message }
        if emptyTableLabel?.superview?.isHidden != !rows.isEmpty {
            emptyTableLabel?.superview?.isHidden = !rows.isEmpty
        }
        if scroll?.isHidden != rows.isEmpty { scroll?.isHidden = rows.isEmpty }
        logTable.update(rows, followLatest: followLatest)
    }

    private func filteredLogs() -> [LogEntry] {
        let entries = pausedLogs ?? model.logs
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty, logLevel == .all { return entries }
        return entries.filter { entry in
            logLevel.includes(entry.level) && (query.isEmpty || entry.text.localizedCaseInsensitiveContains(query)
                || entry.level.localizedCaseInsensitiveContains(query))
        }
    }

    private func addLogTable(_ rows: [LogEntry]) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: 585).isActive = true
        let table = LogTable(rows)
        logTable = table
        scroll.documentView = table.view
        content.addArrangedSubview(scroll)
        content.layoutSubtreeIfNeeded()
        table.view.sizeLastColumnToFit()
        table.view.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
        if !rows.isEmpty { table.view.scrollRowToVisible(rows.count - 1) }
    }

    private func renameOverride(_ override: Override) {
        let name = nameField(override.name)
        sheet(title: T("Rename"), fields: [label(T("Name")), name], save: T("Rename"), initialFirstResponder: name) { [model] in
            var value = override
            value.name = try Self.validOverrideName(name.stringValue)
            try await model.saveOverride(value)
        }
    }

    private func editSubscriptionYAML(_ profile: Profile) {
        let editor = YAMLEditor(source: profile.yaml, height: 290, wrapsLines: true)
        sheet(title: T("Edit Subscription"), fields: [editor], save: T("Save"),
              initialFirstResponder: editor.textView, saveShortcut: "s") { [model] in
            try await model.editProfile { try await model.saveProfileYAML(editor.source, id: profile.id) }
        }
    }

    private func editOverrideContents(_ override: Override) {
        let isNew = override.name.isEmpty
        let area = window?.screen?.visibleFrame.size ?? NSSize(width: 1_100, height: 850)
        let width = max(620, min(1_040, area.width - 80))
        let height = max(340, min(700, area.height - 210))
        let editor = YAMLEditor(source: override.yaml, height: height)
        let name = isNew ? nameField("") : nil
        let fields: [NSView] = name.map { [$0, editor] } ?? [editor]
        sheet(title: T(isNew ? "New YAML" : "Edit Contents"), fields: fields, save: T("Save"),
              initialFirstResponder: (name as NSView?) ?? editor.textView, width: width, saveShortcut: "s") { [model] in
            var value = override
            if let name { value.name = try Self.validOverrideName(name.stringValue) }
            value.yaml = try editor.validatedSource()
            try await model.saveOverride(value)
        }
    }

    private static func validOverrideName(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AppError(T("Enter an override name.")) }
        return name
    }

    private func nameField(_ name: String) -> NSTextField {
        networkInput(T("Name"), name, placeholder: T("Name"), width: nil)
    }

    private func showSubscriptionQR(_ url: URL) {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(url.absoluteString.utf8)
        generator.correctionLevel = "M"
        guard let output = generator.outputImage else {
            alert(AppError(T("The subscription URL could not be encoded as a QR code.")))
            return
        }
        let moduleScale = max(1, floor(290 / (output.extent.width + 8)))
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
        let quietZone = output.extent.insetBy(dx: -4, dy: -4)
        let code = output.composited(over: white).cropped(to: quietZone)
            .transformed(by: CGAffineTransform(scaleX: moduleScale, y: moduleScale))
        guard let bitmap = CIContext().createCGImage(code, from: code.extent) else {
            alert(AppError(T("The subscription URL could not be encoded as a QR code.")))
            return
        }
        let size = NSSize(width: bitmap.width, height: bitmap.height)
        let image = NSImageView(image: NSImage(cgImage: bitmap, size: size))
        image.imageScaling = .scaleNone
        image.setAccessibilityLabel(T("Subscription QR Code"))
        image.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        sheet(title: T("Subscription QR Code"), fields: [image], save: nil, operation: nil)
    }

    private func importLocal(override: Bool) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "yaml"), UTType(filenameExtension: "yml")].compactMap { $0 }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            self?.run { model in
                if override { try await model.importOverride(url, remote: false) }
                else { try await model.importProfile(url, remote: false) }
            }
        }
    }

    func importLocalProfileFromMenu() {
        navigate(.profiles)
        importLocal(override: false)
    }

    private func confirmRemoval(_ override: Override) {
        sheet(title: T("Remove Override"),
              fields: [wrappingLabel(L("将从全局覆写及配置绑定中移除 \(override.name)。","Remove \(override.name) from global and profile bindings."))],
              save: T("Remove"), collectionAction: .remove) { [model] in try await model.removeOverride(override.id) }
    }

    private func bindings(_ profile: Profile) {
        let options = model.settings.overrides
        let scroll = ListScrollView()
        let rows = NSStackView()
        let draft = OverrideBindingDraft(options: options, ids: profile.overrideIDs)
        configureScroll(scroll, list: rows, inset: 0)
        scroll.heightAnchor.constraint(equalToConstant: 208).isActive = true
        renderBindings(draft, rows: rows, scroll: scroll)
        sheet(title: T("Bind Overrides"), fields: [secondary(profile.name), scroll],
              save: options.isEmpty ? nil : T("Save"), operation: options.isEmpty ? nil : { [model] in
                  try await model.saveBindings(profile: profile.id, bindings: draft.ids)
              })
    }

    private func renderBindings(_ draft: OverrideBindingDraft, rows: NSStackView, scroll: ListScrollView) {
        clear(rows)
        let update: (@escaping () -> Void) -> Void = { [weak self, weak rows, weak scroll] change in
            guard let self, let rows, let scroll else { return }
            change()
            self.renderBindings(draft, rows: rows, scroll: scroll)
        }
        for global in draft.options where global.global {
            rows.addArrangedSubview(card(row([label(global.name), spacer(), badge(T("Global"), color: accent)]), inset: 6))
        }
        for (index, id) in draft.ids.enumerated() {
            guard let item = draft.options.first(where: { $0.id == id }), !item.global else { continue }
            let earlierIndex = (0..<index).last { earlier in draft.options.contains { $0.id == draft.ids[earlier] && !$0.global } }
            let laterIndex = ((index + 1)..<draft.ids.count).first { later in draft.options.contains { $0.id == draft.ids[later] && !$0.global } }
            let earlier = iconButton("arrow.up", T("Move Earlier")) {
                if let earlierIndex { update { draft.ids.swapAt(index, earlierIndex) } }
            }
            earlier.isEnabled = earlierIndex != nil
            let later = iconButton("arrow.down", T("Move Later")) {
                if let laterIndex { update { draft.ids.swapAt(index, laterIndex) } }
            }
            later.isEnabled = laterIndex != nil
            let remove = ActionButton(.remove, description: T("Remove Binding")) { update { draft.ids.remove(at: index) } }
            rows.addArrangedSubview(card(row([label(item.name), spacer(), earlier, later, remove]), inset: 6))
        }
        let available = draft.options.filter { !$0.global && !draft.ids.contains($0.id) }
        if !available.isEmpty {
            let add = menuButton(title: T("Add Binding"), collectionAction: .add) { menu in
                for item in available {
                    menu.addItem(ActionMenuItem(item.name) { update { draft.ids.append(item.id) } })
                }
            }
            rows.addArrangedSubview(card(row([spacer(), add, spacer()]), inset: 6))
        }
        if draft.options.isEmpty { rows.addArrangedSubview(secondary(T("Create a YAML override first."))) }
        fillWidth(rows)
        scroll.needsLayout = true
    }

    private func edit(title: String, name: String? = nil, yaml: String,
                      apply: ((String?, String) async throws -> Void)? = nil) {
        let editor = NSTextView()
        editor.string = yaml
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isEditable = apply != nil
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        let scroller = NSScrollView()
        scroller.documentView = editor
        scroller.hasVerticalScroller = true
        scroller.borderType = .noBorder
        scroller.heightAnchor.constraint(equalToConstant: 290).isActive = true
        scroller.wantsLayer = true
        scroller.layer?.cornerRadius = CornerRadius.inset
        scroller.layer?.cornerCurve = .continuous
        scroller.layer?.borderColor = lineColor.cgColor
        scroller.layer?.borderWidth = 1
        scroller.layer?.masksToBounds = true
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.autoresizingMask = [.width]
        var fields: [NSView] = []
        let field = nameField(name ?? "")
        if name != nil { fields.append(field) }
        fields.append(scroller)
        if let apply {
            sheet(title: title, fields: fields, save: T("Save")) { try await apply(name == nil ? nil : field.stringValue, editor.string) }
        } else { sheet(title: title, fields: fields, save: nil, operation: nil) }
    }

    private func sheet(title: String, fields: [NSView], save: String?, initialFirstResponder: NSView? = nil,
                       width: CGFloat = 600, saveShortcut: String = "\r", collectionAction: CollectionAction? = nil,
                       operation: (() async throws -> Void)?) {
        guard let window, !dialogOpen, !model.busy else { return }
        dialogOpen = true
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
                            styleMask: [.titled], backing: .buffered, defer: true)
        sheet.title = title
        let errorLabel = wrappingLabel("")
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        let close = ActionButton(operation == nil ? T("Close") : T("Cancel")) { [weak window, weak sheet] in
            guard let window, let sheet else { return }
            window.endSheet(sheet)
        }
        close.keyEquivalent = "\u{1b}"
        let actions = row([spacer(), close])
        if let save, let operation {
            let apply = ActionButton(save) { [weak window, weak sheet, weak actions] in
                guard let window, let sheet else { return }
                let buttons = actions?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
                buttons.forEach { $0.isEnabled = false }
                Task { @MainActor in
                    do {
                        try await operation()
                        window.endSheet(sheet)
                    } catch {
                        errorLabel.stringValue = error.localizedDescription
                        errorLabel.isHidden = false
                        buttons.forEach { $0.isEnabled = true }
                    }
                }
            }
            apply.style(.prominent)
            if let collectionAction { apply.setCollectionAction(collectionAction, description: title) }
            apply.keyEquivalent = saveShortcut
            apply.keyEquivalentModifierMask = saveShortcut == "\r" ? [] : [.command]
            actions.addArrangedSubview(apply)
        }
        let form = padded(stack([label(title, size: 19, weight: .bold)] + fields + [errorLabel, actions]), 18)
        sheet.contentView = form
        sheet.initialFirstResponder = initialFirstResponder
        form.widthAnchor.constraint(equalToConstant: width).isActive = true
        window.beginSheet(sheet) { [weak self] _ in
            self?.dialogOpen = false
            self?.redraw()
        }
    }

    private func alert(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = T("Operation Failed")
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }

    private func empty(_ message: String) {
        content.addArrangedSubview(card(wrappingLabel(message)))
    }

    private func action(_ title: String, context: String? = nil, enabled: Bool = true,
                        _ body: @escaping (MainWindow) -> Void) -> ActionButton {
        let result = ActionButton(title) { [weak self] in if let self { body(self) } }
        if let context { result.describeAction(context) }
        result.isEnabled = enabled && !model.busy
        return result
    }

    private func label(_ title: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSTextField {
        let view = NSTextField(labelWithString: title)
        view.font = .systemFont(ofSize: size, weight: weight)
        view.textColor = textColor
        view.lineBreakMode = .byTruncatingTail
        return view
    }

    private func wrappingLabel(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.maximumNumberOfLines = 0
        return field
    }

    private func secondary(_ title: String) -> NSTextField {
        let field = label(title, size: 12)
        field.textColor = mutedColor
        return field
    }

    private func stack(_ children: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let view = NSStackView(views: children)
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = spacing
        fillWidth(view)
        return view
    }

    private func row(_ children: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let view = NSStackView(views: children)
        view.orientation = .horizontal
        view.alignment = .centerY
        view.spacing = spacing
        return view
    }

    private func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    private func padded(_ child: NSView, _ inset: CGFloat) -> NSView {
        let view = NSView()
        pin(child, view, inset: inset)
        return view
    }

    private func symbolImage(_ name: String, size: CGFloat) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        return image.withSymbolConfiguration(.init(pointSize: size, weight: .medium)) ?? image
    }

    private func iconButton(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> ActionButton {
        ActionButton(symbol: symbol, description: title, action: action)
    }

    private func menuButton(_ symbol: String = "ellipsis", title: String, prominent: Bool = false,
                            collectionAction: CollectionAction? = nil,
                            items: @escaping (NSMenu) -> Void) -> ActionButton {
        weak var anchor: ActionButton?
        let open: () -> Void = {
            guard let anchor else { return }
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            items(menu)
            let below = NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY)
            menu.popUp(positioning: nil, at: below, in: anchor)
        }
        let button: ActionButton
        if let collectionAction {
            button = ActionButton(collectionAction, description: title, action: open)
            if prominent { button.style(.prominent) }
        } else {
            button = iconButton(symbol, title, open)
            if prominent { button.style(.prominentIcon) }
        }
        anchor = button
        return button
    }

    private func cardTitle(_ title: String, accessibility: String? = nil,
                           action: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title, action)
        button.style(.bare)
        button.font = .systemFont(ofSize: 16, weight: .bold)
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let accessibility { button.setAccessibilityLabel(accessibility) }
        button.toolTip = title
        return button
    }

    private func badge(_ title: String, color: NSColor) -> NSView {
        let text = label(title, size: 11, weight: .medium)
        text.textColor = color
        text.alignment = .center
        let inset: CGFloat = 4
        let height = ceil(text.intrinsicContentSize.height) + 2 * inset
        let view = padded(text, inset)
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        view.widthAnchor.constraint(greaterThanOrEqualTo: view.heightAnchor).isActive = true
        view.wantsLayer = true
        view.layer?.borderColor = color.cgColor
        view.layer?.borderWidth = 1
        view.layer?.cornerRadius = height / 2
        return view
    }

    private func formattedBytes(_ value: Int64, as style: ByteCountFormatStyle.Style = .file) -> String {
        value.formatted(.byteCount(style: style, spellsOutZero: false).locale(AppLanguage.formattingLocale))
    }

    private func subscriptionRefreshLabel(_ date: Date, compact: Bool = false) -> NSTextField {
        let format = Date.FormatStyle(date: .numeric, time: .shortened).locale(AppLanguage.formattingLocale)
        let timestamp = String.localizedStringWithFormat(T("Refreshed %@"), date.formatted(format))
        let field = label(relativeDate(date, compact: compact), size: 11, weight: .medium)
        field.alignment = .right
        field.toolTip = timestamp
        field.setAccessibilityLabel(timestamp)
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
        return field
    }

    private func updateSubscriptionRefreshTimes() {
        let currentMinute = Int(Date().timeIntervalSince1970 / 60)
        guard displayedRefreshMinute != currentMinute else { return }
        displayedRefreshMinute = currentMinute
        if let (field, date) = sidebarRefreshTime { field.stringValue = relativeDate(date, compact: true) }
        for (field, date) in profileRefreshTimes { field.stringValue = relativeDate(date) }
    }

    private func subscriptionExpiryLabel(_ date: Date) -> NSTextField {
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLanguage.formattingLocale)
        let field = label(String.localizedStringWithFormat(T("Expires %@"), date.formatted(format)), size: 11)
        field.textColor = mutedColor
        return field
    }

    private func relativeDate(_ date: Date, compact: Bool = false) -> String {
        let now = Date()
        if abs(date.timeIntervalSince(now)) < 60 { return T("Just Now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.formattingLocale
        if compact { formatter.unitsStyle = .short }
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private func divider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = lineColor.cgColor
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func cardFill(active: Bool, navigation: Bool) -> NSColor {
        guard active else { return panelColor }
        return navigation && darkColors ? accent : selectionTint
    }

    private func card(_ child: NSView, active: Bool = false, inset: CGFloat = 12, navigation: Bool = false) -> CardSurface {
        let view = CardSurface()
        pin(child, view, inset: inset)
        view.wantsLayer = true
        view.layer?.cornerRadius = CornerRadius.card
        view.layer?.cornerCurve = .continuous
        view.layer?.backgroundColor = cardFill(active: active, navigation: navigation).cgColor
        view.layer?.borderColor = (active && navigation ? accent : lineColor).cgColor
        view.layer?.borderWidth = 0.5
        return view
    }

    private func clear(_ stack: NSStackView, keeping preservedView: NSView? = nil) {
        for child in stack.arrangedSubviews where child !== preservedView {
            stack.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
    }

    private func fillWidth(_ stack: NSStackView, excluding excludedView: NSView? = nil) {
        for child in stack.arrangedSubviews where child !== excludedView {
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
}
