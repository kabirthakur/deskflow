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
            respondWithPage(connection, message: nil)
        case ("GET", "/health"):
            respond(connection, contentType: "application/json", body: "{\"ok\":true}")
        case ("POST", "/switch/personal"):
            onSwitch(.personal)
            respondWithPage(connection, message: "Switching to Personal Mac…", switchingTo: .personal)
        case ("POST", "/switch/work"):
            onSwitch(.work)
            respondWithPage(connection, message: "Switching to Work Mac…", switchingTo: .work)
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
                self.queue.async { self.respondWithPage(connection, message: note) }
            }
        }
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
                    // Kept by the phone, so the page can reload without asking again.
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

    private func respondWithPage(_ connection: NWConnection, message: String?, switchingTo: Side? = nil) {
        respond(
            connection,
            contentType: "text/html; charset=utf-8",
            body: page(message: message, owner: switchingTo ?? MonitorInput.claimed())
        )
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
            "Content-Security-Policy: default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close"
        ] + extraHeaders + ["", ""]).joined(separator: "\r\n")
        connection.send(content: Data(headers.utf8) + payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func page(message: String?, owner: Side?) -> String {
        // With a known owner there is one button, showing where the monitor is and
        // where a press takes it.
        let targets = owner.map { [$0.other] } ?? Side.allCases
        let switches = targets.map { side -> String in
            let from = owner.map { "<span class=\"from\">\(Art.side($0))</span>\(Art.arrow)" } ?? ""
            return """
            <form method="post" action="/switch/\(side.rawValue)"><button class="switch \(side.rawValue)" aria-label="Switch to \(side.title)">\(from)\(Art.side(side))</button></form>
            """
        }.joined()
        let status = escaped(message ?? "")
        let columns = Side.allCases.map { side -> String in
            let rows = DeskApps.all.filter { $0.side == side }.map { app -> String in
                let next = app.cycles
                    ? """
                    <form method="post" action="/next/\(app.id)"><button class="next" aria-label="Next \(app.title) window">\(Art.nextWindow)</button></form>
                    """
                    : ""
                return """
                <div class="row"><form class="wide" method="post" action="/open/\(app.id)"><button class="app" aria-label="\(app.title)"><img src="/icon/\(app.id)" alt="\(app.title)"></button></form>\(next)</div>
                """
            }.joined()
            return "<section class=\"\(side.rawValue)\"><h2 aria-label=\"\(side.title)\">\(Art.side(side))</h2>\(rows)</section>"
        }.joined()
        // Reload the home page now and then so the switch button follows hotkey
        // switches. Going to "/" never repeats a button press.
        return """
        <!doctype html><html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta http-equiv="refresh" content="8;url=/">
        <meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#0b1020"><title>Deskflow Desk Control</title>
        <style>
        *{box-sizing:border-box}body{margin:0;min-height:100vh;background:#0b1020;color:#fff;font:600 16px system-ui,-apple-system,sans-serif;padding:calc(16px + env(safe-area-inset-top)) calc(14px + env(safe-area-inset-right)) calc(16px + env(safe-area-inset-bottom)) calc(14px + env(safe-area-inset-left))}.deck{max-width:720px;margin:0 auto}form{margin:0}button{width:100%;border:0;color:#fff;padding:0;display:flex;align-items:center;justify-content:center;touch-action:manipulation;-webkit-appearance:none}button:active{transform:scale(.95);filter:brightness(1.3)}.switches{display:flex;gap:12px}.switches form{flex:1}.switch{min-height:20vh;gap:5%;border-radius:28px;box-shadow:0 12px 36px #0008}.switch svg{width:84px;height:84px}.switch .from{display:flex;opacity:.5}.switch .from svg{width:52px;height:52px}.switch .arrow{width:40px;height:40px;opacity:.7}.switch.personal{background:linear-gradient(145deg,#6254ff,#8a4dff)}.switch.work{background:linear-gradient(145deg,#087fce,#00a9a0)}.status{text-align:center;min-height:20px;margin:10px 0 0}hr{border:0;border-top:2px solid #2a3350;margin:12px 0 16px}.columns{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.25fr)}section{padding-right:12px}section+section{border-left:2px solid #2a3350;padding:0 0 0 12px}h2{display:flex;justify-content:center;margin:0 0 12px}h2 svg{width:30px;height:30px}.personal h2{color:#a99bff}.work h2{color:#4fd6cf}.row{display:flex;gap:8px;margin-bottom:12px}.wide{flex:1;min-width:0}.app,.next{min-height:86px;border-radius:22px}.app{box-shadow:inset 0 1px 0 #ffffff1f}.app img{width:66px;height:66px;max-width:90%;object-fit:contain}.personal .app{background:linear-gradient(160deg,#2c2758,#1d1a3d)}.work .app{background:linear-gradient(160deg,#113a50,#0c2638)}.next{width:58px;background:#1b2440;color:#9fb0d8}.next svg{width:32px;height:32px}
        </style></head><body><main class="deck">
        <div class="switches">\(switches)</div>
        <p class="status">\(status)</p><hr><div class="columns">\(columns)</div>
        </main></body></html>
        """
    }

    private func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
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
