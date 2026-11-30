import AppKit

/// The desk control helper that Deskflow bundles and runs. It has no Dock icon. It
/// shows the desk switch in the menu bar, and Deskflow's own menus drive it through
/// `HostChannel`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let switcher = Switcher()
    private let hotkeys = Hotkeys()
    private let arrangement = ArrangementController()
    private let host = HostChannel()
    private var controlServer: ControlServer?
    private var menuBar: MenuBar?

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("desk control starting as the \(Config.side.title)")
        if !SharedDisplay.isSupported {
            log("SkyLight is unavailable; software disconnect will not work on this macOS build")
        }
        // An old standalone Deskbridge would hold the ports and hotkeys.
        LegacyDeskbridge.retire()

        switcher.onUpdate = { [weak self] in self?.render() }
        switcher.start()
        if Config.side == .personal {
            do {
                let server = try ControlServer(
                    onSwitch: { [weak self] side in
                        Task { @MainActor in self?.switcher.makePrimary(side) }
                    },
                    onApp: { [weak self] verb, app in
                        await self?.runApp(verb, app) ?? "Deskflow is closing."
                    },
                    onIcon: { [weak self] app in
                        await self?.appIcon(app)
                    }
                )
                try server.start()
                controlServer = server
            } catch {
                log("could not start phone control: \(error.localizedDescription)")
            }
        }

        menuBar = MenuBar(switcher: switcher, controlURL: controlServer?.enrollmentURL) { [weak self] in
            self?.arrangement.show()
        }

        hotkeys.install([
            .init(keyCode: Hotkeys.keyOne, modifiers: Hotkeys.controlOptionCommand) { [weak self] in
                self?.switcher.makePrimary(.personal)
            },
            .init(keyCode: Hotkeys.keyTwo, modifiers: Hotkeys.controlOptionCommand) { [weak self] in
                self?.switcher.makePrimary(.work)
            }
        ])

        render()
        host.listen(
            onCommand: { [weak self] command in
                Task { @MainActor in self?.handle(command) }
            },
            onClose: {
                // Deskflow quit or died. Never outlive it.
                log("Deskflow closed the connection; stopping desk control")
                exit(0)
            }
        )
    }

    private func runApp(_ verb: DeskVerb, _ app: DeskApp) async -> String {
        await switcher.runApp(verb, app)
    }

    private func appIcon(_ app: DeskApp) async -> Data? {
        await switcher.appIcon(app)
    }

    private func handle(_ command: String) {
        switch command {
        case "personal": switcher.makePrimary(.personal)
        case "work": switcher.makePrimary(.work)
        case "arrange": arrangement.show()
        case "pair": switcher.pairMonitor()
        default: log("unknown command from Deskflow: \(command)")
        }
    }

    private func render() {
        menuBar?.render()
        controlServer?.update(linked: switcher.isLinked)
        arrangement.update(
            local: DisplayInventory.local(),
            remote: switcher.remoteDisplays,
            linked: switcher.isLinked,
            owner: switcher.panelSide
        )
        host.publish(HostStatus(
            side: Config.side.rawValue,
            panel: switcher.panelSide?.rawValue,
            linked: switcher.isLinked,
            display: SharedDisplay.describe(),
            paired: TizenRemote.isPaired,
            busy: switcher.activity != nil,
            activity: switcher.activity,
            problem: switcher.panelError,
            phoneURL: controlServer?.enrollmentURL.absoluteString
        ))
    }
}

@main
enum Entry {
    // NSApplication does not retain its delegate.
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        let command = CommandLine.arguments.dropFirst().first ?? ""
        guard command == "--embedded" else {
            runCommand(command)
            return
        }
        // A closed pipe must not kill the process before it can exit cleanly.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// Diagnostics, so the moving parts can be checked one at a time from a shell.
    /// Detached because the main thread blocks on the semaphore below.
    private static func runCommand(_ command: String) {
        if command == "--displays" {
            // On the main thread. Hopping to the main actor from the detached task
            // below deadlocks, because this function is already blocking the main thread.
            printDisplays(DisplayInventory.local())
            return
        }
        if command == "--tls-selftest" {
            do {
                try TLSSelfTest.run()
                print("TLS self-test passed")
            } catch {
                print("TLS self-test FAILED: \(error.localizedDescription)")
                exit(1)
            }
            return
        }
        // Screen names can only be read here, on the main thread; this remembers them.
        _ = SharedDisplay.state()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            switch command {
            case "--status":
                print("this Mac:     \(Config.side.title) (\(Config.side.inputSource))")
                print("TLS identity: \(PeerTLS.localFingerprint() ?? "unavailable")")
                print("TLS peer pin: \(PeerTrust.pinned ?? "none yet")")
                print("SkyLight:     \(SharedDisplay.isSupported ? "available" : "MISSING")")
                print("M70 here:     \(SharedDisplay.describe())")
                print("LAN remote:   \(TizenRemote.isPaired ? "paired" : "NOT PAIRED — use Desk Control > Pair Monitor")")
                print("claimed:      \(MonitorInput.claimed()?.title ?? "none yet (press a hotkey once)")")
                print("keys:         personal=\(Config.tizenKeyPersonal)  work=\(Config.tizenKeyWork)")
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
                print("Approve the prompt on the M70 now. Waiting up to 90s…")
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
                print("asked the running Deskflow to make the \(side.title) primary")
            default:
                print("This helper is started by Deskflow. Diagnostics: deskflow-desk-control [--status | --tls-selftest | --control-url | --displays | --personal | --work | --detach | --attach | --toggle | --select-personal | --select-work | --pair]")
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
