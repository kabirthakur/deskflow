import CoreGraphics
import Foundation

/// Software connect/disconnect for the shared M70, the same call BetterDisplay
/// uses. The cable stays plugged; WindowServer just stops using the panel, which
/// is what removes the ghost desktop on whichever Mac is not driving it.
enum SharedDisplay {
    enum State: Equatable {
        /// On this Mac's desktop right now.
        case attached(CGDirectDisplayID)
        /// Known to WindowServer but software-disconnected.
        case detached(CGDirectDisplayID)
        /// Cable out, or this Mac has never seen it.
        case absent

        var isAttached: Bool { if case .attached = self { return true }; return false }
    }

    // MARK: - SkyLight

    private typealias GetDisplayList = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef?, UInt32, UInt8) -> Int32

    private static let skyLight: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY
    )

    private static let slsGetDisplayList: GetDisplayList? = skyLight
        .flatMap { dlsym($0, "SLSGetDisplayList") }
        .map { unsafeBitCast($0, to: GetDisplayList.self) }

    private static let slsConfigureDisplayEnabled: ConfigureEnabled? = skyLight
        .flatMap { dlsym($0, "SLSConfigureDisplayEnabled") }
        .map { unsafeBitCast($0, to: ConfigureEnabled.self) }

    static var isSupported: Bool { slsGetDisplayList != nil && slsConfigureDisplayEnabled != nil }

    // MARK: - Lookup

    private static func onlineIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Every display WindowServer knows about, including ones it has been told to
    /// stop using. CoreGraphics only reports the online subset.
    private static func windowServerIDs() -> [CGDirectDisplayID] {
        guard let getList = slsGetDisplayList else { return [] }
        var count: UInt32 = 0
        guard getList(0, nil, &count) == 0, count > 0 else { return [] }
        var ids = [UInt32](repeating: 0, count: Int(count))
        guard getList(count, &ids, &count) == 0 else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// The EDID numbers are not enough: the work Mac names the panel "Smart M70D"
    /// but reports different numbers for it, so the name counts too.
    static func isSharedDisplay(_ id: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsBuiltin(id) == 0 else { return false }
        if CGDisplayVendorNumber(id) == Config.sharedDisplayVendor,
           CGDisplayModelNumber(id) == Config.sharedDisplayModel {
            return true
        }
        return hasSharedName(id)
    }

    private static let namedLock = NSLock()
    private static var namedIDs: Set<CGDirectDisplayID> = []

    /// Names come from AppKit, so the list is read on the main thread and other
    /// threads use the last one read there.
    private static func hasSharedName(_ id: CGDirectDisplayID) -> Bool {
        let fresh: Set<CGDirectDisplayID>? = Thread.isMainThread
            ? Set(DisplayInventory.screenNames().filter { $0.value.hasPrefix(Config.sharedDisplayName) }.keys)
            : nil
        namedLock.lock()
        defer { namedLock.unlock() }
        if let fresh { namedIDs = fresh }
        return namedIDs.contains(id)
    }

    private static var cachedID: CGDirectDisplayID? {
        get {
            guard let raw = try? String(contentsOf: Config.displayIDFile, encoding: .utf8),
                  let value = UInt32(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            else { return nil }
            return value
        }
        set {
            guard let newValue else {
                try? FileManager.default.removeItem(at: Config.displayIDFile)
                return
            }
            try? FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
            try? String(newValue).write(to: Config.displayIDFile, atomically: true, encoding: .utf8)
        }
    }

    /// A software-disconnected display keeps its numeric id but drops its UUID and
    /// EDID, so it can no longer be recognised by vendor/model. That is why the id
    /// is written to disk every time the panel is seen online: it is the only way
    /// back. Each Mac has its own id and they are not interchangeable.
    static func state() -> State {
        let online = onlineIDs()
        if let id = online.first(where: isSharedDisplay) {
            cachedID = id
            return .attached(id)
        }
        let hidden = Set(windowServerIDs()).subtracting(online)
        if let cached = cachedID, hidden.contains(cached) {
            return .detached(cached)
        }
        if hidden.count == 1, let only = hidden.first {
            return .detached(only)
        }
        return .absent
    }

    // MARK: - Actions

    private static func setEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) throws {
        guard let configure = slsConfigureDisplayEnabled else {
            throw Failure("SkyLight is unavailable on this macOS build.")
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else {
            throw Failure("Could not begin a display configuration.")
        }
        guard configure(config, id, enabled ? 1 : 0) == 0 else {
            CGCancelDisplayConfiguration(config)
            throw Failure("WindowServer refused to \(enabled ? "enable" : "disable") display \(id).")
        }
        // Permanent is what makes the change survive; a session-scoped config is
        // reverted the moment the app that made it goes away.
        guard CGCompleteDisplayConfiguration(config, .permanently) == .success else {
            CGCancelDisplayConfiguration(config)
            throw Failure("Could not commit the display configuration.")
        }
    }

    /// Hand the monitor off: drop it from this Mac's desktop. Must happen before
    /// the panel switches inputs, otherwise this Mac can lose the display from
    /// WindowServer entirely and there is no id left to come back with.
    static func detach() throws {
        switch state() {
        case .detached, .absent:
            return
        case .attached(let id):
            guard CGDisplayIsBuiltin(id) == 0 else {
                throw Failure("Refusing to disconnect the built-in display.")
            }
            guard onlineIDs().count > 1 else {
                throw Failure("Refusing to disconnect the only display.")
            }
            cachedID = id
            try setEnabled(id, false)
            log("detached shared display id \(id)")
        }
    }

    /// Take the monitor back. Safe to call when it is already attached.
    static func attach() throws {
        switch state() {
        case .attached:
            return
        case .detached(let id):
            try setEnabled(id, true)
            log("attached shared display id \(id)")
        case .absent:
            throw Failure("The M70 is not in this Mac's display list. Check the cable.")
        }
    }

    static func describe() -> String {
        switch state() {
        case .attached(let id): return "on this Mac (id \(id))"
        case .detached(let id): return "disconnected here (id \(id))"
        case .absent: return "not seen by this Mac"
        }
    }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
