import AppKit
import CoreGraphics
import Foundation

/// One display as a Mac reports it. `id` is that Mac's WindowServer id, so the
/// same panel has a different id on each machine. `key` is the stable pair.
struct DeskMonitor: Codable, Equatable, Sendable {
    var id: UInt32
    var name: String
    /// This Mac's current macOS arrangement, in pixels. The desk canvas does not
    /// use these as the user's placement; it only uses them to keep monitors that
    /// share a Mac in their existing relative layout until the user drags them.
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var vendor: UInt32
    var model: UInt32
    var builtin: Bool
    var shared: Bool
    var attached: Bool
    var side: String

    var key: String { "\(side):\(id)" }
}

enum DisplayInventory {
    /// Online displays, plus the shared panel when this Mac has software-disconnected
    /// it. Call on the main thread; names come from `NSScreen`.
    static func local() -> [DeskMonitor] {
        let names = screenNames()
        var monitors: [DeskMonitor] = []

        for id in onlineIDs() where CGDisplayMirrorsDisplay(id) == 0 {
            let bounds = CGDisplayBounds(id)
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            let shared = isShared(vendor: vendor, model: model)
            monitors.append(DeskMonitor(
                id: id,
                name: names[id] ?? (shared ? Config.sharedDisplayName : "Display \(id)"),
                x: bounds.origin.x,
                y: bounds.origin.y,
                width: bounds.width,
                height: bounds.height,
                vendor: vendor,
                model: model,
                builtin: CGDisplayIsBuiltin(id) != 0,
                shared: shared,
                attached: true,
                side: Config.side.rawValue
            ))
        }

        if case .detached(let id) = SharedDisplay.state(), !monitors.contains(where: { $0.id == id }) {
            let bounds = CGDisplayBounds(id)
            monitors.append(DeskMonitor(
                id: id,
                name: Config.sharedDisplayName,
                x: bounds.origin.x,
                y: bounds.origin.y,
                width: bounds.width > 1 ? bounds.width : 3840,
                height: bounds.height > 1 ? bounds.height : 2160,
                vendor: Config.sharedDisplayVendor,
                model: Config.sharedDisplayModel,
                builtin: false,
                shared: true,
                attached: false,
                side: Config.side.rawValue
            ))
        }

        return monitors.sorted { lhs, rhs in
            if lhs.x != rhs.x { return lhs.x < rhs.x }
            return lhs.y < rhs.y
        }
    }

    private static func isShared(vendor: UInt32, model: UInt32) -> Bool {
        vendor == Config.sharedDisplayVendor && model == Config.sharedDisplayModel
    }

    private static func onlineIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        for screen in NSScreen.screens {
            let raw = screen.deviceDescription[key]
            let id: CGDirectDisplayID?
            if let number = raw as? NSNumber {
                id = number.uint32Value
            } else if let number = raw as? CGDirectDisplayID {
                id = number
            } else {
                id = nil
            }
            if let id {
                names[id] = screen.localizedName
            }
        }
        return names
    }
}
