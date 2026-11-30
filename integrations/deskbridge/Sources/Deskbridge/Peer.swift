import Foundation
import Network

struct PeerMessage: Codable {
    var type: String
    var side: String?
    var id: String?
    var ok: Bool?
    var error: String?
    var attached: Bool?
    /// Claimed M70 ownership (`personal` / `work`). Kept in sync so both Macs
    /// agree without asking Samsung's cloud.
    var panel: String?
    /// On `take`: the sender has already switched the monitor's input.
    var moved: Bool?
    /// Displays this Mac can see right now, in its own macOS arrangement.
    var displays: [DeskMonitor]?
    /// On `app`: which button (see `DeskApps`) and what to do with it.
    var app: String?
    var verb: String?
    /// On `appDone`: the sentence to show on the phone.
    var note: String?
}

/// The link between the two Macs. A hotkey has to make one Mac let the monitor go
/// before the other one takes it, and that needs a real acknowledgement — Deskflow
/// can relay a keypress but never tells you it landed.
///
/// The work Mac listens and advertises over Bonjour; the personal Mac dials it.
/// Direction only decides who connects, not who can send. The bytes are TLS,
/// and each side pins the other's certificate the first time it sees it.
final class Peer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kabir.deskbridge.peer")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var inbound = Data()
    private var waiting: [String: CheckedContinuation<PeerMessage, Never>] = [:]
    private var retry: DispatchWorkItem?

    /// A TCP connection is not proof of a peer. It has to say hello and name itself
    /// as the other Mac first, otherwise a stale build or a second copy on this
    /// machine looks like a working link and silently eats every release request.
    private var greeted = false
    private var currentKey: String?
    private var refused: Set<String> = []

    /// Called when the other Mac asks this one to give up the monitor.
    var onRelease: (@Sendable () async -> Result<Void, Error>)?
    /// Called when the other Mac says it has already let go and this Mac should take over.
    var onTake: (@Sendable (_ panelMoved: Bool) async -> Void)?
    /// Called when the other Mac could not switch the input and asks this one to.
    var onMove: (@Sendable (Side) async -> Void)?
    /// Called when the phone asks for an app button that belongs to this Mac.
    var onApp: (@Sendable (DeskVerb, String) async -> Result<String, Error>)?
    /// Called whenever the link or the peer's reported state changes.
    var onChange: (@Sendable () -> Void)?

    private(set) var isLinked = false
    private(set) var peerAttached = false
    /// The other Mac's view of which side owns the panel, when it last said.
    private(set) var peerPanel: Side?

    private let displaysLock = NSLock()
    private var storedDisplays: [DeskMonitor] = []
    private var remoteSignature = ""

    /// Displays the other Mac last reported. Safe to read from the main thread.
    var remoteDisplays: [DeskMonitor] {
        displaysLock.lock()
        defer { displaysLock.unlock() }
        return storedDisplays
    }

    // MARK: - Lifecycle

    private var isDialer: Bool { Config.side != Config.listeningSide }

    func start() {
        queue.async {
            if self.isDialer {
                self.dial()
            } else {
                self.listen()
            }
        }
    }

    private func listen() {
        do {
            let listener = try NWListener(using: PeerTLS.parameters(), on: NWEndpoint.Port(rawValue: Config.peerPort)!)
            listener.service = NWListener.Service(name: Config.side.rawValue, type: Config.peerServiceType)
            listener.newConnectionHandler = { [weak self] incoming in
                self?.adopt(incoming)
            }
            listener.start(queue: queue)
            self.listener = listener
            log("peer listener up on \(Config.peerPort)")
        } catch {
            log("peer listener failed: \(error.localizedDescription); retrying")
            scheduleRetry { self.listen() }
        }
    }

    private func dial() {
        guard connection == nil else { return }
        browser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjour(type: Config.peerServiceType, domain: nil)
        let params: NWParameters
        do {
            params = try PeerTLS.parameters()
        } catch {
            log("peer TLS setup failed: \(error.localizedDescription); retrying")
            scheduleRetry { self.dial() }
            return
        }
        let browser = NWBrowser(for: descriptor, using: params)
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                log("peer browser failed: \(error.localizedDescription); retrying")
                self?.scheduleRetry { self?.dial() }
            case .waiting(let error):
                // Almost always the Local Network permission being denied or unset.
                log("peer browser waiting: \(error.localizedDescription)")
            case .ready:
                log("peer browser ready; looking for the \(Config.side.other.title)")
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            log("peer browser sees \(results.count) service(s): \(results.map { String(describing: $0.endpoint) }.joined(separator: ", "))")
            guard self.connection == nil else { return }
            for found in results {
                let key = String(describing: found.endpoint)
                guard !self.refused.contains(key) else { continue }
                log("dialing \(key)")
                let connectionParams: NWParameters
                do {
                    connectionParams = try PeerTLS.parameters()
                } catch {
                    log("peer TLS setup failed: \(error.localizedDescription)")
                    return
                }
                self.adopt(NWConnection(to: found.endpoint, using: connectionParams), key: key)
                return
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func scheduleRetry(_ work: @escaping () -> Void) {
        retry?.cancel()
        let item = DispatchWorkItem(block: work)
        retry = item
        queue.asyncAfter(deadline: .now() + 5, execute: item)
    }

    private func adopt(_ connection: NWConnection, key: String? = nil) {
        self.connection?.cancel()
        self.connection = connection
        self.currentKey = key
        self.inbound = Data()
        self.greeted = false
        self.isLinked = false
        // A connection that was replaced or dropped still reports its own ending.
        // Acting on that would tear down the newer connection, so only the current
        // one is listened to.
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .ready:
                self.announce()
            case .failed(let error):
                log("peer connection failed: \(error.localizedDescription)")
                self.drop()
            case .waiting(let error):
                log("peer connection waiting: \(error.localizedDescription)")
            case .cancelled:
                self.drop()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
        // Nothing counts as a link until the other end identifies itself. An
        // attempt can also stall without ever failing, and while it is current no
        // new one is made, so give up on it and let the dialer start again.
        queue.asyncAfter(deadline: .now() + Config.linkTimeout) { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection, !self.greeted else { return }
            log("the connection to the other Mac did not complete; trying again")
            self.drop()
        }
    }

    /// Hang up and remember not to dial this endpoint again.
    private func refuse(_ reason: String) {
        log("refusing the peer on \(currentKey ?? "an inbound connection"): \(reason)")
        if let currentKey { refused.insert(currentKey) }
        drop()
    }

    private func drop() {
        connection?.cancel()
        connection = nil
        currentKey = nil
        greeted = false
        isLinked = false
        peerAttached = false
        peerPanel = nil
        setRemoteDisplays([])
        remoteSignature = ""
        for (_, continuation) in waiting {
            continuation.resume(returning: PeerMessage(type: "released", ok: false, error: "The other Mac went away."))
        }
        waiting.removeAll()
        onChange?()
        if isDialer {
            scheduleRetry { self.dial() }
        }
    }

    // MARK: - Wire

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection else { return }
            if let data, !data.isEmpty {
                self.inbound.append(data)
                while let newline = self.inbound.firstIndex(of: 0x0A) {
                    let line = self.inbound[self.inbound.startIndex..<newline]
                    self.inbound.removeSubrange(self.inbound.startIndex...newline)
                    if let message = try? JSONDecoder().decode(PeerMessage.self, from: Data(line)) {
                        self.handle(message)
                    }
                }
            }
            // Handling a message can drop this connection.
            guard self.connection === connection else { return }
            if isComplete || error != nil {
                self.drop()
                return
            }
            self.receive(on: connection)
        }
    }

    private func write(_ message: PeerMessage) {
        guard let connection, let data = try? JSONEncoder().encode(message) else { return }
        connection.send(content: data + Data([0x0A]), completion: .contentProcessed { _ in })
    }

    private func announce() {
        queue.async {
            let displays = self.snapshotDisplays()
            self.write(PeerMessage(
                type: "hello",
                side: Config.side.rawValue,
                attached: SharedDisplay.state().isAttached,
                panel: MonitorInput.claimed()?.rawValue,
                displays: displays
            ))
        }
    }

    /// Display names come from AppKit, so the inventory runs on the main thread.
    /// Callers always reach `announce` through `queue.async`, so waiting on main
    /// here cannot deadlock against a main thread that is itself waiting on this queue.
    private func snapshotDisplays() -> [DeskMonitor] {
        if Thread.isMainThread { return DisplayInventory.local() }
        return DispatchQueue.main.sync { DisplayInventory.local() }
    }

    private func setRemoteDisplays(_ displays: [DeskMonitor]) {
        displaysLock.lock()
        storedDisplays = displays
        displaysLock.unlock()
        let signature = displays.map(\.key).sorted().joined(separator: ",")
        guard signature != remoteSignature else { return }
        remoteSignature = signature
        if displays.isEmpty {
            log("other Mac reports no displays")
        } else {
            log("other Mac sees \(displays.map { "\($0.name) \(Int($0.width))×\(Int($0.height))" }.joined(separator: ", "))")
        }
    }

    /// Let the other Mac know whether this one currently has the panel on its desktop.
    func publishState() { announce() }

    private func handle(_ message: PeerMessage) {
        // Nothing but a hello is acted on before the other end is identified, so a
        // stray connection can never talk this Mac into dropping its display.
        guard message.type == "hello" || greeted else {
            log("ignoring \(message.type) from an unidentified peer")
            return
        }
        switch message.type {
        case "hello":
            guard let side = message.side.flatMap(Side.init(rawValue:)) else {
                refuse("its hello named no side, so it is not this version of desk control")
                return
            }
            guard side != Config.side else {
                refuse("it claims to be the \(side.title) too, so it is this machine or a duplicate")
                return
            }
            if !greeted {
                greeted = true
                isLinked = true
                log("linked to the \(side.title)")
            }
            peerAttached = message.attached ?? false
            if let claimed = message.panel.flatMap(Side.init(rawValue:)) {
                peerPanel = claimed
                MonitorInput.adoptClaim(claimed)
            }
            if let displays = message.displays {
                setRemoteDisplays(displays)
            }
            onChange?()

        case "release":
            let id = message.id ?? ""
            Task { [weak self] in
                guard let self else { return }
                let result = await self.onRelease?() ?? .success(())
                var reply = PeerMessage(type: "released", id: id)
                switch result {
                case .success:
                    reply.ok = true
                case .failure(let error):
                    reply.ok = false
                    reply.error = error.localizedDescription
                }
                reply.attached = SharedDisplay.state().isAttached
                self.queue.async { self.write(reply) }
            }

        case "released":
            guard let id = message.id, let continuation = waiting.removeValue(forKey: id) else { return }
            peerAttached = message.attached ?? false
            continuation.resume(returning: message)

        case "take":
            let moved = message.moved ?? false
            Task { [weak self] in
                await self?.onTake?(moved)
                self?.announce()
            }

        case "move":
            guard let side = message.side.flatMap(Side.init(rawValue:)) else { return }
            Task { [weak self] in
                await self?.onMove?(side)
                self?.announce()
            }

        case "app":
            let id = message.id ?? ""
            let verb = message.verb.flatMap(DeskVerb.init(rawValue:))
            let app = message.app ?? ""
            Task { [weak self] in
                guard let self else { return }
                var result: Result<String, Error> = .failure(Failure("The other Mac cannot do that."))
                if let verb, let onApp = self.onApp {
                    result = await onApp(verb, app)
                }
                var reply = PeerMessage(type: "appDone", id: id)
                switch result {
                case .success(let note):
                    reply.ok = true
                    reply.note = note
                case .failure(let error):
                    reply.ok = false
                    reply.error = error.localizedDescription
                }
                self.queue.async { self.write(reply) }
            }

        case "appDone":
            guard let id = message.id, let continuation = waiting.removeValue(forKey: id) else { return }
            continuation.resume(returning: message)

        default:
            break
        }
    }

    // MARK: - Requests

    /// Ask the other Mac to software-disconnect the monitor, and wait for it to
    /// confirm. Returns `nil` when there is no link, which the caller treats as
    /// "the other Mac is off" rather than an error.
    func requestRelease() async -> Result<Void, Error>? {
        guard isLinked else { return nil }
        let id = UUID().uuidString
        let reply = await withCheckedContinuation { (continuation: CheckedContinuation<PeerMessage, Never>) in
            queue.async {
                self.waiting[id] = continuation
                self.write(PeerMessage(type: "release", side: Config.side.rawValue, id: id))
                self.queue.asyncAfter(deadline: .now() + Config.releaseTimeout) {
                    guard let timedOut = self.waiting.removeValue(forKey: id) else { return }
                    timedOut.resume(returning: PeerMessage(
                        type: "released", ok: false, error: "The other Mac did not answer in time."
                    ))
                }
            }
        }
        if reply.ok == true { return .success(()) }
        return .failure(Failure(reply.error ?? "The other Mac could not let the monitor go."))
    }

    /// Ask the other Mac to run one of its app buttons, and wait for the answer.
    func requestApp(_ verb: DeskVerb, id app: String) async -> Result<String, Error> {
        guard isLinked else { return .failure(Failure("The \(Config.side.other.title) is offline.")) }
        let id = UUID().uuidString
        let reply = await withCheckedContinuation { (continuation: CheckedContinuation<PeerMessage, Never>) in
            queue.async {
                self.waiting[id] = continuation
                self.write(PeerMessage(type: "app", id: id, app: app, verb: verb.rawValue))
                self.queue.asyncAfter(deadline: .now() + Config.appTimeout) {
                    guard let timedOut = self.waiting.removeValue(forKey: id) else { return }
                    timedOut.resume(returning: PeerMessage(
                        type: "appDone",
                        ok: false,
                        error: "The \(Config.side.other.title) did not answer. Check that it is up to date."
                    ))
                }
            }
        }
        if reply.ok == true { return .success(reply.note ?? "Done.") }
        return .failure(Failure(reply.error ?? "The \(Config.side.other.title) could not do that."))
    }

    /// Tell the other Mac to take the monitor. Only sent after this Mac has
    /// already disconnected, so the other side does not need to ask anything back.
    func sendTake(panelMoved: Bool) {
        queue.async { self.write(PeerMessage(type: "take", side: Config.side.rawValue, moved: panelMoved)) }
    }

    /// Ask the other Mac to switch the monitor's input to this one.
    func sendMove() {
        queue.async { self.write(PeerMessage(type: "move", side: Config.side.rawValue)) }
    }
}
