import AppKit
import Foundation

/// The desk as the user placed it. Positions are in pixels, y down, and are
/// independent of each Mac's System Settings arrangement. Missing keys are filled
/// from that macOS layout so monitors on the same Mac start out where macOS has
/// them, with the other Mac's group set to the right.
@MainActor
final class ArrangementController: NSWindowController {
    private let canvas = ArrangementCanvas()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var local: [DeskMonitor] = []
    private var remote: [DeskMonitor] = []
    private var linked = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Arrange Desk"
        window.minSize = NSSize(width: 680, height: 440)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        installContents()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The helper stays an accessory process so it never adds a Dock icon.
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    /// Both Macs can report the shared panel, but there is only one. It is listed
    /// under `owner`, the Mac the monitor was last switched to.
    func update(local: [DeskMonitor], remote: [DeskMonitor], linked: Bool, owner: Side?) {
        let reports = (local + remote).filter(\.shared)
        let keep = reports.first(where: { $0.side == owner?.rawValue })
            ?? reports.first(where: { $0.attached })
            ?? reports.first
        let ownerSide = owner?.rawValue ?? keep?.side
        func once(_ monitors: [DeskMonitor], on side: Side) -> [DeskMonitor] {
            var list = monitors.filter { !$0.shared }
            if var panel = keep, ownerSide == side.rawValue {
                // Borrowed from the other Mac: the owner does not have it yet.
                if panel.side != side.rawValue { panel.attached = false }
                panel.side = side.rawValue
                list.append(panel)
            }
            return list
        }
        self.local = once(local, on: Config.side)
        self.remote = once(remote, on: Config.side.other)
        self.linked = linked
        canvas.seed(local: self.local, remote: self.remote)
        status.stringValue = summary()
    }

    private func installContents() {
        guard let content = window?.contentView else { return }
        status.maximumNumberOfLines = 4
        status.textColor = .labelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let reset = NSButton(title: "Reset to Current Layouts", target: self, action: #selector(reset))
        reset.bezelStyle = .rounded

        for view in [status, canvas, reset] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            canvas.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 12),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            reset.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: 12),
            reset.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            reset.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    @objc private func reset() {
        canvas.clearPlacements()
        canvas.seed(local: local, remote: remote)
        status.stringValue = summary()
    }

    private func summary() -> String {
        let here = Self.describe(local, side: Config.side)
        let there: String
        if !linked {
            there = "\(Config.side.other.title): offline — its displays show up when the link is up"
        } else if remote.isEmpty {
            there = "\(Config.side.other.title): connected, no displays reported yet"
        } else {
            there = Self.describe(remote, side: Config.side.other)
        }
        return "Drag each display to where it sits on the desk.\n\(here)\n\(there)"
    }

    private static func describe(_ monitors: [DeskMonitor], side: Side) -> String {
        guard !monitors.isEmpty else { return "\(side.title): none" }
        let names = monitors.map { monitor -> String in
            var name = monitor.name
            if monitor.shared { name += " (shared)" }
            if !monitor.attached { name += ", disconnected" }
            return name
        }
        return "\(side.title): \(names.joined(separator: ", "))"
    }
}

// MARK: - Canvas

@MainActor
private final class ArrangementCanvas: NSView {
    private struct Tile {
        var monitor: DeskMonitor
        var origin: CGPoint
        var frame: CGRect {
            CGRect(x: origin.x, y: origin.y, width: monitor.width, height: monitor.height)
        }
    }

    private struct Transform {
        var scale: CGFloat
        var offset: CGPoint

