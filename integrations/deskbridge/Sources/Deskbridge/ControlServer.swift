import Foundation
import Network
import Security

/// A tiny authenticated HTTPS control surface intended for an old phone on the
/// desk. It deliberately has two actions and no general command execution.
final class ControlServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kabir.deskbridge.control")
    private let token: String
    private let onSwitch: @Sendable (Side) -> Void
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(onSwitch: @escaping @Sendable (Side) -> Void) throws {
        token = try Self.loadOrCreateToken()
        self.onSwitch = onSwitch
    }

    var enrollmentURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = ProcessInfo.processInfo.hostName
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
            respond(connection, contentType: "text/html; charset=utf-8", body: page(message: nil))
        case ("GET", "/health"):
            respond(connection, contentType: "application/json", body: "{\"ok\":true}")
        case ("POST", "/switch/personal"):
            onSwitch(.personal)
            respond(connection, contentType: "text/html; charset=utf-8", body: page(message: "Switching to Personal Mac…"))
        case ("POST", "/switch/work"):
            onSwitch(.work)
            respond(connection, contentType: "text/html; charset=utf-8", body: page(message: "Switching to Work Mac…"))
        default:
            respond(connection, status: "404 Not Found", body: "Not found.")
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
        extraHeaders: [String] = []
    ) {
        let payload = Data(body.utf8)
        let headers = ([
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(payload.count)",
            "Cache-Control: no-store",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close"
        ] + extraHeaders + ["", ""]).joined(separator: "\r\n")
        connection.send(content: Data(headers.utf8) + payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func page(message: String?) -> String {
        let status = message.map { "<p class=\"status\">\($0)</p>" } ?? "<p class=\"status\">Choose where the desk should go.</p>"
        return """
        <!doctype html><html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#0b1020"><title>Deskflow Desk Control</title>
        <style>
        *{box-sizing:border-box}body{margin:0;min-height:100vh;background:#0b1020;color:#fff;font:600 18px system-ui,-apple-system,sans-serif;display:grid;place-items:center;padding:calc(24px + env(safe-area-inset-top)) 24px calc(24px + env(safe-area-inset-bottom))}.deck{width:min(680px,100%)}h1{font-size:clamp(30px,8vw,54px);margin:0 0 8px}.status{color:#aab4d0;margin:0 0 28px}.buttons{display:grid;grid-template-columns:repeat(2,1fr);gap:18px}form{margin:0}button{width:100%;min-height:42vh;border:0;border-radius:28px;color:#fff;font:700 clamp(24px,7vw,44px) system-ui;box-shadow:0 18px 50px #0008;touch-action:manipulation}button:active{transform:scale(.97)}.personal{background:linear-gradient(145deg,#6254ff,#8a4dff)}.work{background:linear-gradient(145deg,#087fce,#00a9a0)}small{display:block;font-size:15px;opacity:.72;margin-top:12px}@media(max-width:560px){.buttons{grid-template-columns:1fr}button{min-height:30vh}}
        </style></head><body><main class="deck"><h1>Deskflow</h1>\(status)<div class="buttons">
        <form method="post" action="/switch/personal"><button class="personal">Personal<small>HDMI 2</small></button></form>
        <form method="post" action="/switch/work"><button class="work">Work<small>USB-C</small></button></form>
        </div></main></body></html>
        """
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
