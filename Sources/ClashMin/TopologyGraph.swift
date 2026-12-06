import AppKit

@MainActor
final class TopologyGraph: NSObject {
    private struct Layout {
        let node: TopologyNode
        let frame: NSRect
        let parent: [String]?
    }

    let scroll = NSScrollView()
    private let canvas = TopologyCanvas()
    private var topology = NetworkTopology([])
    private var expansion: [[String]: Bool] = [:]
    private var buttons: [[String]: NSButton] = [:]
    private var layouts: [Layout] = []
    private var frames: [[String]: NSRect] = [:]
    private static let widths: [CGFloat] = [144, 170, 214, 150, 92]
    private static let gap: CGFloat = 28
    private static let canvasInset: CGFloat = 14

    override init() {
        super.init()
        scroll.documentView = canvas
        canvas.render = { [weak self] rect in self?.draw(rect) }
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.heightAnchor.constraint(equalToConstant: 320).isActive = true
    }

    static func color(for kind: TopologyNode.Kind) -> NSColor {
        switch kind {
        case .group: return .systemGreen
        case .proxy: return .systemRed
        case .rule: return .systemBlue
        case .client: return .systemTeal
        case .port: return .systemOrange
        }
    }

    func update(_ topology: NetworkTopology) {
        self.topology = topology
        let nodes = Set(topology.roots.flatMap { paths(in: $0) })
        expansion = expansion.filter { nodes.contains($0.key) }
        rebuildLayout()
    }

    private func paths(in node: TopologyNode) -> [[String]] {
        [node.path] + node.children.flatMap { paths(in: $0) }
    }

    private func expanded(_ node: TopologyNode) -> Bool {
        expansion[node.path] ?? (node.kind == .group || node.kind == .proxy)
    }

    private func rebuildLayout() {
        let offset = scroll.contentView.bounds.origin
        let columns = Self.widths.indices.map { column in
            Self.canvasInset + Self.widths.prefix(column).reduce(0, +) + CGFloat(column) * Self.gap
        }
        var nextY: CGFloat = 33
        var next: [Layout] = []
        func place(_ node: TopologyNode, parent: [String]?) -> CGFloat {
            let column = node.kind.rawValue
            let children = expanded(node) ? node.children : []
            var middle: CGFloat
            if let first = children.first {
                let firstY = place(first, parent: node.path)
                let lastY = children.dropFirst().reduce(firstY) { _, child in place(child, parent: node.path) }
                middle = (firstY + lastY) / 2
            } else {
                middle = nextY
                nextY += 49
            }
            let frame = NSRect(x: columns[column], y: middle - 13, width: Self.widths[column], height: 27)
            next.append(Layout(node: node, frame: frame, parent: parent))
            return middle
        }
        for root in topology.roots {
            _ = place(root, parent: nil)
            nextY += 9
        }
        layouts = next
        frames = Dictionary(uniqueKeysWithValues: next.map { ($0.node.path, $0.frame) })
        for path in buttons.keys.filter({ frames[$0] == nil }) {
            buttons.removeValue(forKey: path)?.removeFromSuperview()
        }
        for item in next.reversed() { configure(item) }
        let maxX = next.map(\.frame.maxX).max() ?? 0
        canvas.setFrameSize(NSSize(width: max(scroll.contentSize.width, maxX + Self.canvasInset),
                            height: max(scroll.contentSize.height, nextY)))
        var viewport = scroll.contentView.bounds
        viewport.origin = offset
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(viewport).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        canvas.needsDisplay = true
    }

    private func configure(_ item: Layout) {
        let node = item.node
        let button: GraphNodeButton
        if let existing = buttons[node.path] as? GraphNodeButton {
            button = existing
        } else {
            button = GraphNodeButton()
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.layer?.borderWidth = 1.5
            button.target = self
            button.action = #selector(toggleNode(_:))
            button.path = node.path
            canvas.addSubview(button)
            buttons[node.path] = button
        }
        let color = Self.color(for: node.kind)
        let opened = expanded(node)
        let suffix = node.children.isEmpty ? "" : (opened ? "  −" : "  +")
        button.title = node.name + suffix
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.contentTintColor = color
        button.lineBreakMode = .byTruncatingMiddle
        button.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
        button.layer?.borderColor = color.cgColor
        button.frame = item.frame
        let details = "\(node.kind.title) · \(node.name) · \(node.count.formatted()) · \(SubscriptionUsage.formatBytes(node.traffic.total))"
        button.toolTip = details
        button.setAccessibilityLabel(details)
        button.setAccessibilityValue(node.children.isEmpty ? nil : T(opened ? "Expanded" : "Collapsed"))
    }

    @objc private func toggleNode(_ button: GraphNodeButton) {
        guard let node = layouts.first(where: { $0.node.path == button.path })?.node, !node.children.isEmpty else { return }
        expansion[node.path] = !expanded(node)
        rebuildLayout()
    }

    private func draw(_ dirtyRect: NSRect) {
        let edges = NSBezierPath()
        for item in layouts {
            guard let parent = item.parent.flatMap({ frames[$0] }) else { continue }
            let start = NSPoint(x: parent.maxX, y: parent.midY)
            let end = NSPoint(x: item.frame.minX, y: item.frame.midY)
            let middle = (start.x + end.x) / 2
            edges.move(to: start)
            edges.curve(to: end, controlPoint1: NSPoint(x: middle, y: start.y), controlPoint2: NSPoint(x: middle, y: end.y))
        }
        NSColor.secondaryLabelColor.withAlphaComponent(0.42).setStroke()
        edges.lineWidth = 1
        edges.stroke()
        for item in layouts where item.frame.insetBy(dx: 0, dy: -14).intersects(dirtyRect) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: Self.color(for: item.node.kind)
            ]
            let count = item.node.count.formatted() as NSString
            let size = count.size(withAttributes: attrs)
            count.draw(at: NSPoint(x: item.frame.midX - size.width / 2, y: item.frame.minY - 13), withAttributes: attrs)
        }
    }
}

private final class TopologyCanvas: NSView {
    var render: ((NSRect) -> Void)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        render?(dirtyRect)
    }
}

private final class GraphNodeButton: NSButton {
    var path: [String] = []
}