        func viewPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: offset.x + point.x * scale, y: offset.y + point.y * scale)
        }

        func viewRect(_ rect: CGRect) -> CGRect {
            CGRect(
                x: offset.x + rect.origin.x * scale,
                y: offset.y + rect.origin.y * scale,
                width: rect.width * scale,
                height: rect.height * scale
            )
        }

        func arrangementPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale)
        }
    }

    private var placements: [String: CGPoint] = ArrangementStore.load()
    private var tiles: [Tile] = []
    private var dragKey: String?
    private var dragOffset = CGPoint.zero
    private var frozen: Transform?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func clearPlacements() {
        placements = [:]
        dragKey = nil
        frozen = nil
        ArrangementStore.delete()
        needsDisplay = true
    }

    /// Keep monitors that share a Mac in their macOS relative positions until the
    /// user has a saved point for them. The other Mac starts to the right.
    func seed(local: [DeskMonitor], remote: [DeskMonitor]) {
        let known = placements
        place(local, defaultOriginX: 0)
        let localRight = local.compactMap { monitor -> Double? in
            guard let origin = placements[monitor.key] else { return nil }
            return origin.x + monitor.width
        }.max() ?? 0
        place(remote, defaultOriginX: localRight + 160)
        tiles = (local + remote).compactMap { monitor in
            guard let origin = placements[monitor.key] else { return nil }
            return Tile(monitor: monitor, origin: origin)
        }
        // A software-disconnected panel often loses its macOS frame and comes back
        // at the origin, which piles it on top of the built-in display.
        nudgeFreshDetached(knownBefore: known)
        if dragKey == nil { frozen = nil }
        needsDisplay = true
    }

    private func nudgeFreshDetached(knownBefore: [String: CGPoint]) {
        for index in tiles.indices {
            let tile = tiles[index]
            guard !tile.monitor.attached, knownBefore[tile.monitor.key] == nil else { continue }
            let overlaps = tiles.contains { other in
                other.monitor.key != tile.monitor.key && other.frame.intersects(tile.frame)
            }
            guard overlaps else { continue }
            let right = tiles.map { $0.frame.maxX }.max() ?? 0
            let origin = CGPoint(x: right + 80, y: 0)
            placements[tile.monitor.key] = origin
            tiles[index].origin = origin
        }
    }

    private func place(_ group: [DeskMonitor], defaultOriginX: Double) {
        let missing = group.filter { placements[$0.key] == nil }
        guard !missing.isEmpty else { return }
        if let anchor = group.first(where: { placements[$0.key] != nil }),
           let anchorPoint = placements[anchor.key] {
            for monitor in missing {
                placements[monitor.key] = CGPoint(
                    x: anchorPoint.x + (monitor.x - anchor.x),
                    y: anchorPoint.y + (monitor.y - anchor.y)
                )
            }
            return
        }
        let minX = group.map(\.x).min() ?? 0
        let minY = group.map(\.y).min() ?? 0
        for monitor in group {
            placements[monitor.key] = CGPoint(
                x: defaultOriginX + (monitor.x - minX),
                y: monitor.y - minY
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()

        let transform = currentTransform()
        for tile in tiles {
            draw(tile, transform: transform)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = arrangementPoint(from: event)
        guard let index = tiles.lastIndex(where: { $0.frame.contains(point) }) else {
            dragKey = nil
            return
        }
        let tile = tiles.remove(at: index)
        tiles.append(tile)
        dragKey = tile.monitor.key
        dragOffset = CGPoint(x: point.x - tile.origin.x, y: point.y - tile.origin.y)
        frozen = fitTransform()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragKey else { return }
        let point = arrangementPoint(from: event)
        let origin = CGPoint(x: point.x - dragOffset.x, y: point.y - dragOffset.y)
        placements[dragKey] = origin
        if let index = tiles.firstIndex(where: { $0.monitor.key == dragKey }) {
            tiles[index].origin = origin
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragKey != nil else { return }
        dragKey = nil
        frozen = nil
        ArrangementStore.save(placements)
        needsDisplay = true
    }

    private func arrangementPoint(from event: NSEvent) -> CGPoint {
        let viewPoint = convert(event.locationInWindow, from: nil)
        return currentTransform().arrangementPoint(viewPoint)
    }

    private func currentTransform() -> Transform {
        if let frozen, dragKey != nil { return frozen }
        return fitTransform()
    }

    private func fitTransform() -> Transform {
        let pad: CGFloat = 28
        let union = tiles.reduce(CGRect.null) { $0.union($1.frame) }
        guard union.width > 1, union.height > 1, bounds.width > pad * 2, bounds.height > pad * 2 else {
            return Transform(scale: 0.1, offset: CGPoint(x: pad, y: pad))
        }
        let available = CGSize(width: bounds.width - pad * 2, height: bounds.height - pad * 2)
        let scale = min(available.width / union.width, available.height / union.height)
        let used = CGSize(width: union.width * scale, height: union.height * scale)
        let offset = CGPoint(
            x: pad + (available.width - used.width) / 2 - union.origin.x * scale,
            y: pad + (available.height - used.height) / 2 - union.origin.y * scale
        )
        return Transform(scale: scale, offset: offset)
    }

    private func draw(_ tile: Tile, transform: Transform) {
        let rect = transform.viewRect(tile.frame).insetBy(dx: 4, dy: 4)
        guard rect.width > 2, rect.height > 2 else { return }

        let fill = (tile.monitor.side == Side.work.rawValue ? NSColor.systemOrange : NSColor.systemBlue)
            .withAlphaComponent(tile.monitor.attached ? 0.28 : 0.12)
        let stroke = tile.monitor.shared ? NSColor.systemGreen : fill.withAlphaComponent(0.95)

        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = tile.monitor.shared ? 3 : 1.5
        path.stroke()

        let side = Side(rawValue: tile.monitor.side)?.title ?? tile.monitor.side
        var detail = "\(side) · \(Int(tile.monitor.width))×\(Int(tile.monitor.height))"
        if !tile.monitor.attached { detail += " · disconnected" }
        if tile.monitor.shared { detail += " · shared" }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: tile.monitor.name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ])
        let subtitle = NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ])

        let textRect = rect.insetBy(dx: 10, dy: 8)
        title.draw(in: CGRect(x: textRect.minX, y: textRect.minY, width: textRect.width, height: 18))
        subtitle.draw(in: CGRect(x: textRect.minX, y: textRect.minY + 20, width: textRect.width, height: 32))
    }
}

// MARK: - Persistence

private struct SavedPoint: Codable {
    var x: Double
    var y: Double
}

private enum ArrangementStore {
    static func load() -> [String: CGPoint] {
        guard let data = try? Data(contentsOf: Config.arrangementFile),
              let saved = try? JSONDecoder().decode([String: SavedPoint].self, from: data)
        else { return [:] }
        return saved.mapValues { CGPoint(x: $0.x, y: $0.y) }
    }

    static func save(_ placements: [String: CGPoint]) {
        let saved = placements.mapValues { SavedPoint(x: $0.x, y: $0.y) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        try? FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Config.arrangementFile, options: .atomic)
    }

    static func delete() {
        try? FileManager.default.removeItem(at: Config.arrangementFile)
    }
}
