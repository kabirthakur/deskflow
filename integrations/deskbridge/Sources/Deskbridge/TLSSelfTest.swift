import Foundation
import Network

/// Proves on this Mac that the saved identity loads and that two ends can finish a
/// mutually authenticated TLS handshake with it. Runs over loopback and never
/// reads or changes the pinned fingerprint of the other Mac.
enum TLSSelfTest {
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var failure: String?
        private var finished = false
        private var accepted: [NWConnection] = []
        let done = DispatchSemaphore(value: 0)

        func finish(_ failure: String?) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            self.failure = failure
            done.signal()
        }

        /// Keeps the server side of the connection alive for the length of the test.
        func hold(_ connection: NWConnection) {
            lock.lock()
            defer { lock.unlock() }
            accepted.append(connection)
        }

        func release() {
            lock.lock()
            defer { lock.unlock() }
            accepted.forEach { $0.cancel() }
            accepted.removeAll()
        }

        var error: String? {
            lock.lock()
            defer { lock.unlock() }
            return failure
        }
    }

    static func run() throws {
        let queue = DispatchQueue(label: "com.kabir.deskbridge.selftest")
        let outcome = Outcome()
        let parameters = try PeerTLS.selfTestParameters()
        let listener = try NWListener(using: parameters)
        let clientParameters = try PeerTLS.selfTestParameters()

        listener.newConnectionHandler = { connection in
            outcome.hold(connection)
            connection.stateUpdateHandler = { state in
                if case .failed(let error) = state { outcome.finish("server side: \(error)") }
            }
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, _, error in
                if let data, !data.isEmpty {
                    outcome.finish(nil)
                } else {
                    outcome.finish("server received nothing: \(String(describing: error))")
                }
            }
        }
        let client = SelfTestClient(parameters: clientParameters, queue: queue, outcome: { outcome.finish($0) })
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                guard let port = listener?.port else { return outcome.finish("no listening port") }
                client.connect(port: port)
            case .failed(let error):
                outcome.finish("listener: \(error)")
            default:
                break
            }
        }
        listener.start(queue: queue)
        let timedOut = outcome.done.wait(timeout: .now() + 10) == .timedOut
        client.cancel()
        outcome.release()
        listener.cancel()
        if timedOut { throw Failure("The loopback handshake timed out.") }
        if let error = outcome.error { throw Failure(error) }
    }

    private final class SelfTestClient: @unchecked Sendable {
        private let parameters: NWParameters
        private let queue: DispatchQueue
        private let outcome: @Sendable (String) -> Void
        private var connection: NWConnection?

        init(parameters: NWParameters, queue: DispatchQueue, outcome: @escaping @Sendable (String) -> Void) {
            self.parameters = parameters
            self.queue = queue
            self.outcome = outcome
        }

        func connect(port: NWEndpoint.Port) {
            let connection = NWConnection(host: "127.0.0.1", port: port, using: parameters)
            let outcome = self.outcome
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready:
                    connection?.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
                case .failed(let error):
                    outcome("client side: \(error)")
                default:
                    break
                }
            }
            self.connection = connection
            connection.start(queue: queue)
        }

        func cancel() {
            queue.sync { connection?.cancel() }
        }
    }
}
