import AppKit

/// Desk control used to be a separate Deskbridge.app with its own login agent.
/// Turn that copy off if it is still around. Its state in `~/.deskbridge` is kept.
enum LegacyDeskbridge {
    private static let label = "com.kabir.deskbridge"

    static func retire() {
        let agent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        if FileManager.default.fileExists(atPath: agent.path) {
            let launchctl = Process()
            launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            launchctl.arguments = ["bootout", "gui/\(getuid())/\(label)"]
            do {
                try launchctl.run()
                launchctl.waitUntilExit()
            } catch {
                log("could not stop the old Deskbridge agent: \(error.localizedDescription)")
            }
            do {
                try FileManager.default.removeItem(at: agent)
                log("removed the old Deskbridge login agent")
            } catch {
                log("could not remove the old Deskbridge login agent: \(error.localizedDescription)")
            }
        }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: label) {
            log("stopping the old Deskbridge app")
            app.forceTerminate()
        }
    }
}
