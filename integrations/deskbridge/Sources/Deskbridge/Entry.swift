import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let switcher = Switcher()
    private let hotkeys = Hotkeys()
    private let arrangement = ArrangementController()
    private var menuBar: MenuBar?
    private var controlServer: ControlServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("Deskbridge starting as the \(Config.side.title)")
        if !SharedDisplay.isSupported {
            log("SkyLight is unavailable; software disconnect will not work on this macOS build")
        }

        switcher.start()
        if Config.side == .personal {
            do {
                let server = try ControlServer { [weak self] side in
                    Task { @MainActor in self?.switcher.makePrimary(side) }
                }
                try server.start()
                controlServer = server
            } catch {
                log("could not start phone control: \(error.localizedDescription)")
            }
        }
        menuBar = MenuBar(switcher: switcher, controlURL: controlServer?.enrollmentURL) { [weak self] in
            self?.arrangement.show()
        }
        switcher.onUpdate = { [weak self] in
            guard let self else { return }
            self.menuBar?.render()
            self.arrangement.update(
                local: DisplayInventory.local(),
                remote: self.switcher.remoteDisplays,
                linked: self.switcher.isLinked
            )
        }
        menuBar?.render()
        arrangement.update(
            local: DisplayInventory.local(),
            remote: switcher.remoteDisplays,
            linked: switcher.isLinked
        )
        arrangement.show()

        hotkeys.install([
            .init(keyCode: Hotkeys.keyOne, modifiers: Hotkeys.controlOptionCommand) { [weak self] in
                self?.switcher.makePrimary(.personal)
            },
            .init(keyCode: Hotkeys.keyTwo, modifiers: Hotkeys.controlOptionCommand) { [weak self] in
                self?.switcher.makePrimary(.work)
            }
        ])
    }
}

@main
enum Entry {
    // NSApplication does not retain its delegate.
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        if let command = CommandLine.arguments.dropFirst().first {
            runCommand(command)
            return
        }
        let app = NSApplication.shared
        delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// Diagnostics, so the moving parts can be checked one at a time from a shell
    /// instead of through the menu bar. Detached because the main thread blocks on
    /// the semaphore below.
    private static func runCommand(_ command: String) {
        if command == "--displays" {
            // On the main thread. Hopping to the main actor from the detached task
            // below deadlocks, because this function is already blocking the main thread.
            printDisplays(DisplayInventory.local())
            return
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            switch command {
            case "--status":
                print("this Mac:     \(Config.side.title) (\(Config.side.inputSource))")
                print("TLS identity: \(PeerTLS.localFingerprint() ?? "unavailable")")
                print("TLS peer pin: \(PeerTrust.pinned ?? "none yet")")
                print("SkyLight:     \(SharedDisplay.isSupported ? "available" : "MISSING")")
                print("M70 here:     \(SharedDisplay.describe())")
                print("LAN remote:   \(TizenRemote.isPaired ? "paired" : "NOT PAIRED — run --pair")")
                print("claimed:      \(MonitorInput.claimed()?.title ?? "none yet (press a hotkey once)")")
                print("keys:         personal=\(Config.tizenKeyPersonal)  work=\(Config.tizenKeyWork)")
                if Config.side == .personal,
                   let server = try? ControlServer(onSwitch: { _ in }) {
                    print("phone:        \(server.enrollmentURL.absoluteString)")
                }
            case "--control-url":
                guard Config.side == .personal else {
                    print("phone control runs on the Personal Mac")
                    break
                }
                do {
                    let server = try ControlServer(onSwitch: { _ in })
                    print(server.enrollmentURL.absoluteString)
                } catch {
                    print("failed: \(error.localizedDescription)")
                }
            case "--detach":
                do { try SharedDisplay.detach(); print("detached; \(SharedDisplay.describe())") }
                catch { print("failed: \(error.localizedDescription)") }
            case "--attach":
                do { try SharedDisplay.attach(); print("attached; \(SharedDisplay.describe())") }
                catch { print("failed: \(error.localizedDescription)") }
            case "--pair":
                print("Approve the prompt on the M70 now. Waiting up to 60s…")
                do { try await TizenRemote.pair(); print("paired with the M70") }
                catch { print("failed: \(error.localizedDescription)") }
            case "--toggle":
                do { try await TizenRemote.toggleSource(); print("pressed \(Config.tizenToggleKey) over the LAN") }
                catch { print("failed: \(error.localizedDescription)") }
            case "--select-personal", "--select-work":
                let side: Side = command == "--select-personal" ? .personal : .work
                do {
                    try await MonitorInput.select(side)
                    print("sent \(side.tizenKey); claimed \(side.inputSource)")
                } catch {
                    print("failed: \(error.localizedDescription)")
                }
            case "--personal", "--work":
                let side = command == "--personal" ? Side.personal : Side.work
                DistributedNotificationCenter.default().postNotificationName(
                    switchNotification, object: side.rawValue, deliverImmediately: true
                )
                print("asked the running Deskbridge to make the \(side.title) primary")
            default:
                print("usage: Deskbridge [--status | --control-url | --displays | --personal | --work | --detach | --attach | --toggle | --select-personal | --select-work | --pair]")
            }
            done.signal()
        }
        done.wait()
    }

    private static func printDisplays(_ monitors: [DeskMonitor]) {
        if monitors.isEmpty { print("no displays") }
        for monitor in monitors {
            let flags = [
                monitor.builtin ? "builtin" : nil,
                monitor.shared ? "shared" : nil,
                monitor.attached ? "attached" : "disconnected"
            ].compactMap { $0 }.joined(separator: ", ")
            print("\(monitor.name)  id=\(monitor.id)  \(Int(monitor.width))×\(Int(monitor.height)) at \(Int(monitor.x)),\(Int(monitor.y))  \(flags)")
        }
    }
}
