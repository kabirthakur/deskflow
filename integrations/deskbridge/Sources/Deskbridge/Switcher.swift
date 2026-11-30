import AppKit
import Foundation

/// The whole point of the app: two hotkeys, each one making one Mac the owner of
/// the M70.
///
/// Making a Mac primary is three steps in a strict order:
///   1. the Mac losing the monitor software-disconnects it, so it has no ghost desktop
///   2. the panel switches to the winning Mac's input (whichever Mac saw the keypress
///      sends this, and asks the other one to if it cannot)
///   3. the winning Mac software-reconnects it
///
/// Step 1 has to come first. If the input moves while the losing Mac still holds
/// the display, that Mac can drop it out of WindowServer completely and lose the
/// numeric id it needs to get the panel back later.
@MainActor
final class Switcher {
    private let peer = Peer()

    private(set) var panelSide: Side?
    private(set) var panelError: String?
    private(set) var localDisplay: SharedDisplay.State = .absent
    private(set) var activity: String?

    var isLinked: Bool { peer.isLinked }
    var remoteDisplays: [DeskMonitor] { peer.remoteDisplays }
    var onUpdate: (() -> Void)?

    private var working = false
    private var icons: [String: Data] = [:]
    private var mismatchStreak = 0

    func start() {
        DistributedNotificationCenter.default().addObserver(
            forName: switchNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.object as? String, let side = Side(rawValue: raw) else { return }
            Task { @MainActor in self?.makePrimary(side) }
        }

        peer.onRelease = { [weak self] in
            await self?.handleReleaseRequest() ?? .success(())
        }
        peer.onTake = { [weak self] moved in
            await self?.takeOver(panelMoved: moved)
        }
        peer.onMove = { side in
            do {
                try await MonitorInput.select(side, force: true)
            } catch {
                log("could not move the panel for the other Mac: \(error.localizedDescription)")
            }
        }
        peer.onApp = { verb, id in
            await DeskApps.perform(verb, id: id)
        }
        peer.onChange = { [weak self] in
            Task { @MainActor in self?.onUpdate?() }
        }
        peer.start()

        localDisplay = SharedDisplay.state()
        Task { await refresh() }

        Timer.scheduledTimer(withTimeInterval: Config.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.localDisplay = SharedDisplay.state()
                self?.peer.publishState()
                self?.onUpdate?()
            }
        }
    }

    // MARK: - Public entry points

    /// Bound to a hotkey on both Macs. Whichever Mac receives the keypress runs
    /// this, so the same two keys work no matter which screen the cursor is on.
    func makePrimary(_ side: Side) {
        guard !working else {
            log("ignoring switch to \(side.rawValue); one is already running")
            return
        }
        Task { await run(side) }
    }

    /// Apply the current owner again from the start: the other Mac lets go, the input
    /// is sent, and the owner reconnects. For when the desk and the monitor disagree.
    func refreshNow() {
        guard let owner = MonitorInput.claimed() ?? panelSide else {
            panelError = "Choose which Mac should have the monitor first."
            onUpdate?()
            return
        }
        log("refresh: applying the \(owner.title) again")
        makePrimary(owner)
    }

    /// A button on the phone page. Returns the sentence shown on the phone.
    func runApp(_ verb: DeskVerb, _ app: DeskApp) async -> String {
        switch await send(verb, app) {
        case .success(let note):
            return note
        case .failure(let error):
            return error.localizedDescription
        }
    }

    /// The picture for a phone button, fetched once from the Mac that has the app.
    func appIcon(_ app: DeskApp) async -> Data? {
        if let saved = icons[app.id] { return saved }
        guard case .success(let encoded) = await send(.icon, app),
              let picture = Data(base64Encoded: encoded)
        else { return nil }
        icons[app.id] = picture
        return picture
    }

    /// Run it here, or ask the Mac the app belongs to.
    private func send(_ verb: DeskVerb, _ app: DeskApp) async -> Result<String, Error> {
        if app.side == Config.side {
            return await DeskApps.perform(verb, id: app.id)
        }
        return await peer.requestApp(verb, id: app.id)
    }

    /// One-time approval on the monitor, started from Deskflow's menu.
    func pairMonitor() {
        guard !working else { return }
        working = true
        activity = "Approve the prompt on the monitor…"
        onUpdate?()
        Task {
            do {
                try await TizenRemote.pair()
                panelError = nil
                log("paired with the M70")
            } catch {
                panelError = "Pairing failed: \(error.localizedDescription)"
                log("pairing failed: \(error.localizedDescription)")
            }
            working = false
            activity = nil
            await refresh()
        }
    }

    // MARK: - Sequences

    private func run(_ side: Side) async {
        working = true
        activity = "Switching to \(side.title)…"
        onUpdate?()
        defer {
            working = false
            activity = nil
            onUpdate?()
        }

        if side == Config.side {
            await claim()
        } else {
            await concede(to: side)
        }
        await refresh()
    }

    /// This Mac wants the monitor.
    private func claim() async {
        switch await peer.requestRelease() {
        case .none:
            log("no link to the other Mac; taking the monitor anyway")
        case .success:
            log("the other Mac let the monitor go")
        case .failure(let error):
            // Recoverable: the other Mac keeps a ghost desktop until its next
            // switch, but its display id is still on disk, so nothing is lost.
            log("the other Mac did not release cleanly: \(error.localizedDescription)")
            panelError = "Other Mac did not release: \(error.localizedDescription)"
        }
        await takeOver()
    }

    /// Take the monitor without asking. Used after the other Mac has confirmed it
    /// let go, and when it tells us over the link that it already has.
    private func takeOver(panelMoved: Bool = false) async {
        if panelMoved {
            MonitorInput.setClaimed(Config.side)
            panelSide = Config.side
            panelError = nil
        } else {
            do {
                try await MonitorInput.select(Config.side, force: true)
                panelSide = Config.side
                panelError = nil
            } catch {
                panelError = error.localizedDescription
                log("could not move the panel: \(error.localizedDescription)")
                if peer.isLinked {
                    log("asking the other Mac to move the panel")
                    peer.sendMove()
                }
            }
        }
        await ensureAttached()
        peer.publishState()
        await repeatInput()
    }

    /// The first input command can arrive while this Mac's display is still
    /// disconnected, so the monitor sees no picture on that port and may stay where
    /// it was. Send it again once the picture is back. This does not read the input.
    private func repeatInput() async {
        try? await Task.sleep(nanoseconds: UInt64(Config.inputRepeatDelay * 1_000_000_000))
        // Another switch may have happened while waiting.
        guard MonitorInput.claimed() == Config.side else { return }
        do {
            try await MonitorInput.select(Config.side, force: true)
        } catch {
            log("could not repeat the input command: \(error.localizedDescription)")
        }
    }

    /// This Mac is giving the monitor away.
    private func concede(to side: Side) async {
        do {
            try SharedDisplay.detach()
            localDisplay = SharedDisplay.state()
            panelError = nil
        } catch {
            panelError = error.localizedDescription
            log("could not disconnect locally: \(error.localizedDescription)")
        }

        // Record the new owner immediately so the reconciler does not reattach
        // this Mac while the other one is still taking over.
        MonitorInput.setClaimed(side)
        panelSide = side

        // This Mac has let go, so it can safely move the input itself.
        var moved = false
        do {
            try await MonitorInput.select(side, force: true)
            moved = true
        } catch {
            panelError = error.localizedDescription
            log("could not move the panel from here: \(error.localizedDescription)")
        }
        // The other Mac reconnects its display, and moves the input if this one could not.
        if peer.isLinked {
            peer.sendTake(panelMoved: moved)
        }
        peer.publishState()
    }

    /// Answer to the other Mac's release request.
    private func handleReleaseRequest() async -> Result<Void, Error> {
        log("the other Mac asked for the monitor")
        do {
            try SharedDisplay.detach()
            localDisplay = SharedDisplay.state()
            onUpdate?()
            return .success(())
        } catch {
            log("release failed: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    /// Bring the panel back onto this Mac's desktop. An absent display means the
    /// input only just moved and macOS has not hot-plugged it yet, so wait it out.
    private func ensureAttached() async {
        for _ in 0..<10 {
            switch SharedDisplay.state() {
            case .attached:
                localDisplay = SharedDisplay.state()
                onUpdate?()
                return
            case .detached:
                do {
                    try SharedDisplay.attach()
                } catch {
                    log("reconnect attempt failed: \(error.localizedDescription)")
                }
            case .absent:
                break
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        localDisplay = SharedDisplay.state()
        if !localDisplay.isAttached {
            panelError = "The M70 did not come back on this Mac."
        }
        onUpdate?()
    }

    // MARK: - State

    private func refresh() async {
        localDisplay = SharedDisplay.state()
        panelSide = MonitorInput.claimed() ?? peer.peerPanel
        if !TizenRemote.isPaired {
            panelError = "Not paired with the monitor — choose Pair Monitor"
        }
        peer.publishState()
        onUpdate?()
        await reconcile()
    }

    /// Hold the display when claimed ownership says this Mac owns the panel, let
    /// it go when it does not. Claimed ownership is `last-input`, kept in sync
    /// over the peer link — not a live read from the panel.
    ///
    /// The handshake is what makes a switch fast and correctly ordered. This is
    /// what makes it end up right anyway when the other Mac is asleep, unreachable,
    /// or never got the message. Without it, a Mac that conceded stays disconnected
    /// forever and the panel shows a source nobody is driving.
    private func reconcile() async {
        guard !working, let panel = panelSide else {
            mismatchStreak = 0
            return
        }
        // Nothing to correct if this Mac cannot see the panel at all.
        if case .absent = localDisplay {
            mismatchStreak = 0
            return
        }

        let shouldHold = panel == Config.side
        guard shouldHold != localDisplay.isAttached else {
            mismatchStreak = 0
            return
        }

        // A single disagreement right after a switch is usually still settling.
        // Act only on one that survives the next poll.
        mismatchStreak += 1
        guard mismatchStreak >= 2 else { return }
        mismatchStreak = 0

        if shouldHold {
            log("claim is this Mac but the display is disconnected here; reattaching")
            await ensureAttached()
        } else {
            log("claim is the \(panel.title) but this Mac still holds the display; disconnecting")
            do {
                try SharedDisplay.detach()
                localDisplay = SharedDisplay.state()
                onUpdate?()
            } catch {
                log("could not disconnect: \(error.localizedDescription)")
            }
        }
        peer.publishState()
    }
}
