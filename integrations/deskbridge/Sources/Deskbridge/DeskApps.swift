import AppKit
import ApplicationServices

/// When the phone chimes for a button: at these minutes of every hour, from `from`
/// o'clock up to `until` o'clock on the 24-hour clock.
struct DeskAlarm: Sendable {
    var minutes: [Int]
    var from: Int
    var until: Int
}

/// One app button on the phone page.
struct DeskApp: Sendable {
    let id: String
    /// The Mac the app opens on.
    let side: Side
    let title: String
    /// Tried in order.
    let bundleIDs: [String]
    /// The name in the Applications folder, used if no identifier is found.
    let appName: String
    /// Opened in the app when set.
    var page: URL? = nil
    /// Whether the button has a "next window" companion.
    var cycles = false
    /// When set, the phone chimes for this button on a schedule.
    var alarm: DeskAlarm? = nil
}

enum DeskVerb: String, Sendable {
    case open
    case next
    /// Fetch the app's picture for the phone page.
    case icon
}

/// The app buttons. This list is the whole of what the phone page, or the other
/// Mac, can ask for: a request carries only a verb and an id, never a path, a
/// command or a web address.
enum DeskApps {
    static let all: [DeskApp] = [
        DeskApp(
            id: "personal-chrome", side: .personal, title: "Chrome",
            bundleIDs: ["com.google.Chrome"], appName: "Google Chrome"
        ),
        DeskApp(
            id: "personal-whatsapp", side: .personal, title: "WhatsApp",
            bundleIDs: ["net.whatsapp.WhatsApp"], appName: "WhatsApp"
        ),
        DeskApp(
            id: "personal-visa", side: .personal, title: "US Visa",
            bundleIDs: ["com.google.Chrome"], appName: "Google Chrome",
            page: URL(string: "https://www.ustraveldocs.com/in/en/nonimmigrant-visa"),
            alarm: DeskAlarm(minutes: [24, 54], from: 9, until: 19)
        ),
        DeskApp(
            id: "work-chrome", side: .work, title: "Chrome",
            bundleIDs: ["com.google.Chrome"], appName: "Google Chrome", cycles: true
        ),
        DeskApp(
            id: "work-teams", side: .work, title: "Teams",
            bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"], appName: "Microsoft Teams", cycles: true
        ),
        DeskApp(
            id: "work-outlook", side: .work, title: "Outlook",
            bundleIDs: ["com.microsoft.Outlook"], appName: "Microsoft Outlook", cycles: true
        ),
        DeskApp(
            id: "work-slack", side: .work, title: "Slack",
            bundleIDs: ["com.tinyspeck.slackmacgap"], appName: "Slack", cycles: true
        ),
        DeskApp(
            id: "work-cursor", side: .work, title: "Cursor",
            bundleIDs: ["com.todesktop.230313mzl4w4u92"], appName: "Cursor", cycles: true
        )
    ]

    static func find(_ id: String) -> DeskApp? {
        all.first { $0.id == id }
    }

    /// Runs on the Mac the app belongs to. Success carries a sentence for the phone,
    /// or for `.icon` the picture as a base64 PNG.
    @MainActor
    static func perform(_ verb: DeskVerb, id: String) async -> Result<String, Error> {
        guard let app = find(id), app.side == Config.side else {
            return .failure(Failure("That button is not available on the \(Config.side.title)."))
        }
        if verb != .icon { log("app button: \(verb.rawValue) \(id)") }
        do {
            switch verb {
            case .open:
                return .success(try await open(app))
            case .next:
                return .success(try nextWindow(app))
            case .icon:
                return .success(try icon(app).base64EncodedString())
            }
        } catch {
            log("app button \(id) failed: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    @MainActor
    private static func location(of app: DeskApp) -> URL? {
        for identifier in app.bundleIDs {
            if let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                return found
            }
        }
        return ["/Applications", NSHomeDirectory() + "/Applications"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("\(app.appName).app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @MainActor
    private static func open(_ app: DeskApp) async throws -> String {
        guard let location = location(of: app) else {
            throw Failure("\(app.appName) is not installed on the \(app.side.title).")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let page = app.page {
            _ = try await NSWorkspace.shared.open([page], withApplicationAt: location, configuration: configuration)
        } else {
            _ = try await NSWorkspace.shared.openApplication(at: location, configuration: configuration)
        }
        return "Opened \(app.title) on the \(app.side.title)."
    }

    /// The icon macOS shows for the installed app, as a small PNG.
    @MainActor
    private static func icon(_ app: DeskApp) throws -> Data {
        guard let location = location(of: app) else {
            throw Failure("\(app.appName) is not installed on the \(app.side.title).")
        }
        let pixels = 160
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Failure("Could not draw the \(app.title) icon.")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSWorkspace.shared.icon(forFile: location.path).draw(
            in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
            from: .zero, operation: .copy, fraction: 1
        )
        context.flushGraphics()
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure("Could not save the \(app.title) icon.")
        }
        return png
    }

    /// Bring the app's backmost window to the front. Pressing again brings the next
    /// backmost, so repeated presses go round every window. Windows that are
    /// minimised, full screen elsewhere or on another desktop are not listed by macOS
    /// or are skipped.
    @MainActor
    private static func nextWindow(_ app: DeskApp) throws -> String {
        guard AXIsProcessTrusted() else {
            throw Failure("Allow Deskflow under Accessibility on the \(app.side.title) to change windows.")
        }
        var identifiers = app.bundleIDs
        if let installed = location(of: app).flatMap({ Bundle(url: $0)?.bundleIdentifier }),
           !identifiers.contains(installed) {
            identifiers.append(installed)
        }
        guard let running = identifiers
            .flatMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0) })
            .first
        else {
            throw Failure("\(app.title) is not open on the \(app.side.title).")
        }

        let process = AXUIElementCreateApplication(running.processIdentifier)
        // An app that has hung must not hang desk control with it.
        AXUIElementSetMessagingTimeout(process, 2)
        guard let listed = attribute(process, kAXWindowsAttribute) as? [AXUIElement] else {
            throw Failure("Could not read the \(app.title) windows.")
        }
        let windows = listed.filter { window in
            (attribute(window, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole
                && (attribute(window, kAXMinimizedAttribute) as? Bool) != true
        }
        // The list runs front to back.
        guard let target = windows.last else {
            throw Failure("\(app.title) has no window on the current desktop.")
        }
        AXUIElementSetAttributeValue(process, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        running.activate(options: [])
        // Window titles stay on this Mac; only the count is sent back.
        return windows.count == 1
            ? "\(app.title) has one window here."
            : "\(app.title): showing the next of \(windows.count) windows."
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
