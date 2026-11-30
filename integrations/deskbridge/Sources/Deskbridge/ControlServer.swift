import Foundation
import Network
import Security

/// A tiny authenticated HTTPS control surface intended for an old phone on the
/// desk. It switches the monitor and presses the fixed app buttons in `DeskApps`;
/// there is no general command execution.
final class ControlServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kabir.deskbridge.control")
    private let token: String
    private let onSwitch: @Sendable (Side) -> Void
    private let onApp: @Sendable (DeskVerb, DeskApp) async -> String
    private let onIcon: @Sendable (DeskApp) async -> Data?
    private let weather = Weather()
    /// Whether the other Mac is connected. Only touched on `queue`.
    private var linked = false
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(
        onSwitch: @escaping @Sendable (Side) -> Void,
        onApp: @escaping @Sendable (DeskVerb, DeskApp) async -> String = { _, _ in "" },
        onIcon: @escaping @Sendable (DeskApp) async -> Data? = { _ in nil }
    ) throws {
        token = try Self.loadOrCreateToken()
        self.onSwitch = onSwitch
        self.onApp = onApp
        self.onIcon = onIcon
    }

    private struct DeckState: Encodable {
        var owner: String?
        var linked: Bool
    }

    private struct Reply: Encodable {
        var message: String
    }

    func update(linked: Bool) {
        queue.async { self.linked = linked }
    }

    var enrollmentURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = PeerTLS.localHostName
        components.port = Int(Config.controlPort)
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        return components.url!
    }

    func start() throws {
        guard Config.side == .personal else { return }
        let listener = try NWListener(
            using: PeerTLS.controlServerParameters(),
            on: NWEndpoint.Port(rawValue: Config.controlPort)!
        )
        listener.service = NWListener.Service(name: "Deskbridge Control", type: Config.controlServiceType)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                log("phone control ready on HTTPS port \(Config.controlPort)")
            case .failed(let error):
                log("phone control failed: \(error.localizedDescription)")
            case .waiting(let error):
                log("phone control waiting: \(error.localizedDescription)")
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.receive(on: connection, accumulated: Data())
            case .failed, .cancelled:
                self.connections.removeValue(forKey: ObjectIdentifier(connection))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, complete, error in
            guard let self else { return }
            var request = accumulated
            if let data { request.append(data) }
            if request.count > 16_384 {
                self.respond(connection, status: "413 Payload Too Large", body: "Request too large.")
                return
            }
            if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.route(request, on: connection)
            } else if complete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, accumulated: request)
            }
        }
    }

    private func route(_ data: Data, on connection: NWConnection) {
        guard let text = String(data: data, encoding: .utf8) else {
            respond(connection, status: "400 Bad Request", body: "Invalid request.")
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count >= 2 else {
            respond(connection, status: "400 Bad Request", body: "Invalid request.")
            return
        }
        let method = String(request[0])
        let target = String(request[1])
        let headerPairs = lines.dropFirst().compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (
                line[..<colon].lowercased(),
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            )
        }
        // Repeated headers are valid HTTP. Joining them also prevents an
        // unauthenticated duplicate header from crashing the process.
        let headers = headerPairs.reduce(into: [String: String]()) { result, pair in
            result[pair.0] = result[pair.0].map { "\($0), \(pair.1)" } ?? pair.1
        }

        let components = URLComponents(string: "https://deskbridge.local\(target)")
        let supplied = components?.queryItems?.first(where: { $0.name == "token" })?.value
        if let supplied, secureEqual(supplied, token) {
            respond(
                connection,
                status: "303 See Other",
                body: "Enrolled.",
                extraHeaders: [
                    "Location: /",
                    "Set-Cookie: deskbridge=\(token); Path=/; Max-Age=31536000; Secure; HttpOnly; SameSite=Strict"
                ]
            )
            return
        }

        guard authorized(cookie: headers["cookie"]) else {
            respond(connection, status: "401 Unauthorized", body: "Choose Copy Phone Control Link in Deskflow on the Personal Mac, then open it here.")
            return
        }

        let path = components?.path ?? "/"
        switch (method, path) {
        case ("GET", "/"):
            respond(
                connection,
                contentType: "text/html; charset=utf-8",
                body: DeckPage.html(owner: MonitorInput.claimed())
            )
        case ("GET", "/app.js"):
            respond(connection, contentType: "text/javascript; charset=utf-8", body: DeckPage.script)
        case ("GET", "/state"):
            respond(connection, json: DeckState(owner: MonitorInput.claimed()?.rawValue, linked: linked))
        case ("GET", "/weather"):
            Task {
                let report = await self.weather.current()
                self.queue.async {
                    if let report {
                        self.respond(connection, json: report)
                    } else {
                        self.respond(connection, json: Reply(message: "Weather unavailable"))
                    }
                }
            }
        case ("GET", "/health"):
            respond(connection, contentType: "application/json", body: "{\"ok\":true}")
        case ("POST", "/switch/personal"):
            onSwitch(.personal)
            respond(connection, json: Reply(message: "Switching to Personal Mac…"))
        case ("POST", "/switch/work"):
            onSwitch(.work)
            respond(connection, json: Reply(message: "Switching to Work Mac…"))
        default:
            // `/icon/<id>`, `/open/<id>` and `/next/<id>`, for `DeskApps` only.
            let parts = path.split(separator: "/").map(String.init)
            if method == "GET", parts.count == 2, parts[0] == "icon", let app = DeskApps.find(parts[1]) {
                respondWithIcon(connection, app: app)
                return
            }
            guard method == "POST", parts.count == 2,
                  let verb = DeskVerb(rawValue: parts[0]),
                  let app = DeskApps.find(parts[1]),
                  verb == .open || (verb == .next && app.cycles)
            else {
                respond(connection, status: "404 Not Found", body: "Not found.")
                return
            }
            Task {
                let note = await self.onApp(verb, app)
                self.queue.async { self.respond(connection, json: Reply(message: note)) }
            }
        }
    }

    private func respond<Value: Encodable>(_ connection: NWConnection, json value: Value) {
        let data = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        respond(connection, contentType: "application/json", body: "", data: data)
    }

    private func respondWithIcon(_ connection: NWConnection, app: DeskApp) {
        // A button that opens a web page has its own picture.
        if app.page != nil {
            respond(connection, contentType: "image/svg+xml", body: Art.visa)
            return
        }
        Task {
            let picture = await self.onIcon(app)
            self.queue.async {
                if let picture {
                    // Kept by the phone, so it is only asked for once.
                    self.respond(
                        connection, contentType: "image/png", body: "",
                        data: picture, cache: "private, max-age=86400"
                    )
                } else {
                    self.respond(connection, contentType: "image/svg+xml", body: Art.letter(app.title))
                }
            }
        }
    }

    private func authorized(cookie: String?) -> Bool {
        let value = cookie?.split(separator: ";").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("deskbridge=") }?
            .dropFirst("deskbridge=".count)
        return value.map { secureEqual(String($0), token) } ?? false
    }

    private func secureEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func respond(
        _ connection: NWConnection,
        status: String = "200 OK",
        contentType: String = "text/plain; charset=utf-8",
        body: String,
        extraHeaders: [String] = [],
        data: Data? = nil,
        cache: String = "no-store"
    ) {
        let payload = data ?? Data(body.utf8)
        let headers = ([
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(payload.count)",
            "Cache-Control: \(cache)",
            "Content-Security-Policy: default-src 'none'; script-src 'self'; connect-src 'self'; img-src 'self'; style-src 'unsafe-inline'; form-action 'none'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close"
        ] + extraHeaders + ["", ""]).joined(separator: "\r\n")
        connection.send(content: Data(headers.utf8) + payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func loadOrCreateToken() throws -> String {
        if let saved = try? String(contentsOf: Config.controlTokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            return saved
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Failure("Could not create the phone control token.")
        }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
        try Data(token.utf8).write(to: Config.controlTokenFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Config.controlTokenFile.path)
        return token
    }
}
